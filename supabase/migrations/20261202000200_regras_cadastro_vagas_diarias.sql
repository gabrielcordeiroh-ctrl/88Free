-- ====================================================================
-- 88Free: regras de cadastro, vagas, diárias, notificações e avaliações
-- ====================================================================
-- Revisão de 2026-12-02. Itens da revisão tratados aqui:
--   3   validação das transições de status da diária por papel
--   4   alocação única por vaga e trigger de avaliação sem ambiguidade
--   7   regra anti-CLT alinhada com o limite de 14 diárias em 30 dias
--   9   taxa de urgência em coluna própria, recalculada em UPDATE
--   10  vaga passa para 'concluida' quando a diária é paga
--   11  notificação de cancelamento para a outra parte
--   12  handle_new_user sem CPF/CNPJ falsos
--   13  datas no fuso America/Sao_Paulo
--
-- Ordem das triggers BEFORE em diarias_realizadas (ordem alfabética):
--   trg_validar_nova_alocacao       (INSERT)
--   trg_validar_transicao_alocacao  (UPDATE)
--   trigger_valida_anti_clt         (INSERT)
--   trigger_valida_limite_30_dias   (INSERT)
-- ====================================================================


-- ====================================================================
-- 1. Funções utilitárias
-- ====================================================================

CREATE OR REPLACE FUNCTION interno.documento_normalizado(p_valor TEXT, p_tamanho INT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
    -- Mantém só os dígitos. Retorna NULL se o tamanho estiver errado ou se
    -- todos os dígitos forem iguais (00000000000, 11111111111...).
    SELECT CASE
             WHEN length(d) = p_tamanho AND d !~ '^(.)\1*$' THEN d
           END
      FROM (SELECT regexp_replace(COALESCE(p_valor, ''), '[^0-9]', '', 'g') AS d) s;
$$;

CREATE OR REPLACE FUNCTION interno.formatar_data(p_momento TIMESTAMPTZ)
RETURNS TEXT
LANGUAGE sql STABLE
SET search_path = ''
AS $$
    SELECT to_char(p_momento AT TIME ZONE 'America/Sao_Paulo', 'DD/MM/YYYY "às" HH24:MI');
$$;

CREATE OR REPLACE FUNCTION interno.formatar_reais(p_valor NUMERIC)
RETURNS TEXT
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
    SELECT 'R$ ' || translate(to_char(COALESCE(p_valor, 0), 'FM999,999,990.00'), ',.', '.,');
$$;

-- Toda notificação passa por aqui. Informe trabalhador OU estabelecimento.
CREATE OR REPLACE FUNCTION interno.notificar(
    p_trabalhador_id UUID,
    p_estabelecimento_id UUID,
    p_vaga_id UUID,
    p_tipo TEXT,
    p_mensagem TEXT
)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER
SET search_path = ''
AS $$
    INSERT INTO public.notificacoes (trabalhador_id, estabelecimento_id, vaga_id, tipo, mensagem)
    VALUES (p_trabalhador_id, p_estabelecimento_id, p_vaga_id, p_tipo, p_mensagem);
$$;

-- Lê a vaga com FOR UPDATE. É SECURITY DEFINER porque o trabalhador não
-- tem permissão de UPDATE na vaga e o FOR UPDATE exige essa permissão.
CREATE OR REPLACE FUNCTION interno.travar_vaga(p_vaga_id UUID)
RETURNS public.vagas
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v public.vagas;
BEGIN
    SELECT * INTO v FROM public.vagas WHERE id = p_vaga_id FOR UPDATE;
    RETURN v;
END;
$$;


-- ====================================================================
-- 2. Cadastro (item 12)
-- ====================================================================
-- CPF, CNPJ e telefone ausentes ou inválidos ficam NULL. O trabalhador
-- só aceita vagas com CPF preenchido e o estabelecimento só publica vagas
-- com CNPJ preenchido (validações nas seções 3 e 4).
-- CPF ou CNPJ já cadastrado em outra conta faz o cadastro falhar pela
-- UNIQUE. O app deve checar isso antes de chamar o signUp.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_meta JSONB := COALESCE(NEW.raw_user_meta_data, '{}'::jsonb);
    v_tipo TEXT := COALESCE(NULLIF(btrim(v_meta->>'tipo_usuario'), ''), 'trabalhador');
BEGIN
    IF v_tipo = 'contratante' THEN
        INSERT INTO public.estabelecimentos (razao_social, cnpj, endereco, dono_id)
        VALUES (
            COALESCE(NULLIF(btrim(v_meta->>'razao_social'), ''), 'Estabelecimento não informado'),
            interno.documento_normalizado(v_meta->>'cnpj', 14),
            COALESCE(NULLIF(btrim(v_meta->>'endereco'), ''), 'Endereço não informado'),
            NEW.id
        );
    ELSE
        INSERT INTO public.profiles (id, full_name, cpf, phone, email, localizacao)
        VALUES (
            NEW.id,
            COALESCE(NULLIF(btrim(v_meta->>'full_name'), ''),
                     NULLIF(split_part(COALESCE(NEW.email, ''), '@', 1), ''),
                     'Nome não informado'),
            interno.documento_normalizado(v_meta->>'cpf', 11),
            NULLIF(regexp_replace(COALESCE(v_meta->>'phone', ''), '[^0-9]', '', 'g'), ''),
            COALESCE(NEW.email, ''),
            NULL  -- coordenadas enviadas depois pelo app
        )
        ON CONFLICT (id) DO NOTHING;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
    AFTER INSERT ON auth.users
    FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();


-- ====================================================================
-- 3. Vagas: valores, urgência e proteção de campos (item 9)
-- ====================================================================
-- Regras:
-- * valor_pagamento é o valor-base do trabalhador e não é mais alterado
--   pela urgência.
-- * taxa_urgencia = valor_pagamento x 20% quando a diária começa em menos
--   de 48 h. É calculada no INSERT e de novo em todo UPDATE de valor ou
--   data. Depois de cobrada ela não diminui: adiar a data ou baixar o
--   valor não remove a taxa.
-- * O estabelecimento só altera valor, data, duração e função enquanto a
--   vaga está 'aberta' (sem trabalhador). Com trabalhador alocado é
--   preciso cancelar e publicar outra vaga.
-- * O estabelecimento só muda o status para 'cancelada'. Os outros status
--   são controlados pelas triggers de diarias_realizadas.
-- * adicional_clima acompanha o valor_pagamento quando já existe.
-- Esta função é SECURITY INVOKER para que interno.eh_cliente() enxergue
-- o papel de quem fez o comando.
CREATE OR REPLACE FUNCTION public.calcular_valores_vaga()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
    p public.parametros_plataforma := interno.parametros();
    v_cliente BOOLEAN := interno.eh_cliente();
    v_taxa NUMERIC(10, 2);
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF v_cliente THEN
            IF NEW.data_diaria <= NOW() THEN
                RAISE EXCEPTION 'A data da diária precisa estar no futuro.';
            END IF;
            IF NOT EXISTS (SELECT 1 FROM public.estabelecimentos e
                            WHERE e.id = NEW.estabelecimento_id AND e.cnpj IS NOT NULL) THEN
                RAISE EXCEPTION 'Cadastre o CNPJ do estabelecimento antes de publicar vagas.';
            END IF;
        END IF;

        NEW.taxa_urgencia := 0;
        NEW.clima_atual := NEW.clima_na_solicitacao;
        NEW.clima_atualizado_em := NOW();
        NEW.clima_no_dia := NULL;

        -- Parte 2, clima ruim na solicitação: o estabelecimento paga o adicional.
        IF NEW.clima_na_solicitacao = 'ruim' THEN
            NEW.adicional_clima := round(NEW.valor_pagamento * p.adicional_clima_percentual, 2);
            NEW.adicional_clima_origem := 'estabelecimento';
        ELSE
            NEW.adicional_clima := 0;
            NEW.adicional_clima_origem := NULL;
        END IF;
    ELSE
        IF v_cliente THEN
            IF OLD.status IN ('cancelada', 'concluida') THEN
                RAISE EXCEPTION 'A vaga está % e não pode ser alterada.', OLD.status;
            END IF;

            IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status <> 'cancelada' THEN
                RAISE EXCEPTION 'O estabelecimento só pode mudar o status da vaga para cancelada.';
            END IF;

            IF (NEW.valor_pagamento, NEW.data_diaria, NEW.duracao_prevista_minutos, NEW.funcao_id)
               IS DISTINCT FROM
               (OLD.valor_pagamento, OLD.data_diaria, OLD.duracao_prevista_minutos, OLD.funcao_id) THEN
                IF OLD.status <> 'aberta' THEN
                    RAISE EXCEPTION 'Valor, data, duração e função só mudam enquanto a vaga está aberta, sem trabalhador alocado.';
                END IF;
                IF NEW.data_diaria <= NOW() THEN
                    RAISE EXCEPTION 'A data da diária precisa estar no futuro.';
                END IF;
            END IF;
        END IF;

        IF NEW.valor_pagamento <> OLD.valor_pagamento AND NEW.adicional_clima > 0 THEN
            NEW.adicional_clima := round(NEW.valor_pagamento * p.adicional_clima_percentual, 2);
        END IF;

        NEW.updated_at := NOW();
    END IF;

    -- Taxa de urgência
    IF TG_OP = 'INSERT'
       OR NEW.valor_pagamento <> OLD.valor_pagamento
       OR NEW.data_diaria <> OLD.data_diaria THEN
        IF NEW.data_diaria - NOW() < make_interval(hours => p.antecedencia_minima_horas) THEN
            v_taxa := round(NEW.valor_pagamento * p.taxa_urgencia_percentual, 2);
        ELSE
            v_taxa := 0;
        END IF;

        IF TG_OP = 'INSERT' THEN
            NEW.taxa_urgencia := v_taxa;
        ELSE
            NEW.taxa_urgencia := GREATEST(OLD.taxa_urgencia, v_taxa);
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

-- Remove a regra antiga, que somava os 20% em valor_pagamento.
DROP TRIGGER IF EXISTS trigger_urgencia_vaga ON public.vagas;
DROP FUNCTION IF EXISTS public.aplica_taxa_urgencia_vaga();

DROP TRIGGER IF EXISTS trg_calcular_valores_vaga ON public.vagas;
CREATE TRIGGER trg_calcular_valores_vaga
    BEFORE INSERT OR UPDATE ON public.vagas
    FOR EACH ROW
    EXECUTE FUNCTION public.calcular_valores_vaga();

-- Guarda o clima informado pelo estabelecimento no histórico.
CREATE OR REPLACE FUNCTION public.registrar_clima_inicial_vaga()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    INSERT INTO public.historico_clima_vaga (vaga_id, clima, fonte, registrado_em)
    VALUES (NEW.id, NEW.clima_na_solicitacao, 'estabelecimento', NEW.created_at);
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_registrar_clima_inicial_vaga ON public.vagas;
CREATE TRIGGER trg_registrar_clima_inicial_vaga
    AFTER INSERT ON public.vagas
    FOR EACH ROW
    EXECUTE FUNCTION public.registrar_clima_inicial_vaga();

-- Vaga cancelada cancela a alocação ativa. SECURITY INVOKER: quando o
-- dono cancela pelo app, a alocação é cancelada com as regras do dono
-- (só antes do início da jornada) e cancelado_por = 'estabelecimento'.
CREATE OR REPLACE FUNCTION public.cancelar_alocacao_da_vaga()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    IF NEW.status = 'cancelada' AND OLD.status <> 'cancelada' THEN
        UPDATE public.diarias_realizadas
           SET status_alocacao = 'cancelado'
         WHERE vaga_id = NEW.id
           AND status_alocacao <> 'cancelado';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_cancelar_alocacao_da_vaga ON public.vagas;
CREATE TRIGGER trg_cancelar_alocacao_da_vaga
    AFTER UPDATE OF status ON public.vagas
    FOR EACH ROW
    EXECUTE FUNCTION public.cancelar_alocacao_da_vaga();


-- ====================================================================
-- 4. Diárias: nova alocação e transições de status (itens 3 e 4)
-- ====================================================================

-- Validação ao aceitar uma vaga. A vaga é travada com FOR UPDATE, e o
-- índice uq_diarias_uma_ativa_por_vaga cobre o caso de dois aceites
-- simultâneos.
CREATE OR REPLACE FUNCTION public.validar_nova_alocacao()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
    v public.vagas;
BEGIN
    v := interno.travar_vaga(NEW.vaga_id);
    IF v.id IS NULL THEN
        RAISE EXCEPTION 'Vaga não encontrada.';
    END IF;

    IF interno.eh_cliente() THEN
        -- A política de INSERT também exige isso, mas as triggers BEFORE
        -- rodam antes do RLS. Sem esta checagem a mensagem seria a do CPF.
        IF NEW.trabalhador_id IS DISTINCT FROM (SELECT auth.uid()) THEN
            RAISE EXCEPTION 'Você só pode aceitar vagas em seu próprio nome.';
        END IF;
        IF v.data_diaria <= NOW() THEN
            RAISE EXCEPTION 'Esta vaga já começou ou já passou.';
        END IF;
    END IF;

    IF NEW.status_alocacao IS DISTINCT FROM 'confirmado' THEN
        RAISE EXCEPTION 'Uma alocação nova sempre começa com status confirmado.';
    END IF;

    IF v.status <> 'aberta' THEN
        RAISE EXCEPTION 'A vaga não está aberta (status atual: %).', v.status;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.profiles p
                    WHERE p.id = NEW.trabalhador_id AND p.cpf IS NOT NULL) THEN
        RAISE EXCEPTION 'Complete o CPF no perfil de trabalhador antes de aceitar vagas.';
    END IF;

    NEW.cancelado_por := NULL;
    NEW.cancelado_em := NULL;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validar_nova_alocacao ON public.diarias_realizadas;
