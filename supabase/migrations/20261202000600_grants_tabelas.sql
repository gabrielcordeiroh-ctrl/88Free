-- GRANTs explícitos nas tabelas e views de public (Issue #13).
--
-- As migrations anteriores contavam com o privilégio padrão do Supabase,
-- que dava ALL em toda tabela nova de public para anon, authenticated e
-- service_role, e só faziam REVOKE do que o app não pode escrever.
-- A imagem supabase/postgres 17.6.1.134 mudou esse padrão: tabela criada
-- por postgres só recebe TRUNCATE, REFERENCES, TRIGGER e MAINTAIN para
-- esses papéis. Sem SELECT, o app e os testes recebem "permission denied".
--
-- Esta migration concede os privilégios de tabela que o modelo da
-- migration 20261202000100_estrutura.sql pressupõe. A escrita do app
-- continua restrita aos GRANTs de coluna daquela migration e ao RLS.
-- O GRANT não depende do privilégio padrão do projeto, então o resultado
-- é o mesmo no banco local e no remoto.

-- Leitura para o app. O RLS filtra as linhas.
GRANT SELECT ON
    public.profiles,
    public.estabelecimentos,
    public.funcoes,
    public.vagas,
    public.diarias_realizadas,
    public.notificacoes,
    public.avaliacoes,
    public.transacoes_financeiras,
    public.parametros_plataforma,
    public.janelas_saque,
    public.historico_clima_vaga,
    public.jornadas,
    public.jornada_pausas,
    public.horas_extras,
    public.produtos_uniforme,
    public.pedidos_uniforme,
    public.vw_fechamento_diarias,
    public.vw_jornadas,
    public.vw_saldos_trabalhadores
TO anon, authenticated;

-- O contratante cadastra o próprio estabelecimento. A migration de
-- estrutura só revogava UPDATE e DELETE nessa tabela, então o INSERT
-- vinha do privilégio padrão. Aqui ele fica restrito a authenticated.
GRANT INSERT ON public.estabelecimentos TO authenticated;

-- receitas_plataforma não recebe GRANT para anon e authenticated.

-- O sistema (service_role) tem acesso total, como antes.
GRANT ALL ON ALL TABLES IN SCHEMA public TO service_role;
