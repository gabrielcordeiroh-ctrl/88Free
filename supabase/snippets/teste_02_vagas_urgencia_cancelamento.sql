-- ====================================================================
-- Teste 02: vagas, taxa de urgência e cancelamento pelo estabelecimento
-- Itens da revisão: 9, 10 (status) e 11 (notificação ao trabalhador)
-- ====================================================================
-- Rodar depois de `supabase db reset`:
--   docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < supabase/snippets/teste_02_vagas_urgencia_cancelamento.sql
-- Tudo roda numa transação desfeita no final (ROLLBACK).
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
SELECT set_config('t.garcom', (SELECT id FROM public.funcoes WHERE nome_funcao = 'Garçom')::TEXT, TRUE);

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');

-- Vaga urgente: valor do trabalhador fica intacto e a taxa vai para coluna própria.
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (current_setting('t.estab')::UUID, current_setting('t.garcom')::UUID, NOW() + INTERVAL '12 hours', 100)
    RETURNING id
) SELECT set_config('t.urgente', id::TEXT, TRUE) FROM v;
SELECT pg_temp.confere(
    (SELECT valor_pagamento = 100 AND taxa_urgencia = 20 FROM public.vagas WHERE id = current_setting('t.urgente')::UUID),
    'vaga com menos de 48 h: valor_pagamento 100 e taxa_urgencia 20');

-- Vaga com antecedência: sem taxa.
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (current_setting('t.estab')::UUID, current_setting('t.garcom')::UUID, NOW() + INTERVAL '6 days', 150)
    RETURNING id
) SELECT set_config('t.normal', id::TEXT, TRUE) FROM v;
SELECT pg_temp.confere(
    (SELECT taxa_urgencia = 0 FROM public.vagas WHERE id = current_setting('t.normal')::UUID),
    'vaga com 6 dias de antecedência não tem taxa');

-- O app não escreve a taxa.
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, taxa_urgencia) VALUES (%L, %L, NOW() + INTERVAL ''6 days'', 100, 0)',
    current_setting('t.estab'), current_setting('t.garcom')),
    'permission denied', 'app não grava taxa_urgencia no INSERT');
SELECT pg_temp.espera_erro(format(
    'UPDATE public.vagas SET taxa_urgencia = 0 WHERE id = %L', current_setting('t.urgente')),
    'permission denied', 'app não zera taxa_urgencia no UPDATE');

-- Trazer a data para menos de 48 h aplica a taxa.
UPDATE public.vagas SET data_diaria = NOW() + INTERVAL '10 hours' WHERE id = current_setting('t.normal')::UUID;
SELECT pg_temp.confere(
    (SELECT taxa_urgencia = 30 FROM public.vagas WHERE id = current_setting('t.normal')::UUID),
    'mudar a data para menos de 48 h cobra a taxa (30)');

-- Adiar de novo não remove a taxa.
UPDATE public.vagas SET data_diaria = NOW() + INTERVAL '6 days' WHERE id = current_setting('t.normal')::UUID;
SELECT pg_temp.confere(
    (SELECT taxa_urgencia = 30 FROM public.vagas WHERE id = current_setting('t.normal')::UUID),
    'adiar a data não remove a taxa já cobrada');

-- Baixar o valor também não reduz a taxa.
UPDATE public.vagas SET valor_pagamento = 80 WHERE id = current_setting('t.urgente')::UUID;
SELECT pg_temp.confere(
    (SELECT valor_pagamento = 80 AND taxa_urgencia = 20 FROM public.vagas WHERE id = current_setting('t.urgente')::UUID),
    'baixar o valor de vaga urgente mantém a taxa de 20');

-- Status só vai para cancelada pelo app.
SELECT pg_temp.espera_erro(format(
    'UPDATE public.vagas SET status = ''concluida'' WHERE id = %L', current_setting('t.normal')),
    'só pode mudar o status da vaga para cancelada', 'app não marca vaga como concluída');

-- DELETE não é permitido.
SELECT pg_temp.espera_erro(format(
    'DELETE FROM public.vagas WHERE id = %L', current_setting('t.normal')),
    'permission denied', 'app não apaga vaga');

-- Com trabalhador alocado, valor e data ficam travados.
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
VALUES (current_setting('t.normal')::UUID, '11111111-1111-1111-1111-111111111111');

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(
    (SELECT status = 'preenchida' FROM public.vagas WHERE id = current_setting('t.normal')::UUID),
    'aceite muda a vaga para preenchida');
SELECT pg_temp.espera_erro(format(
    'UPDATE public.vagas SET valor_pagamento = 10 WHERE id = %L', current_setting('t.normal')),
    'só mudam enquanto a vaga está aberta', 'valor travado com trabalhador alocado');

-- Estabelecimento cancela a vaga: a alocação é cancelada e o trabalhador avisado.
UPDATE public.vagas SET status = 'cancelada' WHERE id = current_setting('t.normal')::UUID;

SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(
    (SELECT status_alocacao = 'cancelado' AND cancelado_por = 'estabelecimento' AND cancelado_em IS NOT NULL
       FROM public.diarias_realizadas WHERE vaga_id = current_setting('t.normal')::UUID),
    'cancelar a vaga cancela a alocação com cancelado_por = estabelecimento');
SELECT pg_temp.confere(
    (SELECT status = 'cancelada' FROM public.vagas WHERE id = current_setting('t.normal')::UUID),
    'vaga continua cancelada (não volta para aberta)');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM public.notificacoes
             WHERE trabalhador_id = '11111111-1111-1111-1111-111111111111'
               AND tipo = 'cancelamento_estabelecimento'),
    'trabalhador recebe aviso de cancelamento pelo estabelecimento');

-- Vaga cancelada não é mais editada.
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.espera_erro(format(
    'UPDATE public.vagas SET valor_pagamento = 300 WHERE id = %L', current_setting('t.normal')),
    'não pode ser alterada', 'vaga cancelada não muda');

ROLLBACK;