CREATE TRIGGER trg_validar_nova_alocacao
    BEFORE INSERT ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.validar_nova_alocacao();

-- Matriz de transições:
--   de            para          quem pode
--   confirmado    cancelado     trabalhador, estabelecimento, plataforma
--   confirmado    em_andamento  só o ponto digital (confirmar_inicio_jornada)
--   em_andamento  pago          estabelecimento ou plataforma, com jornada encerrada
--   em_andamento  cancelado     só a plataforma (suporte)
-- 'pago' e 'cancelado' são finais.
CREATE OR REPLACE FUNCTION public.validar_transicao_alocacao()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
    v_cliente BOOLEAN := interno.eh_cliente();
    v_eh_trabalhador BOOLEAN := NEW.trabalhador_id = (SELECT auth.uid());
    v_eh_dono BOOLEAN := interno.eh_dono_da_vaga(NEW.vaga_id);
    v_status_jornada public.status_jornada;
    v_inicio TIMESTAMPTZ;
BEGIN
    IF NEW.vaga_id <> OLD.vaga_id OR NEW.trabalhador_id <> OLD.trabalhador_id THEN
        RAISE EXCEPTION 'Vaga e trabalhador de uma alocação não podem ser trocados.';
    END IF;

    IF NEW.status_alocacao = OLD.status_alocacao THEN
        NEW.updated_at := NOW();
        RETURN NEW;
    END IF;

    IF (OLD.status_alocacao, NEW.status_alocacao) NOT IN (
           ('confirmado', 'cancelado'),
           ('confirmado', 'em_andamento'),
           ('em_andamento', 'pago'),
           ('em_andamento', 'cancelado')) THEN
        RAISE EXCEPTION 'Transição de status inválida: % para %.', OLD.status_alocacao, NEW.status_alocacao;
    END IF;

    SELECT j.status, j.inicio_confirmado_em
      INTO v_status_jornada, v_inicio
      FROM public.jornadas j
     WHERE j.diaria_id = NEW.id;

    IF NEW.status_alocacao = 'cancelado' THEN
        IF v_cliente THEN
            IF OLD.status_alocacao <> 'confirmado' THEN
                RAISE EXCEPTION 'Depois do início da jornada a diária só pode ser cancelada pelo suporte da 88Free.';
            END IF;
            NEW.cancelado_por := CASE
                                   WHEN v_eh_trabalhador THEN 'trabalhador'
                                   WHEN v_eh_dono THEN 'estabelecimento'
                                 END::public.ator_cancelamento;
            IF NEW.cancelado_por IS NULL THEN
                RAISE EXCEPTION 'Sem permissão para cancelar esta diária.';
            END IF;
        ELSE
            NEW.cancelado_por := COALESCE(NEW.cancelado_por, 'plataforma');
        END IF;
        NEW.cancelado_em := NOW();

    ELSIF NEW.status_alocacao = 'em_andamento' THEN
        IF v_cliente THEN
            RAISE EXCEPTION 'O início da diária é registrado pelo ponto digital (confirmar_inicio_jornada).';
        END IF;
        IF v_inicio IS NULL THEN
            RAISE EXCEPTION 'O início da jornada ainda não foi confirmado.';
        END IF;

    ELSIF NEW.status_alocacao = 'pago' THEN
        IF v_cliente AND NOT v_eh_dono THEN
            RAISE EXCEPTION 'Somente o estabelecimento registra o pagamento da diária.';
        END IF;
        IF v_status_jornada IS DISTINCT FROM 'encerrada' THEN
            RAISE EXCEPTION 'Encerre a jornada no ponto digital antes de registrar o pagamento.';
        END IF;
    END IF;

    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validar_transicao_alocacao ON public.diarias_realizadas;
