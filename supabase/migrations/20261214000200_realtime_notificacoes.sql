-- ====================================================================
-- 88Free: notificações no Realtime (Issue #45)
-- ====================================================================
-- O app escuta INSERT em notificacoes para o pop-up de vaga nova
-- (vaga_disponivel) e o aviso vaga_preenchida. O Realtime só envia
-- mudanças de tabelas da publicação supabase_realtime e aplica o RLS da
-- tabela, então cada usuário recebe só as próprias notificações.
-- ====================================================================
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
       AND NOT EXISTS (SELECT 1 FROM pg_publication_tables
                        WHERE pubname = 'supabase_realtime'
                          AND schemaname = 'public' AND tablename = 'notificacoes') THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.notificacoes;
    END IF;
END $$;
