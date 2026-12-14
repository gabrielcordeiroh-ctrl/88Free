-- ====================================================================
-- Teste 09: contratos e bucket de contratos (Issue #22)
-- ====================================================================
-- Rodar depois de `supabase db reset`:
--   docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < supabase/snippets/teste_09_contratos.sql
-- Tudo roda numa transação desfeita no final (ROLLBACK).
-- Seed: João 11111111-..., Maria 33333333-..., dono da Padaria Central 22222222-...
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
SELECT set_config('t.estab', (SELECT id::TEXT FROM public.estabelecimentos
                               WHERE dono_id = '22222222-2222-2222-2222-222222222222'), TRUE);
SELECT set_config('t.hash', encode(extensions.digest('pdf de teste', 'sha256'), 'hex'), TRUE);

-- Bucket privado.
SELECT pg_temp.confere(
    (SELECT NOT public FROM storage.buckets WHERE id = 'contratos'),
    'bucket contratos existe e é privado');

-- A service_role grava o contrato (Edge Function validar-contrato).
SET LOCAL ROLE service_role;
INSERT INTO public.contratos (id, trabalhador_id, estabelecimento_id, url_documento, hash_original)
VALUES ('c0000000-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111',
        current_setting('t.estab')::UUID,
        '11111111-1111-1111-1111-111111111111/contrato.pdf', current_setting('t.hash'));
SELECT pg_temp.confere(
    (SELECT status = 'pendente' FROM public.contratos WHERE id = 'c0000000-0000-0000-0000-000000000001'),
    'contrato novo começa pendente');
UPDATE public.contratos
   SET status = 'rejeitado', meta_dados_extraidos = '{"motivo": "hash diferente do original"}', updated_at = NOW()
 WHERE id = 'c0000000-0000-0000-0000-000000000001';
SELECT pg_temp.confere(
    (SELECT status = 'rejeitado' FROM public.contratos WHERE id = 'c0000000-0000-0000-0000-000000000001'),
    'service_role muda o status');

SELECT pg_temp.espera_erro($$
    INSERT INTO public.contratos (trabalhador_id, estabelecimento_id, url_documento, hash_original)
    VALUES ('11111111-1111-1111-1111-111111111111', current_setting('t.estab')::UUID,
            '33333333-3333-3333-3333-333333333333/contrato.pdf', current_setting('t.hash'))
$$, 'contratos_documento_na_pasta_do_trabalhador', 'documento fora da pasta do trabalhador é recusado');
SELECT pg_temp.espera_erro($$
    INSERT INTO public.contratos (trabalhador_id, estabelecimento_id, url_documento, hash_original)
    VALUES ('11111111-1111-1111-1111-111111111111', current_setting('t.estab')::UUID,
            '11111111-1111-1111-1111-111111111111/b.pdf', 'abc')
$$, 'contratos_hash_original_check', 'hash fora do formato SHA-256 é recusado');

-- Leitura pelas partes.
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere((SELECT count(*) FROM public.contratos) = 1, 'João vê o próprio contrato');
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere((SELECT count(*) FROM public.contratos) = 1, 'dono do estabelecimento vê o contrato');
SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.confere((SELECT count(*) FROM public.contratos) = 0, 'Maria não vê o contrato do João');

-- Escrita pelo app é bloqueada.
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.espera_erro($$
    UPDATE public.contratos SET status = 'aprovado' WHERE id = 'c0000000-0000-0000-0000-000000000001'
$$, 'permission denied', 'trabalhador não muda o status');
SELECT pg_temp.espera_erro($$
    INSERT INTO public.contratos (trabalhador_id, estabelecimento_id, url_documento, hash_original)
    VALUES ('11111111-1111-1111-1111-111111111111', current_setting('t.estab')::UUID,
            '11111111-1111-1111-1111-111111111111/c.pdf', current_setting('t.hash'))
$$, 'permission denied', 'trabalhador não cria contrato');
SELECT pg_temp.espera_erro($$
    DELETE FROM public.contratos WHERE id = 'c0000000-0000-0000-0000-000000000001'
$$, 'permission denied', 'trabalhador não apaga contrato');
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.espera_erro($$
    UPDATE public.contratos SET status = 'aprovado' WHERE id = 'c0000000-0000-0000-0000-000000000001'
$$, 'permission denied', 'estabelecimento não muda o status');

-- Storage: upload só na própria pasta, e só por trabalhador.
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
INSERT INTO storage.objects (bucket_id, name) VALUES ('contratos', '11111111-1111-1111-1111-111111111111/contrato.pdf');
SELECT pg_temp.confere(
    (SELECT count(*) FROM storage.objects WHERE bucket_id = 'contratos') = 1,
    'João sobe e lê o arquivo na própria pasta');
SELECT pg_temp.espera_erro($$
    INSERT INTO storage.objects (bucket_id, name) VALUES ('contratos', '33333333-3333-3333-3333-333333333333/contrato.pdf')
$$, 'row-level security', 'João não sobe arquivo na pasta da Maria');
SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.confere(
    (SELECT count(*) FROM storage.objects WHERE bucket_id = 'contratos') = 0,
    'Maria não lê o arquivo do João');
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.espera_erro($$
    INSERT INTO storage.objects (bucket_id, name) VALUES ('contratos', '22222222-2222-2222-2222-222222222222/contrato.pdf')
$$, 'row-level security', 'contratante não sobe arquivo');

ROLLBACK;