CREATE TRIGGER trg_validar_transicao_alocacao
    BEFORE UPDATE ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.validar_transicao_alocacao();


-- ====================================================================
-- 5. Regras anti-vínculo (item 7)
-- ====================================================================
-- Decisão: o intervalo mínimo passa a ser "dia sim, dia não". No mesmo
-- estabelecimento, duas diárias do mesmo trabalhador precisam estar a
-- pelo menos 2 dias de distância (diferença de datas >= 2). Ficam
-- bloqueados o mesmo dia e dias consecutivos.
--
-- A regra antiga usava "<= 2" e exigia 3 dias de distância. Com ela o
-- máximo possível era 10 diárias em 30 dias e o limite de 14 nunca era
-- alcançado. A mensagem de erro antiga já falava em "intervalo menor que
-- 2 dias", então o código passou a seguir a mensagem.
--
-- Com dia sim, dia não, cabem até 15 diárias em 30 dias, e o limite de
-- 14 por qualquer período de 30 dias volta a valer. Os dois números
-- ficam em parametros_plataforma (intervalo_minimo_dias e
-- limite_diarias_30_dias).
--
-- As duas regras valem só no INSERT: é o único momento em que uma
-- alocação entra em 'confirmado'. As datas são comparadas no horário de
-- Brasília.

