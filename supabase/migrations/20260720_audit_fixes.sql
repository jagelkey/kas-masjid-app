-- Fixes from the 2026-12 end-to-end audit. Safe to run repeatedly.

-- 1. Ketua may manage Qurban (UI + qurban_* RLS), and every Qurban payment
--    writes its own income row into public.transactions. The transactions
--    policy only allowed admin/bendahara, so a ketua's payment push failed
--    RLS forever (and its tombstone silently matched 0 rows, orphaning the
--    income on every other device). Allow ketua on Qurban-sourced rows only.
DROP POLICY IF EXISTS "Ketua can modify qurban transactions" ON public.transactions;
CREATE POLICY "Ketua can modify qurban transactions"
ON public.transactions
FOR ALL
TO authenticated
USING (
  source = 'qurban' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'ketua')
)
WITH CHECK (
  source = 'qurban' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'ketua')
);

-- 2. Package names must be unique among LIVE packages only. Deletes are soft
--    (deleted_at), so the old full index made "delete Paket X, recreate
--    Paket X" fail with 23505 on every sync.
DROP INDEX IF EXISTS public.idx_qurban_packages_name_unique;
CREATE UNIQUE INDEX IF NOT EXISTS idx_qurban_packages_name_unique
ON public.qurban_packages(lower(name))
WHERE deleted_at IS NULL;

-- 3. Receipts: the bucket stays public so stored public URLs keep working,
--    but anonymous callers must not be able to LIST every receipt.
DROP POLICY IF EXISTS "Public Access Proofs" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Read Proofs" ON storage.objects;
CREATE POLICY "Authenticated Read Proofs"
ON storage.objects
FOR SELECT
TO authenticated
USING (bucket_id = 'proofs');

-- 4. claim_first_admin(): serialize concurrent claims so two simultaneous
--    registrations can't both pass the EXISTS check.
CREATE OR REPLACE FUNCTION public.claim_first_admin()
RETURNS void AS $$
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('public.claim_first_admin'));

  IF EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin') THEN
    RAISE EXCEPTION 'An admin already exists for this mosque';
  END IF;

  UPDATE public.profiles SET role = 'admin' WHERE id = auth.uid();

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Profile not found for current user';
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

GRANT EXECUTE ON FUNCTION public.claim_first_admin() TO authenticated;

-- 5. Close public self-signup once the mosque has an admin. Every read policy
--    is "any authenticated user", so an open signup let anyone holding the
--    APK's anon key create a viewer account and read all finances and
--    jamaah data. Accounts created by an admin through the admin-users Edge
--    Function carry app_metadata.provisioned_by_admin = true (clients cannot
--    set app_metadata), and the very first signup (mosque registration)
--    happens while no admin exists yet.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin')
     AND COALESCE((new.raw_app_meta_data->>'provisioned_by_admin')::boolean, false) = false
  THEN
    RAISE EXCEPTION 'Pendaftaran publik ditutup: akun baru harus dibuat oleh admin masjid';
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

-- 6. Never allow the last admin to be demoted or deleted: with zero admins,
--    claim_first_admin() would hand the whole mosque to the next caller.
CREATE OR REPLACE FUNCTION public.prevent_last_admin_removal()
RETURNS trigger AS $$
BEGIN
  IF OLD.role = 'admin'
     AND (TG_OP = 'DELETE' OR NEW.role IS DISTINCT FROM 'admin')
     AND NOT EXISTS (
       SELECT 1 FROM public.profiles WHERE role = 'admin' AND id <> OLD.id
     )
  THEN
    RAISE EXCEPTION 'Tidak bisa menghapus atau menurunkan admin terakhir masjid';
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS profiles_prevent_last_admin_removal ON public.profiles;
CREATE TRIGGER profiles_prevent_last_admin_removal
  BEFORE UPDATE OF role OR DELETE ON public.profiles
  FOR EACH ROW EXECUTE PROCEDURE public.prevent_last_admin_removal();

NOTIFY pgrst, 'reload schema';
