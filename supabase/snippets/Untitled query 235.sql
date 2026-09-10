DO $$
DECLARE
    v_vaga_id UUID;
BEGIN
    SELECT id INTO v_vaga_id FROM public.vagas ORDER BY created_at ASC LIMIT 1;

    -- Alocar o trabalhador
    INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id, status_alocacao)
    VALUES (v_vaga_id, '11111111-1111-1111-1111-111111111111', 'confirmado');
END $$;

-- 🔍 CONFERIR RESULTADOS:
-- 1. O status da vaga mudou para 'preenchida'?
SELECT id, status FROM public.vagas;

-- 2. A notificação foi gerada para o trabalhador?
SELECT * FROM public.notificacoes WHERE trabalhador_id = '11111111-1111-1111-1111-111111111111';