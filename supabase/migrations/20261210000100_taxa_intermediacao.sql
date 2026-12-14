-- ====================================================================
-- 88Free: taxa de intermediação de 15% e repasse da urgência (Issue #36)
-- ====================================================================
-- Regra do documento de alinhamento do MVP (dezembro de 2026):
-- a 88Free retém 15% do valor-base de cada diária. É a taxa única de
-- intermediação da plataforma.
--
-- Separação dos valores de uma diária a partir desta migration:
--   valor_pagamento        valor-base publicado pelo estabelecimento
--   taxa_intermediacao     valor_pagamento x 15%, retido do trabalhador,
--                          receita da 88Free (taxa_intermediacao)
--   taxa_urgencia          valor_pagamento x 20% em vaga com menos de
--                          48 h, paga pelo estabelecimento e repassada
--                          inteira ao trabalhador (adicional_urgencia)
--   adicional_clima        sem mudança (ver 20261202000400)
--   horas extras aceitas   sem mudança, sem retenção
--
-- Exemplo: diária de R$ 100,00 urgente. O estabelecimento paga
-- R$ 120,00, o trabalhador recebe R$ 85,00 + R$ 20,00 = R$ 105,00 e a
-- 88Free fica com R$ 15,00.
--
-- Decisões:
-- * Os 15% incidem só sobre o valor-base. Urgência, clima e hora extra
--   não sofrem retenção.
-- * O desconto do uniformizado (interno.aplicar_beneficio_uniforme) não
--   vale para os 15%. O documento define a taxa como única e fixa.
-- * O percentual fica gravado na vaga no momento da publicação. Mudar o
--   parâmetro depois não altera vagas já publicadas.
-- * Vagas concluídas antes desta migration ficam com percentual 0,
--   porque foram pagas sem retenção.
-- * O valor de origem_receita 'taxa_urgencia' continua no enum (o
--   PostgreSQL não remove valores de enum), mas deixa de ser usado.
-- ====================================================================


-- ====================================================================
-- 1. Parâmetro e coluna na vaga
-- ====================================================================
ALTER TABLE public.parametros_plataforma
    ADD COLUMN IF NOT EXISTS taxa_intermediacao_percentual NUMERIC(5, 4) NOT NULL DEFAULT 0.15
        CHECK (taxa_intermediacao_percentual BETWEEN 0 AND 1);

ALTER TABLE public.vagas
    ADD COLUMN IF NOT EXISTS taxa_intermediacao_percentual NUMERIC(5, 4)
        CHECK (taxa_intermediacao_percentual BETWEEN 0 AND 1);

UPDATE public.vagas
   SET taxa_intermediacao_percentual = CASE
           WHEN status = 'concluida' THEN 0
           ELSE (interno.parametros()).taxa_intermediacao_percentual
       END
 WHERE taxa_intermediacao_percentual IS NULL;

ALTER TABLE public.vagas ALTER COLUMN taxa_intermediacao_percentual SET NOT NULL;

-- Grava o percentual vigente na publicação. O app não tem GRANT nessa
-- coluna, então o valor sempre vem do parâmetro.
CREATE OR REPLACE FUNCTION public.fixar_taxa_intermediacao_vaga()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    NEW.taxa_intermediacao_percentual := (interno.parametros()).taxa_intermediacao_percentual;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_fixar_taxa_intermediacao ON public.vagas;
CREATE TRIGGER trg_fixar_taxa_intermediacao
    BEFORE INSERT ON public.vagas
    FOR EACH ROW
    EXECUTE FUNCTION public.fixar_taxa_intermediacao_vaga();


-- ====================================================================
-- 2. Saldo: adicional_urgencia é crédito
-- ====================================================================
CREATE OR REPLACE FUNCTION interno.saldo_trabalhador(p_trabalhador_id UUID)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT COALESCE(sum(
               CASE
                   WHEN t.tipo::TEXT IN ('entrada_diaria', 'adicional_clima', 'adicional_urgencia', 'hora_extra', 'estorno') THEN t.valor
                   WHEN t.tipo::TEXT IN ('saque', 'taxa') THEN -t.valor
                   ELSE 0
               END), 0)
      FROM public.transacoes_financeiras t
     WHERE t.trabalhador_id = p_trabalhador_id;
$$;

CREATE OR REPLACE VIEW public.vw_saldos_trabalhadores WITH (security_invoker = true) AS
SELECT
    t.trabalhador_id,
    COALESCE(sum(
        CASE
            WHEN t.tipo::TEXT IN ('entrada_diaria', 'adicional_clima', 'adicional_urgencia', 'hora_extra', 'estorno') THEN t.valor
            WHEN t.tipo::TEXT IN ('saque', 'taxa') THEN -t.valor
            ELSE 0
        END), 0) AS saldo_atual,
    max(t.created_at) AS ultima_movimentacao
FROM public.transacoes_financeiras t
GROUP BY t.trabalhador_id;


-- ====================================================================
-- 3. Fechamento da diária
-- ====================================================================
-- O retorno ganha a coluna taxa_intermediacao, e CREATE OR REPLACE não
-- muda o tipo de retorno. Por isso a view e a função são recriadas.
DROP VIEW IF EXISTS public.vw_fechamento_diarias;
DROP FUNCTION IF EXISTS interno.calcular_fechamento(UUID);

CREATE FUNCTION interno.calcular_fechamento(p_diaria_id UUID)
RETURNS TABLE (
    valor_base NUMERIC,
    taxa_intermediacao NUMERIC,
    taxa_urgencia NUMERIC,
    adicional_clima NUMERIC,
    clima_considerado public.clima_locomocao,
    adicional_clima_trabalhador NUMERIC,
    retencao_clima_plataforma NUMERIC,
    valor_horas_extras NUMERIC,
    total_trabalhador NUMERIC,
    total_estabelecimento NUMERIC,
    receita_plataforma NUMERIC
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    WITH base AS (
        SELECT v.valor_pagamento AS vb,
               round(v.valor_pagamento * v.taxa_intermediacao_percentual, 2) AS ti,
               v.taxa_urgencia AS tu,
               v.adicional_clima AS ac,
               COALESCE(v.clima_no_dia, v.clima_atual, v.clima_na_solicitacao) AS clima,
               COALESCE((SELECT sum(he.valor_adicional)
                           FROM public.jornadas j
                           JOIN public.horas_extras he ON he.jornada_id = j.id
                          WHERE j.diaria_id = dr.id AND he.status = 'aceita'), 0) AS he
          FROM public.diarias_realizadas dr
          JOIN public.vagas v ON v.id = dr.vaga_id
         WHERE dr.id = p_diaria_id
    ), partes AS (
        SELECT b.*,
               CASE WHEN b.clima = 'ruim' THEN b.ac ELSE 0 END AS ac_trab,
               CASE WHEN b.clima = 'ruim' THEN 0 ELSE b.ac END AS ac_plat
          FROM base b
    )
    SELECT x.vb, x.ti, x.tu, x.ac, x.clima, x.ac_trab, x.ac_plat, x.he,
           x.vb - x.ti + x.tu + x.ac_trab + x.he,
           x.vb + x.tu + x.ac + x.he,
           x.ti + x.ac_plat
      FROM partes x;
$$;

CREATE VIEW public.vw_fechamento_diarias WITH (security_invoker = true) AS
SELECT
    dr.id AS diaria_id,
    dr.vaga_id,
    dr.trabalhador_id,
    v.estabelecimento_id,
    dr.status_alocacao,
    f.valor_base,
    f.taxa_intermediacao,
    f.taxa_urgencia,
    f.adicional_clima,
    f.clima_considerado,
    f.adicional_clima_trabalhador,
    f.retencao_clima_plataforma,
    f.valor_horas_extras,
    f.total_trabalhador,
    f.total_estabelecimento,
    f.receita_plataforma
FROM public.diarias_realizadas dr
JOIN public.vagas v ON v.id = dr.vaga_id
CROSS JOIN LATERAL interno.calcular_fechamento(dr.id) f;

GRANT SELECT ON public.vw_fechamento_diarias TO anon, authenticated;
GRANT ALL ON public.vw_fechamento_diarias TO service_role;

-- Crédito no extrato e receitas da 88Free quando a diária vira 'pago'.
CREATE OR REPLACE FUNCTION public.gerar_credito_diaria_concluida()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    f RECORD;
    v_estabelecimento_id UUID;
    v_estabelecimento_nome TEXT;
    v_liquido NUMERIC(10, 2);
BEGIN
    IF NEW.status_alocacao <> 'pago' OR OLD.status_alocacao = 'pago' THEN
        RETURN NEW;
    END IF;

    SELECT * INTO f FROM interno.calcular_fechamento(NEW.id);

    SELECT e.id, e.razao_social INTO v_estabelecimento_id, v_estabelecimento_nome
      FROM public.vagas v JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
     WHERE v.id = NEW.vaga_id;

    -- O extrato mostra o valor líquido da diária. A descrição registra o
    -- valor-base e a retenção.
    v_liquido := f.valor_base - f.taxa_intermediacao;
    IF v_liquido > 0 THEN
        INSERT INTO public.transacoes_financeiras (trabalhador_id, vaga_id, valor, tipo, descricao)
        VALUES (NEW.trabalhador_id, NEW.vaga_id, v_liquido, 'entrada_diaria',
                format('Diária concluída em %s: %s menos %s de taxa de intermediação',
                       COALESCE(v_estabelecimento_nome, 'estabelecimento'),
                       interno.formatar_reais(f.valor_base), interno.formatar_reais(f.taxa_intermediacao)));
    END IF;

    IF f.taxa_urgencia > 0 THEN
        INSERT INTO public.transacoes_financeiras (trabalhador_id, vaga_id, valor, tipo, descricao)
        VALUES (NEW.trabalhador_id, NEW.vaga_id, f.taxa_urgencia, 'adicional_urgencia',
                'Adicional de urgência (vaga publicada com menos de 48 h)');
    END IF;

    IF f.adicional_clima_trabalhador > 0 THEN
        INSERT INTO public.transacoes_financeiras (trabalhador_id, vaga_id, valor, tipo, descricao)
        VALUES (NEW.trabalhador_id, NEW.vaga_id, f.adicional_clima_trabalhador, 'adicional_clima',
                'Adicional de clima ruim');
    END IF;

    IF f.valor_horas_extras > 0 THEN
        INSERT INTO public.transacoes_financeiras (trabalhador_id, vaga_id, valor, tipo, descricao)
        VALUES (NEW.trabalhador_id, NEW.vaga_id, f.valor_horas_extras, 'hora_extra',
                'Horas extras aceitas');
    END IF;

    IF f.taxa_intermediacao > 0 THEN
        INSERT INTO public.receitas_plataforma (origem, valor, vaga_id, diaria_id, trabalhador_id, estabelecimento_id, descricao)
        VALUES ('taxa_intermediacao', f.taxa_intermediacao, NEW.vaga_id, NEW.id, NEW.trabalhador_id, v_estabelecimento_id,
                'Taxa de intermediação retida do valor-base da diária');
    END IF;

    IF f.retencao_clima_plataforma > 0 THEN
        INSERT INTO public.receitas_plataforma (origem, valor, vaga_id, diaria_id, estabelecimento_id, descricao)
        VALUES ('retencao_clima', f.retencao_clima_plataforma, NEW.vaga_id, NEW.id, v_estabelecimento_id,
                'Adicional de clima cobrado com clima bom no dia da diária');
    END IF;

    PERFORM interno.notificar(NEW.trabalhador_id, NULL, NEW.vaga_id, 'pagamento_creditado',
        format('Pagamento da diária creditado: %s.', interno.formatar_reais(f.total_trabalhador)));

    RETURN NEW;
END;
$$;


-- ====================================================================
-- 4. Prévia dos valores de uma vaga
-- ====================================================================
-- Para o app mostrar, antes do aceite, quanto o trabalhador recebe e,
-- antes da publicação, quanto o estabelecimento paga. Vagas são visíveis
-- para todo usuário logado, então a prévia também é.
-- adicional_clima entra no líquido do trabalhador só se o clima do dia
-- for ruim, por isso aparece em coluna separada.
CREATE OR REPLACE FUNCTION public.previa_valores_vaga(p_vaga_id UUID)
RETURNS TABLE (
    valor_base NUMERIC,
    taxa_intermediacao_percentual NUMERIC,
    taxa_intermediacao NUMERIC,
    taxa_urgencia NUMERIC,
    adicional_clima NUMERIC,
    liquido_trabalhador NUMERIC,
    total_estabelecimento NUMERIC
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT v.valor_pagamento,
           v.taxa_intermediacao_percentual,
           round(v.valor_pagamento * v.taxa_intermediacao_percentual, 2),
           v.taxa_urgencia,
           v.adicional_clima,
           v.valor_pagamento - round(v.valor_pagamento * v.taxa_intermediacao_percentual, 2) + v.taxa_urgencia,
           v.valor_pagamento + v.taxa_urgencia + v.adicional_clima
      FROM public.vagas v
     WHERE v.id = p_vaga_id;
$$;

REVOKE EXECUTE ON FUNCTION public.previa_valores_vaga(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.previa_valores_vaga(UUID) TO authenticated, service_role;