CREATE OR REPLACE FUNCTION public.check_regra_consecutiva_anti_clt()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_estabelecimento_id UUID;
    v_dia DATE;
    v_intervalo INT := (interno.parametros()).intervalo_minimo_dias;
    v_conflito DATE;
BEGIN
    SELECT v.estabelecimento_id, interno.data_local(v.data_diaria)
      INTO v_estabelecimento_id, v_dia
      FROM public.vagas v
     WHERE v.id = NEW.vaga_id;

    SELECT interno.data_local(v.data_diaria)
      INTO v_conflito
      FROM public.diarias_realizadas dr
      JOIN public.vagas v ON v.id = dr.vaga_id
     WHERE dr.trabalhador_id = NEW.trabalhador_id
       AND v.estabelecimento_id = v_estabelecimento_id
       AND dr.status_alocacao IN ('confirmado', 'em_andamento', 'pago')
       AND abs(interno.data_local(v.data_diaria) - v_dia) < v_intervalo
     LIMIT 1;

    IF v_conflito IS NOT NULL THEN
        RAISE EXCEPTION 'Regra anti-CLT: no mesmo estabelecimento as diárias precisam ter pelo menos % dias de distância. Já existe diária em %.',
            v_intervalo, to_char(v_conflito, 'DD/MM/YYYY');
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trigger_valida_anti_clt ON public.diarias_realizadas;
CREATE TRIGGER trigger_valida_anti_clt
    BEFORE INSERT ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.check_regra_consecutiva_anti_clt();

