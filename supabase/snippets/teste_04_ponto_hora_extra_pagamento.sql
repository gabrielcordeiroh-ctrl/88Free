-- ====================================================================
-- Teste 04: ponto digital, hora extra, pagamento e avaliações
-- Itens da revisão: 3, 4, 5, 6, 8 e 10. Parte 2: ponto e hora extra.
-- ====================================================================
-- Rodar depois de `supabase db reset`:
--   docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < supabase/snippets/teste_04_ponto_hora_extra_pagamento.sql
-- Tudo roda numa transação desfeita no final (ROLLBACK).
-- Dentro da transação NOW() é fixo, então a jornada tem 0 minutos. O
-- teste confere o fluxo e os valores, não a duração.
-- ====================================================================
BEGIN;

-- Auxiliares de teste ------------------------------------------------
-- pg_temp.como(id): simula o usuário logado (papel authenticated + JWT).
-- pg_temp.como(NULL): volta para o postgres (papel do sistema).
CREATE FUNCTION pg_temp.como(p_usuario UUID) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    RESET ROLE;
    PERFORM set_config('request.jwt.claims',
        CASE WHEN p_usuario IS NULL THEN ''
             ELSE json_build_object('sub', p_usuario, 'role', 'authenticated')::TEXT END, TRUE);
    IF p_usuario IS NOT NULL THEN
        SET LOCAL ROLE authenticated;
    END IF;
END $$;

CREATE FUNCTION pg_temp.confere(p_ok BOOLEAN, p_descricao TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    IF NOT COALESCE(p_ok, FALSE) THEN
        RAISE EXCEPTION 'FALHOU: %', p_descricao;
    END IF;
    RAISE NOTICE 'OK: %', p_descricao;
END $$;

CREATE FUNCTION pg_temp.espera_erro(p_sql TEXT, p_trecho TEXT, p_descricao TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
    v_passou BOOLEAN := FALSE;
BEGIN
    BEGIN
        EXECUTE p_sql;
        v_passou := TRUE;
    EXCEPTION WHEN OTHERS THEN
        IF position(p_trecho IN SQLERRM) = 0 THEN
            RAISE EXCEPTION 'FALHOU: % (erro diferente do esperado: "%")', p_descricao, SQLERRM;
        END IF;
        RAISE NOTICE 'OK: % (bloqueado: %)', p_descricao, SQLERRM;
    END;
    IF v_passou THEN
        RAISE EXCEPTION 'FALHOU: % (o comando não foi bloqueado)', p_descricao;
    END IF;
END $$;
-- --------------------------------------------------------------------

-- Vaga daqui a 1 hora, R$ 160 por 8 horas. Urgente: taxa de R$ 32.
SELECT pg_temp.como(NULL);
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, duracao_prevista_minutos)
    SELECT e.id, f.id, NOW() + INTERVAL '1 hour', 160, 480
      FROM public.estabelecimentos e, public.funcoes f
     WHERE e.dono_id = '22222222-2222-2222-2222-222222222222' AND f.nome_funcao = 'Repositor'
    RETURNING id
) SELECT set_config('t.vaga', id::TEXT, TRUE) FROM v;

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
WITH d AS (
    INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
    VALUES (current_setting('t.vaga')::UUID, '11111111-1111-1111-1111-111111111111')
    RETURNING id
) SELECT set_config('t.diaria', id::TEXT, TRUE) FROM d;

-- Pagamento antes do ponto é recusado.
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.espera_erro(format(
    'UPDATE public.diarias_realizadas SET status_alocacao = ''pago'' WHERE id = %L', current_setting('t.diaria')),
    'Transição de status inválida', 'diária confirmada não vai direto para paga');

-- 1. Chegada ------------------------------------------------------------
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT set_config('t.jornada',
    public.registrar_chegada(current_setting('t.diaria')::UUID, NULL, NULL, TRUE)::TEXT, TRUE);
SELECT pg_temp.confere(
    (SELECT status = 'aguardando_confirmacao' AND uniformizado_declarado
       FROM public.jornadas WHERE id = current_setting('t.jornada')::UUID),
    'chegada registrada e aguardando o ADM');
SELECT pg_temp.espera_erro(format(
    'SELECT public.registrar_chegada(%L)', current_setting('t.diaria')),
    'já foi registrada', 'chegada não é registrada duas vezes');
SELECT pg_temp.espera_erro(format(
    'SELECT public.confirmar_inicio_jornada(%L)', current_setting('t.jornada')),
    'Somente o ADM', 'trabalhador não confirma o próprio início');

SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.espera_erro(format(
    'SELECT public.registrar_chegada(%L)', current_setting('t.diaria')),
    'Diária não encontrada', 'outro trabalhador não registra chegada na diária');

