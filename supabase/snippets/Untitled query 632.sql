-- 1. Média de Nota do Estabelecimento (Deve retornar 5.00 e 1 avaliação)
SELECT * FROM public.obter_reputacao_estabelecimento('88888888-8888-8888-8888-888888888888');

-- 2. Média de Nota do Trabalhador (Deve retornar 4.00 e 1 avaliação)
SELECT * FROM public.obter_reputacao_trabalhador('99999999-9999-9999-9999-999999999999');