-- ====================================================================
-- 88Free: estrutura (tabelas, colunas, restrições, RLS e permissões)
-- ====================================================================
-- Revisão de 2026-12-02. Este arquivo só mexe em estrutura e acesso.
-- As regras de negócio (funções e triggers) ficam nos arquivos 200, 300
-- e 400.
--
-- Itens da revisão tratados aqui:
--   2   profiles: leitura restrita (LGPD)
--   3   diarias_realizadas: políticas de INSERT e UPDATE
--   4   diarias_realizadas: uma alocação ativa por vaga
--   5   avaliacoes: UNIQUE NULLS NOT DISTINCT
--   6   avaliacoes: INSERT só para quem participou da diária
--   8   receitas_plataforma e escrita restrita no extrato
--   9   vagas: colunas de taxa e permissão de escrita por coluna
--   11  notificacoes: destinatário trabalhador ou estabelecimento
--   12  CPF e CNPJ opcionais, válidos e únicos
--   13  extensão http removida
-- Parte 2: parâmetros, janelas de saque, clima, ponto digital, hora
-- extra e uniforme.
--
-- Convenção de permissões: o app (papel authenticated) só escreve nas
-- colunas liberadas por GRANT de coluna. Tudo que é calculado pelo banco
-- (taxas, status internos, valores) é escrito por triggers e funções
-- SECURITY DEFINER.
-- ====================================================================


-- ====================================================================
-- 1. Extensão http (item 13)
-- ====================================================================
-- Nenhuma função usa a extensão. A consulta à API de clima roda fora do
-- banco (Edge Function ou job agendado) e grava o resultado chamando
-- public.registrar_clima_vaga.
DROP EXTENSION IF EXISTS http;


-- ====================================================================
-- 2. Schema interno
-- ====================================================================
-- Funções auxiliares usadas por políticas e triggers. O schema não está
-- na lista de schemas da API (config.toml), então o app não chama essas
-- funções diretamente.
CREATE SCHEMA IF NOT EXISTS interno;
REVOKE ALL ON SCHEMA interno FROM PUBLIC;
GRANT USAGE ON SCHEMA interno TO authenticated, service_role;


