-- ====================================================================
-- Teste 07: taxa de intermediação, seguro do turno e match (Issues #36 e #25)
-- ====================================================================
-- Rodar depois de `supabase db reset`:
--   docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < supabase/snippets/teste_07_taxa_seguro_match.sql
-- Tudo roda numa transação desfeita no final (ROLLBACK).
--
-- Posições usadas (Bragança, PA):
--   Padaria Central  -1.0536, -46.7656
--   João             cerca de 1 km ao norte
--   Maria            cerca de 5 km ao norte
-- ====================================================================
BEGIN;

-- Auxiliares de teste ------------------------------------------------
CREATE FUNCTION pg_temp.como(p_usuario UUID) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    RESET ROLE;
    PERFORM set_config('request.jwt.claims',
        CASE WHEN p_usuario IS NULL THEN ''
             ELSE json_build_object('sub', p_usuario, 'role', 'authenticated')::TEXT END, TRUE);
    IF p_usuario IS NOT NULL THEN
        SET LOCAL ROLE authenticated;
    END IF;
END $$;

CREATE FUNCTION pg_temp.confere(p_ok BOOLEAN, p_descricao TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    IF NOT COALESCE(p_ok, FALSE) THEN
        RAISE EXCEPTION 'FALHOU: %', p_descricao;
    END IF;
    RAISE NOTICE 'OK: %', p_descricao;
END $$;

CREATE FUNCTION pg_temp.espera_erro(p_sql TEXT, p_trecho TEXT, p_descricao TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
    v_passou BOOLEAN := FALSE;
BEGIN
    BEGIN
        EXECUTE p_sql;
        v_passou := TRUE;
    EXCEPTION WHEN OTHERS THEN
        IF position(p_trecho IN SQLERRM) = 0 THEN
            RAISE EXCEPTION 'FALHOU: % (erro diferente do esperado: "%")', p_descricao, SQLERRM;
        END IF;
        RAISE NOTICE 'OK: % (bloqueado: %)', p_descricao, SQLERRM;
    END;
    IF v_passou THEN
        RAISE EXCEPTION 'FALHOU: % (o comando não foi bloqueado)', p_descricao;
    END IF;
END $$;
-- --------------------------------------------------------------------

-- Preparação ------------------------------------------------------------
SELECT pg_temp.como(NULL);
SELECT set_config('t.estab', (SELECT id FROM public.estabelecimentos
                               WHERE dono_id = '22222222-2222-2222-2222-222222222222')::TEXT, TRUE);
SELECT set_config('t.garcom', (SELECT id FROM public.funcoes WHERE nome_funcao = 'Garçom')::TEXT, TRUE);
SELECT set_config('t.gerais', (SELECT id FROM public.funcoes WHERE nome_funcao = 'Serviços Gerais')::TEXT, TRUE);
SELECT set_config('t.repositor', (SELECT id FROM public.funcoes WHERE nome_funcao = 'Repositor')::TEXT, TRUE);
-- Dia da vaga do match: daqui a 10 dias, das 10h às 18h de Brasília.
SELECT set_config('t.dia', (interno.data_local(NOW()) + 10)::TEXT, TRUE);

UPDATE public.estabelecimentos
   SET localizacao = extensions.st_setsrid(extensions.st_makepoint(-46.7656, -1.0536), 4326)::extensions.geography
 WHERE id = current_setting('t.estab')::UUID;
UPDATE public.profiles
   SET localizacao = extensions.st_setsrid(extensions.st_makepoint(-46.7656, -1.0446), 4326)::extensions.geography
 WHERE id = '11111111-1111-1111-1111-111111111111';
UPDATE public.profiles
   SET localizacao = extensions.st_setsrid(extensions.st_makepoint(-46.7656, -1.0086), 4326)::extensions.geography
 WHERE id = '33333333-3333-3333-3333-333333333333';


-- ====================================================================
-- Parte 1: taxa de intermediação
-- ====================================================================
SELECT pg_temp.confere((interno.parametros()).taxa_intermediacao_percentual = 0.15,
    'taxa de intermediação padrão é 15%');

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
-- Vaga normal, R$ 100 daqui a 5 dias.
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (current_setting('t.estab')::UUID, current_setting('t.repositor')::UUID, NOW() + INTERVAL '5 days', 100)
    RETURNING id
) SELECT set_config('t.normal', id::TEXT, TRUE) FROM v;
SELECT pg_temp.confere(
    (SELECT taxa_intermediacao = 15 AND taxa_urgencia = 0 AND liquido_trabalhador = 85 AND total_estabelecimento = 100
       FROM public.previa_valores_vaga(current_setting('t.normal')::UUID)),
    'vaga normal de R$ 100: trabalhador recebe 85, estabelecimento paga 100');

-- Vaga urgente, R$ 100 daqui a 1 hora (exemplo do documento de regras).
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (current_setting('t.estab')::UUID, current_setting('t.gerais')::UUID, NOW() + INTERVAL '1 hour', 100)
    RETURNING id
) SELECT set_config('t.urgente', id::TEXT, TRUE) FROM v;
SELECT pg_temp.confere(
    (SELECT taxa_intermediacao = 15 AND taxa_urgencia = 20 AND liquido_trabalhador = 105 AND total_estabelecimento = 120
       FROM public.previa_valores_vaga(current_setting('t.urgente')::UUID)),
    'vaga urgente de R$ 100: trabalhador recebe 85 + 20 = 105, estabelecimento paga 120');

SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, taxa_intermediacao_percentual) VALUES (%L, %L, NOW() + INTERVAL ''6 days'', 100, 0)',
    current_setting('t.estab'), current_setting('t.repositor')),
    'permission denied', 'app não grava o percentual da taxa');

