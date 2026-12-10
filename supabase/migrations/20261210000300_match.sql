-- ====================================================================
-- 88Free: match por disponibilidade, localização, avaliação e perfil
-- técnico, com estado online do trabalhador (Issues #36 e #25)
-- ====================================================================
-- Regra do documento de alinhamento do MVP: o match cruza os quatro
-- critérios oficiais. Esta é a primeira versão, por regras e pesos
-- fixos em parametros_plataforma. O roadmap de IA de 10 semanas pode
-- trocar o cálculo de interno.candidatos_match sem mudar as funções que
-- o app chama.
--
-- Critérios eliminatórios (o trabalhador fica fora da lista):
--   perfil técnico   declarou a função da vaga (trabalhador_funcoes)
--   disponibilidade  está online (profiles.online) e não tem outra
--                    diária ativa no mesmo horário
--   localização      a última localização está a até raio_match_metros
--                    do estabelecimento
--   validação        CPF preenchido (mesma exigência do aceite)
--   anti-CLT         passaria pelas regras de intervalo e de limite de
--                    diárias no estabelecimento
--
-- Pontuação de 0 a 100 (média ponderada pelos pesos do parâmetro):
--   avaliação    média das notas recebidas (1 a 5). Sem avaliação, vale
--                match_nota_sem_avaliacao
--   distância    1 no estabelecimento, 0 no limite do raio
--   experiência  diárias pagas na mesma função, até
--                match_experiencia_referencia
--
-- Fluxos:
--   * Vaga publicada: broadcast para todos os candidatos online
--     (notificação vaga_disponivel). O primeiro que aceita leva, e os
--     outros avisados recebem vaga_preenchida. Decisão de 2026-12-10,
--     registrada na Issue #29.
--   * Estabelecimento: sugerir_trabalhadores(vaga), em ordem de
--     pontuação, e convidar_trabalhador(vaga, trabalhador).
--   * Trabalhador: vagas_compativeis() lista as vagas abertas em que ele
--     passa nos critérios, da maior para a menor pontuação. Essa lista
--     não exige que ele esteja online, porque ele está procurando vaga.
-- A alocação continua sendo feita pelo aceite do trabalhador.
--
-- Vagas de estabelecimento sem localização cadastrada não têm match,
-- porque a distância não pode ser calculada.
-- ====================================================================


-- ====================================================================
-- 1. Parâmetros
-- ====================================================================
-- Premissas iniciais (Issue #11). Os três pesos não precisam somar 1: a
-- pontuação é dividida pela soma deles.
ALTER TABLE public.parametros_plataforma
    ADD COLUMN IF NOT EXISTS raio_match_metros INT NOT NULL DEFAULT 20000
        CHECK (raio_match_metros > 0),
    ADD COLUMN IF NOT EXISTS match_peso_avaliacao NUMERIC(4, 3) NOT NULL DEFAULT 0.40
        CHECK (match_peso_avaliacao BETWEEN 0 AND 1),
    ADD COLUMN IF NOT EXISTS match_peso_distancia NUMERIC(4, 3) NOT NULL DEFAULT 0.35
        CHECK (match_peso_distancia BETWEEN 0 AND 1),
    ADD COLUMN IF NOT EXISTS match_peso_experiencia NUMERIC(4, 3) NOT NULL DEFAULT 0.25
        CHECK (match_peso_experiencia BETWEEN 0 AND 1),
    ADD COLUMN IF NOT EXISTS match_nota_sem_avaliacao NUMERIC(3, 2) NOT NULL DEFAULT 3.00
        CHECK (match_nota_sem_avaliacao BETWEEN 1 AND 5),
    ADD COLUMN IF NOT EXISTS match_experiencia_referencia INT NOT NULL DEFAULT 10
        CHECK (match_experiencia_referencia > 0);

ALTER TABLE public.parametros_plataforma DROP CONSTRAINT IF EXISTS parametros_match_peso_positivo;
ALTER TABLE public.parametros_plataforma ADD CONSTRAINT parametros_match_peso_positivo
    CHECK (match_peso_avaliacao + match_peso_distancia + match_peso_experiencia > 0);


-- ====================================================================
-- 2. Perfil técnico e estado online do trabalhador
-- ====================================================================
CREATE TABLE IF NOT EXISTS public.trabalhador_funcoes (
    trabalhador_id UUID NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
    funcao_id UUID NOT NULL REFERENCES public.funcoes (id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (trabalhador_id, funcao_id)
);
CREATE INDEX IF NOT EXISTS idx_trabalhador_funcoes_funcao ON public.trabalhador_funcoes (funcao_id);

-- Issue #25. O botão "online" da Home do app grava profiles.online. A
-- última localização do aparelho vai em profiles.localizacao, que o
-- trabalhador já escrevia. Os horários de cada mudança são gravados pelo
-- banco.
ALTER TABLE public.profiles
    ADD COLUMN IF NOT EXISTS online BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS online_atualizado_em TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS localizacao_atualizada_em TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION public.marcar_atualizacao_presenca()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    IF NEW.online IS DISTINCT FROM OLD.online THEN
        NEW.online_atualizado_em := NOW();
    END IF;
    IF NEW.localizacao IS DISTINCT FROM OLD.localizacao THEN
        NEW.localizacao_atualizada_em := NOW();
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_marcar_atualizacao_presenca ON public.profiles;
CREATE TRIGGER trg_marcar_atualizacao_presenca
    BEFORE UPDATE OF online, localizacao ON public.profiles
    FOR EACH ROW
    EXECUTE FUNCTION public.marcar_atualizacao_presenca();

-- A política "Usuários podem atualizar seus próprios perfis" limita a
-- escrita ao próprio perfil.
GRANT UPDATE (online) ON public.profiles TO authenticated;

-- Busca por raio só entre quem está online.
CREATE INDEX IF NOT EXISTS idx_profiles_online_localizacao
    ON public.profiles USING GIST (localizacao) WHERE online;
CREATE INDEX IF NOT EXISTS idx_avaliacoes_avaliado_perfil ON public.avaliacoes (avaliado_perfil_id);

-- O trabalhador mantém o próprio perfil técnico.
ALTER TABLE public.trabalhador_funcoes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Trabalhador vê suas funções" ON public.trabalhador_funcoes;
CREATE POLICY "Trabalhador vê suas funções"
ON public.trabalhador_funcoes FOR SELECT TO authenticated
USING (trabalhador_id = (SELECT auth.uid()));
DROP POLICY IF EXISTS "Trabalhador adiciona suas funções" ON public.trabalhador_funcoes;
CREATE POLICY "Trabalhador adiciona suas funções"
ON public.trabalhador_funcoes FOR INSERT TO authenticated
WITH CHECK (trabalhador_id = (SELECT auth.uid()));
DROP POLICY IF EXISTS "Trabalhador remove suas funções" ON public.trabalhador_funcoes;
CREATE POLICY "Trabalhador remove suas funções"
ON public.trabalhador_funcoes FOR DELETE TO authenticated
USING (trabalhador_id = (SELECT auth.uid()));

GRANT SELECT ON public.trabalhador_funcoes TO anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.trabalhador_funcoes FROM anon, authenticated;
GRANT INSERT (trabalhador_id, funcao_id), DELETE ON public.trabalhador_funcoes TO authenticated;
GRANT ALL ON public.trabalhador_funcoes TO service_role;


-- ====================================================================
-- 3. Regras anti-CLT reaproveitadas pelo match
-- ====================================================================
-- A lógica sai das triggers de 20261202000200 para funções auxiliares.
-- As triggers continuam com as mesmas mensagens de erro.

-- Data da diária que fica a menos de intervalo_minimo_dias da vaga, no
-- mesmo estabelecimento. NULL quando não há conflito.
CREATE OR REPLACE FUNCTION interno.conflito_intervalo_anti_clt(p_trabalhador_id UUID, p_vaga_id UUID)
RETURNS DATE
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT interno.data_local(v.data_diaria)
      FROM public.vagas alvo
      JOIN public.vagas v ON v.estabelecimento_id = alvo.estabelecimento_id
      JOIN public.diarias_realizadas dr ON dr.vaga_id = v.id
     WHERE alvo.id = p_vaga_id
       AND dr.trabalhador_id = p_trabalhador_id
       AND dr.status_alocacao IN ('confirmado', 'em_andamento', 'pago')
       AND abs(interno.data_local(v.data_diaria) - interno.data_local(alvo.data_diaria))
           < (interno.parametros()).intervalo_minimo_dias
     LIMIT 1;
$$;

-- Maior número de diárias do trabalhador no estabelecimento da vaga em
-- qualquer janela de 30 dias que contenha a data da vaga.
CREATE OR REPLACE FUNCTION interno.maximo_diarias_janela_30_dias(p_trabalhador_id UUID, p_vaga_id UUID)
RETURNS INT
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    WITH alvo AS (
        SELECT v.estabelecimento_id, interno.data_local(v.data_diaria) AS dia
          FROM public.vagas v WHERE v.id = p_vaga_id
    ), existentes AS (
        SELECT interno.data_local(v.data_diaria) AS dia
          FROM alvo a
          JOIN public.vagas v ON v.estabelecimento_id = a.estabelecimento_id
          JOIN public.diarias_realizadas dr ON dr.vaga_id = v.id
         WHERE dr.trabalhador_id = p_trabalhador_id
           AND dr.status_alocacao IN ('confirmado', 'em_andamento', 'pago')
           AND interno.data_local(v.data_diaria) BETWEEN a.dia - 29 AND a.dia + 29
    )
    SELECT COALESCE(max(c.qtd), 0)
      FROM alvo a
      CROSS JOIN generate_series(0, 29) AS g(desloc)
      CROSS JOIN LATERAL (
          SELECT count(*)::INT AS qtd
            FROM existentes e
           WHERE e.dia BETWEEN a.dia - g.desloc AND a.dia - g.desloc + 29
      ) c;
$$;

CREATE OR REPLACE FUNCTION public.check_regra_consecutiva_anti_clt()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_conflito DATE := interno.conflito_intervalo_anti_clt(NEW.trabalhador_id, NEW.vaga_id);
BEGIN
    IF v_conflito IS NOT NULL THEN
        RAISE EXCEPTION 'Regra anti-CLT: no mesmo estabelecimento as diárias precisam ter pelo menos % dias de distância. Já existe diária em %.',
            (interno.parametros()).intervalo_minimo_dias, to_char(v_conflito, 'DD/MM/YYYY');
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.check_limite_diarias_30_dias()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_limite INT := (interno.parametros()).limite_diarias_30_dias;
BEGIN
    IF interno.maximo_diarias_janela_30_dias(NEW.trabalhador_id, NEW.vaga_id) >= v_limite THEN
        RAISE EXCEPTION 'Bloqueio de vínculo: o limite de % diárias em 30 dias no mesmo estabelecimento foi atingido.', v_limite;
    END IF;
    RETURN NEW;
END;
$$;


-- ====================================================================
-- 4. Cálculo do match
-- ====================================================================
-- Candidatos de uma vaga aberta e futura. Com p_trabalhador_id, avalia só
-- esse trabalhador (usado por vagas_compativeis e convidar_trabalhador).
-- Com p_exigir_online = FALSE, o estado online não é conferido.
CREATE OR REPLACE FUNCTION interno.candidatos_match(
    p_vaga_id UUID,
    p_trabalhador_id UUID DEFAULT NULL,
    p_exigir_online BOOLEAN DEFAULT TRUE
)
RETURNS TABLE (
    trabalhador_id UUID,
    distancia_metros NUMERIC,
    media_nota NUMERIC,
    total_avaliacoes BIGINT,
    diarias_na_funcao BIGINT,
    pontuacao NUMERIC
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    WITH par AS (
        SELECT * FROM interno.parametros()
    ), vaga AS (
        SELECT v.id, v.funcao_id, v.data_diaria,
               v.data_diaria + make_interval(mins => v.duracao_prevista_minutos) AS fim,
               e.localizacao
          FROM public.vagas v
          JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
         WHERE v.id = p_vaga_id
           AND v.status = 'aberta'
           AND v.data_diaria > NOW()
           AND e.localizacao IS NOT NULL
    ), elegiveis AS (
        SELECT p.id, va.id AS vaga_id, va.funcao_id,
               extensions.st_distance(p.localizacao, va.localizacao)::NUMERIC AS dist
          FROM vaga va
          CROSS JOIN par
          JOIN public.trabalhador_funcoes tf ON tf.funcao_id = va.funcao_id
          JOIN public.profiles p ON p.id = tf.trabalhador_id
         WHERE (p_trabalhador_id IS NULL OR p.id = p_trabalhador_id)
           AND (p.online OR NOT p_exigir_online)
           AND p.cpf IS NOT NULL
           AND p.localizacao IS NOT NULL
           AND extensions.st_dwithin(p.localizacao, va.localizacao, par.raio_match_metros)
           AND NOT EXISTS (
                SELECT 1 FROM public.diarias_realizadas dr
                  JOIN public.vagas v2 ON v2.id = dr.vaga_id
                 WHERE dr.trabalhador_id = p.id
                   AND dr.status_alocacao IN ('confirmado', 'em_andamento')
                   AND tstzrange(v2.data_diaria, v2.data_diaria + make_interval(mins => v2.duracao_prevista_minutos))
                       && tstzrange(va.data_diaria, va.fim))
           AND interno.conflito_intervalo_anti_clt(p.id, va.id) IS NULL
           AND interno.maximo_diarias_janela_30_dias(p.id, va.id) < par.limite_diarias_30_dias
    ), dados AS (
        SELECT el.id, el.dist, r.media, r.total, x.qtd
          FROM elegiveis el
          CROSS JOIN LATERAL (
              SELECT avg(a.nota)::NUMERIC AS media, count(*) AS total
                FROM public.avaliacoes a
               WHERE a.avaliado_perfil_id = el.id
          ) r
          CROSS JOIN LATERAL (
              SELECT count(*) AS qtd
                FROM public.diarias_realizadas dr
                JOIN public.vagas v3 ON v3.id = dr.vaga_id
               WHERE dr.trabalhador_id = el.id
                 AND dr.status_alocacao = 'pago'
                 AND v3.funcao_id = el.funcao_id
          ) x
    )
    SELECT d.id,
           round(d.dist),
           round(d.media, 2),
           d.total,
           d.qtd,
           round(100 * (
                 par.match_peso_avaliacao * (COALESCE(d.media, par.match_nota_sem_avaliacao) - 1) / 4
               + par.match_peso_distancia * (1 - d.dist / par.raio_match_metros)
               + par.match_peso_experiencia * least(d.qtd, par.match_experiencia_referencia)::NUMERIC
                                            / par.match_experiencia_referencia
             ) / (par.match_peso_avaliacao + par.match_peso_distancia + par.match_peso_experiencia), 1)
      FROM dados d
      CROSS JOIN par;
$$;

REVOKE EXECUTE ON FUNCTION interno.candidatos_match(UUID, UUID, BOOLEAN) FROM PUBLIC, anon, authenticated;


-- ====================================================================
-- 5. Funções do app
-- ====================================================================

-- Estabelecimento: trabalhadores online que atendem à vaga, por
-- pontuação. Mostra só o primeiro nome e a distância arredondada (LGPD,
-- como obter_perfis_publicos).
CREATE OR REPLACE FUNCTION public.sugerir_trabalhadores(p_vaga_id UUID, p_limite INT DEFAULT 10)
RETURNS TABLE (
    trabalhador_id UUID,
    primeiro_nome TEXT,
    distancia_km NUMERIC,
    media_nota NUMERIC,
    total_avaliacoes BIGINT,
    diarias_na_funcao BIGINT,
    uniformizado BOOLEAN,
    pontuacao NUMERIC
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NOT interno.eh_dono_da_vaga(p_vaga_id) THEN
        RAISE EXCEPTION 'Somente o estabelecimento da vaga vê as sugestões de trabalhadores.';
    END IF;

    RETURN QUERY
    SELECT c.trabalhador_id,
           split_part(p.full_name, ' ', 1),
           round(c.distancia_metros / 1000, 1),
           c.media_nota,
           c.total_avaliacoes,
           c.diarias_na_funcao,
           interno.trabalhador_uniformizado(c.trabalhador_id),
           c.pontuacao
      FROM interno.candidatos_match(p_vaga_id) c
      JOIN public.profiles p ON p.id = c.trabalhador_id
     ORDER BY c.pontuacao DESC, c.distancia_metros
     LIMIT least(greatest(COALESCE(p_limite, 10), 1), 50);
END;
$$;

-- Estabelecimento: convida um trabalhador sugerido. O convite é uma
-- notificação. A vaga continua aberta até o aceite.
CREATE OR REPLACE FUNCTION public.convidar_trabalhador(p_vaga_id UUID, p_trabalhador_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_texto TEXT;
BEGIN
    IF NOT interno.eh_dono_da_vaga(p_vaga_id) THEN
        RAISE EXCEPTION 'Somente o estabelecimento da vaga convida trabalhadores.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM interno.candidatos_match(p_vaga_id, p_trabalhador_id)) THEN
        RAISE EXCEPTION 'Este trabalhador não atende aos critérios da vaga ou a vaga não está aberta.';
    END IF;
    IF EXISTS (SELECT 1 FROM public.notificacoes n
                WHERE n.trabalhador_id = p_trabalhador_id
                  AND n.vaga_id = p_vaga_id
                  AND n.tipo = 'convite_vaga') THEN
        RAISE EXCEPTION 'Este trabalhador já foi convidado para a vaga.';
    END IF;

    SELECT format('O %s convidou você para a vaga de %s em %s. Você recebe %s.',
                  e.razao_social, f.nome_funcao, interno.formatar_data(v.data_diaria),
                  interno.formatar_reais(pv.liquido_trabalhador))
      INTO v_texto
      FROM public.vagas v
      JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
      JOIN public.funcoes f ON f.id = v.funcao_id
      CROSS JOIN LATERAL public.previa_valores_vaga(v.id) pv
     WHERE v.id = p_vaga_id;

    PERFORM interno.notificar(p_trabalhador_id, NULL, p_vaga_id, 'convite_vaga', v_texto);
END;
$$;

-- Trabalhador: vagas abertas em que ele passa nos critérios.
CREATE OR REPLACE FUNCTION public.vagas_compativeis(p_limite INT DEFAULT 20)
RETURNS TABLE (
    vaga_id UUID,
    funcao TEXT,
    estabelecimento TEXT,
    data_diaria TIMESTAMPTZ,
    duracao_prevista_minutos INT,
    liquido_trabalhador NUMERIC,
    distancia_km NUMERIC,
    pontuacao NUMERIC
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := (SELECT auth.uid());
BEGIN
    IF v_uid IS NULL OR NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = v_uid) THEN
        RAISE EXCEPTION 'Somente trabalhadores veem vagas compatíveis.';
    END IF;

    RETURN QUERY
    SELECT v.id, f.nome_funcao, e.razao_social, v.data_diaria, v.duracao_prevista_minutos,
           pv.liquido_trabalhador, round(c.distancia_metros / 1000, 1), c.pontuacao
      FROM public.vagas v
      JOIN public.trabalhador_funcoes tf ON tf.funcao_id = v.funcao_id AND tf.trabalhador_id = v_uid
      JOIN public.funcoes f ON f.id = v.funcao_id
      JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
      CROSS JOIN LATERAL interno.candidatos_match(v.id, v_uid, FALSE) c
      CROSS JOIN LATERAL public.previa_valores_vaga(v.id) pv
     WHERE v.status = 'aberta'
       AND v.data_diaria > NOW()
     ORDER BY c.pontuacao DESC, v.data_diaria
     LIMIT least(greatest(COALESCE(p_limite, 20), 1), 100);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.sugerir_trabalhadores(UUID, INT) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.convidar_trabalhador(UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.vagas_compativeis(INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sugerir_trabalhadores(UUID, INT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.convidar_trabalhador(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.vagas_compativeis(INT) TO authenticated, service_role;


-- ====================================================================
-- 6. Broadcast da vaga nova e aviso de vaga preenchida (Issue #29)
-- ====================================================================
-- Todos os candidatos online recebem a vaga. A notificação é o gatilho
-- do pop-up no app (Realtime em notificacoes).
CREATE OR REPLACE FUNCTION public.notificar_match_vaga()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_texto TEXT;
BEGIN
    SELECT format('Vaga disponível: %s no %s em %s. Você recebe %s.',
                  f.nome_funcao, e.razao_social, interno.formatar_data(NEW.data_diaria),
                  interno.formatar_reais(pv.liquido_trabalhador))
      INTO v_texto
      FROM public.funcoes f
      CROSS JOIN public.estabelecimentos e
      CROSS JOIN LATERAL public.previa_valores_vaga(NEW.id) pv
     WHERE f.id = NEW.funcao_id AND e.id = NEW.estabelecimento_id;

    INSERT INTO public.notificacoes (trabalhador_id, vaga_id, tipo, mensagem)
    SELECT cm.trabalhador_id, NEW.id, 'vaga_disponivel', v_texto
      FROM interno.candidatos_match(NEW.id) cm;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_notificar_match_vaga ON public.vagas;
CREATE TRIGGER trg_notificar_match_vaga
    AFTER INSERT ON public.vagas
    FOR EACH ROW
    EXECUTE FUNCTION public.notificar_match_vaga();

-- Depois do aceite, quem recebeu a vaga ou um convite e não aceitou é
-- avisado de que ela foi preenchida, e o app fecha o pop-up.
CREATE OR REPLACE FUNCTION public.notificar_vaga_preenchida()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NEW.status_alocacao <> 'confirmado' THEN
        RETURN NEW;
    END IF;

    INSERT INTO public.notificacoes (trabalhador_id, vaga_id, tipo, mensagem)
    SELECT DISTINCT n.trabalhador_id, NEW.vaga_id, 'vaga_preenchida',
           'A vaga que você recebeu já foi preenchida por outro trabalhador.'
      FROM public.notificacoes n
     WHERE n.vaga_id = NEW.vaga_id
       AND n.tipo IN ('vaga_disponivel', 'convite_vaga')
       AND n.trabalhador_id IS NOT NULL
       AND n.trabalhador_id <> NEW.trabalhador_id;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_notificar_vaga_preenchida ON public.diarias_realizadas;
CREATE TRIGGER trg_notificar_vaga_preenchida
    AFTER INSERT ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.notificar_vaga_preenchida();
