# Arquitetura e Banco de Dados - 88Free

Este documento consolida a estrutura de tabelas, povoamentos iniciais e regras de automação (triggers) do banco de dados PostgreSQL/Supabase da plataforma 88Free.

---

## 📌 Contexto do Sistema
A **88Free** é uma plataforma focada em conectar trabalhadores autônomos e estabelecimentos (contratantes) para alocação de diárias de trabalho em funções específicas.

**Cargos Suportados:**
* Serviços Gerais
* Garçom
* Operador de Caixa
* Repositor

---

## 1. Tabelas Core (`core_tables.sql`)

Mapeamento das tabelas de perfis, estabelecimentos, funções, vagas, diárias e notificações.

```sql

-- Tabela de Funções
CREATE TABLE IF NOT EXISTS public.funcoes (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    nome_funcao TEXT UNIQUE NOT NULL,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

-- Tabela de Perfis (Trabalhadores)
CREATE TABLE IF NOT EXISTS public.profiles (
    id UUID REFERENCES auth.users ON DELETE CASCADE PRIMARY KEY,
    full_name TEXT NOT NULL,
    cpf TEXT CONSTRAINT cpf_length CHECK (char_length(cpf) = 11) NOT NULL,
    phone TEXT NOT NULL,
    email TEXT NOT NULL,
    localizacao TEXT NOT NULL,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

-- Tabela de Estabelecimentos (Contratantes)
CREATE TABLE IF NOT EXISTS public.estabelecimentos (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    razao_social TEXT NOT NULL,
    cnpj TEXT CONSTRAINT cnpj_length CHECK (char_length(cnpj) = 14) NOT NULL,
    endereco TEXT NOT NULL,
    dono_id UUID REFERENCES auth.users ON DELETE SET NULL,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

-- Tabela de Vagas de Diárias
CREATE TABLE IF NOT EXISTS public.vagas (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    estabelecimento_id UUID REFERENCES public.estabelecimentos ON DELETE CASCADE NOT NULL,
    funcao_id UUID REFERENCES public.funcoes ON DELETE RESTRICT NOT NULL,
    data_diaria TIMESTAMPTZ NOT NULL,
    valor_pagamento NUMERIC(10, 2) NOT NULL,
    status TEXT DEFAULT 'aberta' CHECK (status IN ('aberta', 'preenchida', 'cancelada', 'concluida')),
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

-- Tabela de Diárias Realizadas (Escala/Alocação)
CREATE TABLE IF NOT EXISTS public.diarias_realizadas (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    vaga_id UUID REFERENCES public.vagas ON DELETE CASCADE NOT NULL,
    trabalhador_id UUID REFERENCES public.profiles ON DELETE CASCADE NOT NULL,
    status_alocacao TEXT DEFAULT 'confirmado' CHECK (status_alocacao IN ('confirmado', 'cancelado', 'pago')),
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

-- Tabela de Notificação Pós Match
CREATE TABLE IF NOT EXISTS public.notificacoes (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    trabalhador_id UUID REFERENCES public.profiles ON DELETE CASCADE NOT NULL,
    mensagem TEXT NOT NULL,
    mensagem_lida BOOLEAN DEFAULT FALSE,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

```
---

## 2. Tabelas sistema de avaliações (`sistema_avaliacoes.sql`)
Tabela para criar sistema de avaliações, definir regra para apenas uma avaliação por dirária
e proibir auto avaliação