-- O percentual fica gravado na vaga: mudar o parâmetro não altera vagas publicadas.
SELECT pg_temp.como(NULL);
UPDATE public.parametros_plataforma SET taxa_intermediacao_percentual = 0.10;
SELECT pg_temp.confere(
    (SELECT taxa_intermediacao = 15 FROM public.previa_valores_vaga(current_setting('t.normal')::UUID)),
    'vaga publicada mantém 15% depois de mudar o parâmetro');
UPDATE public.parametros_plataforma SET taxa_intermediacao_percentual = 0.15;


-- ====================================================================
-- Parte 2: diária urgente paga e seguro do turno
-- ====================================================================
SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
WITH d AS (
    INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
    VALUES (current_setting('t.urgente')::UUID, '33333333-3333-3333-3333-333333333333')
    RETURNING id
) SELECT set_config('t.diaria', id::TEXT, TRUE) FROM d;

SELECT pg_temp.confere(
    (SELECT status = 'pendente' AND numero_apolice IS NULL
       FROM public.seguros_turno WHERE diaria_id = current_setting('t.diaria')::UUID),
    'aceite cria o seguro do turno pendente');
SELECT pg_temp.espera_erro(format(
    'UPDATE public.seguros_turno SET status = ''cancelado'' WHERE diaria_id = %L', current_setting('t.diaria')),
    'permission denied', 'app não altera o seguro');
SELECT pg_temp.espera_erro('SELECT * FROM public.seguros_para_emitir()',
    'permission denied', 'app não lista os seguros para emissão');

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    NOT EXISTS (SELECT 1 FROM public.seguros_turno WHERE diaria_id = current_setting('t.diaria')::UUID),
    'outro trabalhador não vê o seguro');

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM public.seguros_turno WHERE diaria_id = current_setting('t.diaria')::UUID),
    'ADM do estabelecimento vê o seguro');

-- Integração da seguradora.
SELECT pg_temp.como(NULL);
SELECT set_config('t.seguro', (SELECT seguro_id FROM public.seguros_para_emitir()
                                WHERE diaria_id = current_setting('t.diaria')::UUID)::TEXT, TRUE);
SELECT pg_temp.confere(current_setting('t.seguro') <> '', 'seguros_para_emitir lista o turno sem apólice');
SELECT public.registrar_apolice_seguro(current_setting('t.seguro')::UUID, 'Seguradora Teste', 'AP-0001', 3.50);
SELECT pg_temp.confere(
    (SELECT numero_apolice = 'AP-0001' AND emitido_em IS NOT NULL AND status = 'pendente'
       FROM public.seguros_turno WHERE id = current_setting('t.seguro')::UUID),
    'apólice registrada');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM public.notificacoes WHERE trabalhador_id = '33333333-3333-3333-3333-333333333333'
               AND tipo = 'seguro_emitido'),
    'trabalhadora é avisada da apólice');

