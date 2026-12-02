-- ====================================================================
-- Teste 06: saque com janela e taxa, uniforme e benefício
-- Item 8 da revisão e capitalização (parte 2)
-- ====================================================================
-- Rodar depois de `supabase db reset`:
--   docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < supabase/snippets/teste_06_saque_uniforme.sql
-- Tudo roda numa transação desfeita no final (ROLLBACK).
-- O teste liga e desliga as janelas de saque para não depender do dia da
-- semana em que roda.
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

-- Saldo inicial de R$ 100 para o João e todas as janelas desligadas.
SELECT pg_temp.como(NULL);
INSERT INTO public.transacoes_financeiras (trabalhador_id, valor, tipo, descricao)
VALUES ('11111111-1111-1111-1111-111111111111', 100, 'entrada_diaria', 'crédito de teste');
UPDATE public.janelas_saque SET ativo = FALSE;

-- Saque fora da janela ---------------------------------------------------
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.espera_erro(
    $sql$INSERT INTO public.transacoes_financeiras (trabalhador_id, valor, tipo) VALUES ('11111111-1111-1111-1111-111111111111', 10, 'saque')$sql$,
    'permission denied', 'saque direto na tabela é bloqueado (só via solicitar_saque)');

SELECT pg_temp.confere(
    (SELECT NOT dentro_da_janela AND taxa = 5 AND saldo_apos_saque = 45 FROM public.simular_saque(50)),
    'simulação fora da janela mostra taxa de R$ 5');

SELECT pg_temp.confere(
    (SELECT taxa = 5 AND saldo_restante = 45 FROM public.solicitar_saque(50)),
    'saque de 50 fora da janela cobra 5 e deixa 45');
SELECT pg_temp.confere(public.obter_meu_saldo() = 45, 'saldo considera saque e taxa');

SELECT pg_temp.espera_erro('SELECT * FROM public.solicitar_saque(45)',
    'Saldo insuficiente', 'saque que não cobre a taxa é recusado');
SELECT pg_temp.espera_erro('SELECT * FROM public.solicitar_saque(0)',
    'maior que zero', 'saque zero é recusado');

SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(
    (SELECT count(*) = 1 AND sum(valor) = 5 FROM public.receitas_plataforma WHERE origem = 'taxa_saque'),
    'taxa de saque lançada como receita da 88Free');

-- Estorno devolve ao trabalhador (ex.: PIX recusado pelo gateway).
INSERT INTO public.transacoes_financeiras (trabalhador_id, valor, tipo, descricao)
VALUES ('11111111-1111-1111-1111-111111111111', 50, 'estorno', 'PIX recusado');
SELECT pg_temp.confere(interno.saldo_trabalhador('11111111-1111-1111-1111-111111111111') = 95,
    'estorno volta para o saldo (45 + 50)');

-- O banco recusa débito maior que o saldo mesmo vindo do sistema.
SELECT pg_temp.espera_erro(
    $sql$INSERT INTO public.transacoes_financeiras (trabalhador_id, valor, tipo) VALUES ('11111111-1111-1111-1111-111111111111', 500, 'taxa')$sql$,
    'Saldo insuficiente', 'débito maior que o saldo é recusado em qualquer caminho');

-- Saque dentro da janela ----------------------------------------------------
INSERT INTO public.janelas_saque (dia_semana, hora_inicio, hora_fim)
VALUES (extract(dow FROM NOW() AT TIME ZONE 'America/Sao_Paulo')::INT, '00:00', '24:00')
ON CONFLICT ON CONSTRAINT janelas_saque_unica DO UPDATE SET ativo = TRUE;

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    (SELECT taxa = 0 FROM public.solicitar_saque(10)),
    'saque dentro da janela não tem taxa');

-- Uniforme --------------------------------------------------------------------
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.pedidos_uniforme (trabalhador_id, produto_id, tamanho) VALUES (%L, %L, ''XG'')',
    '11111111-1111-1111-1111-111111111111', (SELECT id FROM public.produtos_uniforme WHERE nome = 'Camiseta 88Free')),
    'Tamanho XG indisponível', 'tamanho fora do catálogo é recusado');

