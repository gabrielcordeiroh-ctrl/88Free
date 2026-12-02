-- ====================================================================
-- 88Free: ponto digital, hora extra e clima (parte 2)
-- ====================================================================
-- Funções chamadas pelo app via RPC (supabase.rpc). Todas são SECURITY
-- DEFINER, conferem auth.uid() e gravam em tabelas que o app não pode
-- escrever diretamente.
--
-- Fluxo do ponto digital:
--   1. trabalhador: registrar_chegada            jornada 'aguardando_confirmacao'
--                                                 notificação para o ADM
--   2. ADM:         confirmar_inicio_jornada     jornada 'em_andamento'
--                                                 diária 'em_andamento'
--   3. qualquer um: pausar_jornada / retomar_jornada
--   4. ADM:         solicitar_hora_extra         notificação para o trabalhador
--   5. trabalhador: responder_hora_extra         valor calculado no aceite
--   6. qualquer um: encerrar_jornada             minutos trabalhados gravados
--   7. ADM:         UPDATE status_alocacao = 'pago' (arquivo 400 credita)
--
-- Clima: a API de clima roda fora do banco e chama registrar_clima_vaga
-- com a service_role. vagas_para_monitorar_clima devolve a lista de
-- vagas que o job precisa consultar.
-- ====================================================================


-- ====================================================================
-- 1. Cálculos
-- ====================================================================

-- Minutos trabalhados: do início confirmado até o fim (ou agora),
-- descontadas as pausas.
CREATE OR REPLACE FUNCTION interno.minutos_trabalhados(p_jornada_id UUID)
RETURNS INT
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT GREATEST(0, floor(extract(epoch FROM
               (COALESCE(j.fim_em, NOW()) - j.inicio_confirmado_em)
             - COALESCE((SELECT sum(COALESCE(pa.fim, NOW()) - pa.inicio)
                           FROM public.jornada_pausas pa
                          WHERE pa.jornada_id = j.id), INTERVAL '0')
           ) / 60))::INT
      FROM public.jornadas j
     WHERE j.id = p_jornada_id
       AND j.inicio_confirmado_em IS NOT NULL;
$$;

-- Valor de uma hora extra: valor-hora da diária x horas x (1 + adicional).
-- Valor-hora = valor_pagamento / duração prevista em horas.
CREATE OR REPLACE FUNCTION interno.valor_hora_extra(p_vaga_id UUID, p_minutos INT)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT round(
               v.valor_pagamento / (v.duracao_prevista_minutos / 60.0)
             * (p_minutos / 60.0)
             * (1 + (interno.parametros()).adicional_hora_extra_percentual),
           2)
      FROM public.vagas v
     WHERE v.id = p_vaga_id;
$$;

-- Carrega jornada, diária e vaga. Usada pelas funções do ponto.
CREATE OR REPLACE FUNCTION interno.contexto_jornada(
    p_jornada_id UUID,
    OUT jornada public.jornadas,
    OUT diaria public.diarias_realizadas,
    OUT vaga public.vagas
)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    SELECT * INTO jornada FROM public.jornadas WHERE id = p_jornada_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Jornada não encontrada.';
    END IF;
    SELECT * INTO diaria FROM public.diarias_realizadas WHERE id = jornada.diaria_id;
    SELECT * INTO vaga FROM public.vagas WHERE id = diaria.vaga_id;
END;
$$;


-- ====================================================================
-- 2. Ponto digital
-- ====================================================================

-- Trabalhador avisa que chegou. Se o estabelecimento tem localização
-- cadastrada, a posição do aparelho é obrigatória e precisa estar dentro
-- de parametros_plataforma.raio_chegada_metros.
CREATE OR REPLACE FUNCTION public.registrar_chegada(
    p_diaria_id UUID,
    p_latitude DOUBLE PRECISION DEFAULT NULL,
    p_longitude DOUBLE PRECISION DEFAULT NULL,
    p_uniformizado BOOLEAN DEFAULT FALSE
)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    p public.parametros_plataforma := interno.parametros();
    d public.diarias_realizadas;
    v public.vagas;
    e public.estabelecimentos;
    v_ponto extensions.geography;
    v_jornada_id UUID;
    v_nome TEXT;
