-- Finalizar a diária como "pago"
UPDATE public.diarias_realizadas 
SET status_alocacao = 'pago' 
WHERE trabalhador_id = '11111111-1111-1111-1111-111111111111';

-- 🔍 CONFERIR RESULTADOS:
-- 1. O saldo na view/função foi atualizado?
SELECT public.obter_meu_saldo(); -- (Precisa rodar como o usuário autenticado ou ver a view direto)

-- 2. Transação criada na tabela financeira:
SELECT * FROM public.transacoes_financeiras;