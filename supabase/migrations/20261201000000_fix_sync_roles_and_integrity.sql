-- Fixes found in the 2026-12 end-to-end audit.
-- Safe to run repeatedly on an existing Supabase project. Requires the earlier
-- migrations (soft-delete columns in particular).

-- 1. Ketua may record qurban payments in the app, and every payment creates a
--    linked income transaction -- but only admin/bendahara could write to
--    transactions, so a ketua's payments never synced. Grant exactly that:
--    rows whose source is 'qurban'.
DROP POLICY IF EXISTS "Ketua can manage qurban transactions" ON public.transactions;
CREATE POLICY "Ketua can manage qurban transactions" ON public.transactions
FOR ALL USING (
  source = 'qurban' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'ketua')
) WITH CHECK (
  source = 'qurban' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'ketua')
);

-- 2. Two simultaneous registrations could both pass the "no admin yet" check.
--    Serialize the claim.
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

REVOKE EXECUTE ON FUNCTION public.claim_first_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_first_admin() TO authenticated;

-- 3. Packages are soft-deleted, so a deleted package kept its name reserved and
--    re-creating it failed on every sync. Only live rows need unique names.
DROP INDEX IF EXISTS public.idx_qurban_packages_name_unique;
CREATE UNIQUE INDEX IF NOT EXISTS idx_qurban_packages_name_unique
ON public.qurban_packages(lower(name))
WHERE deleted_at IS NULL;

-- 4. Audit entries are uploaded long after they happen when a device is
--    offline. Devices page through them by arrival time, not action time.
ALTER TABLE public.audit_logs
  ADD COLUMN IF NOT EXISTS received_at timestamptz NOT NULL DEFAULT now();

CREATE INDEX IF NOT EXISTS idx_audit_logs_received_at
ON public.audit_logs(received_at, id);

NOTIFY pgrst, 'reload schema';
