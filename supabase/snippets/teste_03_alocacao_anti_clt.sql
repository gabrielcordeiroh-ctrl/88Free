-- ====================================================================
-- Teste 03: aceite de vaga, transições, regras anti-CLT e notificações
-- Itens da revisão: 3, 4, 7, 11 e 13 (fuso)
-- ====================================================================
-- Rodar depois de `supabase db reset`:
--   docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < supabase/snippets/teste_03_alocacao_anti_clt.sql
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

-- Vagas em dias D+10, D+11 e D+12 (meio-dia de Brasília), valor 91.
INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
SELECT current_setting('t.estab')::UUID, current_setting('t.garcom')::UUID,
       ((interno.data_local(NOW()) + d) + TIME '12:00') AT TIME ZONE 'America/Sao_Paulo', 91
  FROM unnest(ARRAY[10, 11, 12]) AS d;

SELECT set_config('t.d10', (SELECT id FROM public.vagas WHERE valor_pagamento = 91
                             AND interno.data_local(data_diaria) = interno.data_local(NOW()) + 10)::TEXT, TRUE);
SELECT set_config('t.d11', (SELECT id FROM public.vagas WHERE valor_pagamento = 91
                             AND interno.data_local(data_diaria) = interno.data_local(NOW()) + 11)::TEXT, TRUE);
SELECT set_config('t.d12', (SELECT id FROM public.vagas WHERE valor_pagamento = 91
                             AND interno.data_local(data_diaria) = interno.data_local(NOW()) + 12)::TEXT, TRUE);

-- Aceite pelo app ------------------------------------------------------
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
VALUES (current_setting('t.d10')::UUID, '11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    (SELECT status_alocacao = 'confirmado' FROM public.diarias_realizadas WHERE vaga_id = current_setting('t.d10')::UUID),
    'trabalhador aceita vaga pelo app');

SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id) VALUES (%L, %L)',
    current_setting('t.d12'), '33333333-3333-3333-3333-333333333333'),
    'em seu próprio nome', 'trabalhador não aceita vaga em nome de outro');

SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id, status_alocacao) VALUES (%L, %L, ''pago'')',
    current_setting('t.d12'), '11111111-1111-1111-1111-111111111111'),
    'permission denied', 'app não escolhe o status no aceite');

-- Item 4: vaga preenchida não aceita outro trabalhador.
SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id) VALUES (%L, %L)',
    current_setting('t.d10'), '33333333-3333-3333-3333-333333333333'),
    'não está aberta', 'segunda alocação na mesma vaga é recusada');

-- Item 4: o índice único segura mesmo se o status da vaga estiver errado.
SELECT pg_temp.como(NULL);
UPDATE public.vagas SET status = 'aberta' WHERE id = current_setting('t.d10')::UUID;
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id) VALUES (%L, %L)',
    current_setting('t.d10'), '33333333-3333-3333-3333-333333333333'),
    'uq_diarias_uma_ativa_por_vaga', 'índice único impede duas alocações ativas');
UPDATE public.vagas SET status = 'preenchida' WHERE id = current_setting('t.d10')::UUID;

-- Item 7: intervalo mínimo (dia sim, dia não) -------------------------
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id) VALUES (%L, %L)',
    current_setting('t.d11'), '11111111-1111-1111-1111-111111111111'),
    'Regra anti-CLT', 'dia seguinte no mesmo estabelecimento é bloqueado');

INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
VALUES (current_setting('t.d12')::UUID, '11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM public.diarias_realizadas WHERE vaga_id = current_setting('t.d12')::UUID),
    'dois dias depois (dia sim, dia não) é permitido');

-- Outro trabalhador pega o dia do meio.
SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
VALUES (current_setting('t.d11')::UUID, '33333333-3333-3333-3333-333333333333');
SELECT pg_temp.confere(TRUE, 'outro trabalhador aceita o dia intermediário');

-- Item 7: limite de 14 diárias em 30 dias -----------------------------
-- 15 vagas em dias alternados (D+40, D+42 ... D+68). As 14 primeiras
-- cabem. A 15ª cairia numa janela de 30 dias com 15 diárias.
SELECT pg_temp.como(NULL);
INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
SELECT current_setting('t.estab')::UUID, current_setting('t.garcom')::UUID,
       ((interno.data_local(NOW()) + d) + TIME '12:00') AT TIME ZONE 'America/Sao_Paulo', 77
  FROM generate_series(40, 68, 2) AS d;

SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
DO $$
DECLARE
    r RECORD;
    n INT := 0;
BEGIN
    FOR r IN SELECT id FROM public.vagas WHERE valor_pagamento = 77 ORDER BY data_diaria LIMIT 14 LOOP
        INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
        VALUES (r.id, '33333333-3333-3333-3333-333333333333');
        n := n + 1;
    END LOOP;
    RAISE NOTICE 'OK: % diárias em dias alternados aceitas', n;
