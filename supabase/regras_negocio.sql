-- ====================================================================
-- REGRAS DE NEGÓCIO COMPLEXAS E AUTOMAÇÕES
-- ====================================================================

-- 1. Mudar status da vaga automaticamente (Caso o negócio permita apenas 1 vaga por diária)
-- Se o sistema permitir múltiplas alocações, esta lógica deve ser adaptada.
CREATE OR REPLACE FUNCTION public.atualizar_status_vaga_apos_alocacao()
RETURNS TRIGGER AS $$
BEGIN
    -- Quando uma diária é confirmada, muda o status da vaga para 'preenchida'
    IF NEW.status_alocacao = 'confirmado' THEN
        UPDATE public.vagas
        SET status = 'preenchida'
        WHERE id = NEW.vaga_id;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS tg_vaga_preenchida ON public.diarias_realizadas;
CREATE TRIGGER tg_vaga_preenchida
    AFTER INSERT ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.atualizar_status_vaga_apos_alocacao();

-- 2. Bloquear cancelamento de vaga já iniciada ou paga
CREATE OR REPLACE FUNCTION public.impedir_cancelamento_vaga_ativa()
RETURNS TRIGGER AS $$
BEGIN
    IF OLD.status = 'preenchida' OR OLD.status = 'concluida' THEN
        RAISE EXCEPTION 'Não é possível cancelar uma vaga que já foi preenchida ou concluída.';
    END IF;
    RETURN OLD;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS tg_bloquear_cancelamento ON public.vagas;
CREATE TRIGGER tg_bloquear_cancelamento
    BEFORE UPDATE OF status ON public.vagas
    FOR EACH ROW
    WHEN (NEW.status = 'cancelada')
    EXECUTE FUNCTION public.impedir_cancelamento_vaga_ativa();
