-- Pegar o ID do estabelecimento criado acima
DO $$
DECLARE
    v_estab_id UUID;
    v_funcao_id UUID;
BEGIN
    SELECT id INTO v_estab_id FROM public.estabelecimentos LIMIT 1;
    SELECT id INTO v_funcao_id FROM public.funcoes WHERE nome_funcao = 'Garçom' LIMIT 1;

    -- Vaga normal (daqui a 5 dias) - Valor R$ 100.00
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (v_estab_id, v_funcao_id, NOW() + INTERVAL '5 days', 100.00);

    -- Vaga URGENTE (daqui a 12 horas) - Valor base R$ 100.00 -> Esperado: R$ 120.00 (+20%)
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (v_estab_id, v_funcao_id, NOW() + INTERVAL '12 hours', 100.00);
END $$;

-- 🔍 CONFERIR RESULTADO:
SELECT data_diaria, valor_pagamento FROM public.vagas;