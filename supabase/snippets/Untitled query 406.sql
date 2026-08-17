-- ====================================================================
-- SIMULAÇÃO E2E COMPLETA: DO ANÚNCIO DA VAGA AO SAQUE
-- ====================================================================

-- PASSO 1: Estabelecimento cria uma Vaga de R$ 180,00
INSERT INTO public.vagas (id, estabelecimento_id, funcao_id, data_diaria, valor_pagamento, status)
VALUES (
    'a1a1a1a1-a1a1-a1a1-a1a1-a1a1a1a1a1a1',
    '88888888-8888-8888-8888-888888888888',
    'c2a5079b-ebb7-45af-b08a-633bda87c7db',
    NOW() + INTERVAL '1 day',
    180.00,
    'aberta'
);

-- PASSO 2: Trabalhador faz o Match / Aceita a Vaga (Status: 'confirmado')
-- (A trigger automática vai mudar a Vaga para 'preenchida' e mandar Notificação)
INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id, status_alocacao)
VALUES (
    'a1a1a1a1-a1a1-a1a1-a1a1-a1a1a1a1a1a1',
    '99999999-9999-9999-9999-999999999999',
    'confirmado'
);

-- PASSO 3: Diária é Concluída / Finalizada (Status: 'pago')
-- (A trigger 'trg_credito_diaria' vai gerar automaticamente os +R$ 180,00 no extrato)
UPDATE public.diarias_realizadas
SET status_alocacao = 'pago'
WHERE vaga_id = 'a1a1a1a1-a1a1-a1a1-a1a1-a1a1a1a1a1a1';

-- PASSO 4: Trabalhador solicita um Saque VÁLIDO de R$ 100,00
-- (Como o saldo é R$ 180,00, a trava de segurança vai APROVAR)
INSERT INTO public.transacoes_financeiras (trabalhador_id, valor, tipo, descricao)
VALUES (
    '99999999-9999-9999-9999-999999999999',
    100.00,
    'saque',
    'Transferência Pix para Conta Bancária'
);