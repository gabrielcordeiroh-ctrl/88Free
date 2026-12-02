-- ====================================================================
-- 88Free: financeiro, saque, uniforme e perfis públicos
-- ====================================================================
-- Revisão de 2026-12-02. Item 8 da revisão e capitalização (parte 2).
--
-- Separação dos valores de uma diária:
--   valor_pagamento       vai para o trabalhador (entrada_diaria)
--   adicional_clima       pago pelo estabelecimento. Vai para o
--                         trabalhador se o clima do dia for ruim
--                         (adicional_clima). Se for bom, fica com a 88Free
--                         (receita retencao_clima)
--   horas extras aceitas  vão para o trabalhador (hora_extra)
--   taxa_urgencia         paga pelo estabelecimento, receita da 88Free
--
-- Extrato do trabalhador (transacoes_financeiras):
--   créditos: entrada_diaria, adicional_clima, hora_extra, estorno
--   débitos:  saque, taxa
--   saldo = créditos - débitos
-- 'estorno' é a devolução de um débito ao trabalhador, por exemplo um
-- PIX de saque que falhou no gateway. É lançado pela service_role.
-- ====================================================================


-- ====================================================================
-- 1. Saldo
-- ====================================================================

CREATE OR REPLACE FUNCTION interno.saldo_trabalhador(p_trabalhador_id UUID)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT COALESCE(sum(
               CASE
                   WHEN t.tipo::TEXT IN ('entrada_diaria', 'adicional_clima', 'hora_extra', 'estorno') THEN t.valor
                   WHEN t.tipo::TEXT IN ('saque', 'taxa') THEN -t.valor
                   ELSE 0
               END), 0)
      FROM public.transacoes_financeiras t
     WHERE t.trabalhador_id = p_trabalhador_id;
$$;

-- A view antiga somava só entrada_diaria e saque e era executada com os
-- privilégios do dono, então qualquer usuário autenticado lia o saldo de
-- todos. Agora ela usa security_invoker e respeita o RLS do extrato.
CREATE OR REPLACE VIEW public.vw_saldos_trabalhadores WITH (security_invoker = true) AS
SELECT
    t.trabalhador_id,
    COALESCE(sum(
        CASE
            WHEN t.tipo::TEXT IN ('entrada_diaria', 'adicional_clima', 'hora_extra', 'estorno') THEN t.valor
            WHEN t.tipo::TEXT IN ('saque', 'taxa') THEN -t.valor
            ELSE 0
        END), 0) AS saldo_atual,
    max(t.created_at) AS ultima_movimentacao
FROM public.transacoes_financeiras t
GROUP BY t.trabalhador_id;

CREATE OR REPLACE FUNCTION public.obter_meu_saldo()
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT interno.saldo_trabalhador((SELECT auth.uid()));
$$;

-- Defesa final contra saldo negativo. Vale para qualquer débito, venha
-- da função de saque ou da service_role. O advisory lock por trabalhador
-- serializa débitos simultâneos. A versão anterior usava FOR UPDATE nas
-- transações existentes, que não bloqueia nada quando o extrato está
-- vazio nem impede inserções concorrentes.
CREATE OR REPLACE FUNCTION public.validar_saldo_saque()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_saldo NUMERIC;
BEGIN
    IF NEW.tipo::TEXT IN ('saque', 'taxa') THEN
        PERFORM pg_advisory_xact_lock(hashtextextended(NEW.trabalhador_id::TEXT, 0));
        v_saldo := interno.saldo_trabalhador(NEW.trabalhador_id);
        IF v_saldo < NEW.valor THEN
            RAISE EXCEPTION 'Saldo insuficiente para este débito. Saldo disponível: %.', interno.formatar_reais(v_saldo);
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tg_validar_saldo_antes_de_sacar ON public.transacoes_financeiras;
CREATE TRIGGER tg_validar_saldo_antes_de_sacar
    BEFORE INSERT ON public.transacoes_financeiras
    FOR EACH ROW
    EXECUTE FUNCTION public.validar_saldo_saque();


-- ====================================================================
-- 2. Uniforme
-- ====================================================================
-- Benefício do uniformizado: o trabalhador precisa ter um pedido de
-- uniforme entregue e a jornada mais recente com início confirmado nos
-- últimos validade_uso_uniforme_dias dias precisa ter o uniforme
-- confirmado pelo ADM. A declaração do trabalhador sozinha não conta.

