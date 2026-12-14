-- ====================================================================
-- Teste 01: cadastro (CPF/CNPJ) e LGPD
-- Itens da revisão: 2, 12 e parte da 8 (view de saldos)
-- ====================================================================
-- Rodar depois de `supabase db reset`:
--   docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < supabase/snippets/teste_01_cadastro_e_lgpd.sql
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

-- Cadastro de trabalhador sem CPF e sem telefone: NULL, não zeros.
INSERT INTO auth.users (id, instance_id, aud, role, email, raw_user_meta_data, created_at, updated_at)
VALUES ('44444444-4444-4444-4444-444444444444', '00000000-0000-0000-0000-000000000000',
        'authenticated', 'authenticated', 'semcpf@teste.com',
        '{"tipo_usuario": "trabalhador", "full_name": "Pedro Sem CPF"}', NOW(), NOW());
SELECT pg_temp.confere(
    (SELECT cpf IS NULL AND phone IS NULL FROM public.profiles WHERE id = '44444444-4444-4444-4444-444444444444'),
    'cadastro sem CPF e telefone grava NULL');

-- CPF de zeros vira NULL.
INSERT INTO auth.users (id, instance_id, aud, role, email, raw_user_meta_data, created_at, updated_at)
VALUES ('46464646-4646-4646-4646-464646464646', '00000000-0000-0000-0000-000000000000',
        'authenticated', 'authenticated', 'zeros@teste.com',
        '{"tipo_usuario": "trabalhador", "full_name": "Ana Zeros", "cpf": "000.000.000-00"}', NOW(), NOW());
SELECT pg_temp.confere(
    (SELECT cpf IS NULL FROM public.profiles WHERE id = '46464646-4646-4646-4646-464646464646'),
    'CPF 000.000.000-00 grava NULL');

-- Contratante sem CNPJ.
INSERT INTO auth.users (id, instance_id, aud, role, email, raw_user_meta_data, created_at, updated_at)
VALUES ('55555555-5555-5555-5555-555555555555', '00000000-0000-0000-0000-000000000000',
        'authenticated', 'authenticated', 'semcnpj@teste.com',
        '{"tipo_usuario": "contratante", "razao_social": "Bar Sem CNPJ"}', NOW(), NOW());
SELECT pg_temp.confere(
    (SELECT cnpj IS NULL FROM public.estabelecimentos WHERE dono_id = '55555555-5555-5555-5555-555555555555'),
    'cadastro de contratante sem CNPJ grava NULL');

-- CPF já usado por outra conta: o cadastro é criado com CPF NULL (Issue #49).
INSERT INTO auth.users (id, instance_id, aud, role, email, raw_user_meta_data, created_at, updated_at)
VALUES ('66666666-6666-6666-6666-666666666666', '00000000-0000-0000-0000-000000000000',
        'authenticated', 'authenticated', 'duplicado@teste.com',
        '{"tipo_usuario": "trabalhador", "full_name": "Duplicado", "cpf": "12345678909"}', NOW(), NOW());
SELECT pg_temp.confere(
    (SELECT cpf IS NULL FROM public.profiles WHERE id = '66666666-6666-6666-6666-666666666666'),
    'CPF de outra conta no cadastro grava NULL');

-- Dois cadastros com CPF NULL convivem (UNIQUE com NULLS DISTINCT).
SELECT pg_temp.confere(
    (SELECT count(*) FROM public.profiles WHERE cpf IS NULL) >= 2,
    'vários cadastros sem CPF são aceitos');

-- Trabalhador sem CPF não aceita vaga.
SELECT pg_temp.como('44444444-4444-4444-4444-444444444444');
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id) VALUES (%L, %L)',
    (SELECT id FROM public.vagas WHERE valor_pagamento = 120.00 LIMIT 1),
    '44444444-4444-4444-4444-444444444444'),
    'Complete o CPF', 'trabalhador sem CPF não aceita vaga');

