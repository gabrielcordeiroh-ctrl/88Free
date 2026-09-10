-- ===================================================
-- SEED DE DESENVOLVIMENTO - 88FREE
-- ===================================================

-- ===================================================
-- 1. Inserir Usuários de Teste no Auth
-- ===================================================

INSERT INTO auth.users (
    id, 
    instance_id, 
    aud, 
    role, 
    email, 
    encrypted_password, 
    email_confirmed_at, 
    raw_app_meta_data, 
    raw_user_meta_data, 
    created_at, 
    updated_at
)
VALUES 
(
    '11111111-1111-1111-1111-111111111111',
    '00000000-0000-0000-0000-000000000000',
    'authenticated',
    'authenticated',
    'trabalhador@88free.com',
    '$2a$10$abcdefghijklmnopqrstuuuuuuuuuuuuuuuuuuuuuuuuuuuuuu', -- senha fictícia hash
    NOW(),
    '{"provider": "email", "providers": ["email"]}'::jsonb,
    '{"tipo_usuario": "trabalhador", "full_name": "João da Silva", "cpf": "12345678901", "phone": "48999999999"}'::jsonb,
    NOW(),
    NOW()
),
(
    '22222222-2222-2222-2222-222222222222',
    '00000000-0000-0000-0000-000000000000',
    'authenticated',
    'authenticated',
    'contratante@88free.com',
    '$2a$10$abcdefghijklmnopqrstuuuuuuuuuuuuuuuuuuuuuuuuuuuuuu',
    NOW(),
    '{"provider": "email", "providers": ["email"]}'::jsonb,
    '{"tipo_usuario": "contratante", "razao_social": "Padaria Central", "cnpj": "12345678000199", "endereco": "Rua das Flores, 123"}'::jsonb,
    NOW(),
    NOW()
)
ON CONFLICT (id) DO NOTHING;

-- ===================================================
-- 2. Criar Vagas Iniciais de Exemplo para Teste no App
-- ===================================================

DO $$
DECLARE
    v_estab_id UUID;
    v_garcom_id UUID;
    v_cozinheiro_id UUID;
BEGIN
    SELECT id INTO v_estab_id FROM public.estabelecimentos WHERE dono_id = '22222222-2222-2222-2222-222222222222' LIMIT 1;
    SELECT id INTO v_garcom_id FROM public.funcoes WHERE nome_funcao = 'Garçom' LIMIT 1;
    SELECT id INTO v_cozinheiro_id FROM public.funcoes WHERE nome_funcao = 'Cozinheiro' LIMIT 1;

    IF v_estab_id IS NOT NULL THEN
        -- Vaga Normal (daqui a 5 dias)
        INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, status)
        VALUES (v_estab_id, v_garcom_id, NOW() + INTERVAL '5 days', 120.00, 'aberta');

        -- Vaga Urgente (daqui a 12 horas - vai aplicar os 20% automaticamente)
        INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, status)
        VALUES (v_estab_id, v_garcom_id, NOW() + INTERVAL '12 hours', 100.00, 'aberta');

        -- Vaga de Cozinheiro (daqui a 3 dias)
        IF v_cozinheiro_id IS NOT NULL THEN
            INSERT INTO public.vagas (estabelecimento_id, funcao_id, data_diaria, valor_pagamento, status)
            VALUES (v_estab_id, v_cozinheiro_id, NOW() + INTERVAL '3 days', 180.00, 'aberta');
        END IF;
    END IF;
END $$;