-- Ponto digital.
SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT set_config('t.jornada',
    public.registrar_chegada(current_setting('t.diaria')::UUID, -1.0536, -46.7656, FALSE)::TEXT, TRUE);
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT public.confirmar_inicio_jornada(current_setting('t.jornada')::UUID);
SELECT pg_temp.confere(
    (SELECT status = 'em_cobertura' AND inicio_cobertura IS NOT NULL
       FROM public.seguros_turno WHERE id = current_setting('t.seguro')::UUID),
    'confirmação do início abre a cobertura');
SELECT public.encerrar_jornada(current_setting('t.jornada')::UUID);
SELECT pg_temp.confere(
    (SELECT status = 'encerrado' AND fim_cobertura IS NOT NULL
       FROM public.seguros_turno WHERE id = current_setting('t.seguro')::UUID),
    'encerramento da jornada fecha a cobertura');

-- Pagamento.
UPDATE public.diarias_realizadas SET status_alocacao = 'pago' WHERE id = current_setting('t.diaria')::UUID;
SELECT pg_temp.confere(
    (SELECT valor_base = 100 AND taxa_intermediacao = 15 AND taxa_urgencia = 20
            AND total_trabalhador = 105 AND total_estabelecimento = 120 AND receita_plataforma = 15
       FROM public.vw_fechamento_diarias WHERE diaria_id = current_setting('t.diaria')::UUID),
    'fechamento: trabalhador 105, estabelecimento 120, 88Free 15');

SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.confere(public.obter_meu_saldo() = 105, 'saldo da trabalhadora = 85 + 20');
SELECT pg_temp.confere(
    (SELECT valor = 85 FROM public.transacoes_financeiras
      WHERE vaga_id = current_setting('t.urgente')::UUID AND tipo = 'entrada_diaria'),
    'entrada_diaria de 85 (100 menos 15%)');
SELECT pg_temp.confere(
    (SELECT valor = 20 FROM public.transacoes_financeiras
      WHERE vaga_id = current_setting('t.urgente')::UUID AND tipo = 'adicional_urgencia'),
    'adicional_urgencia de 20 repassado');
SELECT pg_temp.confere(
    (SELECT saldo_atual = 105 FROM public.vw_saldos_trabalhadores
      WHERE trabalhador_id = '33333333-3333-3333-3333-333333333333'),
    'vw_saldos_trabalhadores soma o adicional de urgência');

SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(
    (SELECT valor = 15 FROM public.receitas_plataforma
      WHERE diaria_id = current_setting('t.diaria')::UUID AND origem = 'taxa_intermediacao'),
    'receita da 88Free: R$ 15 de intermediação');
SELECT pg_temp.confere(
    NOT EXISTS (SELECT 1 FROM public.receitas_plataforma
                 WHERE diaria_id = current_setting('t.diaria')::UUID AND origem = 'taxa_urgencia'),
    'urgência não vira receita');

-- Apólice obrigatória para iniciar.
UPDATE public.parametros_plataforma SET exigir_apolice_para_inicio = TRUE;
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
WITH d AS (
    INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
    VALUES (current_setting('t.normal')::UUID, '11111111-1111-1111-1111-111111111111')
    RETURNING id
) SELECT set_config('t.diaria2', id::TEXT, TRUE) FROM d;
-- A vaga normal é daqui a 5 dias. Para registrar a chegada, a data é
-- trazida para daqui a 1 hora pelo sistema.
SELECT pg_temp.como(NULL);
UPDATE public.vagas SET data_diaria = NOW() + INTERVAL '1 hour' WHERE id = current_setting('t.normal')::UUID;
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT set_config('t.jornada2',
    public.registrar_chegada(current_setting('t.diaria2')::UUID, -1.0536, -46.7656)::TEXT, TRUE);
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.espera_erro(format(
    'SELECT public.confirmar_inicio_jornada(%L)', current_setting('t.jornada2')),
    'ainda não foi emitido', 'com a exigência ligada, o início sem apólice é recusado');
SELECT pg_temp.confere(
    (SELECT status = 'aguardando_confirmacao' FROM public.jornadas WHERE id = current_setting('t.jornada2')::UUID),
    'jornada continua aguardando confirmação');

