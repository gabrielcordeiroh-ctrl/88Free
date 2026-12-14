-- ====================================================================
-- 88Free: documento_disponivel só para o próprio documento, com limite
-- de consultas (Issue #49)
-- ====================================================================
-- Antes: anon consultava qualquer CPF ou CNPJ, sem limite, e descobria
-- quem tem conta na 88Free. O usuário logado descobria o mesmo trocando
-- profiles.cpf ou estabelecimentos.cnpj e lendo o erro da UNIQUE.
--
-- Agora:
--   - Só usuário logado consulta, e só o documento da própria conta
--     (metadados do cadastro, perfil ou estabelecimento). A service_role
--     e o SQL Editor consultam qualquer documento.
--   - 'cadastrado' quer dizer "cadastrado em outra conta".
--   - O signUp não falha mais por documento repetido: o cadastro é criado
--     com o documento NULL, e o app avisa depois do login com
--     documento_disponivel.
--   - Cada usuário tem limite_consultas_documento consultas por
--     janela_consultas_documento_minutos. Gravar CPF ou CNPJ pelo app
--     conta no mesmo limite.
--
-- O usuário muda os próprios metadados com auth.updateUser, então o
-- "próprio documento" pode ser trocado. O limite é o que segura uma
-- varredura nesse caso.
-- ====================================================================


-- ====================================================================
-- 1. Parâmetros e registro das consultas
-- ====================================================================
ALTER TABLE public.parametros_plataforma
    ADD COLUMN IF NOT EXISTS limite_consultas_documento INT NOT NULL DEFAULT 5
        CHECK (limite_consultas_documento > 0),
    ADD COLUMN IF NOT EXISTS janela_consultas_documento_minutos INT NOT NULL DEFAULT 60
        CHECK (janela_consultas_documento_minutos > 0);

CREATE TABLE IF NOT EXISTS interno.consultas_documento (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    usuario_id UUID NOT NULL,
    consultado_em TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_consultas_documento_usuario
    ON interno.consultas_documento (usuario_id, consultado_em);
REVOKE ALL ON interno.consultas_documento FROM PUBLIC, anon, authenticated;


-- Conta uma consulta do usuário logado ou recusa se o limite da janela
-- foi atingido. A recusa desfaz a transação, então ela não conta.
CREATE OR REPLACE FUNCTION interno.registrar_consulta_documento()
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_usuario UUID := auth.uid();
    v_param public.parametros_plataforma := interno.parametros();
    v_inicio TIMESTAMPTZ := NOW() - make_interval(mins => v_param.janela_consultas_documento_minutos);
BEGIN
    IF v_usuario IS NULL THEN
        RAISE EXCEPTION 'É preciso estar logado para consultar ou alterar CPF ou CNPJ.';
    END IF;

    -- Serializa as consultas do mesmo usuário, para o limite valer com chamadas simultâneas.
    PERFORM pg_advisory_xact_lock(hashtext('consulta_documento'), hashtext(v_usuario::TEXT));

    DELETE FROM interno.consultas_documento
     WHERE usuario_id = v_usuario AND consultado_em < v_inicio;

    IF (SELECT count(*) FROM interno.consultas_documento WHERE usuario_id = v_usuario)
       >= v_param.limite_consultas_documento THEN
        RAISE EXCEPTION 'Limite de % consultas de CPF ou CNPJ em % minutos atingido. Tente de novo mais tarde.',
            v_param.limite_consultas_documento, v_param.janela_consultas_documento_minutos;
    END IF;

    INSERT INTO interno.consultas_documento (usuario_id) VALUES (v_usuario);
END;
$$;

-- Documento informado no cadastro (metadados) ou gravado na conta.
CREATE OR REPLACE FUNCTION interno.documento_da_conta(p_digitos TEXT, p_usuario UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM auth.users u
         WHERE u.id = p_usuario
           AND p_digitos IN (interno.documento_normalizado(u.raw_user_meta_data->>'cpf', 11),
                             interno.documento_normalizado(u.raw_user_meta_data->>'cnpj', 14)))
        OR EXISTS (SELECT 1 FROM public.profiles WHERE id = p_usuario AND cpf = p_digitos)
        OR EXISTS (SELECT 1 FROM public.estabelecimentos WHERE dono_id = p_usuario AND cnpj = p_digitos);
$$;

-- Documento gravado em outra conta. Com p_usuario NULL, em qualquer conta.
CREATE OR REPLACE FUNCTION interno.documento_em_outra_conta(p_digitos TEXT, p_usuario UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT CASE length(p_digitos)
             WHEN 11 THEN EXISTS (SELECT 1 FROM public.profiles
                                   WHERE cpf = p_digitos AND id IS DISTINCT FROM p_usuario)
             WHEN 14 THEN EXISTS (SELECT 1 FROM public.estabelecimentos
                                   WHERE cnpj = p_digitos AND dono_id IS DISTINCT FROM p_usuario)
             ELSE FALSE
           END;
$$;

REVOKE EXECUTE ON FUNCTION interno.registrar_consulta_documento() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION interno.documento_da_conta(TEXT, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION interno.documento_em_outra_conta(TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION interno.registrar_consulta_documento() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION interno.documento_da_conta(TEXT, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION interno.documento_em_outra_conta(TEXT, UUID) TO authenticated, service_role;


-- ====================================================================
-- 2. documento_disponivel
-- ====================================================================
-- Não é SECURITY DEFINER: interno.eh_cliente() precisa ver o papel de
-- quem chamou (ver contexto.md). As leituras sem RLS ficam nas funções
-- auxiliares acima.
DROP FUNCTION IF EXISTS public.documento_disponivel(TEXT);
CREATE FUNCTION public.documento_disponivel(p_documento TEXT)
RETURNS TEXT
LANGUAGE plpgsql VOLATILE
SET search_path = ''
AS $$
DECLARE
    v_digitos TEXT := regexp_replace(COALESCE(p_documento, ''), '[^0-9]', '', 'g');
    v_cliente BOOLEAN := interno.eh_cliente();
    v_usuario UUID := CASE WHEN v_cliente THEN auth.uid() END;
BEGIN
    IF v_cliente THEN
        PERFORM interno.registrar_consulta_documento();
    END IF;

    IF COALESCE(p_documento, '') ~ '[^0-9./ -]' OR NOT interno.documento_valido(v_digitos) THEN
        RETURN 'invalido';
    END IF;

    IF v_cliente AND NOT interno.documento_da_conta(v_digitos, v_usuario) THEN
        RAISE EXCEPTION 'Só é possível consultar o CPF ou CNPJ da própria conta.';
    END IF;

    IF interno.documento_em_outra_conta(v_digitos, v_usuario) THEN
        RETURN 'cadastrado';
    END IF;
    RETURN 'disponivel';
END;
$$;

COMMENT ON FUNCTION public.documento_disponivel(TEXT) IS
    'Estado do CPF ou CNPJ da própria conta: invalido, cadastrado (em outra conta) ou disponivel. Com limite de consultas.';

REVOKE EXECUTE ON FUNCTION public.documento_disponivel(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.documento_disponivel(TEXT) TO authenticated, service_role;

-- documento_valido é chamada por documento_disponivel com o papel do app.
-- Ela só faz conta com o texto recebido e não lê tabela.
GRANT EXECUTE ON FUNCTION interno.documento_valido(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION interno.dv_modulo_11(TEXT, INT) TO authenticated;


-- ====================================================================
-- 3. Troca de CPF ou CNPJ pelo app conta no limite
-- ====================================================================
CREATE OR REPLACE FUNCTION public.limitar_troca_documento()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
    v_antigo TEXT;
    v_novo TEXT;
BEGIN
    IF TG_TABLE_NAME = 'profiles' THEN
        v_novo := NEW.cpf;
        v_antigo := CASE WHEN TG_OP = 'UPDATE' THEN OLD.cpf END;
    ELSE
        v_novo := NEW.cnpj;
        v_antigo := CASE WHEN TG_OP = 'UPDATE' THEN OLD.cnpj END;
    END IF;

    IF interno.eh_cliente() AND v_novo IS NOT NULL AND v_novo IS DISTINCT FROM v_antigo THEN
        PERFORM interno.registrar_consulta_documento();
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_limitar_troca_cpf ON public.profiles;
CREATE TRIGGER trg_limitar_troca_cpf
    BEFORE UPDATE OF cpf ON public.profiles
    FOR EACH ROW
    EXECUTE FUNCTION public.limitar_troca_documento();

DROP TRIGGER IF EXISTS trg_limitar_troca_cnpj ON public.estabelecimentos;
CREATE TRIGGER trg_limitar_troca_cnpj
    BEFORE INSERT OR UPDATE OF cnpj ON public.estabelecimentos
    FOR EACH ROW
    EXECUTE FUNCTION public.limitar_troca_documento();


-- ====================================================================
-- 4. Cadastro com documento repetido não falha
-- ====================================================================
-- Igual à versão de 20261202000200, com uma mudança: CPF ou CNPJ que já
-- existe em outra conta é gravado como NULL, em vez de derrubar o signUp
-- com "Database error saving new user". O app descobre o caso depois do
-- login com documento_disponivel. Dois cadastros simultâneos com o mesmo
-- documento ainda podem esbarrar na UNIQUE.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_meta JSONB := COALESCE(NEW.raw_user_meta_data, '{}'::jsonb);
    v_tipo TEXT := COALESCE(NULLIF(btrim(v_meta->>'tipo_usuario'), ''), 'trabalhador');
    v_documento TEXT;
BEGIN
    IF v_tipo = 'contratante' THEN
        v_documento := interno.documento_normalizado(v_meta->>'cnpj', 14);
        IF interno.documento_em_outra_conta(v_documento, NEW.id) THEN
            v_documento := NULL;
        END IF;

        INSERT INTO public.estabelecimentos (razao_social, cnpj, endereco, dono_id)
        VALUES (
            COALESCE(NULLIF(btrim(v_meta->>'razao_social'), ''), 'Estabelecimento não informado'),
            v_documento,
            COALESCE(NULLIF(btrim(v_meta->>'endereco'), ''), 'Endereço não informado'),
            NEW.id
        );
    ELSE
        v_documento := interno.documento_normalizado(v_meta->>'cpf', 11);
        IF interno.documento_em_outra_conta(v_documento, NEW.id) THEN
            v_documento := NULL;
        END IF;

        INSERT INTO public.profiles (id, full_name, cpf, phone, email, localizacao)
        VALUES (
            NEW.id,
            COALESCE(NULLIF(btrim(v_meta->>'full_name'), ''),
                     NULLIF(split_part(COALESCE(NEW.email, ''), '@', 1), ''),
                     'Nome não informado'),
            v_documento,
            NULLIF(regexp_replace(COALESCE(v_meta->>'phone', ''), '[^0-9]', '', 'g'), ''),
            COALESCE(NEW.email, ''),
            NULL  -- coordenadas enviadas depois pelo app
        )
        ON CONFLICT (id) DO NOTHING;
    END IF;

    RETURN NEW;
END;
$$;
