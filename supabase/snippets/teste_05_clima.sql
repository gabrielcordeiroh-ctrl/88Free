-- ====================================================================
-- Teste 05: adicional de clima (parte 2)
-- ====================================================================
-- Rodar depois de `supabase db reset`:
--   docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < supabase/snippets/teste_05_clima.sql
-- Tudo roda numa transação desfeita no final (ROLLBACK).
--
-- Casos (adicional = 15% do valor da diária, pago pelo estabelecimento):
--   A  criada com clima ruim, ruim no dia  -> adicional vai para o trabalhador
--   B  criada com clima bom, API avisa ruim -> adicional incluído na vaga
--      B1 ruim no dia -> trabalhador | B2 bom no dia -> 88Free
--   C  criada com clima ruim, bom no dia   -> adicional fica com a 88Free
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

SELECT pg_temp.como(NULL);
SELECT set_config('t.estab', (SELECT id FROM public.estabelecimentos
                               WHERE dono_id = '22222222-2222-2222-2222-222222222222')::TEXT, TRUE);
SELECT set_config('t.funcao', (SELECT id FROM public.funcoes WHERE nome_funcao = 'Serviços Gerais')::TEXT, TRUE);

-- Caso A: estabelecimento publica com clima ruim -------------------------
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, clima_na_solicitacao)
    VALUES (current_setting('t.estab')::UUID, current_setting('t.funcao')::UUID,
            ((interno.data_local(NOW()) + 3) + TIME '12:00') AT TIME ZONE 'America/Sao_Paulo', 200, 'ruim')
    RETURNING id
) SELECT set_config('t.a', id::TEXT, TRUE) FROM v;
SELECT pg_temp.confere(
    (SELECT adicional_clima = 30 AND adicional_clima_origem = 'estabelecimento' AND clima_atual = 'ruim'
       FROM public.vagas WHERE id = current_setting('t.a')::UUID),
    'A: clima ruim na solicitação gera adicional de R$ 30 pago pelo estabelecimento');
SELECT pg_temp.espera_erro(format(
    'UPDATE public.vagas SET adicional_clima = 0 WHERE id = %L', current_setting('t.a')),
    'permission denied', 'estabelecimento não zera o adicional de clima');

-- A API de clima só é chamada pela service_role.
SELECT pg_temp.espera_erro(format(
    'SELECT public.registrar_clima_vaga(%L, ''bom'')', current_setting('t.a')),
    'permission denied', 'app não registra clima');

SELECT pg_temp.como(NULL);
INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
VALUES (current_setting('t.a')::UUID, '33333333-3333-3333-3333-333333333333');
SELECT public.registrar_clima_vaga(current_setting('t.a')::UUID, 'ruim', '{"chuva_mm": 25}',
       (SELECT data_diaria - INTERVAL '2 hours' FROM public.vagas WHERE id = current_setting('t.a')::UUID));
SELECT pg_temp.confere(
    (SELECT adicional_clima_trabalhador = 30 AND retencao_clima_plataforma = 0 AND total_trabalhador = 200
       FROM public.vw_fechamento_diarias WHERE vaga_id = current_setting('t.a')::UUID),
    'A: ruim no dia, trabalhador recebe 200 - 30 (15%) + 30 de clima');

-- Caso B: criada com clima bom, API informa ruim depois ------------------
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (current_setting('t.estab')::UUID, current_setting('t.funcao')::UUID,
            ((interno.data_local(NOW()) + 6) + TIME '12:00') AT TIME ZONE 'America/Sao_Paulo', 100)
    RETURNING id
) SELECT set_config('t.b', id::TEXT, TRUE) FROM v;
INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
VALUES (current_setting('t.b')::UUID, '11111111-1111-1111-1111-111111111111');

SELECT pg_temp.confere(
    (SELECT adicional_clima = 0 FROM public.vagas WHERE id = current_setting('t.b')::UUID),
    'B: vaga criada com clima bom não tem adicional');

SELECT public.registrar_clima_vaga(current_setting('t.b')::UUID, 'ruim', '{"alerta": "tempestade"}');
SELECT pg_temp.confere(
    (SELECT adicional_clima = 15 AND adicional_clima_origem = 'api_clima' AND clima_atual = 'ruim' AND clima_no_dia IS NULL
       FROM public.vagas WHERE id = current_setting('t.b')::UUID),
    'B: previsão ruim inclui adicional de R$ 15 (origem api_clima)');
SELECT pg_temp.confere(
    (SELECT count(*) = 2 FROM public.notificacoes
      WHERE vaga_id = current_setting('t.b')::UUID AND tipo = 'clima_ruim'),
    'B: estabelecimento e trabalhador são avisados');
SELECT pg_temp.confere(
    (SELECT count(*) = 2 FROM public.historico_clima_vaga WHERE vaga_id = current_setting('t.b')::UUID),
    'B: histórico guarda o clima da criação e a leitura da API');