-- ====================================================================
-- 3. Parâmetros da plataforma e janelas de saque
-- ====================================================================
-- Tabela de linha única. Os valores padrão são premissas de negócio e
-- podem ser alterados pela equipe da 88Free (service_role).
CREATE TABLE IF NOT EXISTS public.parametros_plataforma (
    id BOOLEAN PRIMARY KEY DEFAULT TRUE CONSTRAINT parametros_linha_unica CHECK (id),
    -- Vaga criada com menos de N horas de antecedência paga taxa de urgência.
    antecedencia_minima_horas INT NOT NULL DEFAULT 48 CHECK (antecedencia_minima_horas > 0),
    taxa_urgencia_percentual NUMERIC(5, 4) NOT NULL DEFAULT 0.20 CHECK (taxa_urgencia_percentual BETWEEN 0 AND 1),
    -- Adicional de clima ruim, sobre o valor da diária.
    adicional_clima_percentual NUMERIC(5, 4) NOT NULL DEFAULT 0.15 CHECK (adicional_clima_percentual BETWEEN 0 AND 1),
    -- Adicional sobre o valor-hora da diária para cada hora extra aceita.
    adicional_hora_extra_percentual NUMERIC(5, 4) NOT NULL DEFAULT 0.50 CHECK (adicional_hora_extra_percentual BETWEEN 0 AND 5),
    -- Taxa fixa de saque fora das janelas de public.janelas_saque.
    taxa_saque_fora_janela NUMERIC(10, 2) NOT NULL DEFAULT 5.00 CHECK (taxa_saque_fora_janela >= 0),
    -- Desconto em taxas cobradas do trabalhador que trabalha uniformizado.
    desconto_uniformizado_percentual NUMERIC(5, 4) NOT NULL DEFAULT 0.50 CHECK (desconto_uniformizado_percentual BETWEEN 0 AND 1),
    -- Prazo, em dias, em que a última jornada uniformizada mantém o benefício ativo.
    validade_uso_uniforme_dias INT NOT NULL DEFAULT 30 CHECK (validade_uso_uniforme_dias > 0),
    -- Ponto digital: quanto tempo antes do horário a chegada é aceita e
    -- a distância máxima até o estabelecimento.
    antecedencia_chegada_minutos INT NOT NULL DEFAULT 120 CHECK (antecedencia_chegada_minutos >= 0),
    raio_chegada_metros INT NOT NULL DEFAULT 300 CHECK (raio_chegada_metros > 0),
    -- Regras anti-vínculo (item 7).
    limite_diarias_30_dias INT NOT NULL DEFAULT 14 CHECK (limite_diarias_30_dias > 0),
    intervalo_minimo_dias INT NOT NULL DEFAULT 2 CHECK (intervalo_minimo_dias >= 1),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
INSERT INTO public.parametros_plataforma (id) VALUES (TRUE) ON CONFLICT (id) DO NOTHING;

-- Janelas em que o saque não paga taxa. dia_semana segue EXTRACT(DOW):
-- 0 = domingo, 6 = sábado. Horários no fuso America/Sao_Paulo.
CREATE TABLE IF NOT EXISTS public.janelas_saque (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    dia_semana SMALLINT NOT NULL CHECK (dia_semana BETWEEN 0 AND 6),
    hora_inicio TIME NOT NULL,
    hora_fim TIME NOT NULL,
    ativo BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT janelas_saque_horario_valido CHECK (hora_fim > hora_inicio),
    CONSTRAINT janelas_saque_unica UNIQUE (dia_semana, hora_inicio, hora_fim)
);
-- Premissa: saque sem taxa às terças e sextas, o dia inteiro.
INSERT INTO public.janelas_saque (dia_semana, hora_inicio, hora_fim) VALUES
    (2, '00:00', '24:00'),
    (5, '00:00', '24:00')
ON CONFLICT ON CONSTRAINT janelas_saque_unica DO NOTHING;


-- ====================================================================
-- 4. CPF, telefone e CNPJ (item 12)
-- ====================================================================
-- Campos que o cadastro pode não trazer ficam NULL em vez de receber
-- zeros. A UNIQUE usa a semântica padrão (NULLS DISTINCT): vários
-- cadastros incompletos podem ter CPF NULL ao mesmo tempo, mas dois
-- cadastros não podem ter o mesmo CPF preenchido. NULLS NOT DISTINCT
-- permitiria só um cadastro sem CPF em toda a base, por isso não é usado.
ALTER TABLE public.profiles ALTER COLUMN cpf DROP NOT NULL;
ALTER TABLE public.profiles ALTER COLUMN phone DROP NOT NULL;
UPDATE public.profiles SET cpf = NULL
 WHERE cpf IS NOT NULL AND (cpf !~ '^[0-9]{11}$' OR cpf ~ '^(.)\1{10}$');
UPDATE public.profiles SET phone = NULL WHERE phone ~ '^0*$';

ALTER TABLE public.profiles DROP CONSTRAINT IF EXISTS cpf_length;
ALTER TABLE public.profiles DROP CONSTRAINT IF EXISTS profiles_cpf_formato;
ALTER TABLE public.profiles ADD CONSTRAINT profiles_cpf_formato
    CHECK (cpf ~ '^[0-9]{11}$' AND cpf !~ '^(.)\1{10}$');
ALTER TABLE public.profiles DROP CONSTRAINT IF EXISTS profiles_cpf_unico;
ALTER TABLE public.profiles ADD CONSTRAINT profiles_cpf_unico UNIQUE (cpf);

ALTER TABLE public.estabelecimentos ALTER COLUMN cnpj DROP NOT NULL;
UPDATE public.estabelecimentos SET cnpj = NULL
 WHERE cnpj IS NOT NULL AND (cnpj !~ '^[0-9]{14}$' OR cnpj ~ '^(.)\1{13}$');

ALTER TABLE public.estabelecimentos DROP CONSTRAINT IF EXISTS cnpj_length;
ALTER TABLE public.estabelecimentos DROP CONSTRAINT IF EXISTS estabelecimentos_cnpj_formato;
ALTER TABLE public.estabelecimentos ADD CONSTRAINT estabelecimentos_cnpj_formato
    CHECK (cnpj ~ '^[0-9]{14}$' AND cnpj !~ '^(.)\1{13}$');
ALTER TABLE public.estabelecimentos DROP CONSTRAINT IF EXISTS estabelecimentos_cnpj_unico;
ALTER TABLE public.estabelecimentos ADD CONSTRAINT estabelecimentos_cnpj_unico UNIQUE (cnpj);

CREATE INDEX IF NOT EXISTS idx_estabelecimentos_dono ON public.estabelecimentos (dono_id);


-- ====================================================================
-- 5. Vagas: taxa de urgência, duração e clima (itens 8 e 9, parte 2)
-- ====================================================================
-- valor_pagamento passa a ser só o valor-base da diária, que vai para o
-- trabalhador. A taxa de urgência fica em coluna própria e é receita da
-- 88Free. O adicional de clima também fica em coluna própria: o
-- estabelecimento paga, e o destino (trabalhador ou 88Free) depende do
-- clima no dia (ver interno.calcular_fechamento).
-- Atenção: vagas antigas criadas com urgência tinham os 20% somados em
-- valor_pagamento. Não há como separar esses valores automaticamente.
ALTER TABLE public.vagas
    ADD COLUMN IF NOT EXISTS taxa_urgencia NUMERIC(10, 2) NOT NULL DEFAULT 0 CHECK (taxa_urgencia >= 0),
    ADD COLUMN IF NOT EXISTS duracao_prevista_minutos INT NOT NULL DEFAULT 480
        CHECK (duracao_prevista_minutos BETWEEN 60 AND 720),
    ADD COLUMN IF NOT EXISTS clima_na_solicitacao public.clima_locomocao NOT NULL DEFAULT 'bom',
    ADD COLUMN IF NOT EXISTS clima_atual public.clima_locomocao,
    ADD COLUMN IF NOT EXISTS clima_atualizado_em TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS clima_no_dia public.clima_locomocao,
    ADD COLUMN IF NOT EXISTS adicional_clima NUMERIC(10, 2) NOT NULL DEFAULT 0 CHECK (adicional_clima >= 0),
    ADD COLUMN IF NOT EXISTS adicional_clima_origem public.fonte_clima,
    ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW();

ALTER TABLE public.vagas ALTER COLUMN status SET NOT NULL;

CREATE INDEX IF NOT EXISTS idx_vagas_estabelecimento ON public.vagas (estabelecimento_id);
CREATE INDEX IF NOT EXISTS idx_vagas_status_data ON public.vagas (status, data_diaria);


-- ====================================================================
-- 6. Diárias realizadas (itens 3, 4 e 11)
-- ====================================================================
-- Novo status 'em_andamento', ligado ao ponto digital. Fluxo:
--   confirmado -> em_andamento -> pago
--   confirmado -> cancelado
--   em_andamento -> cancelado (só a plataforma)
ALTER TABLE public.diarias_realizadas
    ADD COLUMN IF NOT EXISTS cancelado_por public.ator_cancelamento,
    ADD COLUMN IF NOT EXISTS cancelado_em TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW();

UPDATE public.diarias_realizadas
   SET cancelado_em = created_at, cancelado_por = 'plataforma'
 WHERE status_alocacao = 'cancelado' AND cancelado_em IS NULL;

ALTER TABLE public.diarias_realizadas DROP CONSTRAINT IF EXISTS diarias_realizadas_status_alocacao_check;
ALTER TABLE public.diarias_realizadas DROP CONSTRAINT IF EXISTS diarias_status_alocacao_valido;
ALTER TABLE public.diarias_realizadas ADD CONSTRAINT diarias_status_alocacao_valido
    CHECK (status_alocacao IN ('confirmado', 'em_andamento', 'cancelado', 'pago'));
ALTER TABLE public.diarias_realizadas ALTER COLUMN status_alocacao SET NOT NULL;

-- Item 4: no máximo uma alocação que não esteja cancelada por vaga.
-- Alocações canceladas continuam no histórico e liberam a vaga.
CREATE UNIQUE INDEX IF NOT EXISTS uq_diarias_uma_ativa_por_vaga
    ON public.diarias_realizadas (vaga_id)
    WHERE status_alocacao <> 'cancelado';

CREATE INDEX IF NOT EXISTS idx_diarias_trabalhador ON public.diarias_realizadas (trabalhador_id);
CREATE INDEX IF NOT EXISTS idx_diarias_vaga ON public.diarias_realizadas (vaga_id);


-- ====================================================================
-- 7. Notificações (item 11)
-- ====================================================================
-- Cada notificação vai para um trabalhador ou para um estabelecimento.
-- O estabelecimento é lido pelo dono (dono_id), que é o ADM no app.
ALTER TABLE public.notificacoes ALTER COLUMN trabalhador_id DROP NOT NULL;
ALTER TABLE public.notificacoes
    ADD COLUMN IF NOT EXISTS estabelecimento_id UUID REFERENCES public.estabelecimentos (id) ON DELETE CASCADE,
    ADD COLUMN IF NOT EXISTS vaga_id UUID REFERENCES public.vagas (id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS tipo TEXT NOT NULL DEFAULT 'geral';

UPDATE public.notificacoes SET mensagem_lida = FALSE WHERE mensagem_lida IS NULL;
ALTER TABLE public.notificacoes ALTER COLUMN mensagem_lida SET NOT NULL;

ALTER TABLE public.notificacoes DROP CONSTRAINT IF EXISTS notificacoes_um_destinatario;
ALTER TABLE public.notificacoes ADD CONSTRAINT notificacoes_um_destinatario
    CHECK (num_nonnulls(trabalhador_id, estabelecimento_id) = 1);

CREATE INDEX IF NOT EXISTS idx_notificacoes_trabalhador ON public.notificacoes (trabalhador_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_notificacoes_estabelecimento ON public.notificacoes (estabelecimento_id, created_at DESC);


-- ====================================================================
-- 8. Avaliações (item 5)
-- ====================================================================
-- Uma das colunas de avaliador é sempre NULL. Com a UNIQUE comum o
-- PostgreSQL trata NULLs como diferentes e a restrição não bloqueava
-- nada. NULLS NOT DISTINCT (PostgreSQL 15+) resolve.
ALTER TABLE public.avaliacoes DROP CONSTRAINT IF EXISTS avaliacao_unica_por_vaga_e_avaliador;
ALTER TABLE public.avaliacoes ADD CONSTRAINT avaliacao_unica_por_vaga_e_avaliador
    UNIQUE NULLS NOT DISTINCT (vaga_id, avaliador_perfil_id, avaliador_estabelecimento_id);


-- ====================================================================
-- 9. Receitas da 88Free (item 8 e parte 2)
-- ====================================================================
-- Livro de receitas da plataforma: taxa de urgência, retenção do
-- adicional de clima, taxa de saque e venda de uniforme. Só a equipe
-- (service_role) lê.
CREATE TABLE IF NOT EXISTS public.receitas_plataforma (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    origem public.origem_receita NOT NULL,
    valor NUMERIC(10, 2) NOT NULL CHECK (valor > 0),
    vaga_id UUID REFERENCES public.vagas (id) ON DELETE SET NULL,
    diaria_id UUID REFERENCES public.diarias_realizadas (id) ON DELETE SET NULL,
    trabalhador_id UUID REFERENCES auth.users (id) ON DELETE SET NULL,
    estabelecimento_id UUID REFERENCES public.estabelecimentos (id) ON DELETE SET NULL,
    -- Registro de origem quando não for vaga ou diária (saque, pedido de uniforme).
    referencia_id UUID,
    descricao TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_receitas_origem_data ON public.receitas_plataforma (origem, created_at DESC);
-- Impede lançar a mesma receita de uma diária duas vezes.
CREATE UNIQUE INDEX IF NOT EXISTS uq_receitas_diaria_origem
    ON public.receitas_plataforma (diaria_id, origem) WHERE diaria_id IS NOT NULL;


-- ====================================================================
-- 10. Clima, ponto digital, hora extra e uniforme (parte 2)
-- ====================================================================

-- Histórico de cada leitura de clima de uma vaga.
CREATE TABLE IF NOT EXISTS public.historico_clima_vaga (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    vaga_id UUID NOT NULL REFERENCES public.vagas (id) ON DELETE CASCADE,
    clima public.clima_locomocao NOT NULL,
    fonte public.fonte_clima NOT NULL,
    -- Resposta resumida da API (temperatura, chuva, alerta etc.).
    dados JSONB,
    registrado_em TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_historico_clima_vaga ON public.historico_clima_vaga (vaga_id, registrado_em DESC);

-- Uma jornada por diária: chegada, confirmação do ADM e encerramento.
CREATE TABLE IF NOT EXISTS public.jornadas (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    diaria_id UUID NOT NULL UNIQUE REFERENCES public.diarias_realizadas (id) ON DELETE CASCADE,
    status public.status_jornada NOT NULL DEFAULT 'aguardando_confirmacao',
    chegada_em TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    chegada_localizacao extensions.geography(Point, 4326),
    uniformizado_declarado BOOLEAN NOT NULL DEFAULT FALSE,
    inicio_confirmado_em TIMESTAMPTZ,
    inicio_confirmado_por UUID REFERENCES auth.users (id) ON DELETE SET NULL,
    -- Preenchido pelo ADM ao confirmar o início. É o registro verificável
    -- de uso do uniforme.
    uniforme_confirmado BOOLEAN,
    fim_em TIMESTAMPTZ,
    encerrado_por UUID REFERENCES auth.users (id) ON DELETE SET NULL,
    minutos_trabalhados INT CHECK (minutos_trabalhados >= 0),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT jornadas_inicio_coerente
        CHECK (status = 'aguardando_confirmacao' OR inicio_confirmado_em IS NOT NULL),
    CONSTRAINT jornadas_fim_coerente
        CHECK ((status = 'encerrada') = (fim_em IS NOT NULL)),
    CONSTRAINT jornadas_fim_apos_inicio
        CHECK (fim_em IS NULL OR fim_em >= inicio_confirmado_em)
);

CREATE TABLE IF NOT EXISTS public.jornada_pausas (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    jornada_id UUID NOT NULL REFERENCES public.jornadas (id) ON DELETE CASCADE,
    inicio TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    fim TIMESTAMPTZ,
    CONSTRAINT jornada_pausas_fim_apos_inicio CHECK (fim IS NULL OR fim >= inicio)
);
-- Só uma pausa aberta por jornada.
CREATE UNIQUE INDEX IF NOT EXISTS uq_jornada_pausa_aberta
    ON public.jornada_pausas (jornada_id) WHERE fim IS NULL;

CREATE TABLE IF NOT EXISTS public.horas_extras (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    jornada_id UUID NOT NULL REFERENCES public.jornadas (id) ON DELETE CASCADE,
    solicitada_por UUID REFERENCES auth.users (id) ON DELETE SET NULL,
    minutos INT NOT NULL CHECK (minutos BETWEEN 15 AND 240),
    motivo TEXT,
    status public.status_hora_extra NOT NULL DEFAULT 'solicitada',
    -- Valor calculado no aceite, já com o adicional de hora extra.
    valor_adicional NUMERIC(10, 2) CHECK (valor_adicional >= 0),
    solicitada_em TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    respondida_em TIMESTAMPTZ,
    CONSTRAINT horas_extras_valor_no_aceite CHECK (status <> 'aceita' OR valor_adicional IS NOT NULL)
);
-- Só um pedido de hora extra pendente por jornada.
CREATE UNIQUE INDEX IF NOT EXISTS uq_hora_extra_pendente
    ON public.horas_extras (jornada_id) WHERE status = 'solicitada';

CREATE TABLE IF NOT EXISTS public.produtos_uniforme (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    nome TEXT NOT NULL UNIQUE,
    descricao TEXT,
    preco NUMERIC(10, 2) NOT NULL CHECK (preco > 0),
    tamanhos TEXT[] NOT NULL DEFAULT ARRAY['P', 'M', 'G', 'GG'],
    ativo BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.pedidos_uniforme (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    trabalhador_id UUID NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
    produto_id UUID NOT NULL REFERENCES public.produtos_uniforme (id) ON DELETE RESTRICT,
    tamanho TEXT NOT NULL,
    quantidade INT NOT NULL DEFAULT 1 CHECK (quantidade BETWEEN 1 AND 5),
    valor_total NUMERIC(10, 2) NOT NULL DEFAULT 0 CHECK (valor_total >= 0),
    status public.status_pedido_uniforme NOT NULL DEFAULT 'pendente',
    pago_em TIMESTAMPTZ,
    entregue_em TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_pedidos_uniforme_trabalhador ON public.pedidos_uniforme (trabalhador_id, status);


-- ====================================================================
-- 11. Funções auxiliares das políticas
-- ====================================================================
-- SECURITY DEFINER: leem as tabelas sem passar pelo RLS, o que evita
-- recursão entre políticas. Todas comparam com auth.uid().

-- Verdadeiro quando o comando vem direto do app (PostgREST com papel
-- anon ou authenticated). Dentro de funções SECURITY DEFINER o
-- current_user é o dono da função, então ações feitas pelo próprio banco
-- (triggers, RPCs, service_role, SQL editor) retornam falso.
-- Esta função NÃO pode ser SECURITY DEFINER.
CREATE OR REPLACE FUNCTION interno.eh_cliente()
RETURNS BOOLEAN
LANGUAGE sql STABLE
SET search_path = ''
AS $$
    SELECT current_user IN ('anon', 'authenticated');
$$;

CREATE OR REPLACE FUNCTION interno.parametros()
RETURNS public.parametros_plataforma
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT p.* FROM public.parametros_plataforma p WHERE p.id;
$$;

-- Data civil no horário de Brasília (item 13). Evita que uma vaga às
-- 22h de Brasília (01h UTC do dia seguinte) caia no dia errado.
CREATE OR REPLACE FUNCTION interno.data_local(p_momento TIMESTAMPTZ)
RETURNS DATE
LANGUAGE sql STABLE
SET search_path = ''
AS $$
    SELECT (p_momento AT TIME ZONE 'America/Sao_Paulo')::date;
$$;

CREATE OR REPLACE FUNCTION interno.eh_dono_estabelecimento(p_estabelecimento_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.estabelecimentos e
         WHERE e.id = p_estabelecimento_id
           AND e.dono_id = (SELECT auth.uid())
    );
$$;

CREATE OR REPLACE FUNCTION interno.eh_dono_da_vaga(p_vaga_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.vagas v
          JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
         WHERE v.id = p_vaga_id
           AND e.dono_id = (SELECT auth.uid())
    );
$$;

-- Trabalhador da diária ou dono do estabelecimento da vaga.
CREATE OR REPLACE FUNCTION interno.participa_da_diaria(p_diaria_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.diarias_realizadas dr
          JOIN public.vagas v ON v.id = dr.vaga_id
          JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
         WHERE dr.id = p_diaria_id
           AND (dr.trabalhador_id = (SELECT auth.uid()) OR e.dono_id = (SELECT auth.uid()))
    );
$$;

CREATE OR REPLACE FUNCTION interno.participa_da_jornada(p_jornada_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.jornadas j
         WHERE j.id = p_jornada_id
           AND interno.participa_da_diaria(j.diaria_id)
    );
$$;

-- Dono da vaga ou trabalhador com alocação ativa nela.
CREATE OR REPLACE FUNCTION interno.participa_da_vaga(p_vaga_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT interno.eh_dono_da_vaga(p_vaga_id)
        OR EXISTS (
            SELECT 1 FROM public.diarias_realizadas dr
             WHERE dr.vaga_id = p_vaga_id
               AND dr.trabalhador_id = (SELECT auth.uid())
               AND dr.status_alocacao <> 'cancelado'
        );
$$;

-- Item 2: o contratante só lê o perfil completo (CPF, telefone, e-mail)
-- de quem tem diária ativa nas vagas dele ou concluída nos últimos 30
-- dias. Fora disso vale só public.obter_perfis_publicos.
CREATE OR REPLACE FUNCTION interno.contratante_tem_vinculo(p_trabalhador_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.diarias_realizadas dr
          JOIN public.vagas v ON v.id = dr.vaga_id
          JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
         WHERE dr.trabalhador_id = p_trabalhador_id
           AND e.dono_id = (SELECT auth.uid())
           AND (dr.status_alocacao IN ('confirmado', 'em_andamento')
                OR (dr.status_alocacao = 'pago' AND v.data_diaria >= NOW() - INTERVAL '30 days'))
    );
$$;

-- Item 6: só avalia quem participou da diária paga daquela vaga.
CREATE OR REPLACE FUNCTION interno.pode_avaliar(
    p_vaga_id UUID,
    p_avaliador_perfil_id UUID,
    p_avaliador_estabelecimento_id UUID
)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.diarias_realizadas dr
          JOIN public.vagas v ON v.id = dr.vaga_id
          JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
         WHERE dr.vaga_id = p_vaga_id
           AND dr.status_alocacao = 'pago'
           AND (
                (p_avaliador_perfil_id IS NOT NULL
                 AND p_avaliador_perfil_id = (SELECT auth.uid())
                 AND dr.trabalhador_id = p_avaliador_perfil_id)
             OR (p_avaliador_estabelecimento_id IS NOT NULL
                 AND e.id = p_avaliador_estabelecimento_id
                 AND e.dono_id = (SELECT auth.uid()))
           )
    );
$$;


-- ====================================================================
-- 12. Políticas RLS
-- ====================================================================

-- profiles (item 2)
DROP POLICY IF EXISTS "Perfis são visíveis para usuários autenticados" ON public.profiles;
DROP POLICY IF EXISTS "Usuário vê o próprio perfil" ON public.profiles;
CREATE POLICY "Usuário vê o próprio perfil"
ON public.profiles FOR SELECT TO authenticated
USING (id = (SELECT auth.uid()));

DROP POLICY IF EXISTS "Contratante vê trabalhadores das suas diárias" ON public.profiles;
CREATE POLICY "Contratante vê trabalhadores das suas diárias"
ON public.profiles FOR SELECT TO authenticated
USING (interno.contratante_tem_vinculo(id));

DROP POLICY IF EXISTS "Usuários podem atualizar seus próprios perfis" ON public.profiles;
CREATE POLICY "Usuários podem atualizar seus próprios perfis"
ON public.profiles FOR UPDATE TO authenticated
USING (id = (SELECT auth.uid()))
WITH CHECK (id = (SELECT auth.uid()));

-- estabelecimentos: a política "Dono pode gerenciar seu estabelecimento"
-- continua. A escrita fica limitada por coluna na seção 13.

-- vagas (item 9). A política FOR ALL antiga permitia DELETE, o que
-- apagava diárias pagas em cascata. Agora a vaga é cancelada, não apagada.
DROP POLICY IF EXISTS "Estabelecimentos podem criar e gerenciar vagas" ON public.vagas;
DROP POLICY IF EXISTS "Estabelecimento cria vagas" ON public.vagas;
CREATE POLICY "Estabelecimento cria vagas"
ON public.vagas FOR INSERT TO authenticated
WITH CHECK (interno.eh_dono_estabelecimento(estabelecimento_id));

DROP POLICY IF EXISTS "Estabelecimento altera suas vagas" ON public.vagas;
CREATE POLICY "Estabelecimento altera suas vagas"
ON public.vagas FOR UPDATE TO authenticated
USING (interno.eh_dono_estabelecimento(estabelecimento_id))
WITH CHECK (interno.eh_dono_estabelecimento(estabelecimento_id));

-- diarias_realizadas (item 3). As transições permitidas para cada papel
-- são validadas pela trigger public.validar_transicao_alocacao.
DROP POLICY IF EXISTS "Usuários podem ver suas próprias alocações" ON public.diarias_realizadas;
DROP POLICY IF EXISTS "Participantes veem a diária" ON public.diarias_realizadas;
CREATE POLICY "Participantes veem a diária"
ON public.diarias_realizadas FOR SELECT TO authenticated
USING (trabalhador_id = (SELECT auth.uid()) OR interno.eh_dono_da_vaga(vaga_id));

DROP POLICY IF EXISTS "Trabalhador aceita vaga em nome próprio" ON public.diarias_realizadas;
CREATE POLICY "Trabalhador aceita vaga em nome próprio"
ON public.diarias_realizadas FOR INSERT TO authenticated
WITH CHECK (trabalhador_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS "Participantes atualizam o status da diária" ON public.diarias_realizadas;
CREATE POLICY "Participantes atualizam o status da diária"
ON public.diarias_realizadas FOR UPDATE TO authenticated
USING (trabalhador_id = (SELECT auth.uid()) OR interno.eh_dono_da_vaga(vaga_id))
WITH CHECK (trabalhador_id = (SELECT auth.uid()) OR interno.eh_dono_da_vaga(vaga_id));

-- notificacoes (item 11)
DROP POLICY IF EXISTS "Trabalhador vê apenas suas notificações" ON public.notificacoes;
DROP POLICY IF EXISTS "Trabalhador pode atualizar status de leitura das notificações" ON public.notificacoes;
DROP POLICY IF EXISTS "Destinatário vê suas notificações" ON public.notificacoes;
CREATE POLICY "Destinatário vê suas notificações"
ON public.notificacoes FOR SELECT TO authenticated
USING (trabalhador_id = (SELECT auth.uid()) OR interno.eh_dono_estabelecimento(estabelecimento_id));

DROP POLICY IF EXISTS "Destinatário marca notificação como lida" ON public.notificacoes;
CREATE POLICY "Destinatário marca notificação como lida"
ON public.notificacoes FOR UPDATE TO authenticated
USING (trabalhador_id = (SELECT auth.uid()) OR interno.eh_dono_estabelecimento(estabelecimento_id))
WITH CHECK (trabalhador_id = (SELECT auth.uid()) OR interno.eh_dono_estabelecimento(estabelecimento_id));

-- avaliacoes (item 6)
DROP POLICY IF EXISTS "Usuários autenticados podem criar avaliações" ON public.avaliacoes;
DROP POLICY IF EXISTS "Participantes da diária paga avaliam" ON public.avaliacoes;
CREATE POLICY "Participantes da diária paga avaliam"
ON public.avaliacoes FOR INSERT TO authenticated
WITH CHECK (interno.pode_avaliar(vaga_id, avaliador_perfil_id, avaliador_estabelecimento_id));

-- transacoes_financeiras (item 8). O saque passa a ser feito só pela
-- função public.solicitar_saque, que calcula a taxa de saque.
DROP POLICY IF EXISTS "Usuários podem solicitar saques em suas contas" ON public.transacoes_financeiras;

-- receitas_plataforma: RLS ligado e nenhuma política para o app.
ALTER TABLE public.receitas_plataforma ENABLE ROW LEVEL SECURITY;

-- parametros_plataforma e janelas_saque: leitura para o app mostrar
-- taxas e horários.
ALTER TABLE public.parametros_plataforma ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Parâmetros visíveis para autenticados" ON public.parametros_plataforma;
CREATE POLICY "Parâmetros visíveis para autenticados"
ON public.parametros_plataforma FOR SELECT TO authenticated USING (TRUE);

ALTER TABLE public.janelas_saque ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Janelas de saque visíveis para autenticados" ON public.janelas_saque;
CREATE POLICY "Janelas de saque visíveis para autenticados"
ON public.janelas_saque FOR SELECT TO authenticated USING (TRUE);

-- historico_clima_vaga
ALTER TABLE public.historico_clima_vaga ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Participantes veem o clima da vaga" ON public.historico_clima_vaga;
CREATE POLICY "Participantes veem o clima da vaga"
ON public.historico_clima_vaga FOR SELECT TO authenticated
USING (interno.participa_da_vaga(vaga_id));

-- jornadas, pausas e horas extras: leitura pelos participantes. A
-- escrita é feita só pelas funções do ponto digital (arquivo 300).
ALTER TABLE public.jornadas ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Participantes veem a jornada" ON public.jornadas;
CREATE POLICY "Participantes veem a jornada"
ON public.jornadas FOR SELECT TO authenticated
USING (interno.participa_da_diaria(diaria_id));

ALTER TABLE public.jornada_pausas ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Participantes veem as pausas" ON public.jornada_pausas;
CREATE POLICY "Participantes veem as pausas"
ON public.jornada_pausas FOR SELECT TO authenticated
USING (interno.participa_da_jornada(jornada_id));

ALTER TABLE public.horas_extras ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Participantes veem as horas extras" ON public.horas_extras;
CREATE POLICY "Participantes veem as horas extras"
ON public.horas_extras FOR SELECT TO authenticated
USING (interno.participa_da_jornada(jornada_id));

-- uniforme
ALTER TABLE public.produtos_uniforme ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Catálogo de uniformes ativo" ON public.produtos_uniforme;
CREATE POLICY "Catálogo de uniformes ativo"
ON public.produtos_uniforme FOR SELECT TO authenticated USING (ativo);

ALTER TABLE public.pedidos_uniforme ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Trabalhador vê seus pedidos de uniforme" ON public.pedidos_uniforme;
CREATE POLICY "Trabalhador vê seus pedidos de uniforme"
ON public.pedidos_uniforme FOR SELECT TO authenticated
USING (trabalhador_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS "Trabalhador faz pedido de uniforme" ON public.pedidos_uniforme;
CREATE POLICY "Trabalhador faz pedido de uniforme"
ON public.pedidos_uniforme FOR INSERT TO authenticated
WITH CHECK (trabalhador_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS "Trabalhador cancela pedido pendente" ON public.pedidos_uniforme;
CREATE POLICY "Trabalhador cancela pedido pendente"
ON public.pedidos_uniforme FOR UPDATE TO authenticated
USING (trabalhador_id = (SELECT auth.uid()))
WITH CHECK (trabalhador_id = (SELECT auth.uid()));


-- ====================================================================
-- 13. Permissões por coluna
-- ====================================================================
-- O Supabase concede ALL nas tabelas de public para anon e authenticated.
-- Aqui a escrita é reduzida às colunas que o app pode mandar. O RLS
-- continua filtrando as linhas.

REVOKE INSERT, UPDATE, DELETE ON public.profiles FROM anon, authenticated;
GRANT UPDATE (full_name, cpf, phone, localizacao) ON public.profiles TO authenticated;

REVOKE UPDATE, DELETE ON public.estabelecimentos FROM anon, authenticated;
GRANT UPDATE (razao_social, cnpj, endereco, localizacao) ON public.estabelecimentos TO authenticated;

REVOKE INSERT, UPDATE, DELETE ON public.vagas FROM anon, authenticated;
GRANT INSERT (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, duracao_prevista_minutos, clima_na_solicitacao)
    ON public.vagas TO authenticated;
GRANT UPDATE (funcao_id, data_diaria, valor_pagamento, duracao_prevista_minutos, status)
    ON public.vagas TO authenticated;

REVOKE INSERT, UPDATE, DELETE ON public.diarias_realizadas FROM anon, authenticated;
GRANT INSERT (vaga_id, trabalhador_id) ON public.diarias_realizadas TO authenticated;
GRANT UPDATE (status_alocacao) ON public.diarias_realizadas TO authenticated;

REVOKE INSERT, UPDATE, DELETE ON public.notificacoes FROM anon, authenticated;
GRANT UPDATE (mensagem_lida) ON public.notificacoes TO authenticated;

REVOKE INSERT, UPDATE, DELETE ON public.avaliacoes FROM anon, authenticated;
GRANT INSERT (vaga_id, avaliador_perfil_id, avaliador_estabelecimento_id,
              avaliado_perfil_id, avaliado_estabelecimento_id, nota, comentario)
    ON public.avaliacoes TO authenticated;

REVOKE INSERT, UPDATE, DELETE ON public.funcoes FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.transacoes_financeiras FROM anon, authenticated;
REVOKE ALL ON public.receitas_plataforma FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.parametros_plataforma FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.janelas_saque FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.historico_clima_vaga FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.jornadas FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.jornada_pausas FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.horas_extras FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.produtos_uniforme FROM anon, authenticated;

REVOKE INSERT, UPDATE, DELETE ON public.pedidos_uniforme FROM anon, authenticated;
GRANT INSERT (trabalhador_id, produto_id, tamanho, quantidade) ON public.pedidos_uniforme TO authenticated;
GRANT UPDATE (status) ON public.pedidos_uniforme TO authenticated;
