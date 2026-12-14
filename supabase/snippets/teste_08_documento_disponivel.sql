-- ====================================================================
-- Teste 08: conferência do próprio CPF ou CNPJ, com limite de consultas
-- (Issues #18 e #49)
-- ====================================================================
-- Rodar depois de `supabase db reset`:
--   docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < supabase/snippets/teste_08_documento_disponivel.sql
-- Tudo roda numa transação desfeita no final (ROLLBACK).
-- Seed: João (11111111-...) CPF 123.456.789-09, Maria (33333333-...) CPF
-- 987.654.321-00, dono da Padaria (22222222-...) CNPJ 12.345.678/0001-95.
-- Limite padrão: 5 consultas em 60 minutos por usuário.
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

-- Sem login não consulta.
SELECT pg_temp.como(NULL);
SET LOCAL ROLE anon;
SELECT pg_temp.espera_erro($$SELECT public.documento_disponivel('529.982.247-25')$$,
    'permission denied', 'anon não consulta documento');

-- Dígito verificador e formato (o resultado invalido não revela cadastro).
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(public.documento_disponivel('123.456.789-09') = 'disponivel', 'João consulta o próprio CPF: disponivel');
SELECT pg_temp.confere(public.documento_disponivel('111.111.111-11') = 'invalido', 'CPF com dígitos iguais: invalido');
SELECT pg_temp.confere(public.documento_disponivel('529.982.247-24') = 'invalido', 'CPF com dígito errado: invalido');
SELECT pg_temp.confere(public.documento_disponivel('12.ABC.345/0001-95') = 'invalido', 'CNPJ alfanumérico: invalido');
SELECT pg_temp.espera_erro($$SELECT public.documento_disponivel('987.654.321-00')$$,
    'própria conta', 'João não consulta o CPF da Maria');
SELECT pg_temp.espera_erro($$SELECT public.documento_disponivel('529.982.247-25')$$,
    'própria conta', 'João não consulta um CPF livre de outra pessoa');

-- Contratante consulta o próprio CNPJ.
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(public.documento_disponivel('12.345.678/0001-95') = 'disponivel', 'dono consulta o próprio CNPJ');
SELECT pg_temp.espera_erro($$SELECT public.documento_disponivel('11.222.333/0001-81')$$,
    'própria conta', 'dono não consulta outro CNPJ');

-- Cadastro com CPF de outra conta não falha: grava NULL, e o app avisa depois do login.
SELECT pg_temp.como(NULL);
INSERT INTO auth.users (id, instance_id, aud, role, email, raw_user_meta_data, created_at, updated_at)
VALUES ('48484848-4848-4848-4848-484848484848', '00000000-0000-0000-0000-000000000000',
        'authenticated', 'authenticated', 'carla@teste.com',
        '{"tipo_usuario": "trabalhador", "full_name": "Carla", "cpf": "987.654.321-00"}', NOW(), NOW());
SELECT pg_temp.confere(
    (SELECT cpf IS NULL FROM public.profiles WHERE id = '48484848-4848-4848-4848-484848484848'),
    'cadastro com CPF da Maria grava NULL');
SELECT pg_temp.como('48484848-4848-4848-4848-484848484848');
SELECT pg_temp.confere(public.documento_disponivel('987.654.321-00') = 'cadastrado',
    'Carla vê que o CPF do cadastro está em outra conta (consulta 1)');

-- Carla corrige o CPF nos metadados (auth.updateUser) e no perfil.
SELECT pg_temp.como(NULL);
UPDATE auth.users SET raw_user_meta_data = raw_user_meta_data || '{"cpf": "52998224725"}'
 WHERE id = '48484848-4848-4848-4848-484848484848';
SELECT pg_temp.como('48484848-4848-4848-4848-484848484848');
SELECT pg_temp.confere(public.documento_disponivel('529.982.247-25') = 'disponivel', 'CPF novo da Carla: disponivel (consulta 2)');
UPDATE public.profiles SET cpf = '52998224725' WHERE id = '48484848-4848-4848-4848-484848484848';
SELECT pg_temp.confere(
    (SELECT cpf = '52998224725' FROM public.profiles WHERE id = '48484848-4848-4848-4848-484848484848'),
    'Carla grava o CPF no perfil (consulta 3)');

-- Limite: 5 por janela.
SELECT pg_temp.confere(public.documento_disponivel('529.982.247-25') = 'disponivel', 'consulta 4');
SELECT pg_temp.confere(public.documento_disponivel('529.982.247-25') = 'disponivel', 'consulta 5');
SELECT pg_temp.espera_erro($$SELECT public.documento_disponivel('529.982.247-25')$$,
    'Limite de 5 consultas', 'sexta consulta na janela é recusada');
SELECT pg_temp.como(NULL);
UPDATE auth.users SET raw_user_meta_data = raw_user_meta_data || '{"cpf": "12345678909"}'
 WHERE id = '48484848-4848-4848-4848-484848484848';
SELECT pg_temp.como('48484848-4848-4848-4848-484848484848');
SELECT pg_temp.espera_erro($$UPDATE public.profiles SET cpf = '12345678909' WHERE id = '48484848-4848-4848-4848-484848484848'$$,
    'Limite de 5 consultas', 'troca de CPF no perfil também respeita o limite');

-- Consultas fora da janela deixam de contar.
SELECT pg_temp.como(NULL);
UPDATE interno.consultas_documento SET consultado_em = NOW() - INTERVAL '2 hours'
 WHERE usuario_id = '48484848-4848-4848-4848-484848484848';
SELECT pg_temp.como('48484848-4848-4848-4848-484848484848');
SELECT pg_temp.confere(public.documento_disponivel('123.456.789-09') = 'cadastrado',
    'depois da janela a Carla consulta de novo');

-- O limite de um usuário não afeta outro.
SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.confere(public.documento_disponivel('987.654.321-00') = 'disponivel', 'Maria consulta o próprio CPF');

-- Limite vem de parametros_plataforma.
SELECT pg_temp.como(NULL);
UPDATE public.parametros_plataforma SET limite_consultas_documento = 1;
SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.espera_erro($$SELECT public.documento_disponivel('987.654.321-00')$$,
    'Limite de 1 consultas', 'limite menor em parametros_plataforma vale na hora');

-- Contratante tem o próprio contador.
SELECT pg_temp.como(NULL);
UPDATE public.parametros_plataforma SET limite_consultas_documento = 5;
SELECT pg_temp.confere(
    (SELECT count(*) FROM interno.consultas_documento WHERE usuario_id = '22222222-2222-2222-2222-222222222222') = 1,
    'consulta do dono foi registrada');

-- Sistema (service_role, SQL Editor) consulta qualquer documento, sem limite.
SELECT pg_temp.confere(public.documento_disponivel('987.654.321-00') = 'cadastrado', 'sistema: CPF da Maria cadastrado');
SELECT pg_temp.confere(public.documento_disponivel('11.222.333/0001-81') = 'disponivel', 'sistema: CNPJ livre disponivel');
SELECT pg_temp.confere(public.documento_disponivel('12.345.678/0001-95') = 'cadastrado', 'sistema: CNPJ da Padaria cadastrado');
SELECT pg_temp.confere(
    (SELECT count(*) FROM interno.consultas_documento WHERE usuario_id IS NULL) = 0,
    'consultas do sistema não entram no limite');

ROLLBACK;
