-- ====================================================================
-- 88Free: seed de desenvolvimento
-- ====================================================================
-- Roda só no ambiente local, em `supabase db reset` (config.toml,
-- [db.seed]). Não é aplicada por `supabase db push`.
--
-- Usuários (senha de todos: senha123):
--   11111111-...  trabalhador@88free.com    João da Silva (trabalhador)
--   33333333-...  trabalhadora@88free.com   Maria Souza (trabalhadora)
--   22222222-...  contratante@88free.com    Padaria Central (contratante)
-- ====================================================================

-- ====================================================================
-- 1. Usuários no Auth
-- ====================================================================
-- O handle_new_user cria o perfil ou o estabelecimento a partir do
-- raw_user_meta_data. Os campos de token vazios ('') evitam erro de login
-- no GoTrue.
INSERT INTO auth.users (
    id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
    confirmation_token, recovery_token, email_change_token_new, email_change
)
VALUES
(
    '11111111-1111-1111-1111-111111111111', '00000000-0000-0000-0000-000000000000',
    'authenticated', 'authenticated', 'trabalhador@88free.com',
    extensions.crypt('senha123', extensions.gen_salt('bf')), NOW(),
    '{"provider": "email", "providers": ["email"]}'::jsonb,
    '{"tipo_usuario": "trabalhador", "full_name": "João da Silva", "cpf": "123.456.789-01", "phone": "(48) 99999-9999"}'::jsonb,
    NOW(), NOW(), '', '', '', ''
),
(
    '33333333-3333-3333-3333-333333333333', '00000000-0000-0000-0000-000000000000',
    'authenticated', 'authenticated', 'trabalhadora@88free.com',
    extensions.crypt('senha123', extensions.gen_salt('bf')), NOW(),
    '{"provider": "email", "providers": ["email"]}'::jsonb,
    '{"tipo_usuario": "trabalhador", "full_name": "Maria Souza", "cpf": "98765432100", "phone": "48988887777"}'::jsonb,
    NOW(), NOW(), '', '', '', ''
),
(
    '22222222-2222-2222-2222-222222222222', '00000000-0000-0000-0000-000000000000',
    'authenticated', 'authenticated', 'contratante@88free.com',
    extensions.crypt('senha123', extensions.gen_salt('bf')), NOW(),
    '{"provider": "email", "providers": ["email"]}'::jsonb,
    '{"tipo_usuario": "contratante", "razao_social": "Padaria Central", "cnpj": "12.345.678/0001-99", "endereco": "Rua das Flores, 123"}'::jsonb,
    NOW(), NOW(), '', '', '', ''
)
ON CONFLICT (id) DO NOTHING;

INSERT INTO auth.identities (id, user_id, provider_id, provider, identity_data, last_sign_in_at, created_at, updated_at)
SELECT gen_random_uuid(), u.id, u.id::text, 'email',
       jsonb_build_object('sub', u.id::text, 'email', u.email, 'email_verified', true),
       NOW(), NOW(), NOW()
  FROM auth.users u
 WHERE u.id IN ('11111111-1111-1111-1111-111111111111',
                '22222222-2222-2222-2222-222222222222',
                '33333333-3333-3333-3333-333333333333')
ON CONFLICT DO NOTHING;


-- ====================================================================
-- 2. Vagas de exemplo
-- ====================================================================
DO $$
DECLARE
    v_estab_id UUID;
    v_garcom_id UUID;
    v_caixa_id UUID;
BEGIN
    SELECT id INTO v_estab_id FROM public.estabelecimentos
     WHERE dono_id = '22222222-2222-2222-2222-222222222222' LIMIT 1;
    SELECT id INTO v_garcom_id FROM public.funcoes WHERE nome_funcao = 'Garçom';
    SELECT id INTO v_caixa_id FROM public.funcoes WHERE nome_funcao = 'Operador de Caixa';

    IF v_estab_id IS NULL THEN
        RAISE EXCEPTION 'Seed: estabelecimento do contratante não foi criado.';
    END IF;

    -- Vaga normal, daqui a 5 dias. Sem taxa de urgência.
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (v_estab_id, v_garcom_id, NOW() + INTERVAL '5 days', 120.00);

    -- Vaga urgente, daqui a 12 horas. taxa_urgencia = R$ 20,00 (20% de 100).
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento)
    VALUES (v_estab_id, v_garcom_id, NOW() + INTERVAL '12 hours', 100.00);

    -- Vaga com clima ruim na solicitação, daqui a 3 dias.
    -- adicional_clima = R$ 27,00 (15% de 180), pago pelo estabelecimento.
    INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, clima_na_solicitacao)
    VALUES (v_estab_id, v_caixa_id, NOW() + INTERVAL '3 days', 180.00, 'ruim');
END $$;


-- ====================================================================
-- 3. Catálogo de uniformes
-- ====================================================================
-- Em produção o catálogo é mantido pela equipe da 88Free.
INSERT INTO public.produtos_uniforme (nome, descricao, preco, tamanhos) VALUES
    ('Camiseta 88Free', 'Camiseta preta com logo 88Free', 49.90, ARRAY['P', 'M', 'G', 'GG']),
    ('Avental 88Free', 'Avental de cintura com logo 88Free', 39.90, ARRAY['U'])
ON CONFLICT (nome) DO NOTHING;
