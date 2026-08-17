-- ====================================================================
-- 1. Restrição CHECK para impedir transações com valor zero ou negativo
-- ====================================================================
ALTER TABLE public.transacoes_financeiras
ADD CONSTRAINT transacoes_financeiras_valor_check 
CHECK (valor > 0.00);

-- ====================================================================
-- 2. Índices de Performance para o Extrato e Consultas RLS
-- ====================================================================

-- Acelera o filtro do RLS e buscas por um trabalhador específico
CREATE INDEX IF NOT EXISTS idx_transacoes_financeiras_trabalhador 
ON public.transacoes_financeiras(trabalhador_id);

-- Otimiza a ordenação e paginação do feed do extrato (Mais recentes primeiro)
CREATE INDEX IF NOT EXISTS idx_transacoes_financeiras_feed 
ON public.transacoes_financeiras(trabalhador_id, created_at DESC);

-- ====================================================================
-- 3. Visão de Saldo Atual e Função de Consulta Segura
-- ====================================================================

CREATE OR REPLACE VIEW public.vw_saldos_trabalhadores AS
SELECT 
    trabalhador_id,
    COALESCE(SUM(CASE WHEN tipo = 'entrada_diaria' THEN valor ELSE 0 END), 0) -
    COALESCE(SUM(CASE WHEN tipo = 'saque' THEN valor ELSE 0 END), 0) AS saldo_atual,
    MAX(created_at) AS ultima_movimentacao
FROM public.transacoes_financeiras
GROUP BY trabalhador_id;

-- Função exposta na API para o Flutter consultar o saldo do usuário logado de forma rápida e segura
CREATE OR REPLACE FUNCTION public.obter_meu_saldo()
RETURNS NUMERIC AS $$
DECLARE
    v_saldo NUMERIC(10,2);
BEGIN
    SELECT saldo_atual INTO v_saldo
    FROM public.vw_saldos_trabalhadores
    WHERE trabalhador_id = auth.uid();
    
    RETURN COALESCE(v_saldo, 0.00);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- ====================================================================
-- 4. Trava de Segurança Contra Saque a Descoberto
-- ====================================================================

CREATE OR REPLACE FUNCTION public.validar_saldo_saque()
RETURNS TRIGGER AS $$
DECLARE
    v_saldo_atual NUMERIC(10, 2);
BEGIN
    -- Se for uma tentativa de saque, valida se há saldo suficiente
    IF NEW.tipo = 'saque' THEN
        SELECT saldo_atual INTO v_saldo_atual
        FROM public.vw_saldos_trabalhadores
        WHERE trabalhador_id = NEW.trabalhador_id;

        IF COALESCE(v_saldo_atual, 0) < NEW.valor THEN
            RAISE EXCEPTION 'Saldo insuficiente para realizar este saque. Saldo disponível: R$ %', COALESCE(v_saldo_atual, 0);
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Dispara antes de salvar qualquer inserção no extrato
CREATE OR REPLACE TRIGGER tg_validar_saldo_antes_de_sacar
BEFORE INSERT ON public.transacoes_financeiras
FOR EACH ROW
EXECUTE FUNCTION public.validar_saldo_saque();