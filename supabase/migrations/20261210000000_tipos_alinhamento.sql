-- ====================================================================
-- 88Free: tipos do alinhamento com o documento oficial do MVP (Issue #36)
-- ====================================================================
-- Os valores novos de enum ficam num arquivo separado porque o
-- PostgreSQL não deixa usar um valor de enum na mesma transação em que
-- ele foi adicionado.
-- ====================================================================

-- Taxa de intermediação de 15%, retida do valor-base da diária.
ALTER TYPE public.origem_receita ADD VALUE IF NOT EXISTS 'taxa_intermediacao';

-- A taxa de urgência passa a ser repassada ao trabalhador.
ALTER TYPE public.tipo_transacao ADD VALUE IF NOT EXISTS 'adicional_urgencia';

DO $$
BEGIN
    -- Estados do seguro de acidentes pessoais de um turno.
    IF NOT EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
                   WHERE n.nspname = 'public' AND t.typname = 'status_seguro_turno') THEN
        CREATE TYPE public.status_seguro_turno AS ENUM ('pendente', 'em_cobertura', 'encerrado', 'cancelado');
    END IF;
END $$;
