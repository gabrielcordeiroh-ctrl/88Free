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