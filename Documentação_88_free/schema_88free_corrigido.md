-- ====================================================================
-- SCRIPT CORRIGIDO E CONSOLIDADO - BANCO DE DADOS 88FREE (SUPABASE/POSTGRESQL)
-- ====================================================================
-- Este arquivo corrige os bugs de execução, desalinhamentos de status,
-- falta de RLS, problemas de tipo geométrico com PostGIS, condições de corrida
-- e ausência de triggers descritos na documentação original.
-- ====================================================================


-- ====================================================================
-- ====================================================================
-- 1. HABILITAÇÃO DE EXTENSÕES
-- ====================================================================
-- ====================================================================
CREATE EXTENSION IF NOT EXISTS postgis SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS http WITH SCHEMA extensions;

-- ====================================================================
-- ====================================================================
-- 2. TIPOS ENUM
-- ====================================================================
-- ====================================================================
DO $$ 
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'tipo_avaliador') THEN
        CREATE TYPE public.tipo_avaliador AS ENUM ('usuario', 'estabelecimento');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'tipo_transacao') THEN
        CREATE TYPE public.tipo_transacao AS ENUM ('entrada_diaria', 'saque', 'estorno', 'taxa');
    END IF;
END $$;

-- ====================================================================
-- ====================================================================
-- 3. TABELAS CORE COM RLS E TIPAGEM CORRETA-
-- ====================================================================
-- ====================================================================

-- Tabela de Funções
CREATE TABLE IF NOT EXISTS public.funcoes (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    nome_funcao TEXT UNIQUE NOT NULL,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);
ALTER TABLE public.funcoes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Funções são visíveis para todos os autenticados" ON public.funcoes;
CREATE POLICY "Funções são visíveis para todos os autenticados"
ON public.funcoes FOR SELECT TO authenticated USING (true);