-- Cancelamento antes do início cancela o seguro.
UPDATE public.diarias_realizadas SET status_alocacao = 'cancelado' WHERE id = current_setting('t.diaria2')::UUID;
SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(
    (SELECT status = 'cancelado' AND fim_cobertura IS NULL
       FROM public.seguros_turno WHERE diaria_id = current_setting('t.diaria2')::UUID),
    'diária cancelada antes do início cancela o seguro');
SELECT pg_temp.espera_erro(format(
    'SELECT public.registrar_apolice_seguro(%L, ''X'', ''AP-2'')',
    (SELECT id FROM public.seguros_turno WHERE diaria_id = current_setting('t.diaria2')::UUID)),
    'foi cancelada', 'seguro cancelado não recebe apólice');
UPDATE public.parametros_plataforma SET exigir_apolice_para_inicio = FALSE;


-- ====================================================================
-- Parte 3: estado online e match
-- ====================================================================
-- Estado online (Issue #25).
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
UPDATE public.profiles SET online = TRUE WHERE id = '11111111-1111-1111-1111-111111111111';
SELECT pg_temp.confere(
    (SELECT online AND online_atualizado_em IS NOT NULL
       FROM public.profiles WHERE id = '11111111-1111-1111-1111-111111111111'),
    'trabalhador fica online e o banco grava o horário');
UPDATE public.profiles SET online = TRUE WHERE id = '33333333-3333-3333-3333-333333333333';
SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(
    (SELECT NOT online FROM public.profiles WHERE id = '33333333-3333-3333-3333-333333333333'),
    'trabalhador não muda o estado online de outro (RLS)');
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
UPDATE public.profiles SET online = TRUE WHERE id = '33333333-3333-3333-3333-333333333333';
SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(
    (SELECT NOT online FROM public.profiles WHERE id = '33333333-3333-3333-3333-333333333333'),
    'contratante não muda o estado online de trabalhador');
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.espera_erro(
    'UPDATE public.profiles SET online_atualizado_em = NOW() WHERE id = ''11111111-1111-1111-1111-111111111111''',
    'permission denied', 'app não grava o horário do estado online');

-- Perfil técnico.
INSERT INTO public.trabalhador_funcoes (trabalhador_id, funcao_id)
VALUES ('11111111-1111-1111-1111-111111111111', current_setting('t.garcom')::UUID);
SELECT pg_temp.confere(TRUE, 'trabalhador cadastra a própria função');
SELECT pg_temp.espera_erro(format(
    'INSERT INTO public.trabalhador_funcoes (trabalhador_id, funcao_id) VALUES (%L, %L)',
    '33333333-3333-3333-3333-333333333333', current_setting('t.garcom')),
    'row-level security', 'trabalhador não cadastra função de outro');

-- Maria declara garçom, mas está offline.
SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
INSERT INTO public.trabalhador_funcoes (trabalhador_id, funcao_id)
VALUES ('33333333-3333-3333-3333-333333333333', current_setting('t.garcom')::UUID);

-- Publicação da vaga de garçom: broadcast para os online.
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, duracao_prevista_minutos)
    VALUES (current_setting('t.estab')::UUID, current_setting('t.garcom')::UUID,
            (current_setting('t.dia')::DATE + TIME '10:00') AT TIME ZONE 'America/Sao_Paulo', 100, 480)
    RETURNING id
) SELECT set_config('t.match', id::TEXT, TRUE) FROM v;

SELECT pg_temp.confere(
    (SELECT count(*) = 1 FROM public.sugerir_trabalhadores(current_setting('t.match')::UUID)
      WHERE trabalhador_id = '11111111-1111-1111-1111-111111111111' AND distancia_km = 1.0
        AND pontuacao > 0 AND pontuacao <= 100 AND media_nota IS NULL),
    'sugestão traz João, online a 1 km, sem avaliação');
SELECT pg_temp.confere(
    (SELECT count(*) = 1 FROM public.sugerir_trabalhadores(current_setting('t.match')::UUID)),
    'Maria fica fora da lista enquanto está offline');

SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM public.notificacoes
             WHERE vaga_id = current_setting('t.match')::UUID AND tipo = 'vaga_disponivel'
               AND trabalhador_id = '11111111-1111-1111-1111-111111111111'
               AND mensagem LIKE '%R$ 85,00%'),
    'João, online, recebe a vaga nova com o valor líquido');
