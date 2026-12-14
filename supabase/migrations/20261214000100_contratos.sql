-- ====================================================================
-- 88Free: contratos e bucket de contratos (Issue #22)
-- ====================================================================
-- O trabalhador assina no gov.br o PDF gerado pelo app e sobe o arquivo
-- assinado para o bucket privado "contratos", na pasta com o próprio id
-- (<trabalhador_id>/<arquivo>.pdf). Uma Edge Function com a service_role
-- (Issue #23) chama o serviço de validação e grava a linha em contratos.
-- O app só lê.
--
-- Status:
--   pendente           arquivo recebido, validação ainda não rodou
--   assinatura_valida  assinatura ICP-Brasil conferida, falta conferir o conteúdo
--   aprovado           assinatura e conteúdo conferidos
--   rejeitado          problema no documento. Motivo em meta_dados_extraidos
--   erro               falha do sistema (rede, validador). O job tenta de novo
-- ====================================================================


-- ====================================================================
-- 1. Tabela
-- ====================================================================
DO $$
BEGIN
    CREATE TYPE public.status_contrato AS ENUM
        ('pendente', 'assinatura_valida', 'aprovado', 'rejeitado', 'erro');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

CREATE TABLE IF NOT EXISTS public.contratos (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    trabalhador_id UUID NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
    estabelecimento_id UUID NOT NULL REFERENCES public.estabelecimentos (id) ON DELETE CASCADE,
    -- Caminho do objeto no bucket contratos: <trabalhador_id>/<arquivo>.pdf
    url_documento TEXT NOT NULL,
    -- SHA-256 do PDF gerado pelo app, antes da assinatura.
    hash_original TEXT NOT NULL CHECK (hash_original ~ '^[0-9a-f]{64}$'),
    status public.status_contrato NOT NULL DEFAULT 'pendente',
    meta_dados_extraidos JSONB NOT NULL DEFAULT '{}'::JSONB,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT contratos_documento_na_pasta_do_trabalhador
        CHECK (url_documento LIKE trabalhador_id::TEXT || '/%')
);
CREATE INDEX IF NOT EXISTS idx_contratos_trabalhador ON public.contratos (trabalhador_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_contratos_estabelecimento ON public.contratos (estabelecimento_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_contratos_para_validar ON public.contratos (updated_at)
    WHERE status IN ('pendente', 'assinatura_valida', 'erro');

-- Leitura pelo trabalhador e pelo dono do estabelecimento. Escrita só pela service_role.
ALTER TABLE public.contratos ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Partes veem o contrato" ON public.contratos;
CREATE POLICY "Partes veem o contrato"
ON public.contratos FOR SELECT TO authenticated
USING (trabalhador_id = auth.uid() OR interno.eh_dono_estabelecimento(estabelecimento_id));

GRANT SELECT ON public.contratos TO anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.contratos FROM anon, authenticated;
GRANT ALL ON public.contratos TO service_role;


-- ====================================================================
-- 2. Bucket privado no Storage
-- ====================================================================
INSERT INTO storage.buckets (id, name, public)
VALUES ('contratos', 'contratos', FALSE)
ON CONFLICT (id) DO UPDATE SET public = FALSE;

-- Limite de tamanho e tipo. As colunas vêm das migrations do serviço de
-- Storage e podem não existir num banco iniciado só com `supabase db start`.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'storage' AND table_name = 'buckets'
                  AND column_name = 'allowed_mime_types') THEN
        UPDATE storage.buckets
           SET file_size_limit = 10485760,
               allowed_mime_types = ARRAY['application/pdf']
         WHERE id = 'contratos';
    END IF;
END $$;

-- O trabalhador sobe e lê arquivos só na pasta com o próprio id.
-- Contratante não tem linha em profiles e não sobe arquivo.
-- Não há UPDATE nem DELETE pelo app: o arquivo validado não muda.
DROP POLICY IF EXISTS "Trabalhador sobe o contrato na própria pasta" ON storage.objects;
CREATE POLICY "Trabalhador sobe o contrato na própria pasta"
ON storage.objects FOR INSERT TO authenticated
WITH CHECK (
    bucket_id = 'contratos'
    AND (storage.foldername(name))[1] = auth.uid()::TEXT
    AND EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid())
);

DROP POLICY IF EXISTS "Trabalhador lê os próprios contratos" ON storage.objects;
CREATE POLICY "Trabalhador lê os próprios contratos"
ON storage.objects FOR SELECT TO authenticated
USING (bucket_id = 'contratos' AND (storage.foldername(name))[1] = auth.uid()::TEXT);