-- Uma segunda leitura ruim não duplica o adicional.
SELECT public.registrar_clima_vaga(current_setting('t.b')::UUID, 'ruim');
SELECT pg_temp.confere(
    (SELECT adicional_clima = 15 FROM public.vagas WHERE id = current_setting('t.b')::UUID),
    'B: nova leitura ruim não soma outro adicional');

-- B1: ruim no dia.
SELECT public.registrar_clima_vaga(current_setting('t.b')::UUID, 'ruim', NULL,
       (SELECT data_diaria - INTERVAL '3 hours' FROM public.vagas WHERE id = current_setting('t.b')::UUID));
SELECT pg_temp.confere(
    (SELECT adicional_clima_trabalhador = 15 AND retencao_clima_plataforma = 0
       FROM public.vw_fechamento_diarias WHERE vaga_id = current_setting('t.b')::UUID),
    'B1: ruim no dia, adicional vai para o trabalhador');

-- B2: a última leitura do dia vira bom.
SELECT public.registrar_clima_vaga(current_setting('t.b')::UUID, 'bom', NULL,
       (SELECT data_diaria - INTERVAL '1 hour' FROM public.vagas WHERE id = current_setting('t.b')::UUID));
SELECT pg_temp.confere(
    (SELECT adicional_clima_trabalhador = 0 AND retencao_clima_plataforma = 15
            AND total_estabelecimento = 115 AND total_trabalhador = 85 AND receita_plataforma = 30
       FROM public.vw_fechamento_diarias WHERE vaga_id = current_setting('t.b')::UUID),
    'B2: bom no dia, estabelecimento paga 115, trabalhador recebe 85, 88Free fica com 15 de clima + 15 de taxa');

-- Caso C com pagamento completo ----------------------------------------------
-- Vaga daqui a 1 hora com clima ruim, valor 120: adicional 18, taxa de urgência 24.
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, clima_na_solicitacao)
    VALUES (current_setting('t.estab')::UUID, current_setting('t.funcao')::UUID, NOW() + INTERVAL '1 hour', 120, 'ruim')
    RETURNING id
) SELECT set_config('t.c', id::TEXT, TRUE) FROM v;

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
WITH d AS (
    INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
    VALUES (current_setting('t.c')::UUID, '11111111-1111-1111-1111-111111111111')
    RETURNING id
) SELECT set_config('t.dc', id::TEXT, TRUE) FROM d;

SELECT pg_temp.como(NULL);
SELECT public.registrar_clima_vaga(current_setting('t.c')::UUID, 'bom', '{"chuva_mm": 0}',
       (SELECT data_diaria FROM public.vagas WHERE id = current_setting('t.c')::UUID));

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT set_config('t.jc', public.registrar_chegada(current_setting('t.dc')::UUID)::TEXT, TRUE);
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT public.confirmar_inicio_jornada(current_setting('t.jc')::UUID);
SELECT public.encerrar_jornada(current_setting('t.jc')::UUID);
UPDATE public.diarias_realizadas SET status_alocacao = 'pago' WHERE id = current_setting('t.dc')::UUID;

SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(
    (SELECT sum(valor) = 126 FROM public.transacoes_financeiras
      WHERE vaga_id = current_setting('t.c')::UUID),
    'C: trabalhador recebe 120 - 18 (15%) + 24 de urgência = 126');
SELECT pg_temp.confere(
    NOT EXISTS (SELECT 1 FROM public.transacoes_financeiras
                 WHERE vaga_id = current_setting('t.c')::UUID AND tipo = 'adicional_clima'),
    'C: nenhum crédito de adicional de clima');
SELECT pg_temp.confere(
    (SELECT valor = 18 FROM public.receitas_plataforma
      WHERE vaga_id = current_setting('t.c')::UUID AND origem = 'retencao_clima'),
    'C: R$ 18 de adicional ficam com a 88Free');
SELECT pg_temp.confere(
    (SELECT valor = 18 FROM public.receitas_plataforma
      WHERE vaga_id = current_setting('t.c')::UUID AND origem = 'taxa_intermediacao'),
    'C: taxa de intermediação de R$ 18 é receita');
SELECT pg_temp.confere(
    (SELECT valor = 24 FROM public.transacoes_financeiras
      WHERE vaga_id = current_setting('t.c')::UUID AND tipo = 'adicional_urgencia'),
    'C: taxa de urgência de R$ 24 é repassada ao trabalhador');

-- Vaga concluída não recebe mais leitura de clima.
SELECT pg_temp.espera_erro(format(
    'SELECT public.registrar_clima_vaga(%L, ''ruim'')', current_setting('t.c')),
    'não é mais registrado', 'clima não muda depois da vaga concluída');

-- Lista para o job da API.
SELECT pg_temp.confere(
    (SELECT count(*) >= 2 FROM public.vagas_para_monitorar_clima(7)),
    'vagas_para_monitorar_clima lista as vagas dos próximos 7 dias');

ROLLBACK;