-- Limite de diárias em qualquer janela de 30 dias que contenha a nova
-- diária. A regra antiga contava a partir de NOW() e ignorava diárias
-- futuras fora da janela. Esta testa as 30 janelas possíveis.
CREATE OR REPLACE FUNCTION public.check_limite_diarias_30_dias()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_estabelecimento_id UUID;
    v_dia DATE;
    v_limite INT := (interno.parametros()).limite_diarias_30_dias;
    v_maximo INT;
BEGIN
    SELECT v.estabelecimento_id, interno.data_local(v.data_diaria)
      INTO v_estabelecimento_id, v_dia
      FROM public.vagas v
     WHERE v.id = NEW.vaga_id;

    WITH existentes AS (
        SELECT interno.data_local(v.data_diaria) AS dia
          FROM public.diarias_realizadas dr
          JOIN public.vagas v ON v.id = dr.vaga_id
         WHERE dr.trabalhador_id = NEW.trabalhador_id
           AND v.estabelecimento_id = v_estabelecimento_id
           AND dr.status_alocacao IN ('confirmado', 'em_andamento', 'pago')
           AND interno.data_local(v.data_diaria) BETWEEN v_dia - 29 AND v_dia + 29
    )
    SELECT COALESCE(max(c.qtd), 0)
      INTO v_maximo
      FROM generate_series(0, 29) AS g(desloc)
      CROSS JOIN LATERAL (
          SELECT count(*)::INT AS qtd
            FROM existentes e
           WHERE e.dia BETWEEN v_dia - g.desloc AND v_dia - g.desloc + 29
      ) c;

    IF v_maximo >= v_limite THEN
        RAISE EXCEPTION 'Bloqueio de vínculo: o limite de % diárias em 30 dias no mesmo estabelecimento foi atingido.', v_limite;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trigger_valida_vinculo_15_dias ON public.diarias_realizadas;
