-- ====================================================================
-- POLÍTICAS RLS CENTRALIZADAS - 88FREE
-- ====================================================================

-- Tabela Funcoes
DROP POLICY IF EXISTS "Funções são visíveis para todos" ON public.funcoes;
CREATE POLICY "Funções são visíveis para todos" ON public.funcoes FOR SELECT TO authenticated USING (true);

-- Tabela Profiles
DROP POLICY IF EXISTS "Perfis visíveis para todos" ON public.profiles;
CREATE POLICY "Perfis visíveis para todos" ON public.profiles FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Usuários podem atualizar próprio perfil" ON public.profiles;
CREATE POLICY "Usuários podem atualizar próprio perfil" ON public.profiles FOR UPDATE TO authenticated USING (auth.uid() = id);

-- Tabela Estabelecimentos
DROP POLICY IF EXISTS "Estabelecimentos visíveis para todos" ON public.estabelecimentos;
CREATE POLICY "Estabelecimentos visíveis para todos" ON public.estabelecimentos FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Donos podem atualizar seus estabelecimentos" ON public.estabelecimentos;
CREATE POLICY "Donos podem atualizar seus estabelecimentos" ON public.estabelecimentos FOR UPDATE TO authenticated USING (dono_id = auth.uid());

-- Tabela Vagas
DROP POLICY IF EXISTS "Vagas visíveis para todos" ON public.vagas;
CREATE POLICY "Vagas visíveis para todos" ON public.vagas FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Donos podem gerenciar suas vagas" ON public.vagas;
CREATE POLICY "Donos podem gerenciar suas vagas" ON public.vagas FOR ALL TO authenticated 
USING (EXISTS (SELECT 1 FROM public.estabelecimentos WHERE id = estabelecimento_id AND dono_id = auth.uid()));

-- Tabela Avaliações
DROP POLICY IF EXISTS "Avaliações visíveis para todos" ON public.avaliacoes;
CREATE POLICY "Avaliações visíveis para todos" ON public.avaliacoes FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Usuários podem inserir avaliações" ON public.avaliacoes;
CREATE POLICY "Usuários podem inserir avaliações" ON public.avaliacoes FOR INSERT TO authenticated 
WITH CHECK (
    (avaliador_perfil_id = auth.uid()) OR 
    (EXISTS (SELECT 1 FROM public.estabelecimentos WHERE id = avaliador_estabelecimento_id AND dono_id = auth.uid()))
);