CREATE OR REPLACE FUNCTION interno.possui_uniforme(p_trabalhador_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.pedidos_uniforme pu
         WHERE pu.trabalhador_id = p_trabalhador_id
           AND pu.status = 'entregue'
    );
$$;

CREATE OR REPLACE FUNCTION interno.trabalhador_uniformizado(p_trabalhador_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT interno.possui_uniforme(p_trabalhador_id)
       AND COALESCE((
            SELECT j.uniforme_confirmado
              FROM public.jornadas j
              JOIN public.diarias_realizadas dr ON dr.id = j.diaria_id
             WHERE dr.trabalhador_id = p_trabalhador_id
               AND j.inicio_confirmado_em >= NOW() - make_interval(days => (interno.parametros()).validade_uso_uniforme_dias)
             ORDER BY j.inicio_confirmado_em DESC
             LIMIT 1
           ), FALSE);
$$;

-- Aplica o desconto do uniformizado a uma taxa cobrada do trabalhador.
-- Toda taxa futura cobrada do trabalhador deve passar por esta função.
CREATE OR REPLACE FUNCTION interno.aplicar_beneficio_uniforme(p_trabalhador_id UUID, p_valor NUMERIC)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT CASE
             WHEN interno.trabalhador_uniformizado(p_trabalhador_id)
               THEN round(p_valor * (1 - (interno.parametros()).desconto_uniformizado_percentual), 2)
             ELSE p_valor
           END;
$$;

CREATE OR REPLACE FUNCTION public.meu_status_uniforme()
RETURNS TABLE (
    possui_uniforme BOOLEAN,
    beneficio_ativo BOOLEAN,
    desconto_percentual NUMERIC,
    ultima_jornada_uniformizada TIMESTAMPTZ
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT interno.possui_uniforme((SELECT auth.uid())),
           interno.trabalhador_uniformizado((SELECT auth.uid())),
           (interno.parametros()).desconto_uniformizado_percentual,
           (SELECT max(j.inicio_confirmado_em)
              FROM public.jornadas j
              JOIN public.diarias_realizadas dr ON dr.id = j.diaria_id
             WHERE dr.trabalhador_id = (SELECT auth.uid())
               AND j.uniforme_confirmado);
$$;

-- Pedido de uniforme. O app envia produto, tamanho e quantidade. O valor
-- vem do catálogo. Pagamento, envio e entrega são atualizados pela
-- service_role (gateway e logística). O trabalhador só cancela pedido
-- pendente.
--   pendente -> pago -> enviado -> entregue
--   pendente -> cancelado
CREATE OR REPLACE FUNCTION public.validar_pedido_uniforme()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
    v_produto public.produtos_uniforme;
BEGIN
    IF TG_OP = 'INSERT' THEN
        SELECT * INTO v_produto FROM public.produtos_uniforme WHERE id = NEW.produto_id;
        IF NOT FOUND OR NOT v_produto.ativo THEN
            RAISE EXCEPTION 'Produto de uniforme indisponível.';
        END IF;
        IF NOT (NEW.tamanho = ANY (v_produto.tamanhos)) THEN
            RAISE EXCEPTION 'Tamanho % indisponível. Tamanhos: %.', NEW.tamanho, array_to_string(v_produto.tamanhos, ', ');
        END IF;
        NEW.status := 'pendente';
        NEW.valor_total := v_produto.preco * NEW.quantidade;
        NEW.pago_em := NULL;
        NEW.entregue_em := NULL;
        RETURN NEW;
    END IF;

    IF NEW.status = OLD.status THEN
        RETURN NEW;
    END IF;

    IF interno.eh_cliente() AND NOT (OLD.status = 'pendente' AND NEW.status = 'cancelado') THEN
        RAISE EXCEPTION 'Pelo app só é possível cancelar um pedido pendente.';
    END IF;

    IF (OLD.status::TEXT, NEW.status::TEXT) NOT IN (
           ('pendente', 'pago'), ('pendente', 'cancelado'),
           ('pago', 'enviado'), ('enviado', 'entregue')) THEN
        RAISE EXCEPTION 'Transição de pedido inválida: % para %.', OLD.status, NEW.status;
    END IF;

    IF NEW.status = 'pago' THEN
        NEW.pago_em := NOW();
    ELSIF NEW.status = 'entregue' THEN
        NEW.entregue_em := NOW();
    END IF;
    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validar_pedido_uniforme ON public.pedidos_uniforme;
CREATE TRIGGER trg_validar_pedido_uniforme
    BEFORE INSERT OR UPDATE ON public.pedidos_uniforme
    FOR EACH ROW
    EXECUTE FUNCTION public.validar_pedido_uniforme();

CREATE OR REPLACE FUNCTION public.registrar_receita_uniforme()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NEW.status = 'pago' AND OLD.status <> 'pago' THEN
        INSERT INTO public.receitas_plataforma (origem, valor, trabalhador_id, referencia_id, descricao)
        VALUES ('venda_uniforme', NEW.valor_total, NEW.trabalhador_id, NEW.id,
                format('Pedido de uniforme, %s unidade(s), tamanho %s', NEW.quantidade, NEW.tamanho));
    END IF;
    IF NEW.status = 'entregue' AND OLD.status <> 'entregue' THEN
        PERFORM interno.notificar(NEW.trabalhador_id, NULL, NULL, 'uniforme_entregue',
            'Seu uniforme 88Free foi entregue. Trabalhe uniformizado e peça ao ADM para confirmar no início da diária: você ganha desconto nas taxas.');
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_registrar_receita_uniforme ON public.pedidos_uniforme;
CREATE TRIGGER trg_registrar_receita_uniforme
    AFTER UPDATE OF status ON public.pedidos_uniforme
    FOR EACH ROW
    EXECUTE FUNCTION public.registrar_receita_uniforme();


-- ====================================================================
-- 3. Saque com janelas e taxa
-- ====================================================================

CREATE OR REPLACE FUNCTION interno.saque_na_janela(p_momento TIMESTAMPTZ)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.janelas_saque j
         WHERE j.ativo
           AND j.dia_semana = extract(dow FROM (p_momento AT TIME ZONE 'America/Sao_Paulo'))::INT
           AND (p_momento AT TIME ZONE 'America/Sao_Paulo')::TIME >= j.hora_inicio
           AND (p_momento AT TIME ZONE 'America/Sao_Paulo')::TIME < j.hora_fim
    );
$$;

-- Prévia para o app mostrar a taxa antes de confirmar o saque.
CREATE OR REPLACE FUNCTION public.simular_saque(p_valor NUMERIC)
RETURNS TABLE (
    dentro_da_janela BOOLEAN,
    taxa NUMERIC,
    desconto_uniforme_aplicado BOOLEAN,
    saldo_atual NUMERIC,
    saldo_apos_saque NUMERIC
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := (SELECT auth.uid());
    v_janela BOOLEAN := interno.saque_na_janela(NOW());
    v_taxa_cheia NUMERIC := CASE WHEN v_janela THEN 0 ELSE (interno.parametros()).taxa_saque_fora_janela END;
    v_taxa NUMERIC := interno.aplicar_beneficio_uniforme(v_uid, v_taxa_cheia);
    v_saldo NUMERIC := interno.saldo_trabalhador(v_uid);
BEGIN
    RETURN QUERY SELECT v_janela, v_taxa, v_taxa < v_taxa_cheia, v_saldo, v_saldo - COALESCE(p_valor, 0) - v_taxa;
END;
$$;

-- Único caminho de saque pelo app. Lança o saque e, fora da janela, a
-- taxa (com o desconto do uniformizado) e a receita da 88Free. O envio
-- do PIX é feito pelo gateway fora do banco.
CREATE OR REPLACE FUNCTION public.solicitar_saque(p_valor NUMERIC)
RETURNS TABLE (
    saque_id UUID,
    valor_saque NUMERIC,
    taxa NUMERIC,
    saldo_restante NUMERIC
)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
#variable_conflict use_column
DECLARE
    v_uid UUID := (SELECT auth.uid());
    v_taxa NUMERIC(10, 2) := 0;
    v_saldo NUMERIC;
    v_saque_id UUID;
BEGIN
    IF v_uid IS NULL OR NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = v_uid) THEN
        RAISE EXCEPTION 'Somente trabalhadores podem solicitar saque.';
    END IF;
    IF p_valor IS NULL OR p_valor <= 0 THEN
        RAISE EXCEPTION 'Informe um valor de saque maior que zero.';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(v_uid::TEXT, 0));

    IF NOT interno.saque_na_janela(NOW()) THEN
        v_taxa := interno.aplicar_beneficio_uniforme(v_uid, (interno.parametros()).taxa_saque_fora_janela);
    END IF;

    v_saldo := interno.saldo_trabalhador(v_uid);
    IF v_saldo < p_valor + v_taxa THEN
        RAISE EXCEPTION 'Saldo insuficiente. Saldo: %, saque: %, taxa de saque fora da janela: %.',
            interno.formatar_reais(v_saldo), interno.formatar_reais(p_valor), interno.formatar_reais(v_taxa);
    END IF;

    INSERT INTO public.transacoes_financeiras (trabalhador_id, valor, tipo, descricao)
    VALUES (v_uid, p_valor, 'saque', 'Solicitação de saque PIX')
    RETURNING id INTO v_saque_id;

    IF v_taxa > 0 THEN
        INSERT INTO public.transacoes_financeiras (trabalhador_id, valor, tipo, descricao)
        VALUES (v_uid, v_taxa, 'taxa', 'Taxa de saque fora da janela');

        INSERT INTO public.receitas_plataforma (origem, valor, trabalhador_id, referencia_id, descricao)
        VALUES ('taxa_saque', v_taxa, v_uid, v_saque_id, 'Taxa de saque fora da janela');
    END IF;

    RETURN QUERY SELECT v_saque_id, p_valor, v_taxa, v_saldo - p_valor - v_taxa;
