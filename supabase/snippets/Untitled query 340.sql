-- Tentativa de sacar R$ 9.999,00 (Deve disparar um erro de EXCEPTION)
INSERT INTO public.transacoes_financeiras (trabalhador_id, valor, tipo, descricao)
VALUES ('11111111-1111-1111-1111-111111111111', 9999.00, 'saque', 'Solicitação de Saque PIX');