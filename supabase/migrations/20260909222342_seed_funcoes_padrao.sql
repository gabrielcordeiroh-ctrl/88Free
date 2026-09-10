-- Inserção das funções padrão definidas para a 88Free
INSERT INTO public.funcoes (nome_funcao) VALUES
    ('Serviços Gerais'),
    ('Garçom'),
    ('Operador de Caixa'),
    ('Repositor')
ON CONFLICT (nome_funcao) DO NOTHING;