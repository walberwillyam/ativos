-- ==============================================================================
-- CORREÇÃO COMPLETA DE GESTÃO DE USUÁRIOS (Ativos Apoio)
-- Execute este script UMA VEZ no SQL Editor do Supabase (ícone >_ no menu lateral)
-- ==============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 0. Garante colunas extras em public.profiles e limpa imagens base64 do JWT (raw_user_meta_data)
-- Imagens base64 dentro de user_metadata inflam o token JWT (>8KB) e causam "Failed to fetch" nas requisições autenticadas
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS signature TEXT;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS avatar_url TEXT;

UPDATE public.profiles p
SET signature = COALESCE(p.signature, u.raw_user_meta_data->>'tech_signature')
FROM auth.users u
WHERE p.id = u.id AND u.raw_user_meta_data ? 'tech_signature';

UPDATE auth.users
SET raw_user_meta_data = raw_user_meta_data - 'tech_signature'
WHERE raw_user_meta_data ? 'tech_signature';

UPDATE auth.users
SET raw_user_meta_data = raw_user_meta_data - 'avatar_url'
WHERE (raw_user_meta_data->>'avatar_url') LIKE 'data:image%';

-- 1. Remove TODAS as políticas antigas de public.profiles (evita conflitos ou recursão infinita)
DO $$
DECLARE
  pol RECORD;
BEGIN
  FOR pol IN SELECT policyname FROM pg_policies WHERE schemaname = 'public' AND tablename = 'profiles'
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.profiles', pol.policyname);
  END LOOP;
END $$;

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Allow authenticated read all profiles" ON public.profiles
  FOR SELECT TO authenticated
  USING (true);

CREATE POLICY "Allow users update own profile" ON public.profiles
  FOR UPDATE TO authenticated
  USING (id = auth.uid())
  WITH CHECK (id = auth.uid());

