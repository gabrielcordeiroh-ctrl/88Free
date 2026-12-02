-- Índice em vagas.funcao_id (Issue #3).
-- A migration solta 20261102000000_otimizacoes_seguranca.sql foi descartada.
-- Os outros 5 índices e as 2 políticas dela repetiam objetos que já existem.

CREATE INDEX IF NOT EXISTS idx_vagas_funcao ON public.vagas (funcao_id);