END;
$$;


-- ====================================================================
-- 4. Fechamento da diária e crédito
-- ====================================================================

CREATE OR REPLACE FUNCTION interno.calcular_fechamento(p_diaria_id UUID)
RETURNS TABLE (
    valor_base NUMERIC,
    taxa_urgencia NUMERIC,
    adicional_clima NUMERIC,
    clima_considerado public.clima_locomocao,
    adicional_clima_trabalhador NUMERIC,
    retencao_clima_plataforma NUMERIC,
    valor_horas_extras NUMERIC,
    total_trabalhador NUMERIC,
    total_estabelecimento NUMERIC,
    receita_plataforma NUMERIC
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    WITH base AS (
        SELECT v.valor_pagamento AS vb,
               v.taxa_urgencia AS tu,
               v.adicional_clima AS ac,
               COALESCE(v.clima_no_dia, v.clima_atual, v.clima_na_solicitacao) AS clima,
               COALESCE((SELECT sum(he.valor_adicional)
                           FROM public.jornadas j
                           JOIN public.horas_extras he ON he.jornada_id = j.id
                          WHERE j.diaria_id = dr.id AND he.status = 'aceita'), 0) AS he
          FROM public.diarias_realizadas dr
          JOIN public.vagas v ON v.id = dr.vaga_id
         WHERE dr.id = p_diaria_id
    ), partes AS (
        SELECT b.*,
               CASE WHEN b.clima = 'ruim' THEN b.ac ELSE 0 END AS ac_trab,
               CASE WHEN b.clima = 'ruim' THEN 0 ELSE b.ac END AS ac_plat
          FROM base b
    )
    SELECT x.vb, x.tu, x.ac, x.clima, x.ac_trab, x.ac_plat, x.he,
           x.vb + x.ac_trab + x.he,
           x.vb + x.tu + x.ac + x.he,
           x.tu + x.ac_plat
      FROM partes x;
$$;

CREATE OR REPLACE VIEW public.vw_fechamento_diarias WITH (security_invoker = true) AS
SELECT
    dr.id AS diaria_id,
    dr.vaga_id,
    dr.trabalhador_id,
    v.estabelecimento_id,
    dr.status_alocacao,
    f.valor_base,
    f.taxa_urgencia,
    f.adicional_clima,
    f.clima_considerado,
    f.adicional_clima_trabalhador,
    f.retencao_clima_plataforma,
    f.valor_horas_extras,
    f.total_trabalhador,
    f.total_estabelecimento,
    f.receita_plataforma
FROM public.diarias_realizadas dr
JOIN public.vagas v ON v.id = dr.vaga_id
CROSS JOIN LATERAL interno.calcular_fechamento(dr.id) f;

-- Crédito no extrato e receitas da 88Free quando a diária vira 'pago'.
CREATE OR REPLACE FUNCTION public.gerar_credito_diaria_concluida()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    f RECORD;
    v_estabelecimento_id UUID;
    v_estabelecimento_nome TEXT;
BEGIN
    IF NEW.status_alocacao <> 'pago' OR OLD.status_alocacao = 'pago' THEN
        RETURN NEW;
    END IF;

    SELECT * INTO f FROM interno.calcular_fechamento(NEW.id);

    SELECT e.id, e.razao_social INTO v_estabelecimento_id, v_estabelecimento_nome
      FROM public.vagas v JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
     WHERE v.id = NEW.vaga_id;

    INSERT INTO public.transacoes_financeiras (trabalhador_id, vaga_id, valor, tipo, descricao)
    VALUES (NEW.trabalhador_id, NEW.vaga_id, f.valor_base, 'entrada_diaria',
            'Diária concluída em ' || COALESCE(v_estabelecimento_nome, 'estabelecimento'));

    IF f.adicional_clima_trabalhador > 0 THEN
        INSERT INTO public.transacoes_financeiras (trabalhador_id, vaga_id, valor, tipo, descricao)
        VALUES (NEW.trabalhador_id, NEW.vaga_id, f.adicional_clima_trabalhador, 'adicional_clima',
                'Adicional de clima ruim');
    END IF;

    IF f.valor_horas_extras > 0 THEN
        INSERT INTO public.transacoes_financeiras (trabalhador_id, vaga_id, valor, tipo, descricao)
        VALUES (NEW.trabalhador_id, NEW.vaga_id, f.valor_horas_extras, 'hora_extra',
                'Horas extras aceitas');
    END IF;

    IF f.taxa_urgencia > 0 THEN
        INSERT INTO public.receitas_plataforma (origem, valor, vaga_id, diaria_id, estabelecimento_id, descricao)
        VALUES ('taxa_urgencia', f.taxa_urgencia, NEW.vaga_id, NEW.id, v_estabelecimento_id,
                'Vaga publicada com menos de 48 h de antecedência');
    END IF;

    IF f.retencao_clima_plataforma > 0 THEN
        INSERT INTO public.receitas_plataforma (origem, valor, vaga_id, diaria_id, estabelecimento_id, descricao)
        VALUES ('retencao_clima', f.retencao_clima_plataforma, NEW.vaga_id, NEW.id, v_estabelecimento_id,
                'Adicional de clima cobrado com clima bom no dia da diária');
    END IF;

    PERFORM interno.notificar(NEW.trabalhador_id, NULL, NEW.vaga_id, 'pagamento_creditado',
        format('Pagamento da diária creditado: %s.', interno.formatar_reais(f.total_trabalhador)));

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_credito_diaria ON public.diarias_realizadas;
CREATE TRIGGER trg_credito_diaria
    AFTER UPDATE OF status_alocacao ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.gerar_credito_diaria_concluida();


-- ====================================================================
-- 5. Perfis públicos (item 2)
-- ====================================================================
-- O que qualquer usuário logado pode ver de um trabalhador: primeiro
-- nome, reputação e se trabalha uniformizado. CPF, telefone, e-mail e
-- localização ficam de fora.
CREATE OR REPLACE FUNCTION public.obter_perfis_publicos(p_ids UUID[])
RETURNS TABLE (
    id UUID,
    primeiro_nome TEXT,
    media_nota NUMERIC,
    total_avaliacoes BIGINT,
    uniformizado BOOLEAN
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT p.id,
           split_part(p.full_name, ' ', 1),
           r.media_nota,
           r.total_avaliacoes,
           interno.trabalhador_uniformizado(p.id)
      FROM public.profiles p
     CROSS JOIN LATERAL public.obter_reputacao_trabalhador(p.id) r
     WHERE p.id = ANY (p_ids)
       AND (SELECT auth.uid()) IS NOT NULL;
$$;


-- ====================================================================
-- 6. Permissões de execução
-- ====================================================================
REVOKE EXECUTE ON FUNCTION public.obter_meu_saldo() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.meu_status_uniforme() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.simular_saque(NUMERIC) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.solicitar_saque(NUMERIC) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.obter_perfis_publicos(UUID[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.obter_meu_saldo() TO authenticated;
GRANT EXECUTE ON FUNCTION public.meu_status_uniforme() TO authenticated;
GRANT EXECUTE ON FUNCTION public.simular_saque(NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION public.solicitar_saque(NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION public.obter_perfis_publicos(UUID[]) TO authenticated;

-- Funções do schema interno: usadas por políticas e views executadas
-- com o papel authenticated. O schema não é exposto pela API.
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA interno FROM PUBLIC;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA interno TO authenticated, service_role;
