-- ====================================================================
-- 88Free: tipos usados pela revisão de 2026-12-02
-- ====================================================================
-- Os valores novos de public.tipo_transacao ficam num arquivo separado
-- porque o PostgreSQL não deixa usar um valor de enum na mesma transação
-- em que ele foi adicionado. As migrations seguintes já encontram os
-- valores confirmados.
-- ====================================================================

-- Créditos do trabalhador separados por origem (ver 400_financeiro).
ALTER TYPE public.tipo_transacao ADD VALUE IF NOT EXISTS 'adicional_clima';
ALTER TYPE public.tipo_transacao ADD VALUE IF NOT EXISTS 'hora_extra';

DO $$
BEGIN
    -- Quem cancelou uma alocação (item 11 da revisão).
    IF NOT EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
                   WHERE n.nspname = 'public' AND t.typname = 'ator_cancelamento') THEN
        CREATE TYPE public.ator_cancelamento AS ENUM ('trabalhador', 'estabelecimento', 'plataforma');
    END IF;

    -- Condição de clima para a locomoção do trabalhador.
    IF NOT EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
                   WHERE n.nspname = 'public' AND t.typname = 'clima_locomocao') THEN
        CREATE TYPE public.clima_locomocao AS ENUM ('bom', 'ruim');
    END IF;

    -- Origem de um registro de clima.
    IF NOT EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
                   WHERE n.nspname = 'public' AND t.typname = 'fonte_clima') THEN
        CREATE TYPE public.fonte_clima AS ENUM ('estabelecimento', 'api_clima');
    END IF;

    -- Estados do ponto digital.
    IF NOT EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
                   WHERE n.nspname = 'public' AND t.typname = 'status_jornada') THEN
        CREATE TYPE public.status_jornada AS ENUM ('aguardando_confirmacao', 'em_andamento', 'pausada', 'encerrada');
    END IF;

    -- Estados de um pedido de hora extra.
    IF NOT EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
                   WHERE n.nspname = 'public' AND t.typname = 'status_hora_extra') THEN
        CREATE TYPE public.status_hora_extra AS ENUM ('solicitada', 'aceita', 'recusada', 'expirada');
    END IF;

    -- Origem de cada receita da 88Free.
    IF NOT EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
                   WHERE n.nspname = 'public' AND t.typname = 'origem_receita') THEN
        CREATE TYPE public.origem_receita AS ENUM ('taxa_urgencia', 'retencao_clima', 'taxa_saque', 'venda_uniforme');
    END IF;

    -- Estados de um pedido de uniforme.
    IF NOT EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
                   WHERE n.nspname = 'public' AND t.typname = 'status_pedido_uniforme') THEN
        CREATE TYPE public.status_pedido_uniforme AS ENUM ('pendente', 'pago', 'enviado', 'entregue', 'cancelado');
    END IF;
END $$;