SELECT pg_temp.espera_erro(format(
    'SELECT * FROM public.sugerir_trabalhadores(%L)', current_setting('t.match')),
    'Somente o estabelecimento', 'trabalhador não vê sugestões');

SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.confere(
    NOT EXISTS (SELECT 1 FROM public.notificacoes
                 WHERE vaga_id = current_setting('t.match')::UUID AND tipo = 'vaga_disponivel'),
    'Maria, offline, não recebe a vaga');
SELECT pg_temp.confere(
    (SELECT count(*) = 1 FROM public.vagas_compativeis()
      WHERE vaga_id = current_setting('t.match')::UUID AND liquido_trabalhador = 85),
    'vagas_compativeis mostra a vaga para Maria mesmo offline');
UPDATE public.profiles SET online = TRUE WHERE id = '33333333-3333-3333-3333-333333333333';

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(
    (SELECT array_agg(trabalhador_id ORDER BY pontuacao DESC) =
            ARRAY['11111111-1111-1111-1111-111111111111', '33333333-3333-3333-3333-333333333333']::UUID[]
       FROM public.sugerir_trabalhadores(current_setting('t.match')::UUID)),
    'online, Maria entra na lista, atrás de João (mais perto)');

-- Raio menor deixa Maria (5 km) de fora.
SELECT pg_temp.como(NULL);
UPDATE public.parametros_plataforma SET raio_match_metros = 2000;
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(
    (SELECT count(*) = 1 FROM public.sugerir_trabalhadores(current_setting('t.match')::UUID)),
    'raio de 2 km deixa só João');
SELECT pg_temp.como(NULL);
UPDATE public.parametros_plataforma SET raio_match_metros = 20000;

-- Vaga de outra função não tem candidatos.
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, duracao_prevista_minutos)
    VALUES (current_setting('t.estab')::UUID, current_setting('t.repositor')::UUID,
            (current_setting('t.dia')::DATE + TIME '10:00') AT TIME ZONE 'America/Sao_Paulo', 100, 480)
    RETURNING id
) SELECT set_config('t.outra', id::TEXT, TRUE) FROM v;
SELECT pg_temp.confere(
    NOT EXISTS (SELECT 1 FROM public.sugerir_trabalhadores(current_setting('t.outra')::UUID)),
    'ninguém declarou a função de repositor');

-- Broadcast e aviso de vaga preenchida: com os dois online, os dois
-- recebem a vaga. Maria aceita e João é avisado.
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (current_setting('t.estab')::UUID, current_setting('t.garcom')::UUID,
            (current_setting('t.dia')::DATE + 4 + TIME '10:00') AT TIME ZONE 'America/Sao_Paulo', 100)
    RETURNING id
) SELECT set_config('t.broadcast', id::TEXT, TRUE) FROM v;
SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(
    (SELECT count(DISTINCT trabalhador_id) = 2 FROM public.notificacoes
      WHERE vaga_id = current_setting('t.broadcast')::UUID AND tipo = 'vaga_disponivel'),
    'vaga nova vai para os dois trabalhadores online');
SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
VALUES (current_setting('t.broadcast')::UUID, '33333333-3333-3333-3333-333333333333');
SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(
    (SELECT array_agg(trabalhador_id) = ARRAY['11111111-1111-1111-1111-111111111111']::UUID[]
       FROM public.notificacoes
      WHERE vaga_id = current_setting('t.broadcast')::UUID AND tipo = 'vaga_preenchida'),
    'só quem não aceitou recebe vaga_preenchida');

-- Anti-CLT: João aceita uma diária no dia seguinte, no mesmo
-- estabelecimento, e sai da lista da vaga do dia anterior.
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (current_setting('t.estab')::UUID, current_setting('t.garcom')::UUID,
            (current_setting('t.dia')::DATE + 1 + TIME '10:00') AT TIME ZONE 'America/Sao_Paulo', 100)
    RETURNING id
) SELECT set_config('t.seguinte', id::TEXT, TRUE) FROM v;
SELECT pg_temp.como('11111111-1111-1111-1111-111111111111');
INSERT INTO public.diarias_realizadas (vaga_id, trabalhador_id)
VALUES (current_setting('t.seguinte')::UUID, '11111111-1111-1111-1111-111111111111');
SELECT pg_temp.confere(
    NOT EXISTS (SELECT 1 FROM public.vagas_compativeis() WHERE vaga_id = current_setting('t.match')::UUID),
    'regra anti-CLT tira a vaga de vagas_compativeis');

SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(
    (SELECT array_agg(trabalhador_id) = ARRAY['33333333-3333-3333-3333-333333333333']::UUID[]
       FROM public.sugerir_trabalhadores(current_setting('t.match')::UUID)),
    'regra anti-CLT tira João das sugestões');

-- Outra diária no mesmo horário, em outro estabelecimento (fora da
-- regra anti-CLT), tira o trabalhador da lista.
SELECT pg_temp.como(NULL);
WITH e AS (
    INSERT INTO public.estabelecimentos (razao_social, cnpj, endereco, localizacao)
    VALUES ('Bar do Teste', '11222333000181', 'Rua de Teste, 1',
            extensions.st_setsrid(extensions.st_makepoint(-46.7656, -1.0536), 4326)::extensions.geography)
    RETURNING id
) SELECT set_config('t.estab2', id::TEXT, TRUE) FROM e;
WITH v AS (
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, duracao_prevista_minutos)
    VALUES (current_setting('t.estab2')::UUID, current_setting('t.garcom')::UUID,
            (current_setting('t.dia')::DATE + 4 + TIME '14:00') AT TIME ZONE 'America/Sao_Paulo', 100, 240)
    RETURNING id
) SELECT set_config('t.choque', id::TEXT, TRUE) FROM v;
SELECT pg_temp.confere(
    NOT EXISTS (SELECT 1 FROM interno.candidatos_match(current_setting('t.choque')::UUID)
                 WHERE trabalhador_id = '33333333-3333-3333-3333-333333333333'),
    'Maria, com diária no mesmo horário em outro estabelecimento, fica fora');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM interno.candidatos_match(current_setting('t.choque')::UUID)
             WHERE trabalhador_id = '11111111-1111-1111-1111-111111111111'),
    'João, livre nesse horário, entra');
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');

-- Convite.
SELECT public.convidar_trabalhador(current_setting('t.match')::UUID, '33333333-3333-3333-3333-333333333333');
SELECT pg_temp.espera_erro(format(
    'SELECT public.convidar_trabalhador(%L, %L)', current_setting('t.match'), '33333333-3333-3333-3333-333333333333'),
    'já foi convidado', 'convite não se repete');
SELECT pg_temp.espera_erro(format(
    'SELECT public.convidar_trabalhador(%L, %L)', current_setting('t.match'), '11111111-1111-1111-1111-111111111111'),
    'não atende aos critérios', 'não convida quem está fora dos critérios');

SELECT pg_temp.como('33333333-3333-3333-3333-333333333333');
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM public.notificacoes
             WHERE vaga_id = current_setting('t.match')::UUID AND tipo = 'convite_vaga'),
    'Maria recebe o convite');
SELECT pg_temp.espera_erro(format(
    'SELECT public.convidar_trabalhador(%L, %L)', current_setting('t.match'), '33333333-3333-3333-3333-333333333333'),
    'Somente o estabelecimento', 'trabalhador não envia convite');

-- Offline sai da lista.
UPDATE public.profiles SET online = FALSE WHERE id = '33333333-3333-3333-3333-333333333333';
SELECT pg_temp.como('22222222-2222-2222-2222-222222222222');
SELECT pg_temp.confere(
    NOT EXISTS (SELECT 1 FROM public.sugerir_trabalhadores(current_setting('t.match')::UUID)),
    'Maria offline sai das sugestões');
SELECT pg_temp.espera_erro('SELECT * FROM public.vagas_compativeis()',
    'Somente trabalhadores', 'contratante não usa vagas_compativeis');

-- Realtime: o pop-up de vaga nova depende de notificacoes na publicação (Issue #45).
SELECT pg_temp.como(NULL);
SELECT pg_temp.confere(
    EXISTS (SELECT 1 FROM pg_publication_tables
             WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'notificacoes'),
    'notificacoes está na publicação supabase_realtime');

ROLLBACK;
