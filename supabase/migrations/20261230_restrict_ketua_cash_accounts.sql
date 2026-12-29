-- 20261230: a ketua has no cash access, so they may not manage the accounts
-- that do. Otherwise they could create a bendahara (or set a new password on
-- one) and sign in as them.
--
-- A ketua keeps managing ketua, sekretaris and viewer accounts. They can no
-- longer modify an admin or bendahara, nor give anyone either role. The
-- admin-users Edge Function enforces the same rule for create, update and
-- delete, which bypass RLS: deploy it together with this file.
--
-- Safe to run repeatedly.

DROP POLICY IF EXISTS "Ketua can update non-admin profiles" ON public.profiles;
DROP POLICY IF EXISTS "Ketua can update profiles without cash access" ON public.profiles;
CREATE POLICY "Ketua can update profiles without cash access" ON public.profiles FOR UPDATE USING (
  EXISTS (SELECT 1 FROM public.profiles caller WHERE caller.id = auth.uid() AND caller.role = 'ketua')
  AND id <> auth.uid()
  AND role NOT IN ('admin', 'bendahara')
) WITH CHECK (
  EXISTS (SELECT 1 FROM public.profiles caller WHERE caller.id = auth.uid() AND caller.role = 'ketua')
  AND id <> auth.uid()
  AND role NOT IN ('admin', 'bendahara')
);

NOTIFY pgrst, 'reload schema';