BEGIN
    SELECT * INTO d FROM public.diarias_realizadas WHERE id = p_diaria_id FOR UPDATE;
    IF NOT FOUND OR d.trabalhador_id IS DISTINCT FROM (SELECT auth.uid()) THEN
        RAISE EXCEPTION 'Diária não encontrada para este trabalhador.';
    END IF;
    IF d.status_alocacao <> 'confirmado' THEN
        RAISE EXCEPTION 'A chegada só pode ser registrada em diária confirmada (status atual: %).', d.status_alocacao;
    END IF;

    SELECT * INTO v FROM public.vagas WHERE id = d.vaga_id;
    SELECT * INTO e FROM public.estabelecimentos WHERE id = v.estabelecimento_id;

    IF NOW() < v.data_diaria - make_interval(mins => p.antecedencia_chegada_minutos) THEN
        RAISE EXCEPTION 'A chegada pode ser registrada a partir de %.',
            interno.formatar_data(v.data_diaria - make_interval(mins => p.antecedencia_chegada_minutos));
    END IF;
    IF NOW() > v.data_diaria + make_interval(mins => v.duracao_prevista_minutos) THEN
        RAISE EXCEPTION 'O horário previsto desta diária já terminou.';
    END IF;

    IF p_latitude IS NOT NULL AND p_longitude IS NOT NULL THEN
        v_ponto := extensions.st_setsrid(extensions.st_makepoint(p_longitude, p_latitude), 4326)::extensions.geography;
    END IF;

    IF e.localizacao IS NOT NULL THEN
        IF v_ponto IS NULL THEN
            RAISE EXCEPTION 'Envie a localização do aparelho para registrar a chegada.';
        END IF;
        IF NOT extensions.st_dwithin(e.localizacao, v_ponto, p.raio_chegada_metros) THEN
            RAISE EXCEPTION 'Você está a % m do estabelecimento. O limite para registrar a chegada é % m.',
                round(extensions.st_distance(e.localizacao, v_ponto)), p.raio_chegada_metros;
        END IF;
    END IF;

    INSERT INTO public.jornadas (diaria_id, chegada_localizacao, uniformizado_declarado)
    VALUES (d.id, v_ponto, COALESCE(p_uniformizado, FALSE))
    ON CONFLICT (diaria_id) DO NOTHING
    RETURNING id INTO v_jornada_id;

    IF v_jornada_id IS NULL THEN
        RAISE EXCEPTION 'A chegada desta diária já foi registrada.';
    END IF;

    SELECT p2.full_name INTO v_nome FROM public.profiles p2 WHERE p2.id = d.trabalhador_id;

    PERFORM interno.notificar(NULL, e.id, v.id, 'chegada_trabalhador',
        format('%s chegou%s e aguarda a confirmação do início da diária.',
               v_nome, CASE WHEN p_uniformizado THEN ' uniformizado(a)' ELSE '' END));

    RETURN v_jornada_id;
END;
$$;

