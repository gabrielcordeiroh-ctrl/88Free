-- ====================================================================
-- 88Free: seguro de acidentes pessoais durante o turno (Issue #36)
-- ====================================================================
-- Regra do documento de alinhamento do MVP: cada turno trabalhado tem
-- cobertura de seguro contra acidentes pessoais.
--
-- Ciclo de um registro de seguros_turno:
--   pendente       criado no aceite da vaga. A seguradora ainda pode
--                  emitir a apólice (registrar_apolice_seguro)
--   em_cobertura   início da jornada confirmado pelo ADM
--   encerrado      jornada encerrada, ou diária cancelada pelo suporte
--                  depois do início
--   cancelado      diária cancelada antes do início
--
-- A integração com a seguradora roda fora do banco, como as de clima e
-- pagamento: um job da service_role lê seguros_para_emitir(), pede a
-- apólice e grava o resultado com registrar_apolice_seguro().
--
-- Parâmetro exigir_apolice_para_inicio: com TRUE, o ADM só confirma o
-- início da jornada se a apólice do turno já foi emitida. Fica FALSE
-- até a seguradora ser contratada, para não travar os testes do MVP.
--
-- Em aberto: quem paga o prêmio (estabelecimento, trabalhador ou 88Free).
-- valor_premio só registra o valor informado pela seguradora e não entra
-- no fechamento da diária.
-- ====================================================================


-- ====================================================================
-- 1. Estrutura
-- ====================================================================
ALTER TABLE public.parametros_plataforma
    ADD COLUMN IF NOT EXISTS exigir_apolice_para_inicio BOOLEAN NOT NULL DEFAULT FALSE;

CREATE TABLE IF NOT EXISTS public.seguros_turno (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    diaria_id UUID NOT NULL UNIQUE REFERENCES public.diarias_realizadas (id) ON DELETE CASCADE,
    trabalhador_id UUID NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
    status public.status_seguro_turno NOT NULL DEFAULT 'pendente',
    seguradora TEXT,
    numero_apolice TEXT,
    valor_premio NUMERIC(10, 2) CHECK (valor_premio >= 0),
    emitido_em TIMESTAMPTZ,
    inicio_cobertura TIMESTAMPTZ,
    fim_cobertura TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT seguros_turno_apolice_coerente
        CHECK ((numero_apolice IS NULL) = (emitido_em IS NULL)),
    CONSTRAINT seguros_turno_inicio_coerente
        CHECK (status NOT IN ('em_cobertura', 'encerrado') OR inicio_cobertura IS NOT NULL),
    CONSTRAINT seguros_turno_fim_coerente
        CHECK ((status = 'encerrado') = (fim_cobertura IS NOT NULL)),
    CONSTRAINT seguros_turno_fim_apos_inicio
        CHECK (fim_cobertura IS NULL OR fim_cobertura >= inicio_cobertura)
);
CREATE INDEX IF NOT EXISTS idx_seguros_turno_trabalhador ON public.seguros_turno (trabalhador_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_seguros_turno_sem_apolice ON public.seguros_turno (created_at)
    WHERE numero_apolice IS NULL AND status IN ('pendente', 'em_cobertura');

-- Leitura pelo trabalhador e pelo ADM da diária. Escrita só pelo banco.
ALTER TABLE public.seguros_turno ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Participantes veem o seguro do turno" ON public.seguros_turno;
CREATE POLICY "Participantes veem o seguro do turno"
ON public.seguros_turno FOR SELECT TO authenticated
USING (interno.participa_da_diaria(diaria_id));

GRANT SELECT ON public.seguros_turno TO anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.seguros_turno FROM anon, authenticated;
GRANT ALL ON public.seguros_turno TO service_role;


-- ====================================================================
-- 2. Seguro acompanha a diária
-- ====================================================================
CREATE OR REPLACE FUNCTION public.sincronizar_seguro_diaria()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO public.seguros_turno (diaria_id, trabalhador_id)
        VALUES (NEW.id, NEW.trabalhador_id)
        ON CONFLICT (diaria_id) DO NOTHING;

    ELSIF NEW.status_alocacao = 'cancelado' AND OLD.status_alocacao <> 'cancelado' THEN
        UPDATE public.seguros_turno
           SET status = CASE WHEN status = 'em_cobertura' THEN 'encerrado' ELSE 'cancelado' END::public.status_seguro_turno,
               fim_cobertura = CASE WHEN status = 'em_cobertura' THEN NOW() END,
               updated_at = NOW()
         WHERE diaria_id = NEW.id
           AND status IN ('pendente', 'em_cobertura');
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sincronizar_seguro_diaria ON public.diarias_realizadas;
CREATE TRIGGER trg_sincronizar_seguro_diaria
    AFTER INSERT OR UPDATE OF status_alocacao ON public.diarias_realizadas
    FOR EACH ROW
    EXECUTE FUNCTION public.sincronizar_seguro_diaria();


-- ====================================================================
-- 3. Cobertura acompanha a jornada
-- ====================================================================
-- Início confirmado: a cobertura começa no horário da confirmação.
-- Jornada encerrada: a cobertura termina no horário do encerramento.
-- Com exigir_apolice_para_inicio, a confirmação sem apólice é recusada
-- (o erro desfaz o UPDATE da jornada em confirmar_inicio_jornada).
CREATE OR REPLACE FUNCTION public.sincronizar_seguro_jornada()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF OLD.inicio_confirmado_em IS NULL AND NEW.inicio_confirmado_em IS NOT NULL THEN
        IF (interno.parametros()).exigir_apolice_para_inicio
           AND NOT EXISTS (SELECT 1 FROM public.seguros_turno s
                            WHERE s.diaria_id = NEW.diaria_id AND s.numero_apolice IS NOT NULL) THEN
            RAISE EXCEPTION 'O seguro de acidentes deste turno ainda não foi emitido. Aguarde a emissão para confirmar o início.';
        END IF;

        UPDATE public.seguros_turno
           SET status = 'em_cobertura', inicio_cobertura = NEW.inicio_confirmado_em, updated_at = NOW()
         WHERE diaria_id = NEW.diaria_id AND status = 'pendente';
    END IF;

    IF NEW.status = 'encerrada' AND OLD.status <> 'encerrada' THEN
        UPDATE public.seguros_turno
           SET status = 'encerrado', fim_cobertura = NEW.fim_em, updated_at = NOW()
         WHERE diaria_id = NEW.diaria_id AND status = 'em_cobertura';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sincronizar_seguro_jornada ON public.jornadas;
CREATE TRIGGER trg_sincronizar_seguro_jornada
    AFTER UPDATE ON public.jornadas
    FOR EACH ROW
    EXECUTE FUNCTION public.sincronizar_seguro_jornada();


-- ====================================================================
-- 4. Integração com a seguradora (service_role)
-- ====================================================================
-- Turnos sem apólice, com os dados que a seguradora costuma pedir.
CREATE OR REPLACE FUNCTION public.seguros_para_emitir()
RETURNS TABLE (
    seguro_id UUID,
    diaria_id UUID,
    status public.status_seguro_turno,
    trabalhador_id UUID,
    nome_completo TEXT,
    cpf TEXT,
    inicio_previsto TIMESTAMPTZ,
    fim_previsto TIMESTAMPTZ,
    funcao TEXT,
    estabelecimento TEXT,
    cnpj TEXT,
    endereco TEXT
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT s.id, s.diaria_id, s.status, p.id, p.full_name, p.cpf,
           v.data_diaria, v.data_diaria + make_interval(mins => v.duracao_prevista_minutos),
           f.nome_funcao, e.razao_social, e.cnpj, e.endereco
      FROM public.seguros_turno s
      JOIN public.diarias_realizadas dr ON dr.id = s.diaria_id
      JOIN public.profiles p ON p.id = s.trabalhador_id
      JOIN public.vagas v ON v.id = dr.vaga_id
      JOIN public.funcoes f ON f.id = v.funcao_id
      JOIN public.estabelecimentos e ON e.id = v.estabelecimento_id
     WHERE s.numero_apolice IS NULL
       AND s.status IN ('pendente', 'em_cobertura')
     ORDER BY v.data_diaria;
$$;

CREATE OR REPLACE FUNCTION public.registrar_apolice_seguro(
    p_seguro_id UUID,
    p_seguradora TEXT,
    p_numero_apolice TEXT,
    p_valor_premio NUMERIC DEFAULT NULL
)
RETURNS public.seguros_turno
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    s public.seguros_turno;
    v_data TIMESTAMPTZ;
BEGIN
    IF NULLIF(btrim(p_seguradora), '') IS NULL OR NULLIF(btrim(p_numero_apolice), '') IS NULL THEN
        RAISE EXCEPTION 'Informe a seguradora e o número da apólice.';
    END IF;

    SELECT * INTO s FROM public.seguros_turno WHERE id = p_seguro_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Seguro do turno não encontrado.';
    END IF;
    IF s.status = 'cancelado' THEN
        RAISE EXCEPTION 'A diária deste seguro foi cancelada.';
    END IF;

    UPDATE public.seguros_turno
       SET seguradora = btrim(p_seguradora),
           numero_apolice = btrim(p_numero_apolice),
           valor_premio = p_valor_premio,
           emitido_em = COALESCE(emitido_em, NOW()),
           updated_at = NOW()
     WHERE id = p_seguro_id
    RETURNING * INTO s;

    SELECT v.data_diaria INTO v_data
      FROM public.diarias_realizadas dr JOIN public.vagas v ON v.id = dr.vaga_id
     WHERE dr.id = s.diaria_id;

    PERFORM interno.notificar(s.trabalhador_id, NULL, NULL, 'seguro_emitido',
        format('Seu turno de %s tem seguro de acidentes pessoais (%s, apólice %s).',
               interno.formatar_data(v_data), s.seguradora, s.numero_apolice));

    RETURN s;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.seguros_para_emitir() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.registrar_apolice_seguro(UUID, TEXT, TEXT, NUMERIC) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.seguros_para_emitir() TO service_role;
GRANT EXECUTE ON FUNCTION public.registrar_apolice_seguro(UUID, TEXT, TEXT, NUMERIC) TO service_role;


-- ====================================================================
-- 5. Diárias já existentes
-- ====================================================================
-- Diárias ativas ganham o registro de seguro. Diárias pagas ou
-- canceladas ficam sem registro, porque o turno já passou.
INSERT INTO public.seguros_turno (diaria_id, trabalhador_id, status, inicio_cobertura)
SELECT dr.id, dr.trabalhador_id,
       CASE WHEN dr.status_alocacao = 'em_andamento' THEN 'em_cobertura' ELSE 'pendente' END::public.status_seguro_turno,
       j.inicio_confirmado_em
  FROM public.diarias_realizadas dr
  LEFT JOIN public.jornadas j ON j.diaria_id = dr.id
 WHERE dr.status_alocacao IN ('confirmado', 'em_andamento')
ON CONFLICT (diaria_id) DO NOTHING;
