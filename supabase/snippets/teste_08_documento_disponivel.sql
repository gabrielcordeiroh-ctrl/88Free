-- ====================================================================
-- Teste 08: conferência de CPF ou CNPJ antes do cadastro (Issue #18)
-- ====================================================================
-- Rodar depois de `supabase db reset`:
--   docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < supabase/snippets/teste_08_documento_disponivel.sql
-- Tudo roda numa transação desfeita no final (ROLLBACK).
-- Seed: João tem o CPF 123.456.789-09 e a Padaria Central o CNPJ 12.345.678/0001-95.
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

-- Usuário sem login (papel anon), como na tela de cadastro.
SET LOCAL ROLE anon;

-- CPF
SELECT pg_temp.confere(public.documento_disponivel('529.982.247-25') = 'disponivel', 'CPF válido e livre: disponivel');
SELECT pg_temp.confere(public.documento_disponivel('52998224725') = 'disponivel', 'CPF sem pontuação: disponivel');
SELECT pg_temp.confere(public.documento_disponivel('123.456.789-09') = 'cadastrado', 'CPF do João: cadastrado');
SELECT pg_temp.confere(public.documento_disponivel('987.654.321-00') = 'cadastrado', 'CPF da Maria: cadastrado');
SELECT pg_temp.confere(public.documento_disponivel('529.982.247-24') = 'invalido', 'CPF com segundo dígito errado: invalido');
SELECT pg_temp.confere(public.documento_disponivel('529.982.247-15') = 'invalido', 'CPF com primeiro dígito errado: invalido');
SELECT pg_temp.confere(public.documento_disponivel('111.111.111-11') = 'invalido', 'CPF com dígitos iguais: invalido');
SELECT pg_temp.confere(public.documento_disponivel('5299822472') = 'invalido', 'CPF com 10 dígitos: invalido');

-- CNPJ
SELECT pg_temp.confere(public.documento_disponivel('11.222.333/0001-81') = 'disponivel', 'CNPJ válido e livre: disponivel');
SELECT pg_temp.confere(public.documento_disponivel('12.345.678/0001-95') = 'cadastrado', 'CNPJ da Padaria: cadastrado');
SELECT pg_temp.confere(public.documento_disponivel('12345678000195') = 'cadastrado', 'CNPJ sem pontuação: cadastrado');
SELECT pg_temp.confere(public.documento_disponivel('11.222.333/0001-80') = 'invalido', 'CNPJ com dígito errado: invalido');
SELECT pg_temp.confere(public.documento_disponivel('00.000.000/0000-00') = 'invalido', 'CNPJ de zeros: invalido');

-- Entradas fora do formato
SELECT pg_temp.confere(public.documento_disponivel(NULL) = 'invalido', 'NULL: invalido');
SELECT pg_temp.confere(public.documento_disponivel('') = 'invalido', 'vazio: invalido');
SELECT pg_temp.confere(public.documento_disponivel('529.982.247-2a') = 'invalido', 'letra no CPF: invalido');
SELECT pg_temp.confere(public.documento_disponivel('12.ABC.345/0001-95') = 'invalido', 'CNPJ alfanumérico: invalido');

-- Usuário logado também consulta.
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(public.documento_disponivel('11.222.333/0001-81') = 'disponivel', 'authenticated consulta');

-- O app não chama as funções auxiliares.
SELECT pg_temp.espera_erro($$SELECT interno.documento_valido('52998224725')$$,
    'permission denied', 'app não chama interno.documento_valido');

-- Documento cadastrado depois da consulta passa a aparecer.
SELECT pg_temp.como(NULL);
INSERT INTO auth.users (id, instance_id, aud, role, email, raw_user_meta_data, created_at, updated_at)
VALUES ('48484848-4848-4848-4848-484848484848', '00000000-0000-0000-0000-000000000000',
        'authenticated', 'authenticated', 'cpfnovo@teste.com',
        '{"tipo_usuario": "trabalhador", "full_name": "Carla Nova", "cpf": "529.982.247-25"}', NOW(), NOW());
SET LOCAL ROLE anon;
SELECT pg_temp.confere(public.documento_disponivel('52998224725') = 'cadastrado', 'CPF recém-cadastrado: cadastrado');

ROLLBACK;