```sql

-- 1. Cria o tipo ENUM primeiro
CREATE TYPE public.tipo_avaliador AS ENUM ('usuario', 'estabelecimento');

-- 2. Cria a tabela que depende do ENUM acima
CREATE TABLE public.avaliacoes (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    diaria_id UUID NOT NULL REFERENCES public.diarias_realizadas(id) ON DELETE CASCADE,
    
    avaliador_id UUID NOT NULL REFERENCES public.profiles(id),
    avaliado_id UUID NOT NULL REFERENCES public.profiles(id),
    
    papel_avaliador public.tipo_avaliador NOT NULL,
    
    nota INT NOT NULL CHECK (nota >= 1 AND nota <= 5),
    comentario TEXT,
    
    criado_em TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL,

    CONSTRAINT avaliacao_unica_por_diaria UNIQUE (diaria_id, avaliador_id),
    CONSTRAINT auto_avaliacao_proibida CHECK (avaliador_id <> avaliado_id)
);
```
---

## 3. Habilitação do Postgis ('habilitar_postgis.sql')
Arquivo simples para habilitar extensão do postgis

```sql

CREATE EXTENSION IF NOT EXISTS postgis SCHEMA extensions;

CREATE EXTENSION IF NOT EXISTS http WITH SCHEMA extensions;
```

---

## 4. Colunas para geolocalização ('colunas_geolocalizacao.sql')
Colunas básicas para a localização do usuário e do estabelecimento

```sql

-- 1. Garante que o PostGIS está ativo no schema de extensões
CREATE EXTENSION IF NOT EXISTS postgis SCHEMA extensions;

-- 2. Adiciona o campo de localização na tabela de estabelecimentos
ALTER TABLE public.estabelecimentos 
ADD COLUMN IF NOT EXISTS localizacao extensions.geography(Point, 4326);

-- 3. Adiciona o campo de localização na tabela de perfis (freelancers)
ALTER TABLE public.profiles 
ADD COLUMN IF NOT EXISTS localizacao extensions.geography(Point, 4326);

```

---

## 5. Coluna para Trigger da regra de 15 dias da CLT ('regra_vinculo_15dias.sql')
Essas colunas criam uma trigger para evitar quebra da regra de 15 dias
onde um trabalhador com contrato interemente, nos últimos 30 dias, não 
pode ter 15 dias trabalhados em um mesmo local

```sql

-- 1. Cria a função que executa a validação baseada no seu core_tables.sql
CREATE OR REPLACE FUNCTION public.check_limite_vinculo_15_dias()
RETURNS TRIGGER AS $$
DECLARE
    total_diarias INT;
    v_estabelecimento_id UUID;
BEGIN
    -- Só dispara se o contrato estiver sendo confirmado/ativado
    IF NEW.status_alocacao = 'confirmado' THEN 

        -- Descobre quem é o dono da vaga que está recebendo a alocação
        SELECT estabelecimento_id INTO v_estabelecimento_id
        FROM public.vagas
        WHERE id = NEW.vaga_id;

        -- Conta quantos dias de trabalho confirmados ou pagos o freelancer tem nesse mesmo bar nos últimos 30 dias
        SELECT COUNT(*)
        INTO total_diarias
        FROM public.diarias_realizadas dr
        JOIN public.vagas v ON dr.vaga_id = v.id
        WHERE dr.trabalhador_id = NEW.trabalhador_id
          AND v.estabelecimento_id = v_estabelecimento_id
          AND dr.status_alocacao IN ('confirmado', 'pago') 
          AND v.data_diaria >= NOW()::DATE - INTERVAL '30 days'; -- Compara DATE com DATE perfeitamente

        -- Se a contagem bater 15 diárias, impede o Match
        IF total_diarias >= 15 THEN
            RAISE EXCEPTION 'Bloqueio de Vínculo: O limite de 14 diárias em 30 dias foi atingido para este estabelecimento.';
        END IF;

    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- 2. Cria o gatilho (Trigger) associado à sua tabela
CREATE OR REPLACE TRIGGER trigger_valida_vinculo_15_dias
    BEFORE INSERT OR UPDATE ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.check_limite_vinculo_15_dias();

```

---

## 6. Coluna para notificação ('auto_notificacao.sql')
    Coluna essa que com trigger para duas variáveis, uma para avisar que a vaga foi aprovada
    outra para avisar quando a vaga foi cancelada