-- Tabela de Perfis (Trabalhadores)
-- Correção: localizacao agora utiliza o tipo PostGIS geography e aceita NULL por padrão
CREATE TABLE IF NOT EXISTS public.profiles (
    id UUID REFERENCES auth.users ON DELETE CASCADE PRIMARY KEY,
    full_name TEXT NOT NULL,
    cpf TEXT CONSTRAINT cpf_length CHECK (char_length(cpf) = 11) NOT NULL,
    phone TEXT NOT NULL,
    email TEXT NOT NULL,
    localizacao extensions.geography(Point, 4326),
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Perfis são visíveis para usuários autenticados" ON public.profiles;
CREATE POLICY "Perfis são visíveis para usuários autenticados"
ON public.profiles FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Usuários podem atualizar seus próprios perfis" ON public.profiles;
CREATE POLICY "Usuários podem atualizar seus próprios perfis"
ON public.profiles FOR UPDATE TO authenticated USING (auth.uid() = id);


-- Tabela de Estabelecimentos (Contratantes)
CREATE TABLE IF NOT EXISTS public.estabelecimentos (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    razao_social TEXT NOT NULL,
    cnpj TEXT CONSTRAINT cnpj_length CHECK (char_length(cnpj) = 14) NOT NULL,
    endereco TEXT NOT NULL,
    dono_id UUID REFERENCES auth.users ON DELETE SET NULL,
    localizacao extensions.geography(Point, 4326),
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);
ALTER TABLE public.estabelecimentos ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Estabelecimentos são visíveis para autenticados" ON public.estabelecimentos;
CREATE POLICY "Estabelecimentos são visíveis para autenticados"
ON public.estabelecimentos FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Dono pode gerenciar seu estabelecimento" ON public.estabelecimentos;
CREATE POLICY "Dono pode gerenciar seu estabelecimento"
ON public.estabelecimentos FOR ALL TO authenticated USING (auth.uid() = dono_id);


-- Tabela de Vagas
CREATE TABLE IF NOT EXISTS public.vagas (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    estabelecimento_id UUID REFERENCES public.estabelecimentos ON DELETE CASCADE NOT NULL,
    funcao_id UUID REFERENCES public.funcoes ON DELETE RESTRICT NOT NULL,
    data_diaria TIMESTAMPTZ NOT NULL,
    valor_pagamento NUMERIC(10, 2) NOT NULL CHECK (valor_pagamento > 0),
    status TEXT DEFAULT 'aberta' CHECK (status IN ('aberta', 'preenchida', 'cancelada', 'concluida')),
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);
ALTER TABLE public.vagas ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Vagas são visíveis para usuários autenticados" ON public.vagas;
CREATE POLICY "Vagas são visíveis para usuários autenticados"
ON public.vagas FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Estabelecimentos podem criar e gerenciar vagas" ON public.vagas;
CREATE POLICY "Estabelecimentos podem criar e gerenciar vagas"
ON public.vagas FOR ALL TO authenticated 
USING (
    EXISTS (
        SELECT 1 FROM public.estabelecimentos e 
        WHERE e.id = vagas.estabelecimento_id AND e.dono_id = auth.uid()
    )
);


-- Tabela de Diárias Realizadas (Escala/Alocação)
CREATE TABLE IF NOT EXISTS public.diarias_realizadas (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    vaga_id UUID REFERENCES public.vagas ON DELETE CASCADE NOT NULL,
    trabalhador_id UUID REFERENCES public.profiles ON DELETE CASCADE NOT NULL,
    status_alocacao TEXT DEFAULT 'confirmado' CHECK (status_alocacao IN ('confirmado', 'cancelado', 'pago')),
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);
ALTER TABLE public.diarias_realizadas ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Usuários podem ver suas próprias alocações" ON public.diarias_realizadas;
CREATE POLICY "Usuários podem ver suas próprias alocações"
ON public.diarias_realizadas FOR SELECT TO authenticated
USING (
    trabalhador_id = auth.uid() OR 
    EXISTS (
        SELECT 1 FROM public.vagas v
        JOIN public.estabelecimentos e ON v.estabelecimento_id = e.id
        WHERE v.id = diarias_realizadas.vaga_id AND e.dono_id = auth.uid()
    )
);


-- Tabela de Notificações
CREATE TABLE IF NOT EXISTS public.notificacoes (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    trabalhador_id UUID REFERENCES public.profiles ON DELETE CASCADE NOT NULL,
    mensagem TEXT NOT NULL,
    mensagem_lida BOOLEAN DEFAULT FALSE,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);
ALTER TABLE public.notificacoes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Trabalhador vê apenas suas notificações" ON public.notificacoes;
CREATE POLICY "Trabalhador vê apenas suas notificações"
ON public.notificacoes FOR SELECT TO authenticated USING (trabalhador_id = auth.uid());

DROP POLICY IF EXISTS "Trabalhador pode atualizar status de leitura das notificações" ON public.notificacoes;
CREATE POLICY "Trabalhador pode atualizar status de leitura das notificações"
ON public.notificacoes FOR UPDATE TO authenticated USING (trabalhador_id = auth.uid());

-- ====================================================================
-- ====================================================================
-- 4. TRIGGERS DE CADASTRO E REGRAS DE NEGÓCIO CORE
-- ====================================================================
-- ====================================================================

-- Handle New User (Trigger do Supabase Auth)
-- Correção: SET search_path e tratamento de NULL para evitar erro no PostGIS
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER AS $$
DECLARE
  v_user_type TEXT;
BEGIN
  v_user_type := COALESCE(NEW.raw_user_meta_data->>'tipo_usuario', 'trabalhador');

  IF v_user_type = 'contratante' THEN
    INSERT INTO public.estabelecimentos (
      razao_social,
      cnpj,
      endereco,
      dono_id
    ) VALUES (
      COALESCE(NEW.raw_user_meta_data->>'razao_social', 'Estabelecimento Não Informado'),
      COALESCE(NEW.raw_user_meta_data->>'cnpj', '00000000000000'),
      COALESCE(NEW.raw_user_meta_data->>'endereco', 'Endereço Não Informado'),
      NEW.id
    );
  ELSE
    INSERT INTO public.profiles (
      id,
      full_name,
      cpf,
      phone,
      email,
      localizacao
    ) VALUES (
      NEW.id,
      COALESCE(NEW.raw_user_meta_data->>'full_name', 'Nome Não Informado'),
      COALESCE(NEW.raw_user_meta_data->>'cpf', '00000000000'),
      COALESCE(NEW.raw_user_meta_data->>'phone', '00000000000'),
      COALESCE(NEW.email, ''),
      NULL -- Preenchido posteriormente com coordenadas reais do Flutter/App
    )
    ON CONFLICT (id) DO NOTHING;
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();


-- Regra da Taxa de Urgência (Vagas criadas com menos de 48h)
CREATE OR REPLACE FUNCTION public.aplica_taxa_urgencia_vaga()
RETURNS TRIGGER AS $$
BEGIN
    IF (NEW.data_diaria - NOW()) < INTERVAL '48 hours' THEN
        NEW.valor_pagamento := NEW.valor_pagamento * 1.20;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trigger_urgencia_vaga ON public.vagas;
CREATE TRIGGER trigger_urgencia_vaga
    BEFORE INSERT ON public.vagas
    FOR EACH ROW
    EXECUTE FUNCTION public.aplica_taxa_urgencia_vaga();


-- Regra de Notificações
-- Correção: Utilização de 'cancelado' (masculino) para alinhar com o CHECK da tabela
CREATE OR REPLACE FUNCTION public.gera_notificacao_diaria()
RETURNS TRIGGER AS $$
DECLARE
    v_estabelecimento_nome TEXT;
BEGIN
    -- Cenário 1: Contrato Confirmado
    IF NEW.status_alocacao = 'confirmado' AND (OLD.status_alocacao IS NULL OR OLD.status_alocacao <> 'confirmado') THEN
        SELECT e.razao_social INTO v_estabelecimento_nome 
        FROM public.estabelecimentos e
        JOIN public.vagas v ON v.estabelecimento_id = e.id
        WHERE v.id = NEW.vaga_id;

        INSERT INTO public.notificacoes (trabalhador_id, mensagem)
        VALUES (
            NEW.trabalhador_id, 
            'Vaga aprovada no ' || COALESCE(v_estabelecimento_nome, 'estabelecimento') || ', vamo trabalhar!'
        );
    END IF;

    -- Cenário 2: Contrato Cancelado (CORRIGIDO: 'cancelado')
    IF NEW.status_alocacao = 'cancelado' AND OLD.status_alocacao = 'confirmado' THEN
        INSERT INTO public.notificacoes (trabalhador_id, mensagem)
        VALUES (
            NEW.trabalhador_id, 
            'Poxa, o estabelecimento cancelou a vaga.'
        );
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trigger_notifica_match ON public.diarias_realizadas;
CREATE TRIGGER trigger_notifica_match
    AFTER INSERT OR UPDATE ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.gera_notificacao_diaria();


-- Sincronizar Status da Vaga
-- Correção: 'cancelado' (masculino) para alinhar com a restrição da tabela
CREATE OR REPLACE FUNCTION public.sincronizar_status_vaga_apos_match()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.status_alocacao = 'confirmado' THEN
        UPDATE public.vagas
        SET status = 'preenchida'
        WHERE id = NEW.vaga_id;
    END IF;

    IF NEW.status_alocacao = 'cancelado' THEN
        UPDATE public.vagas
        SET status = 'aberta'
        WHERE id = NEW.vaga_id;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trg_sincronizar_status_vaga ON public.diarias_realizadas;
CREATE TRIGGER trg_sincronizar_status_vaga
    AFTER INSERT OR UPDATE OF status_alocacao ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.sincronizar_status_vaga_apos_match();

-- ====================================================================
-- ====================================================================
-- 5. REGRAS DE PREVENÇÃO DE VÍNCULO EMPREGATÍCIO (ANTI-CLT)
-- ====================================================================
-- ====================================================================

-- Limite de Vínculo: Máximo de 14 diárias nos últimos 30 dias por estabelecimento
-- Correção: Desconsidera a própria diária durante edições (UPDATE)
CREATE OR REPLACE FUNCTION public.check_limite_vinculo_15_dias()
RETURNS TRIGGER AS $$
DECLARE
    total_diarias INT;
    v_estabelecimento_id UUID;
BEGIN
    IF NEW.status_alocacao = 'confirmado' THEN 

        SELECT estabelecimento_id INTO v_estabelecimento_id
        FROM public.vagas
        WHERE id = NEW.vaga_id;

        SELECT COUNT(*)
        INTO total_diarias
        FROM public.diarias_realizadas dr
        JOIN public.vagas v ON dr.vaga_id = v.id
        WHERE dr.trabalhador_id = NEW.trabalhador_id
          AND v.estabelecimento_id = v_estabelecimento_id
          AND dr.status_alocacao IN ('confirmado', 'pago') 
          AND v.data_diaria >= NOW()::DATE - INTERVAL '30 days'
          AND dr.id <> COALESCE(NEW.id, '00000000-0000-0000-0000-000000000000'::uuid);

        IF total_diarias >= 14 THEN
            RAISE EXCEPTION 'Bloqueio de Vínculo: O limite de 14 diárias em 30 dias foi atingido para este estabelecimento.';
        END IF;

    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trigger_valida_vinculo_15_dias ON public.diarias_realizadas;
CREATE TRIGGER trigger_valida_vinculo_15_dias
    BEFORE INSERT OR UPDATE ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.check_limite_vinculo_15_dias();


-- Regra Anti-CLT: Proibir diárias consecutivas num intervalo <= 2 dias
-- Correção: Subtração direta de datas (::date) e adição da instrução CREATE TRIGGER
CREATE OR REPLACE FUNCTION public.check_regra_consecutiva_anti_clt()
RETURNS TRIGGER AS $$
DECLARE
    v_estabelecimento_id UUID;
    v_data_nova TIMESTAMPTZ;
BEGIN
    IF NEW.status_alocacao = 'confirmado' THEN
        SELECT estabelecimento_id, data_diaria 
        INTO v_estabelecimento_id, v_data_nova
        FROM public.vagas
        WHERE id = NEW.vaga_id;

        IF EXISTS (
            SELECT 1
            FROM public.diarias_realizadas dr
            JOIN public.vagas v ON dr.vaga_id = v.id
            WHERE dr.trabalhador_id = NEW.trabalhador_id
              AND v.estabelecimento_id = v_estabelecimento_id
              AND dr.status_alocacao IN ('confirmado', 'pago')
              AND dr.id <> COALESCE(NEW.id, '00000000-0000-0000-0000-000000000000'::uuid)
              AND ABS(v.data_diaria::date - v_data_nova::date) <= 2
        ) THEN
            RAISE EXCEPTION 'Regra Anti-CLT: O trabalhador não pode realizar diárias consecutivas num intervalo menor que 2 dias no mesmo estabelecimento.';
        END IF;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trigger_valida_anti_clt ON public.diarias_realizadas;
CREATE TRIGGER trigger_valida_anti_clt
    BEFORE INSERT OR UPDATE ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.check_regra_consecutiva_anti_clt();

-- ====================================================================
-- ====================================================================
-- 6. MÓDULO FINANCEIRO
-- ====================================================================
-- ====================================================================

CREATE TABLE IF NOT EXISTS public.transacoes_financeiras (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    trabalhador_id UUID REFERENCES auth.users(id) ON DELETE CASCADE NOT NULL,
    vaga_id UUID REFERENCES public.vagas(id) ON DELETE SET NULL,
    valor NUMERIC(10, 2) NOT NULL CONSTRAINT transacoes_financeiras_valor_check CHECK (valor > 0.00),
    tipo public.tipo_transacao NOT NULL,
    descricao TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

ALTER TABLE public.transacoes_financeiras ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Usuários podem ver suas próprias transações" ON public.transacoes_financeiras;
CREATE POLICY "Usuários podem ver suas próprias transações" 
ON public.transacoes_financeiras FOR SELECT 
TO authenticated
USING (auth.uid() = trabalhador_id);

DROP POLICY IF EXISTS "Usuários podem solicitar saques em suas contas" ON public.transacoes_financeiras;
CREATE POLICY "Usuários podem solicitar saques em suas contas"
ON public.transacoes_financeiras FOR INSERT
TO authenticated
WITH CHECK (auth.uid() = trabalhador_id AND tipo = 'saque');

CREATE INDEX IF NOT EXISTS idx_transacoes_financeiras_trabalhador ON public.transacoes_financeiras(trabalhador_id);
CREATE INDEX IF NOT EXISTS idx_transacoes_financeiras_feed ON public.transacoes_financeiras(trabalhador_id, created_at DESC);


-- Visão de Saldos
CREATE OR REPLACE VIEW public.vw_saldos_trabalhadores AS
SELECT 
    trabalhador_id,
    COALESCE(SUM(CASE WHEN tipo = 'entrada_diaria' THEN valor ELSE 0 END), 0) -
    COALESCE(SUM(CASE WHEN tipo = 'saque' THEN valor ELSE 0 END), 0) AS saldo_atual,
    MAX(created_at) AS ultima_movimentacao
FROM public.transacoes_financeiras
GROUP BY trabalhador_id;


-- Função para consultar saldo via API do Flutter
CREATE OR REPLACE FUNCTION public.obter_meu_saldo()
RETURNS NUMERIC AS $$
DECLARE
    v_saldo NUMERIC(10,2);
BEGIN
    SELECT saldo_atual INTO v_saldo
    FROM public.vw_saldos_trabalhadores
    WHERE trabalhador_id = auth.uid();
    
    RETURN COALESCE(v_saldo, 0.00);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;


-- Injeção automática de crédito ao concluir diária
CREATE OR REPLACE FUNCTION public.gerar_credito_diaria_concluida()
RETURNS TRIGGER AS $$
DECLARE
    v_valor_diaria NUMERIC(10, 2);
    v_estabelecimento_nome TEXT;
BEGIN
    IF NEW.status_alocacao = 'pago' AND (OLD.status_alocacao IS NULL OR OLD.status_alocacao <> 'pago') THEN
        SELECT v.valor_pagamento, e.razao_social 
        INTO v_valor_diaria, v_estabelecimento_nome
        FROM public.vagas v
        JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
        WHERE v.id = NEW.vaga_id;

        INSERT INTO public.transacoes_financeiras (trabalhador_id, vaga_id, valor, tipo, descricao)
        VALUES (
            NEW.trabalhador_id,
            NEW.vaga_id,
            v_valor_diaria,
            'entrada_diaria',
            'Diária concluída em ' || COALESCE(v_estabelecimento_nome, 'Estabelecimento')
        );
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trg_credito_diaria ON public.diarias_realizadas;
CREATE TRIGGER trg_credito_diaria
    AFTER UPDATE ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.gerar_credito_diaria_concluida();


-- Trava de Saque a Descoberto com prevenção contra Condição de Corrida (Race Condition)
CREATE OR REPLACE FUNCTION public.validar_saldo_saque()
RETURNS TRIGGER AS $$
DECLARE
    v_saldo_atual NUMERIC(10, 2);
BEGIN
    IF NEW.tipo = 'saque' THEN
        -- Bloqueia de forma pessimista as transações do usuário durante a consulta
        PERFORM 1 
        FROM public.transacoes_financeiras 
        WHERE trabalhador_id = NEW.trabalhador_id 
        FOR UPDATE;

        SELECT saldo_atual INTO v_saldo_atual
        FROM public.vw_saldos_trabalhadores
        WHERE trabalhador_id = NEW.trabalhador_id;

        IF COALESCE(v_saldo_atual, 0) < NEW.valor THEN
            RAISE EXCEPTION 'Saldo insuficiente para realizar este saque. Saldo disponível: R$ %', COALESCE(v_saldo_atual, 0);
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS tg_validar_saldo_antes_de_sacar ON public.transacoes_financeiras;
CREATE TRIGGER tg_validar_saldo_antes_de_sacar
    BEFORE INSERT ON public.transacoes_financeiras
    FOR EACH ROW
    EXECUTE FUNCTION public.validar_saldo_saque();


-- ====================================================================
-- ====================================================================
-- 7. MÓDULO DE AVALIAÇÕES REFATORADO E SEGURO
-- ====================================================================
-- ====================================================================

CREATE TABLE IF NOT EXISTS public.avaliacoes (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    vaga_id UUID REFERENCES public.vagas(id) ON DELETE CASCADE NOT NULL,
    
    avaliador_perfil_id UUID REFERENCES public.profiles(id) ON DELETE CASCADE,
    avaliador_estabelecimento_id UUID REFERENCES public.estabelecimentos(id) ON DELETE CASCADE,
    
    avaliado_perfil_id UUID REFERENCES public.profiles(id) ON DELETE CASCADE,
    avaliado_estabelecimento_id UUID REFERENCES public.estabelecimentos(id) ON DELETE CASCADE,
    
    nota INT NOT NULL CHECK (nota BETWEEN 1 AND 5),
    comentario TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    
    CONSTRAINT chk_avaliador_definido CHECK (
        (avaliador_perfil_id IS NOT NULL AND avaliador_estabelecimento_id IS NULL) OR
        (avaliador_perfil_id IS NULL AND avaliador_estabelecimento_id IS NOT NULL)
    ),
    CONSTRAINT chk_avaliado_definido CHECK (
        (avaliado_perfil_id IS NOT NULL AND avaliado_estabelecimento_id IS NULL) OR
        (avaliado_perfil_id IS NULL AND avaliado_estabelecimento_id IS NOT NULL)
    ),
    -- Garante apenas uma avaliação por vaga por parte do avaliador
    CONSTRAINT avaliacao_unica_por_vaga_e_avaliador UNIQUE (vaga_id, avaliador_perfil_id, avaliador_estabelecimento_id)
);

ALTER TABLE public.avaliacoes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Leitura de avaliações é pública para autenticados" ON public.avaliacoes;
CREATE POLICY "Leitura de avaliações é pública para autenticados" 
ON public.avaliacoes FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Usuários autenticados podem criar avaliações" ON public.avaliacoes;
CREATE POLICY "Usuários autenticados podem criar avaliações"
ON public.avaliacoes FOR INSERT TO authenticated
WITH CHECK (
    (avaliador_perfil_id = auth.uid()) OR
    EXISTS (
        SELECT 1 FROM public.estabelecimentos
        WHERE id = avaliador_estabelecimento_id AND dono_id = auth.uid()
    )
);

CREATE INDEX IF NOT EXISTS idx_avaliacoes_avaliado_perfil ON public.avaliacoes(avaliado_perfil_id);
CREATE INDEX IF NOT EXISTS idx_avaliacoes_avaliado_estab ON public.avaliacoes(avaliado_estabelecimento_id);
CREATE INDEX IF NOT EXISTS idx_avaliacoes_vaga ON public.avaliacoes(vaga_id);


-- Validação: Apenas diárias PAGAS podem ser avaliadas
CREATE OR REPLACE FUNCTION public.validar_status_diaria_para_avaliacao()
RETURNS TRIGGER AS $$
DECLARE
    v_status TEXT;
BEGIN
    SELECT status_alocacao INTO v_status
    FROM public.diarias_realizadas
    WHERE vaga_id = NEW.vaga_id;

    IF v_status IS NULL OR v_status <> 'pago' THEN
        RAISE EXCEPTION 'Apenas diárias concluídas e pagas podem receber avaliações.';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS tg_validar_status_diaria_avaliacao ON public.avaliacoes;
CREATE TRIGGER tg_validar_status_diaria_avaliacao
    BEFORE INSERT ON public.avaliacoes
    FOR EACH ROW
    EXECUTE FUNCTION public.validar_status_diaria_para_avaliacao();


-- Funções para consultar média de notas
CREATE OR REPLACE FUNCTION public.obter_reputacao_trabalhador(p_trabalhador_id UUID)
RETURNS TABLE (media_nota NUMERIC, total_avaliacoes BIGINT) AS $$
BEGIN
    RETURN QUERY
    SELECT 
        COALESCE(ROUND(AVG(nota)::numeric, 2), 0.00),
        COUNT(id)
    FROM public.avaliacoes
    WHERE avaliado_perfil_id = p_trabalhador_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;


CREATE OR REPLACE FUNCTION public.obter_reputacao_estabelecimento(p_estab_id UUID)
RETURNS TABLE (media_nota NUMERIC, total_avaliacoes BIGINT) AS $$
BEGIN
    RETURN QUERY
    SELECT 
        COALESCE(ROUND(AVG(nota)::numeric, 2), 0.00),
        COUNT(id)
    FROM public.avaliacoes
    WHERE avaliado_estabelecimento_id = p_estab_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;


-- ====================================================================
-- ====================================================================
-- 8. SEED DE DADOS INICIAIS
-- ====================================================================
-- ====================================================================

INSERT INTO public.funcoes (nome_funcao) VALUES
    ('Serviços Gerais'),
    ('Garçom'),
    ('Operador de Caixa'),
    ('Repositor')
ON CONFLICT (nome_funcao) DO NOTHING;