CREATE POLICY "Admins can update any profile" ON public.profiles
  FOR UPDATE TO authenticated
  USING (EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin'))
  WITH CHECK (EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin'));

CREATE POLICY "Admins can insert profiles" ON public.profiles
  FOR INSERT TO authenticated
  WITH CHECK (
    id = auth.uid()
    OR EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin')
  );

CREATE POLICY "Admins can delete profiles" ON public.profiles
  FOR DELETE TO authenticated
  USING (EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin'));

-- 2. Sincroniza todos os usuários de auth.users -> public.profiles
INSERT INTO public.profiles (id, email, full_name, role, unit)
SELECT
  u.id,
  u.email,
  COALESCE(u.raw_user_meta_data->>'full_name', split_part(u.email, '@', 1)),
  COALESCE(
    u.raw_user_meta_data->>'role',
    CASE WHEN lower(u.email) LIKE '%walber%' THEN 'admin' ELSE 'employee' END
  ),
  u.raw_user_meta_data->>'unit'
FROM auth.users u
LEFT JOIN public.profiles p ON p.id = u.id
WHERE p.id IS NULL
ON CONFLICT (id) DO NOTHING;

-- Garante que o usuário Walber tenha papel admin em public.profiles
UPDATE public.profiles
SET role = 'admin'
WHERE lower(email) LIKE '%walber%' AND role <> 'admin';

-- 3. Trigger automática para novos usuários em auth.users
CREATE OR REPLACE FUNCTION public.handle_new_user_profile()
RETURNS TRIGGER AS $$
BEGIN
  INSERT INTO public.profiles (id, email, full_name, role, unit)
  VALUES (
    NEW.id,
    NEW.email,
    COALESCE(NEW.raw_user_meta_data->>'full_name', split_part(NEW.email, '@', 1)),
    COALESCE(NEW.raw_user_meta_data->>'role', 'employee'),
    NEW.raw_user_meta_data->>'unit'
  )
  ON CONFLICT (id) DO UPDATE SET
    email = EXCLUDED.email,
    full_name = COALESCE(public.profiles.full_name, EXCLUDED.full_name);
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS on_auth_user_created_profile ON auth.users;
CREATE TRIGGER on_auth_user_created_profile
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_new_user_profile();

-- 4. RPC para criar usuários direto pelo painel (funciona mesmo com signups desativados)
CREATE OR REPLACE FUNCTION public.admin_create_user(
  new_email TEXT,
  new_password TEXT,
  new_full_name TEXT,
  new_role TEXT DEFAULT 'employee',
  new_unit TEXT DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, auth
AS $$
DECLARE
  new_user_id UUID;
  encrypted_pw TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin') THEN
    RAISE EXCEPTION 'Apenas administradores podem cadastrar novos usuários.';
  END IF;

  IF EXISTS (SELECT 1 FROM auth.users WHERE lower(email) = lower(trim(new_email))) THEN
    RAISE EXCEPTION 'Este endereço de e-mail já está cadastrado no sistema.';
  END IF;

  new_user_id := gen_random_uuid();
  encrypted_pw := crypt(new_password, gen_salt('bf'));

  INSERT INTO auth.users (
    instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
    confirmation_token, recovery_token, email_change_token_new, email_change,
    phone_change, phone_change_token, email_change_token_current, reauthentication_token,
    is_sso_user, is_anonymous
  ) VALUES (
    '00000000-0000-0000-0000-000000000000',
    new_user_id, 'authenticated', 'authenticated', lower(trim(new_email)),
    encrypted_pw, now(),
    '{"provider":"email","providers":["email"]}'::jsonb,
    jsonb_build_object('full_name', trim(new_full_name), 'role', new_role, 'unit', new_unit, 'must_change_password', true),
    now(), now(), '', '', '', '', '', '', '', '', false, false
  );

  BEGIN
    INSERT INTO auth.identities (id, user_id, identity_data, provider, provider_id, last_sign_in_at, created_at, updated_at)
    VALUES (gen_random_uuid(), new_user_id, jsonb_build_object('sub', new_user_id::text, 'email', lower(trim(new_email))), 'email', new_user_id::text, now(), now(), now());
  EXCEPTION WHEN OTHERS THEN NULL;
  END;

  INSERT INTO public.profiles (id, email, full_name, role, unit)
  VALUES (new_user_id, lower(trim(new_email)), trim(new_full_name), new_role, new_unit)
  ON CONFLICT (id) DO UPDATE SET full_name = EXCLUDED.full_name, role = EXCLUDED.role, unit = EXCLUDED.unit;

  RETURN jsonb_build_object('id', new_user_id, 'email', lower(trim(new_email)), 'full_name', trim(new_full_name));
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_create_user(TEXT, TEXT, TEXT, TEXT, TEXT) TO authenticated;

-- 5. RPC para excluir usuários pelo painel
CREATE OR REPLACE FUNCTION public.delete_user_by_admin(target_user_id UUID)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin') THEN
    RAISE EXCEPTION 'Apenas administradores podem excluir usuários.';
  END IF;
  IF target_user_id = auth.uid() THEN
    RAISE EXCEPTION 'Você não pode excluir sua própria conta.';
  END IF;

  IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'audit_schedules') THEN
    UPDATE public.audit_schedules SET created_by = NULL WHERE created_by = target_user_id;
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'audit_progress') THEN
    UPDATE public.audit_progress SET scanned_by = NULL WHERE scanned_by = target_user_id;
  END IF;

  DELETE FROM public.profiles WHERE id = target_user_id;
  DELETE FROM auth.users WHERE id = target_user_id;
  RETURN true;
END;
$$;

GRANT EXECUTE ON FUNCTION public.delete_user_by_admin(UUID) TO authenticated;

-- 6. RPC para listar todos os perfis sem risco de bloqueio por RLS
CREATE OR REPLACE FUNCTION public.admin_list_profiles()
RETURNS SETOF public.profiles
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT * FROM public.profiles ORDER BY created_at DESC;
$$;

GRANT EXECUTE ON FUNCTION public.admin_list_profiles() TO authenticated;