WITH p AS (
    INSERT INTO public.pedidos_uniforme (trabalhador_id, produto_id, tamanho, quantidade)
    VALUES ('11111111-1111-1111-1111-111111111111',
            (SELECT id FROM public.produtos_uniforme WHERE nome = 'Camiseta 88Free'), 'M', 2)
    RETURNING id
) SELECT set_config('t.pedido', id::TEXT, TRUE) FROM p;
SELECT pg_temp.confere(
    (SELECT status = 'pendente' AND valor_total = 99.80 FROM public.pedidos_uniforme WHERE id = current_setting('t.pedido')::UUID),
    'pedido de 2 camisetas fica pendente com valor do catálogo (99,80)');
SELECT pg_temp.espera_erro(format(
    'UPDATE public.pedidos_uniforme SET status = ''pago'' WHERE id = %L', current_setting('t.pedido')),
    'só é possível cancelar', 'trabalhador não marca o pedido como pago');

-- Gateway e logística (service_role).
SELECT pg_temp.como(NULL);
UPDATE public.pedidos_uniforme SET status = 'pago' WHERE id = current_setting('t.pedido')::UUID;
UPDATE public.pedidos_uniforme SET status = 'enviado' WHERE id = current_setting('t.pedido')::UUID;
UPDATE public.pedidos_uniforme SET status = 'entregue' WHERE id = current_setting('t.pedido')::UUID;
SELECT pg_temp.confere(
    (SELECT valor = 99.80 FROM public.receitas_plataforma
      WHERE origem = 'venda_uniforme' AND referencia_id = current_setting('t.pedido')::UUID),
    'venda do uniforme lançada como receita');
SELECT pg_temp.espera_erro(format(
    'UPDATE public.pedidos_uniforme SET status = ''pendente'' WHERE id = %L', current_setting('t.pedido')),
    'Transição de pedido inválida', 'pedido entregue não volta para pendente');

-- Ter o uniforme não basta: falta uma jornada com uniforme confirmado.
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    (SELECT possui_uniforme AND NOT beneficio_ativo FROM public.meu_status_uniforme()),
    'uniforme entregue sem jornada uniformizada não dá benefício');

-- Jornada uniformizada confirmada pelo ADM.
SELECT pg_temp.como(NULL);
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    SELECT e.id, f.id, NOW() + INTERVAL '1 hour', 100
      FROM public.estabelecimentos e, public.funcoes f
     WHERE e.dono_id = '22222222-2222-2222-2222-222222222222' AND f.nome_funcao = 'Garçom'
    RETURNING id
) SELECT set_config('t.vaga', id::TEXT, TRUE) FROM v;

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
WITH d AS (
    INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
    VALUES (current_setting('t.vaga')::UUID, '11111111-1111-1111-1111-111111111111')
    RETURNING id
) SELECT set_config('t.diaria', id::TEXT, TRUE) FROM d;
SELECT set_config('t.jornada', public.registrar_chegada(current_setting('t.diaria')::UUID, NULL, NULL, TRUE)::TEXT, TRUE);

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT public.confirmar_inicio_jornada(current_setting('t.jornada')::UUID, TRUE);

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    (SELECT beneficio_ativo FROM public.meu_status_uniforme()),
    'uniforme entregue e confirmado pelo ADM ativa o benefício');
SELECT pg_temp.confere(
    (SELECT uniformizado FROM public.obter_perfis_publicos(ARRAY['11111111-1111-1111-1111-111111111111'::UUID])),
    'perfil público mostra o selo de uniformizado');

-- Fora da janela com benefício: taxa de 5 com 50% de desconto = 2,50.
SELECT pg_temp.como(NULL);
UPDATE public.janelas_saque SET ativo = FALSE;
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    (SELECT taxa = 2.50 AND desconto_uniforme_aplicado FROM public.simular_saque(10)),
    'simulação mostra a taxa reduzida para o uniformizado');
SELECT pg_temp.confere(
    (SELECT taxa = 2.50 FROM public.solicitar_saque(10)),
    'uniformizado paga R$ 2,50 de taxa fora da janela');

-- Jornada mais recente sem uniforme confirmado tira o benefício.
SELECT pg_temp.como(NULL);
UPDATE public.jornadas SET uniforme_confirmado = FALSE WHERE id = current_setting('t.jornada')::UUID;
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    (SELECT NOT beneficio_ativo FROM public.meu_status_uniforme()),
    'última jornada sem uniforme confirmado tira o benefício');

ROLLBACK;