-- 2. ADM é avisado e confirma o início com uniforme -----------------------
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM public.notificacoes WHERE tipo = 'chegada_trabalhador'
               AND vaga_id = current_setting('t.vaga')::UUID),
    'ADM recebe a notificação de chegada');
SELECT public.confirmar_inicio_jornada(current_setting('t.jornada')::UUID, TRUE);
SELECT pg_temp.confere(
    (SELECT status_alocacao = 'em_andamento' FROM public.diarias_realizadas WHERE id = current_setting('t.diaria')::UUID),
    'confirmação do início muda a diária para em_andamento');

-- Depois do início o app não cancela.
SELECT pg_temp.espera_erro(format(
    'UPDATE public.diarias_realizadas SET status_alocacao = ''cancelado'' WHERE id = %L', current_setting('t.diaria')),
    'só pode ser cancelada pelo suporte', 'diária em andamento não é cancelada pelo app');

-- 3. Pausa e retomada ------------------------------------------------------
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT public.pausar_jornada(current_setting('t.jornada')::UUID);
SELECT pg_temp.confere(
    (SELECT status = 'pausada' FROM public.jornadas WHERE id = current_setting('t.jornada')::UUID), 'jornada pausada');
SELECT public.retomar_jornada(current_setting('t.jornada')::UUID);
SELECT pg_temp.confere(
    (SELECT status = 'em_andamento' FROM public.jornadas WHERE id = current_setting('t.jornada')::UUID), 'jornada retomada');

-- 4. Hora extra ---------------------------------------------------------------
SELECT pg_temp.espera_erro(format(
    'SELECT public.solicitar_hora_extra(%L, 60)', current_setting('t.jornada')),
    'Somente o ADM', 'trabalhador não pede hora extra');

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT set_config('t.he', public.solicitar_hora_extra(current_setting('t.jornada')::UUID, 60, 'Fechamento do caixa')::TEXT, TRUE);
SELECT pg_temp.espera_erro(format(
    'SELECT public.solicitar_hora_extra(%L, 30)', current_setting('t.jornada')),
    'aguardando resposta', 'só um pedido pendente por vez');

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM public.notificacoes WHERE tipo = 'hora_extra_solicitada'
               AND trabalhador_id = '11111111-1111-1111-1111-111111111111'),
    'trabalhador recebe o pedido de hora extra');
-- 160 / 8 h = R$ 20 por hora. 1 h com adicional de 50% = R$ 30.
SELECT pg_temp.confere(
    public.responder_hora_extra(current_setting('t.he')::UUID, TRUE) = 30.00,
    'aceite calcula R$ 30,00 (1 h x R$ 20 x 1,5)');
SELECT pg_temp.espera_erro(format(
    'SELECT public.responder_hora_extra(%L, FALSE)', current_setting('t.he')),
    'já foi respondido', 'pedido não é respondido duas vezes');

-- Contador visível para as duas partes.
SELECT pg_temp.confere(
    (SELECT minutos_extras_aceitos = 60 AND valor_horas_extras = 30
       FROM public.vw_jornadas WHERE jornada_id = current_setting('t.jornada')::UUID),
    'trabalhador vê a hora extra no contador');
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(
    (SELECT minutos_previstos = 480 FROM public.vw_jornadas WHERE jornada_id = current_setting('t.jornada')::UUID),
    'ADM vê o contador da jornada');

-- Pedido pendente expira no encerramento.
SELECT public.solicitar_hora_extra(current_setting('t.jornada')::UUID, 30);

-- 5. Encerramento ----------------------------------------------------------
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(public.encerrar_jornada(current_setting('t.jornada')::UUID) = 0, 'jornada encerrada');
SELECT pg_temp.confere(
    (SELECT status = 'expirada' FROM public.horas_extras
      WHERE jornada_id = current_setting('t.jornada')::UUID AND minutos = 30),
    'pedido de hora extra sem resposta expira');

-- 6. Pagamento --------------------------------------------------------------
SELECT pg_temp.espera_erro(format(
    'UPDATE public.diarias_realizadas SET status_alocacao = ''pago'' WHERE id = %L', current_setting('t.diaria')),
    'Somente o estabelecimento', 'trabalhador não registra o pagamento');

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
UPDATE public.diarias_realizadas SET status_alocacao = 'pago' WHERE id = current_setting('t.diaria')::UUID;

SELECT pg_temp.confere(
    (SELECT status = 'concluida' FROM public.vagas WHERE id = current_setting('t.vaga')::UUID),
    'vaga passa para concluida após o pagamento (item 10)');