-- ADM confirma o início. p_uniforme_confirmado é o registro verificável
-- de que o trabalhador está com o uniforme da 88Free.
CREATE OR REPLACE FUNCTION public.confirmar_inicio_jornada(
    p_jornada_id UUID,
    p_uniforme_confirmado BOOLEAN DEFAULT FALSE
)
RETURNS TIMESTAMPTZ
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    c RECORD;
BEGIN
    c := interno.contexto_jornada(p_jornada_id);

    IF NOT interno.eh_dono_da_vaga((c.vaga).id) THEN
        RAISE EXCEPTION 'Somente o ADM do estabelecimento confirma o início da jornada.';
    END IF;
    IF (c.jornada).status <> 'aguardando_confirmacao' THEN
        RAISE EXCEPTION 'O início desta jornada já foi confirmado.';
    END IF;
    IF (c.diaria).status_alocacao <> 'confirmado' THEN
        RAISE EXCEPTION 'A diária não está confirmada (status atual: %).', (c.diaria).status_alocacao;
    END IF;

    UPDATE public.jornadas
       SET status = 'em_andamento',
           inicio_confirmado_em = NOW(),
           inicio_confirmado_por = (SELECT auth.uid()),
           uniforme_confirmado = COALESCE(p_uniforme_confirmado, FALSE),
           updated_at = NOW()
     WHERE id = p_jornada_id;

    UPDATE public.diarias_realizadas
       SET status_alocacao = 'em_andamento'
     WHERE id = (c.diaria).id;

    PERFORM interno.notificar((c.diaria).trabalhador_id, NULL, (c.vaga).id, 'inicio_confirmado',
        format('Início da diária confirmado às %s. Bom trabalho!',
               to_char(NOW() AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI')));

    RETURN NOW();
END;
$$;

CREATE OR REPLACE FUNCTION public.pausar_jornada(p_jornada_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    c RECORD;
BEGIN
    c := interno.contexto_jornada(p_jornada_id);
    IF NOT interno.participa_da_diaria((c.diaria).id) THEN
        RAISE EXCEPTION 'Sem permissão nesta jornada.';
    END IF;
    IF (c.jornada).status <> 'em_andamento' THEN
        RAISE EXCEPTION 'Só uma jornada em andamento pode ser pausada.';
    END IF;

    INSERT INTO public.jornada_pausas (jornada_id) VALUES (p_jornada_id);
    UPDATE public.jornadas SET status = 'pausada', updated_at = NOW() WHERE id = p_jornada_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.retomar_jornada(p_jornada_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    c RECORD;
BEGIN
    c := interno.contexto_jornada(p_jornada_id);
    IF NOT interno.participa_da_diaria((c.diaria).id) THEN
        RAISE EXCEPTION 'Sem permissão nesta jornada.';
    END IF;
    IF (c.jornada).status <> 'pausada' THEN
        RAISE EXCEPTION 'A jornada não está pausada.';
    END IF;

    UPDATE public.jornada_pausas SET fim = NOW() WHERE jornada_id = p_jornada_id AND fim IS NULL;
    UPDATE public.jornadas SET status = 'em_andamento', updated_at = NOW() WHERE id = p_jornada_id;
END;
$$;

-- Encerra a jornada, grava os minutos e expira pedidos de hora extra sem
-- resposta. Avisa a outra parte.
CREATE OR REPLACE FUNCTION public.encerrar_jornada(p_jornada_id UUID)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    c RECORD;
    v_minutos INT;
    v_texto TEXT;
BEGIN
    c := interno.contexto_jornada(p_jornada_id);
    IF NOT interno.participa_da_diaria((c.diaria).id) THEN
        RAISE EXCEPTION 'Sem permissão nesta jornada.';
    END IF;
    IF (c.jornada).status NOT IN ('em_andamento', 'pausada') THEN
        RAISE EXCEPTION 'A jornada não está em andamento.';
    END IF;

    UPDATE public.jornada_pausas SET fim = NOW() WHERE jornada_id = p_jornada_id AND fim IS NULL;
    UPDATE public.jornadas
       SET status = 'encerrada', fim_em = NOW(), encerrado_por = (SELECT auth.uid()), updated_at = NOW()
     WHERE id = p_jornada_id;

    v_minutos := interno.minutos_trabalhados(p_jornada_id);
    UPDATE public.jornadas SET minutos_trabalhados = v_minutos WHERE id = p_jornada_id;

    UPDATE public.horas_extras
       SET status = 'expirada', respondida_em = NOW()
     WHERE jornada_id = p_jornada_id AND status = 'solicitada';

    v_texto := format('Jornada encerrada com %sh%s de trabalho.',
                      v_minutos / 60, lpad((v_minutos % 60)::TEXT, 2, '0'));

    IF (c.diaria).trabalhador_id = (SELECT auth.uid()) THEN
        PERFORM interno.notificar(NULL, (c.vaga).estabelecimento_id, (c.vaga).id, 'jornada_encerrada',
            v_texto || ' Registre o pagamento da diária no app.');
    ELSE
        PERFORM interno.notificar((c.diaria).trabalhador_id, NULL, (c.vaga).id, 'jornada_encerrada', v_texto);
    END IF;

    RETURN v_minutos;
END;
$$;


-- ====================================================================
-- 3. Hora extra
-- ====================================================================

CREATE OR REPLACE FUNCTION public.solicitar_hora_extra(
    p_jornada_id UUID,
    p_minutos INT,
    p_motivo TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    c RECORD;
    v_id UUID;
BEGIN
    c := interno.contexto_jornada(p_jornada_id);
    IF NOT interno.eh_dono_da_vaga((c.vaga).id) THEN
        RAISE EXCEPTION 'Somente o ADM do estabelecimento solicita hora extra.';
    END IF;
    IF (c.jornada).status NOT IN ('em_andamento', 'pausada') THEN
        RAISE EXCEPTION 'Hora extra só pode ser pedida com a jornada em andamento.';
    END IF;

    BEGIN
        INSERT INTO public.horas_extras (jornada_id, solicitada_por, minutos, motivo)
        VALUES (p_jornada_id, (SELECT auth.uid()), p_minutos, p_motivo)
        RETURNING id INTO v_id;
    EXCEPTION WHEN unique_violation THEN
        RAISE EXCEPTION 'Já existe um pedido de hora extra aguardando resposta nesta jornada.';
    END;

    PERFORM interno.notificar((c.diaria).trabalhador_id, NULL, (c.vaga).id, 'hora_extra_solicitada',
        format('O estabelecimento pediu %s min de hora extra. Valor adicional: %s. Responda no app.',
               p_minutos, interno.formatar_reais(interno.valor_hora_extra((c.vaga).id, p_minutos))));

    RETURN v_id;
END;
$$;

-- Trabalhador aceita ou recusa. No aceite o valor é calculado e gravado,
-- e entra no fechamento da diária (arquivo 400).
CREATE OR REPLACE FUNCTION public.responder_hora_extra(p_hora_extra_id UUID, p_aceitar BOOLEAN)
RETURNS NUMERIC
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    h public.horas_extras;
    c RECORD;
    v_valor NUMERIC(10, 2);
BEGIN
    SELECT * INTO h FROM public.horas_extras WHERE id = p_hora_extra_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Pedido de hora extra não encontrado.';
    END IF;

    c := interno.contexto_jornada(h.jornada_id);
    IF (c.diaria).trabalhador_id IS DISTINCT FROM (SELECT auth.uid()) THEN
        RAISE EXCEPTION 'Somente o trabalhador da diária responde ao pedido de hora extra.';
    END IF;
    IF h.status <> 'solicitada' THEN
        RAISE EXCEPTION 'Este pedido de hora extra já foi respondido (%).', h.status;
    END IF;
    IF (c.jornada).status = 'encerrada' THEN
        RAISE EXCEPTION 'A jornada já foi encerrada.';
    END IF;

    IF p_aceitar THEN
        v_valor := interno.valor_hora_extra((c.vaga).id, h.minutos);
        UPDATE public.horas_extras
           SET status = 'aceita', valor_adicional = v_valor, respondida_em = NOW()
         WHERE id = h.id;
        PERFORM interno.notificar(NULL, (c.vaga).estabelecimento_id, (c.vaga).id, 'hora_extra_aceita',
            format('Hora extra de %s min aceita. Valor adicional: %s.', h.minutos, interno.formatar_reais(v_valor)));
    ELSE
        v_valor := 0;
        UPDATE public.horas_extras SET status = 'recusada', respondida_em = NOW() WHERE id = h.id;
        PERFORM interno.notificar(NULL, (c.vaga).estabelecimento_id, (c.vaga).id, 'hora_extra_recusada',
            format('Hora extra de %s min recusada pelo trabalhador.', h.minutos));
    END IF;

    RETURN v_valor;
END;
$$;

-- Contador da jornada para as duas partes. security_invoker: o RLS de
-- jornadas e diarias_realizadas filtra as linhas.
CREATE OR REPLACE VIEW public.vw_jornadas WITH (security_invoker = true) AS
SELECT
    j.id AS jornada_id,
    j.diaria_id,
    dr.trabalhador_id,
    v.estabelecimento_id,
    v.id AS vaga_id,
    j.status,
    j.chegada_em,
    j.uniformizado_declarado,
    j.uniforme_confirmado,
    j.inicio_confirmado_em,
    j.fim_em,
    v.duracao_prevista_minutos AS minutos_previstos,
    COALESCE(j.minutos_trabalhados, interno.minutos_trabalhados(j.id), 0) AS minutos_trabalhados,
    COALESCE((SELECT sum(he.minutos) FROM public.horas_extras he
               WHERE he.jornada_id = j.id AND he.status = 'aceita'), 0) AS minutos_extras_aceitos,
    COALESCE((SELECT sum(he.valor_adicional) FROM public.horas_extras he
               WHERE he.jornada_id = j.id AND he.status = 'aceita'), 0) AS valor_horas_extras
FROM public.jornadas j
JOIN public.diarias_realizadas dr ON dr.id = j.diaria_id
JOIN public.vagas v ON v.id = dr.vaga_id;


-- ====================================================================
-- 4. Clima
-- ====================================================================
-- Regras (detalhes na documentação):
-- A. Vaga criada com clima 'ruim': o estabelecimento paga o adicional
--    (calculado em public.calcular_valores_vaga).
-- B. Vaga criada com clima 'bom' e a API informa 'ruim' depois: o
--    adicional é incluído na vaga, pago pelo estabelecimento, e as duas
--    partes são avisadas.
-- C. Adicional existente e clima 'bom' no dia da diária: o adicional
--    continua cobrado do estabelecimento e fica com a 88Free.
-- O clima considerado no fechamento é o último registro feito no dia da
-- diária (clima_no_dia). Sem registro no dia, vale clima_atual.

CREATE OR REPLACE FUNCTION public.registrar_clima_vaga(
    p_vaga_id UUID,
    p_clima public.clima_locomocao,
    p_dados JSONB DEFAULT NULL,
    p_registrado_em TIMESTAMPTZ DEFAULT NOW()
)
RETURNS public.vagas
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v public.vagas;
    v_trabalhador_id UUID;
    v_no_dia BOOLEAN;
    v_novo_adicional BOOLEAN;
    v_valor NUMERIC(10, 2);
BEGIN
    SELECT * INTO v FROM public.vagas WHERE id = p_vaga_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Vaga não encontrada.';
    END IF;
    IF v.status IN ('cancelada', 'concluida') THEN
        RAISE EXCEPTION 'A vaga está % e o clima não é mais registrado.', v.status;
    END IF;

    INSERT INTO public.historico_clima_vaga (vaga_id, clima, fonte, dados, registrado_em)
    VALUES (v.id, p_clima, 'api_clima', p_dados, p_registrado_em);

    v_no_dia := interno.data_local(p_registrado_em) = interno.data_local(v.data_diaria);
    v_novo_adicional := p_clima = 'ruim' AND v.adicional_clima = 0;
    v_valor := round(v.valor_pagamento * (interno.parametros()).adicional_clima_percentual, 2);

    UPDATE public.vagas
       SET clima_atual = p_clima,
           clima_atualizado_em = p_registrado_em,
           clima_no_dia = CASE WHEN v_no_dia THEN p_clima ELSE clima_no_dia END,
           adicional_clima = CASE WHEN v_novo_adicional THEN v_valor ELSE adicional_clima END,
           adicional_clima_origem = CASE WHEN v_novo_adicional THEN 'api_clima'::public.fonte_clima
                                         ELSE adicional_clima_origem END
     WHERE id = v.id
    RETURNING * INTO v;

    IF v_novo_adicional THEN
        PERFORM interno.notificar(NULL, v.estabelecimento_id, v.id, 'clima_ruim',
            format('Previsão de clima ruim para a diária de %s. Adicional de clima de %s incluído no custo da vaga.',
                   interno.formatar_data(v.data_diaria), interno.formatar_reais(v_valor)));

        SELECT dr.trabalhador_id INTO v_trabalhador_id
          FROM public.diarias_realizadas dr
         WHERE dr.vaga_id = v.id AND dr.status_alocacao <> 'cancelado';

        IF v_trabalhador_id IS NOT NULL THEN
            PERFORM interno.notificar(v_trabalhador_id, NULL, v.id, 'clima_ruim',
                format('Previsão de clima ruim para a diária de %s. Se o clima continuar ruim no dia, você recebe %s de adicional.',
                       interno.formatar_data(v.data_diaria), interno.formatar_reais(v_valor)));
        END IF;
    END IF;

    RETURN v;
END;
$$;

-- Lista para o job de clima: vagas abertas ou preenchidas nos próximos
-- p_dias dias, com coordenadas do estabelecimento quando houver.
CREATE OR REPLACE FUNCTION public.vagas_para_monitorar_clima(p_dias INT DEFAULT 7)
RETURNS TABLE (
    vaga_id UUID,
    data_diaria TIMESTAMPTZ,
    clima_atual public.clima_locomocao,
    latitude DOUBLE PRECISION,
    longitude DOUBLE PRECISION,
    endereco TEXT
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT v.id, v.data_diaria, v.clima_atual,
           extensions.st_y(e.localizacao::extensions.geometry),
           extensions.st_x(e.localizacao::extensions.geometry),
           e.endereco
      FROM public.vagas v
      JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
     WHERE v.status IN ('aberta', 'preenchida')
       AND v.data_diaria BETWEEN NOW() - INTERVAL '12 hours' AND NOW() + make_interval(days => p_dias)
     ORDER BY v.data_diaria;
$$;


-- ====================================================================
-- 5. Permissões de execução
-- ====================================================================
-- Funções do app: só usuários logados.
REVOKE EXECUTE ON FUNCTION public.registrar_chegada(UUID, DOUBLE PRECISION, DOUBLE PRECISION, BOOLEAN) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.confirmar_inicio_jornada(UUID, BOOLEAN) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.pausar_jornada(UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.retomar_jornada(UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.encerrar_jornada(UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.solicitar_hora_extra(UUID, INT, TEXT) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.responder_hora_extra(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.registrar_chegada(UUID, DOUBLE PRECISION, DOUBLE PRECISION, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION public.confirmar_inicio_jornada(UUID, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION public.pausar_jornada(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.retomar_jornada(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.encerrar_jornada(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.solicitar_hora_extra(UUID, INT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.responder_hora_extra(UUID, BOOLEAN) TO authenticated;

-- Funções da integração de clima: só service_role.
REVOKE EXECUTE ON FUNCTION public.registrar_clima_vaga(UUID, public.clima_locomocao, JSONB, TIMESTAMPTZ) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.vagas_para_monitorar_clima(INT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.registrar_clima_vaga(UUID, public.clima_locomocao, JSONB, TIMESTAMPTZ) TO service_role;
GRANT EXECUTE ON FUNCTION public.vagas_para_monitorar_clima(INT) TO service_role;