DROP FUNCTION IF EXISTS public.check_limite_vinculo_15_dias();

DROP TRIGGER IF EXISTS trigger_valida_limite_30_dias ON public.diarias_realizadas;
CREATE TRIGGER trigger_valida_limite_30_dias
    BEFORE INSERT ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.check_limite_diarias_30_dias();


-- ====================================================================
-- 6. Status da vaga e notificações (itens 10 e 11)
-- ====================================================================

CREATE OR REPLACE FUNCTION public.sincronizar_status_vaga_apos_match()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NEW.status_alocacao = 'confirmado' THEN
        UPDATE public.vagas SET status = 'preenchida'
         WHERE id = NEW.vaga_id AND status = 'aberta';

    ELSIF NEW.status_alocacao = 'cancelado' THEN
        -- Volta a ficar aberta se ainda há tempo. Se a data já passou, a
        -- vaga é encerrada como cancelada.
        UPDATE public.vagas
           SET status = CASE WHEN data_diaria > NOW() THEN 'aberta' ELSE 'cancelada' END
         WHERE id = NEW.vaga_id AND status = 'preenchida';

    ELSIF NEW.status_alocacao = 'pago' THEN
        -- Item 10
        UPDATE public.vagas SET status = 'concluida'
         WHERE id = NEW.vaga_id AND status <> 'concluida';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sincronizar_status_vaga ON public.diarias_realizadas;
CREATE TRIGGER trg_sincronizar_status_vaga
    AFTER INSERT OR UPDATE OF status_alocacao ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.sincronizar_status_vaga_apos_match();

-- Notificações de aceite e de cancelamento. As de ponto digital, clima e
-- pagamento são geradas pelas funções desses módulos.
CREATE OR REPLACE FUNCTION public.gera_notificacao_diaria()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_estabelecimento_id UUID;
    v_estabelecimento_nome TEXT;
    v_funcao TEXT;
    v_data TEXT;
    v_trabalhador_nome TEXT;