``` sql

-- 1. Atualiza a função usando apenas as colunas que existem na sua tabela
CREATE OR REPLACE FUNCTION public.gera_notificacao_diaria()
RETURNS TRIGGER AS $$
DECLARE
    v_estabelecimento_nome TEXT;
BEGIN
    -- Cenário 1: Contrato Aprovado (Status mudou para confirmado)
    IF NEW.status_alocacao = 'confirmado' AND (OLD.status_alocacao IS NULL OR OLD.status_alocacao <> 'confirmado') THEN
        
        -- Busca o nome do estabelecimento para a mensagem
        SELECT razao_social INTO v_estabelecimento_nome 
        FROM public.estabelecimentos 
        WHERE id = (SELECT estabelecimento_id FROM public.vagas WHERE id = NEW.vaga_id);

        INSERT INTO public.notificacoes (trabalhador_id, mensagem)
        VALUES (
            NEW.trabalhador_id, 
            'Vaga aprovada na ' || COALESCE(v_estabelecimento_nome, 'Lanchonete') || ', vamo trabalhar!'
        );
    END IF;

    -- Cenário 2: Contrato Cancelado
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

-- 2. Remove a trigger antiga se existir
DROP TRIGGER IF EXISTS trigger_notifica_match ON public.diarias_realizadas;

-- 3. Cria o gatilho novamente
CREATE TRIGGER trigger_notifica_match
    AFTER INSERT OR UPDATE ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.gera_notificacao_diaria();
```
---

## 7. Trigger para regra das 48 horas de antecedência ('regra_48horas.sql')
Essa trigger serve para aplicar um taxa para o estabelecimento pagar
pois toda vaga gerada por um estabeleciomento, precisa ser gerada
com pelo menos 48 horas de antecedência

``` sql

CREATE OR REPLACE FUNCTION public.aplica_taxa_urgencia_vaga()
RETURNS TRIGGER AS $$
BEGIN
    -- Se a data da diária menos o momento atual for menor que 48 horas, aplica a taxa
    IF (NEW.data_diaria - NOW()) < INTERVAL '48 hours' THEN
        -- Aumenta o valor do pagamento em 20%
        NEW.valor_pagamento := NEW.valor_pagamento * 1.20;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Gatilho disparado ANTES de salvar a vaga no banco
CREATE OR REPLACE TRIGGER trigger_urgencia_vaga
    BEFORE INSERT ON public.vagas
    FOR EACH ROW
    EXECUTE FUNCTION public.aplica_taxa_urgencia_vaga();
```

---

## 8.Trigger para regra anti CLT ('regra_anti_clt')
Para evitar fiscalizações que configurem um trabalho
intermitente como formal e forçar contratos e pagamentos
como regime CLT, precisamos de uma trigger que evite isso

``` sql

CREATE OR REPLACE FUNCTION public.check_regra_consecutiva_anti_clt()
RETURNS TRIGGER AS $$
DECLARE
    v_estabelecimento_id UUID;
    v_data_nova TIMESTAMPTZ;
BEGIN
    -- Pega os detalhes da vaga que o trabalhador está tentando assumir
    SELECT estabelecimento_id, data_diaria 
    INTO v_estabelecimento_id, v_data_nova
    FROM public.vagas
    WHERE id = NEW.vaga_id;

    -- Conta se o mesmo trabalhador já tem diárias confirmadas naquele estabelecimento num raio de 2 dias
    IF EXISTS (
        SELECT 1
        FROM public.diarias_realizadas dr
        JOIN public.vagas v ON dr.vaga_id = v.id
        WHERE dr.trabalhador_id = NEW.trabalhador_id
          AND v.estabelecimento_id = v_estabelecimento_id
          AND dr.status_alocacao = 'confirmado'
          -- Correção aqui: Extrai a quantidade de dias como número puro (DOUBLE PRECISION)
          AND ABS(EXTRACT(DAY FROM (v.data_diaria - v_data_nova))) <= 2
    ) THEN
        RAISE EXCEPTION 'Regra Anti-CLT: O trabalhador não pode realizar diárias consecutivas num intervalo menor que 2 dias no mesmo estabelecimento.';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
```