SELECT pg_temp.confere(
    (SELECT valor_base = 160 AND taxa_intermediacao = 24 AND taxa_urgencia = 32 AND valor_horas_extras = 30
            AND total_trabalhador = 198 AND total_estabelecimento = 222 AND receita_plataforma = 24
       FROM public.vw_fechamento_diarias WHERE diaria_id = current_setting('t.diaria')::UUID),
    'fechamento: trabalhador 198 (160 - 24 + 32 + 30), estabelecimento 222, 88Free 24');

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(public.obter_meu_saldo() = 198, 'saldo do trabalhador = 136 líquido + 32 de urgência + 30 de hora extra');
SELECT pg_temp.confere(
    (SELECT count(*) = 3 FROM public.transacoes_financeiras
      WHERE trabalhador_id = '11111111-1111-1111-1111-111111111111'
        AND tipo IN ('entrada_diaria', 'adicional_urgencia', 'hora_extra')),
    'extrato tem entrada_diaria, adicional_urgencia e hora_extra separadas');
SELECT pg_temp.confere(
    (SELECT valor = 136 FROM public.transacoes_financeiras
      WHERE vaga_id = current_setting('t.vaga')::UUID AND tipo = 'entrada_diaria'),
    'entrada_diaria é o líquido: 160 - 15% = 136');

SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(
    (SELECT valor = 24 FROM public.receitas_plataforma
      WHERE diaria_id = current_setting('t.diaria')::UUID AND origem = 'taxa_intermediacao'),
    'taxa de intermediação de 15% lançada como receita da 88Free');
SELECT pg_temp.confere(
    NOT EXISTS (SELECT 1 FROM public.receitas_plataforma
                 WHERE diaria_id = current_setting('t.diaria')::UUID AND origem = 'taxa_urgencia'),
    'taxa de urgência não é mais receita da 88Free');

-- 7. Avaliações (itens 4, 5 e 6) ----------------------------------------------
SELECT set_config('t.estab', (SELECT estabelecimento_id FROM public.vagas
                               WHERE id = current_setting('t.vaga')::UUID)::TEXT, TRUE);

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
INSERT INTO public.avaliacoes (vaga_id, avaliador_perfil_id, avaliado_estabelecimento_id, nota, comentario)
VALUES (current_setting('t.vaga')::UUID, '11111111-1111-1111-1111-111111111111',
        current_setting('t.estab')::UUID, 5, 'Equipe organizada');
SELECT pg_temp.confere(TRUE, 'trabalhador avalia o estabelecimento da diária paga');

SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.avaliacoes (vaga_id, avaliador_perfil_id, avaliado_estabelecimento_id, nota) VALUES (%L, %L, %L, 1)',
    current_setting('t.vaga'), '11111111-1111-1111-1111-111111111111', current_setting('t.estab')),
    'avaliacao_unica_por_vaga_e_avaliador', 'segunda avaliação do mesmo avaliador é recusada (item 5)');

SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.avaliacoes (vaga_id, avaliador_perfil_id, avaliado_perfil_id, nota) VALUES (%L, %L, %L, 5)',
    current_setting('t.vaga'), '11111111-1111-1111-1111-111111111111', '11111111-1111-1111-1111-111111111111'),
    'só avalia o estabelecimento', 'autoavaliação não passa');

SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.avaliacoes (vaga_id, avaliador_perfil_id, avaliado_estabelecimento_id, nota) VALUES (%L, %L, %L, 1)',
    current_setting('t.vaga'), '33333333-3333-3333-3333-333333333333', current_setting('t.estab')),
    'só avalia o estabelecimento da diária que realizou', 'quem não participou da diária não avalia (item 6)');
-- Mesmo se passando pelo trabalhador da diária, o RLS barra (avaliador <> auth.uid()).
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.avaliacoes (vaga_id, avaliador_perfil_id, avaliado_estabelecimento_id, nota) VALUES (%L, %L, %L, 1)',
    current_setting('t.vaga'), '11111111-1111-1111-1111-111111111111', current_setting('t.estab')),
    'row-level security', 'avaliação em nome de outro usuário é barrada pelo RLS (item 6)');

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.avaliacoes (vaga_id, avaliador_estabelecimento_id, avaliado_perfil_id, nota) VALUES (%L, %L, %L, 1)',
    current_setting('t.vaga'), current_setting('t.estab'), '33333333-3333-3333-3333-333333333333'),
    'só avalia o trabalhador que realizou', 'estabelecimento não avalia trabalhador de fora da diária');

INSERT INTO public.avaliacoes (vaga_id, avaliador_estabelecimento_id, avaliado_perfil_id, nota)
VALUES (current_setting('t.vaga')::UUID, current_setting('t.estab')::UUID, '11111111-1111-1111-1111-111111111111', 4);
SELECT pg_temp.confere(
    (SELECT media_nota = 4 AND total_avaliacoes = 1
       FROM public.obter_reputacao_trabalhador('11111111-1111-1111-1111-111111111111')),
    'estabelecimento avalia o trabalhador e a reputação é atualizada');

ROLLBACK;
