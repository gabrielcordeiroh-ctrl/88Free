-- 1. Prepara Vaga e Diária PAGA
INSERT INTO public.vagas (id, estabelecimento_id, funcao_id, data_diaria, valor_pagamento, status)
VALUES (
    'b2b2b2b2-b2b2-b2b2-b2b2-b2b2b2b2b2b2',
    '88888888-8888-8888-8888-888888888888',
    'c2a5079b-ebb7-45af-b08a-633bda87c7db',
    NOW(),
    200.00,
    'concluida'
);

INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id, status_alocacao)
VALUES (
    'b2b2b2b2-b2b2-b2b2-b2b2-b2b2b2b2b2b2',
    '99999999-9999-9999-9999-999999999999',
    'pago'
);

-- 2. Trabalhador avalia o Estabelecimento (Nota 5)
INSERT INTO public.avaliacoes (vaga_id, avaliador_perfil_id, avaliado_estabelecimento_id, nota, comentario)
VALUES (
    'b2b2b2b2-b2b2-b2b2-b2b2-b2b2b2b2b2b2',
    '99999999-9999-9999-9999-999999999999',
    '88888888-8888-8888-8888-888888888888',
    5,
    'Ótimo ambiente e pagamento no prazo!'
);

-- 3. Estabelecimento avalia o Trabalhador (Nota 4)
INSERT INTO public.avaliacoes (vaga_id, avaliador_estabelecimento_id, avaliado_perfil_id, nota, comentario)
VALUES (
    'b2b2b2b2-b2b2-b2b2-b2b2-b2b2b2b2b2b2',
    '88888888-8888-8888-8888-888888888888',
    '99999999-9999-9999-9999-999999999999',
    4,
    'Trabalhador atencioso.'
);