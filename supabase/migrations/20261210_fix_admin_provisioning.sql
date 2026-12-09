-- 20261210: fix admin user creation broken by 20260720.
--
-- 20260720 made handle_new_user() reject every signup after an admin exists
-- unless raw_app_meta_data.provisioned_by_admin = true. But Supabase Auth's
-- admin createUser INSERTs the auth.users row with only the default
-- app_metadata ({provider, providers}) and writes the custom app_metadata in
-- a later UPDATE of the same transaction. The AFTER INSERT trigger therefore
-- never sees the flag, and every "Tambah Pengguna" failed with
-- "Database error creating new user".
--
-- Instead, the admin-users Edge Function (service role) records the e-mail in
-- user_provisioning right before createUser; the trigger consumes that entry.
-- anon/authenticated have no grants and no policies on this table, so a
-- public signUp() can never create an entry for itself.
-- Idempotent.

CREATE TABLE IF NOT EXISTS public.user_provisioning (
  email text PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.user_provisioning ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.user_provisioning FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.user_provisioning TO service_role;

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin') THEN
    -- Consume the one-shot permit written by the admin-users function.
    DELETE FROM public.user_provisioning
     WHERE email = lower(new.email)
       AND created_at > now() - interval '15 minutes';
    IF NOT FOUND
       AND COALESCE((new.raw_app_meta_data->>'provisioned_by_admin')::boolean, false) = false
    THEN
      RAISE EXCEPTION 'Pendaftaran publik ditutup: akun baru harus dibuat oleh admin masjid';
    END IF;
  END IF;

  INSERT INTO public.profiles (id, email, full_name, username, role)
  VALUES (
    new.id,
    new.email,
    COALESCE(new.raw_user_meta_data->>'full_name', ''),
    COALESCE(new.raw_user_meta_data->>'username', ''),
    'viewer'
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN new;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Two admins demoting each other at the same instant could both pass the
-- "another admin exists" check and leave zero admins (which reopens
-- claim_first_admin). Serialize with the same lock claim_first_admin uses.
CREATE OR REPLACE FUNCTION public.prevent_last_admin_removal()
RETURNS trigger AS $$
BEGIN
  IF OLD.role = 'admin'
     AND (TG_OP = 'DELETE' OR NEW.role IS DISTINCT FROM 'admin')
  THEN
    PERFORM pg_advisory_xact_lock(hashtext('public.claim_first_admin'));
    IF NOT EXISTS (
      SELECT 1 FROM public.profiles WHERE role = 'admin' AND id <> OLD.id
    ) THEN
      RAISE EXCEPTION 'Tidak bisa menghapus atau menurunkan admin terakhir masjid';
    END IF;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

NOTIFY pgrst, 'reload schema';
