-- ====================================================================
-- 88Free: conferência de CPF ou CNPJ antes do cadastro (Issue #18)
-- ====================================================================
-- Um CPF ou CNPJ repetido faz o signUp falhar com a mensagem genérica
-- "Database error saving new user", e o app não lê o cadastro dos outros
-- por causa do RLS. documento_disponivel(documento) diz ao app, antes do
-- signUp, se o documento é inválido, já cadastrado ou disponível. Ela não
-- devolve nenhum dado do cadastro existente.
--
-- O documento aceita pontuação (pontos, traço, barra e espaços). Letras
-- tornam o documento inválido, porque o cadastro guarda só dígitos.
-- ====================================================================


-- Dígito verificador módulo 11 de CPF e CNPJ.
-- Os pesos vão de 2 para a esquerda, a partir do último dígito da base.
-- CPF: pesos sem ciclo (2, 3, 4...). Passar p_peso_maximo = 11.
-- CNPJ: pesos em ciclo de 2 a 9. Passar p_peso_maximo = 9.
CREATE OR REPLACE FUNCTION interno.dv_modulo_11(p_base TEXT, p_peso_maximo INT)
RETURNS INT
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
    SELECT CASE WHEN s % 11 < 2 THEN 0 ELSE 11 - s % 11 END
      FROM (SELECT sum(substr(p_base, i, 1)::INT
                       * (2 + (length(p_base) - i) % (p_peso_maximo - 1)))::INT AS s
              FROM generate_series(1, length(p_base)) AS i) t;
$$;

CREATE OR REPLACE FUNCTION interno.documento_valido(p_digitos TEXT)
RETURNS BOOLEAN
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
    SELECT CASE length(p_digitos)
             WHEN 11 THEN interno.documento_normalizado(p_digitos, 11) IS NOT NULL
                      AND interno.dv_modulo_11(left(p_digitos, 9), 11) = substr(p_digitos, 10, 1)::INT
                      AND interno.dv_modulo_11(left(p_digitos, 10), 11) = substr(p_digitos, 11, 1)::INT
             WHEN 14 THEN interno.documento_normalizado(p_digitos, 14) IS NOT NULL
                      AND interno.dv_modulo_11(left(p_digitos, 12), 9) = substr(p_digitos, 13, 1)::INT
                      AND interno.dv_modulo_11(left(p_digitos, 13), 9) = substr(p_digitos, 14, 1)::INT
             ELSE FALSE
           END;
$$;

REVOKE EXECUTE ON FUNCTION interno.dv_modulo_11(TEXT, INT) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION interno.documento_valido(TEXT) FROM PUBLIC, anon, authenticated;


-- Devolve 'invalido', 'cadastrado' ou 'disponivel'.
-- SECURITY DEFINER para consultar profiles e estabelecimentos sem o RLS.
CREATE OR REPLACE FUNCTION public.documento_disponivel(p_documento TEXT)
RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT CASE
             WHEN COALESCE(p_documento, '') ~ '[^0-9./ -]' OR NOT interno.documento_valido(d) THEN 'invalido'
             WHEN length(d) = 11 AND EXISTS (SELECT 1 FROM public.profiles WHERE cpf = d) THEN 'cadastrado'
             WHEN length(d) = 14 AND EXISTS (SELECT 1 FROM public.estabelecimentos WHERE cnpj = d) THEN 'cadastrado'
             ELSE 'disponivel'
           END
      FROM (SELECT regexp_replace(COALESCE(p_documento, ''), '[^0-9]', '', 'g') AS d) s;
$$;

COMMENT ON FUNCTION public.documento_disponivel(TEXT) IS
    'Estado de um CPF ou CNPJ antes do signUp: invalido, cadastrado ou disponivel. Não devolve dados do cadastro.';

REVOKE EXECUTE ON FUNCTION public.documento_disponivel(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.documento_disponivel(TEXT) TO anon, authenticated, service_role;