END $$;

SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id) VALUES (%L, %L)',
    (SELECT id FROM public.vagas WHERE valor_pagamento = 77 ORDER BY data_diaria DESC LIMIT 1),
    '33333333-3333-3333-3333-333333333333'),
    'limite de 14 diárias', 'a 15ª diária em 30 dias é bloqueada');

-- Item 13: o João tem diárias em D+10 e D+12. Uma vaga às 22h30 de D+13
-- (Brasília) é 01h30 de D+14 em UTC. Pela data UTC ela ficaria 2 dias
-- depois de D+12 e passaria. Pela data de Brasília fica colada em D+12 e
-- precisa ser bloqueada.
SELECT pg_temp.como(NULL);
INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
VALUES (current_setting('t.estab')::UUID, current_setting('t.garcom')::UUID,
        ((interno.data_local(NOW()) + 13) + TIME '22:30') AT TIME ZONE 'America/Sao_Paulo', 93);
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id) VALUES (%L, %L)',
    (SELECT id FROM public.vagas WHERE valor_pagamento = 93), '11111111-1111-1111-1111-111111111111'),
    'Regra anti-CLT', 'vaga noturna é comparada pela data de Brasília');

-- Transições pelo app (item 3) ------------------------------------------
SELECT pg_temp.espera_erro(format(
    'UPDATE public.diarias_realizadas SET status_alocacao = ''pago'' WHERE vaga_id = %L', current_setting('t.d12')),
    'Transição de status inválida', 'trabalhador não marca a própria diária como paga');
SELECT pg_temp.espera_erro(format(
    'UPDATE public.diarias_realizadas SET status_alocacao = ''em_andamento'' WHERE vaga_id = %L', current_setting('t.d12')),
    'ponto digital', 'início só pelo ponto digital');
SELECT pg_temp.espera_erro(format(
    'DELETE FROM public.diarias_realizadas WHERE vaga_id = %L', current_setting('t.d12')),
    'permission denied', 'app não apaga diária');

-- Trabalhador cancela: vaga reabre e o estabelecimento é avisado (item 11).
UPDATE public.diarias_realizadas SET status_alocacao = 'cancelado' WHERE vaga_id = current_setting('t.d12')::UUID;

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(
    (SELECT cancelado_por = 'trabalhador' FROM public.diarias_realizadas WHERE vaga_id = current_setting('t.d12')::UUID),
    'cancelado_por = trabalhador');
SELECT pg_temp.confere(
    (SELECT status = 'aberta' FROM public.vagas WHERE id = current_setting('t.d12')::UUID),
    'vaga volta a ficar aberta');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM public.notificacoes
             WHERE estabelecimento_id = current_setting('t.estab')::UUID AND tipo = 'cancelamento_trabalhador'),
    'estabelecimento recebe aviso de cancelamento pelo trabalhador');

-- A vaga reaberta pode ser aceita de novo (índice ignora canceladas).
SELECT pg_temp.como(NULL);
UPDATE public.diarias_realizadas SET status_alocacao = 'cancelado' WHERE vaga_id = current_setting('t.d11')::UUID;
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM public.notificacoes
             WHERE trabalhador_id = '11111111-1111-1111-1111-111111111111' AND tipo = 'vaga_confirmada'),
    'trabalhador recebeu aviso de vaga confirmada');

SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM public.notificacoes
             WHERE trabalhador_id = '33333333-3333-3333-3333-333333333333' AND tipo = 'cancelamento_plataforma'),
    'cancelamento feito pelo sistema avisa o trabalhador como cancelamento da plataforma');

INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
VALUES (current_setting('t.d12')::UUID, '33333333-3333-3333-3333-333333333333');
SELECT pg_temp.confere(TRUE, 'vaga reaberta é aceita por outra trabalhadora');

-- Notificação: o destinatário marca como lida, mas não muda o texto.
UPDATE public.notificacoes SET mensagem_lida = TRUE WHERE trabalhador_id = '33333333-3333-3333-3333-333333333333';
SELECT pg_temp.confere(
    NOT EXISTS (SELECT 1 FROM public.notificacoes
                 WHERE trabalhador_id = '33333333-3333-3333-3333-333333333333' AND NOT mensagem_lida),
    'trabalhadora marca suas notificações como lidas');
SELECT pg_temp.espera_erro(
    $sql$UPDATE public.notificacoes SET mensagem = 'editada' WHERE trabalhador_id = '33333333-3333-3333-3333-333333333333'$sql$,
    'permission denied', 'texto da notificação não é editável');

ROLLBACK;