BEGIN
    SELECT e.id, e.razao_social, f.nome_funcao, interno.formatar_data(v.data_diaria)
      INTO v_estabelecimento_id, v_estabelecimento_nome, v_funcao, v_data
      FROM public.vagas v
      JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
      JOIN public.funcoes f ON f.id = v.funcao_id
     WHERE v.id = NEW.vaga_id;

    SELECT split_part(p.full_name, ' ', 1) INTO v_trabalhador_nome
      FROM public.profiles p WHERE p.id = NEW.trabalhador_id;

    -- Aceite
    IF TG_OP = 'INSERT' AND NEW.status_alocacao = 'confirmado' THEN
        PERFORM interno.notificar(NEW.trabalhador_id, NULL, NEW.vaga_id, 'vaga_confirmada',
            format('Vaga aprovada no %s, vamo trabalhar! %s em %s.', v_estabelecimento_nome, v_funcao, v_data));
        PERFORM interno.notificar(NULL, v_estabelecimento_id, NEW.vaga_id, 'vaga_aceita',
            format('%s aceitou a vaga de %s em %s.', v_trabalhador_nome, v_funcao, v_data));
    END IF;

    -- Cancelamento: avisa a outra parte (item 11)
    IF TG_OP = 'UPDATE' AND NEW.status_alocacao = 'cancelado' AND OLD.status_alocacao <> 'cancelado' THEN
        IF NEW.cancelado_por = 'trabalhador' THEN
            PERFORM interno.notificar(NULL, v_estabelecimento_id, NEW.vaga_id, 'cancelamento_trabalhador',
                format('%s cancelou a diária de %s em %s. A vaga voltou a ficar aberta.', v_trabalhador_nome, v_funcao, v_data));
        ELSIF NEW.cancelado_por = 'estabelecimento' THEN
            PERFORM interno.notificar(NEW.trabalhador_id, NULL, NEW.vaga_id, 'cancelamento_estabelecimento',
                format('Poxa, o %s cancelou a diária de %s em %s.', v_estabelecimento_nome, v_funcao, v_data));
        ELSE
            PERFORM interno.notificar(NEW.trabalhador_id, NULL, NEW.vaga_id, 'cancelamento_plataforma',
                format('A 88Free cancelou a diária de %s em %s no %s.', v_funcao, v_data, v_estabelecimento_nome));
            PERFORM interno.notificar(NULL, v_estabelecimento_id, NEW.vaga_id, 'cancelamento_plataforma',
                format('A 88Free cancelou a diária de %s com %s em %s.', v_funcao, v_trabalhador_nome, v_data));
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trigger_notifica_match ON public.diarias_realizadas;
CREATE TRIGGER trigger_notifica_match
    AFTER INSERT OR UPDATE OF status_alocacao ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.gera_notificacao_diaria();


-- ====================================================================
-- 7. Avaliações (item 4)
-- ====================================================================
-- A leitura antiga fazia SELECT ... INTO por vaga_id e podia pegar uma
-- alocação cancelada. Agora a busca é pela diária paga da vaga (só existe
-- uma, pelo índice uq_diarias_uma_ativa_por_vaga), e o avaliado precisa
-- ser a outra parte da diária. Isso também impede autoavaliação.
CREATE OR REPLACE FUNCTION public.validar_status_diaria_para_avaliacao()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_trabalhador_id UUID;
    v_estabelecimento_id UUID;
BEGIN
    SELECT dr.trabalhador_id, v.estabelecimento_id
      INTO v_trabalhador_id, v_estabelecimento_id
      FROM public.diarias_realizadas dr
      JOIN public.vagas v ON v.id = dr.vaga_id
     WHERE dr.vaga_id = NEW.vaga_id
       AND dr.status_alocacao = 'pago';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Apenas diárias concluídas e pagas podem receber avaliações.';
    END IF;

    IF NEW.avaliador_perfil_id IS NOT NULL THEN
        IF NEW.avaliador_perfil_id <> v_trabalhador_id
           OR NEW.avaliado_estabelecimento_id IS DISTINCT FROM v_estabelecimento_id THEN
            RAISE EXCEPTION 'O trabalhador só avalia o estabelecimento da diária que realizou.';
        END IF;
    ELSE
        IF NEW.avaliador_estabelecimento_id <> v_estabelecimento_id
           OR NEW.avaliado_perfil_id IS DISTINCT FROM v_trabalhador_id THEN
            RAISE EXCEPTION 'O estabelecimento só avalia o trabalhador que realizou a diária.';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tg_validar_status_diaria_avaliacao ON public.avaliacoes;
CREATE TRIGGER tg_validar_status_diaria_avaliacao
    BEFORE INSERT ON public.avaliacoes
    FOR EACH ROW
    EXECUTE FUNCTION public.validar_status_diaria_para_avaliacao();
