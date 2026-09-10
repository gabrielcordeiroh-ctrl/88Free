DO $$
DECLARE
    v_estab_id UUID;
    v_funcao_id UUID;
    v_vaga1_id UUID;
    v_vaga2_id UUID;
BEGIN
    SELECT id INTO v_estab_id FROM public.estabelecimentos LIMIT 1;
    SELECT id INTO v_funcao_id FROM public.funcoes LIMIT 1;

    -- Criar duas vagas no mesmo local para dias seguidos (Adicionado o VALUES correto na linha abaixo)
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (v_estab_id, v_funcao_id, NOW() + INTERVAL '10 days', 100.00) RETURNING id INTO v_vaga1_id;

    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (v_estab_id, v_funcao_id, NOW() + INTERVAL '11 days', 100.00) RETURNING id INTO v_vaga2_id;

    -- Alocar na primeira vaga (Sucesso)
    INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id, status_alocacao)
    VALUES (v_vaga1_id, '11111111-1111-1111-1111-111111111111', 'confirmado');

    -- Tentativa de alocar na segunda vaga no dia seguinte (DEVE DISPARAR EXCEPTION ANTI-CLT)
    INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id, status_alocacao)
    VALUES (v_vaga2_id, '11111111-1111-1111-1111-111111111111', 'confirmado');
END $$;