---

## 9. Trigger para atualizar status da vaga ('gatilho_status_vaga.sql')
Gatilho simples, para alterar status da vaga, tanto
para o usuário quanto para o estabelecimento, com
status de preenchida, cancelada e aberta

``` sql

-- Remove a trigger antiga se ela já existir para evitar conflitos de duplicação
DROP TRIGGER IF EXISTS trg_sincronizar_status_vaga ON public.diarias_realizadas;

-- Cria ou atualiza a função que sincroniza o status da vaga
CREATE OR REPLACE FUNCTION public.sincronizar_status_vaga_apos_match()
RETURNS TRIGGER AS $$
BEGIN
    -- Se o trabalhador foi confirmado na vaga, muda o status da vaga para 'preenchida'
    IF NEW.status_alocacao = 'confirmado' THEN
        UPDATE public.vagas
        SET status = 'preenchida'
        WHERE id = NEW.vaga_id;
    END IF;

    -- Caso no futuro uma alocação seja cancelada, a vaga volta a ficar aberta
    IF NEW.status_alocacao = 'cancelada' THEN
        UPDATE public.vagas
        SET status = 'aberta'
        WHERE id = NEW.vaga_id;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Cria a trigger atrelada à tabela diarias_realizadas
CREATE TRIGGER trg_sincronizar_status_vaga
AFTER INSERT OR UPDATE OF status_alocacao ON public.diarias_realizadas
FOR EACH ROW
EXECUTE FUNCTION public.sincronizar_status_vaga_apos_match();
```

---

## 10. Tabelas para financeiro ('modulo_financeiro.sql')
Tabelas e políticas para exibir extrato e status, garantir que 
apenas o usuário veja seu próprio saldo e garantir que a diária
mude de "em andamento" para "finalizada" após dinheiro ir para a
conta do usuário

``` sql

-- 1. Cria o tipo enum para identificar a categoria da movimentação
CREATE TYPE public.tipo_transacao AS ENUM ('entrada_diaria', 'saque', 'estorno', 'taxa');

-- 2. Cria a tabela de transações financeiras (O extrato)
CREATE TABLE public.transacoes_financeiras (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    trabalhador_id UUID REFERENCES auth.users(id) ON DELETE CASCADE NOT NULL,
    vaga_id UUID REFERENCES public.vagas(id) ON DELETE SET NULL,
    valor NUMERIC(10, 2) NOT NULL,
    tipo public.tipo_transacao NOT NULL,
    descricao TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL
);

-- 3. Habilita o RLS (Row Level Security) por segurança
ALTER TABLE public.transacoes_financeiras ENABLE ROW LEVEL SECURITY;

-- 4. Cria a política para o trabalhador ver apenas o seu próprio extrato no app
CREATE POLICY "Usuários podem ver suas próprias transações" 
ON public.transacoes_financeiras 
FOR SELECT 
USING (auth.uid() = trabalhador_id);

-- 5. Cria a função que vai injetar o dinheiro no extrato
CREATE OR REPLACE FUNCTION public.gerar_credito_diaria_concluida()
RETURNS TRIGGER AS $$
DECLARE
    v_valor_diaria NUMERIC(10, 2);
    v_estabelecimento_nome TEXT;
BEGIN
    -- Ajustado para disparar quando o status vira 'pago'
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

-- 6. Remove a trigger se ela já existir para evitar conflitos
DROP TRIGGER IF EXISTS trg_credito_diaria ON public.diarias_realizadas;

-- 7. Cria o gatilho para disparar após o update do status
CREATE TRIGGER trg_credito_diaria
    AFTER UPDATE ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.gerar_credito_diaria_concluida();
```