-- Contratante sem CNPJ não publica vaga.
SELECT pg_temp.como('55555555-5555-5555-5555-555555555555');
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento) VALUES (%L, %L, NOW() + INTERVAL ''5 days'', 100)',
    (SELECT id FROM public.estabelecimentos WHERE dono_id = '55555555-5555-5555-5555-555555555555'),
    (SELECT id FROM public.funcoes WHERE nome_funcao = 'Garçom')),
    'Cadastre o CNPJ', 'contratante sem CNPJ não publica vaga');

-- LGPD: trabalhador vê só o próprio perfil.
SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.confere((SELECT count(*) FROM public.profiles) = 1, 'trabalhadora vê só o próprio perfil');
SELECT pg_temp.confere(
    (SELECT primeiro_nome FROM public.obter_perfis_publicos(ARRAY['11111111-1111-1111-1111-111111111111'::UUID])) = 'João',
    'perfil público mostra o primeiro nome do outro trabalhador');

-- LGPD: contratante sem vínculo não vê o perfil completo.
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(
    (SELECT count(*) FROM public.profiles WHERE id = '11111111-1111-1111-1111-111111111111') = 0,
    'contratante não vê CPF de trabalhador sem diária com ele');

-- Com diária ativa o contratante passa a ver.
SELECT pg_temp.como(NULL);
INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
VALUES ((SELECT id FROM public.vagas WHERE valor_pagamento = 120.00 LIMIT 1), '11111111-1111-1111-1111-111111111111');

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(
    (SELECT cpf FROM public.profiles WHERE id = '11111111-1111-1111-1111-111111111111') = '12345678909',
    'contratante vê o perfil do trabalhador alocado na vaga dele');

-- O usuário não altera o próprio e-mail pelo perfil (coluna sem GRANT).
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.espera_erro(
    $sql$UPDATE public.profiles SET email = 'outro@teste.com' WHERE id = '11111111-1111-1111-1111-111111111111'$sql$,
    'permission denied', 'e-mail do perfil não é editável pelo app');

-- Saldos: um trabalhador não vê o saldo de outro.
SELECT pg_temp.como(NULL);
INSERT INTO public.transacoes_financeiras (trabalhador_id, valor, tipo, descricao)
VALUES ('11111111-1111-1111-1111-111111111111', 50, 'entrada_diaria', 'crédito de teste');

SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.confere((SELECT count(*) FROM public.vw_saldos_trabalhadores) = 0,
    'vw_saldos_trabalhadores não mostra saldo de outros trabalhadores');

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(public.obter_meu_saldo() = 50, 'obter_meu_saldo devolve o saldo do usuário logado');

-- Notificações: o app não cria notificação.
SELECT pg_temp.espera_erro(
    $sql$INSERT INTO public.notificacoes (trabalhador_id, mensagem) VALUES ('11111111-1111-1111-1111-111111111111', 'falsa')$sql$,
    'permission denied', 'app não insere notificação');

-- GRANTs de tabela explícitos (migration 20261202000600_grants_tabelas.sql).
SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(has_table_privilege('authenticated', 'public.vagas', 'SELECT'),
    'authenticated lê vagas');
SELECT pg_temp.confere(has_table_privilege('anon', 'public.funcoes', 'SELECT'),
    'anon lê funcoes');
SELECT pg_temp.confere(NOT has_table_privilege('authenticated', 'public.receitas_plataforma', 'SELECT'),
    'authenticated não lê receitas_plataforma');
SELECT pg_temp.confere(NOT has_table_privilege('anon', 'public.estabelecimentos', 'INSERT'),
    'anon não insere estabelecimento');
SELECT pg_temp.confere(NOT has_table_privilege('authenticated', 'public.profiles', 'DELETE'),
    'authenticated não apaga perfil');
SELECT pg_temp.confere(has_table_privilege('service_role', 'public.receitas_plataforma', 'INSERT'),
    'service_role escreve em receitas_plataforma');

ROLLBACK;
