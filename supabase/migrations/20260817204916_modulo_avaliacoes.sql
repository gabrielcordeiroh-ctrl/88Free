-- ====================================================================
-- 1. Remoção e Reativação Limpa da Tabela de Avaliações
-- ====================================================================

DROP TABLE IF EXISTS public.avaliacoes CASCADE;

CREATE TABLE public.avaliacoes (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    vaga_id UUID REFERENCES public.vagas(id) ON DELETE CASCADE NOT NULL,
    
    -- Avaliador pode ser um Perfil (Trabalhador) OU um Estabelecimento
    avaliador_perfil_id UUID REFERENCES public.profiles(id) ON DELETE CASCADE,
    avaliador_estabelecimento_id UUID REFERENCES public.estabelecimentos(id) ON DELETE CASCADE,
    
    -- Avaliado pode ser um Perfil (Trabalhador) OU um Estabelecimento
    avaliado_perfil_id UUID REFERENCES public.profiles(id) ON DELETE CASCADE,
    avaliado_estabelecimento_id UUID REFERENCES public.estabelecimentos(id) ON DELETE CASCADE,
    
    nota INT NOT NULL CHECK (nota BETWEEN 1 AND 5),
    comentario TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    
    -- Garante que pelo menos um avaliador e um avaliado foram definidos
    CONSTRAINT chk_avaliador_definido CHECK (
        (avaliador_perfil_id IS NOT NULL AND avaliador_estabelecimento_id IS NULL) OR
        (avaliador_perfil_id IS NULL AND avaliador_estabelecimento_id IS NOT NULL)
    ),
    CONSTRAINT chk_avaliado_definido CHECK (
        (avaliado_perfil_id IS NOT NULL AND avaliado_estabelecimento_id IS NULL) OR
        (avaliado_perfil_id IS NULL AND avaliado_estabelecimento_id IS NOT NULL)
    )
);

ALTER TABLE public.avaliacoes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Leitura de avaliações é pública para autenticados" ON public.avaliacoes;

CREATE POLICY "Leitura de avaliações é pública para autenticados" 
ON public.avaliacoes FOR SELECT TO authenticated USING (true);


-- ====================================================================
-- 2. Índices de Performance
-- ====================================================================

CREATE INDEX IF NOT EXISTS idx_avaliacoes_avaliado_perfil ON public.avaliacoes(avaliado_perfil_id);
CREATE INDEX IF NOT EXISTS idx_avaliacoes_avaliado_estab ON public.avaliacoes(avaliado_estabelecimento_id);
CREATE INDEX IF NOT EXISTS idx_avaliacoes_vaga ON public.avaliacoes(vaga_id);


-- ====================================================================
-- 3. Validação: Apenas Diárias PAGAS podem ser avaliadas
-- ====================================================================

CREATE OR REPLACE FUNCTION public.validar_status_diaria_para_avaliacao()
RETURNS TRIGGER AS $$
DECLARE
    v_status TEXT;
BEGIN
    SELECT status_alocacao INTO v_status
    FROM public.diarias_realizadas
    WHERE vaga_id = NEW.vaga_id;

    IF v_status IS NULL OR v_status <> 'pago' THEN
        RAISE EXCEPTION 'Apenas diárias concluídas e pagas podem receber avaliações.';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS tg_validar_status_diaria_avaliacao ON public.avaliacoes;

CREATE TRIGGER tg_validar_status_diaria_avaliacao
BEFORE INSERT ON public.avaliacoes
FOR EACH ROW
EXECUTE FUNCTION public.validar_status_diaria_para_avaliacao();


-- ====================================================================
-- 4. Views e Funções para Média de Notas
-- ====================================================================

-- Função para consultar nota do Trabalhador
CREATE OR REPLACE FUNCTION public.obter_reputacao_trabalhador(p_trabalhador_id UUID)
RETURNS TABLE (media_nota NUMERIC, total_avaliacoes BIGINT) AS $$
BEGIN
    RETURN QUERY
    SELECT 
        COALESCE(ROUND(AVG(nota)::numeric, 2), 0.00),
        COUNT(id)
    FROM public.avaliacoes
    WHERE avaliado_perfil_id = p_trabalhador_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Função para consultar nota do Estabelecimento
CREATE OR REPLACE FUNCTION public.obter_reputacao_estabelecimento(p_estab_id UUID)
RETURNS TABLE (media_nota NUMERIC, total_avaliacoes BIGINT) AS $$
BEGIN
    RETURN QUERY
    SELECT 
        COALESCE(ROUND(AVG(nota)::numeric, 2), 0.00),
        COUNT(id)
    FROM public.avaliacoes
    WHERE avaliado_estabelecimento_id = p_estab_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;