---

## 11. Tabela para otimizar o financeiro ('otimizacoes_modulo_financeiro.sql')
Otimizações simples para o front end e o evitar bugs

``` sql

-- ====================================================================
-- 1. Restrição CHECK para impedir transações com valor zero ou negativo
-- ====================================================================
ALTER TABLE public.transacoes_financeiras
ADD CONSTRAINT transacoes_financeiras_valor_check 
CHECK (valor > 0.00);

-- ====================================================================
-- 2. Índices de Performance para o Extrato e Consultas RLS
-- ====================================================================

-- Acelera o filtro do RLS e buscas por um trabalhador específico
CREATE INDEX IF NOT EXISTS idx_transacoes_financeiras_trabalhador 
ON public.transacoes_financeiras(trabalhador_id);

-- Otimiza a ordenação e paginação do feed do extrato (Mais recentes primeiro)
CREATE INDEX IF NOT EXISTS idx_transacoes_financeiras_feed 
ON public.transacoes_financeiras(trabalhador_id, created_at DESC);

-- ====================================================================
-- 3. Visão de Saldo Atual e Função de Consulta Segura
-- ====================================================================

CREATE OR REPLACE VIEW public.vw_saldos_trabalhadores AS
SELECT 
    trabalhador_id,
    COALESCE(SUM(CASE WHEN tipo = 'entrada_diaria' THEN valor ELSE 0 END), 0) -
    COALESCE(SUM(CASE WHEN tipo = 'saque' THEN valor ELSE 0 END), 0) AS saldo_atual,
    MAX(created_at) AS ultima_movimentacao
FROM public.transacoes_financeiras
GROUP BY trabalhador_id;

-- Função exposta na API para o Flutter consultar o saldo do usuário logado de forma rápida e segura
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

-- ====================================================================
-- 4. Trava de Segurança Contra Saque a Descoberto
-- ====================================================================

CREATE OR REPLACE FUNCTION public.validar_saldo_saque()
RETURNS TRIGGER AS $$
DECLARE
    v_saldo_atual NUMERIC(10, 2);
BEGIN
    -- Se for uma tentativa de saque, valida se há saldo suficiente
    IF NEW.tipo = 'saque' THEN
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

-- Dispara antes de salvar qualquer inserção no extrato
CREATE OR REPLACE TRIGGER tg_validar_saldo_antes_de_sacar
BEFORE INSERT ON public.transacoes_financeiras
FOR EACH ROW
EXECUTE FUNCTION public.validar_saldo_saque();

```

---

## 12. Tabela do modulo melhorado de avaliações ('modulo_avaliacoes.sql')
Melhora geral nas avaliações

``` sql

-- ====================================================================
-- 1. Remoção e Reativação Limpa da Tabela de Avaliações
-- ====================================================================

DROP TABLE IF EXISTS public.avaliacoes CASCADE;

CREATE TABLE public.avaliacoes (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    vaga_id UUID REFERENCES public.vagas(id) ON DELETE CASCADE NOT NULL,
    
    -- Avaliador pode ser um Perfil (Trabalhador) OU um Estabelecimento
    avaliador_perfil_id UUID REFERENCES public.profiles(id) ON DELETE CASCADE,
    avaliador_estabelecimento_id UUID REFERENCES public.estabelecimentos(id) ON DELETE CASCADE,
    
    -- Avaliado pode ser um Perfil (Trabalhador) OU um Estabelecimento
    avaliado_perfil_id UUID REFERENCES public.profiles(id) ON DELETE CASCADE,
    avaliado_estabelecimento_id UUID REFERENCES public.estabelecimentos(id) ON DELETE CASCADE,
    
    nota INT NOT NULL CHECK (nota BETWEEN 1 AND 5),
    comentario TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    
    -- Garante que pelo menos um avaliador e um avaliado foram definidos
    CONSTRAINT chk_avaliador_definido CHECK (
        (avaliador_perfil_id IS NOT NULL AND avaliador_estabelecimento_id IS NULL) OR
        (avaliador_perfil_id IS NULL AND avaliador_estabelecimento_id IS NOT NULL)
    ),
    CONSTRAINT chk_avaliado_definido CHECK (
        (avaliado_perfil_id IS NOT NULL AND avaliado_estabelecimento_id IS NULL) OR
        (avaliado_perfil_id IS NULL AND avaliado_estabelecimento_id IS NOT NULL)
    )
);

ALTER TABLE public.avaliacoes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Leitura de avaliações é pública para autenticados" ON public.avaliacoes;

CREATE POLICY "Leitura de avaliações é pública para autenticados" 
ON public.avaliacoes FOR SELECT TO authenticated USING (true);


-- ====================================================================
-- 2. Índices de Performance
-- ====================================================================

CREATE INDEX IF NOT EXISTS idx_avaliacoes_avaliado_perfil ON public.avaliacoes(avaliado_perfil_id);
CREATE INDEX IF NOT EXISTS idx_avaliacoes_avaliado_estab ON public.avaliacoes(avaliado_estabelecimento_id);
CREATE INDEX IF NOT EXISTS idx_avaliacoes_vaga ON public.avaliacoes(vaga_id);


-- ====================================================================
-- 3. Validação: Apenas Diárias PAGAS podem ser avaliadas
-- ====================================================================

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


-- ====================================================================
-- 4. Views e Funções para Média de Notas
-- ====================================================================

-- Função para consultar nota do Trabalhador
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

-- Função para consultar nota do Estabelecimento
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

```

---

## 13. Registro das funções para as vagas da 88Free ('seed_funcoes_padrao.sql')
O nome já explica, registrar no DB as funções que terão disponíveis para contrato

``` sql

-- Inserção das funções padrão definidas para a 88Free
INSERT INTO public.funcoes (nome_funcao) VALUES
    ('Serviços Gerais'),
    ('Garçom'),
    ('Operador de Caixa'),
    ('Repositor')
ON CONFLICT (nome_funcao) DO NOTHING;

```

---

## 14. Trigger para criar o ID dos profiles ('trigger_user.sql')
Trigger para gerar automáticamente o ID do usuário após preenchimento de campos obrigatórios

``` sql

-- Função para rotear e criar o cadastro no local correto com base no metadata
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER AS $$
DECLARE
  v_user_type TEXT;
BEGIN
  -- Extrai o tipo de usuário enviado no metadata do cadastro (ex: 'trabalhador' ou 'contratante')
  v_user_type := COALESCE(NEW.raw_user_meta_data->>'tipo_usuario', 'trabalhador');

  IF v_user_type = 'contratante' THEN
    -- Inserção na tabela de Estabelecimentos
    INSERT INTO public.estabelecimentos (
      razao_social,
      cnpj,
      endereco,
      dono_id
    ) VALUES (
      COALESCE(NEW.raw_user_meta_data->>'razao_social', ''),
      COALESCE(NEW.raw_user_meta_data->>'cnpj', ''),
      COALESCE(NEW.raw_user_meta_data->>'endereco', ''),
      NEW.id
    );
  ELSE
    -- Inserção na tabela de Perfis (Trabalhadores)
    INSERT INTO public.profiles (
      id,
      full_name,
      cpf,
      phone,
      email,
      localizacao
    ) VALUES (
      NEW.id,
      COALESCE(NEW.raw_user_meta_data->>'full_name', ''),
      COALESCE(NEW.raw_user_meta_data->>'cpf', ''),
      COALESCE(NEW.raw_user_meta_data->>'phone', ''),
      NEW.email,
      COALESCE(NEW.raw_user_meta_data->>'localizacao', '')
    )
    ON CONFLICT (id) DO NOTHING;
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Trigger disparada imediatamente após o cadastro no Supabase Auth
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

```

---