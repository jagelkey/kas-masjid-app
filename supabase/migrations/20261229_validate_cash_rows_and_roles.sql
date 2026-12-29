-- 20261229: close four gaps where the API accepted what the app refuses.
--   1. Cash rows with a zero/negative/NaN amount or an unknown type.
--   2. Profiles with a role that does not exist.
--   3. A ketua writing an EXPENSE by labelling it source = 'qurban'.
--   4. A ketua changing their own role (to bendahara, for cash access).
--
-- NOT VALID skips rows that already exist, so this applies cleanly to a live
-- project. It still checks every later insert AND update, which is why
-- tombstones are exempt: a bad row that is already there can still be deleted.
--
-- Safe to run repeatedly.

-- Sanity check before applying (should return 0 rows on a healthy project):
--   SELECT * FROM public.transactions WHERE deleted_at IS NULL
--     AND (amount <= 0 OR amount >= 'Infinity'::numeric
--          OR type NOT IN ('income', 'expense'));
--   SELECT id, email, role FROM public.profiles
--     WHERE role NOT IN ('admin', 'ketua', 'bendahara', 'sekretaris', 'viewer');

-- numeric sorts NaN above Infinity, so "< Infinity" rejects both.
ALTER TABLE public.transactions
  DROP CONSTRAINT IF EXISTS transactions_amount_positive;
ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_amount_positive
  CHECK ((amount > 0 AND amount < 'Infinity'::numeric)
         OR deleted_at IS NOT NULL) NOT VALID;

ALTER TABLE public.transactions
  DROP CONSTRAINT IF EXISTS transactions_type_known;
ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_type_known
  CHECK (type IN ('income', 'expense') OR deleted_at IS NOT NULL) NOT VALID;

ALTER TABLE public.profiles
  DROP CONSTRAINT IF EXISTS profiles_role_known;
ALTER TABLE public.profiles
  ADD CONSTRAINT profiles_role_known
  CHECK (role IN ('admin', 'ketua', 'bendahara', 'sekretaris', 'viewer'))
  NOT VALID;

-- A ketua only needs the cash rows that Qurban payments create, and those are
-- always income.
DROP POLICY IF EXISTS "Ketua can modify qurban transactions" ON public.transactions;
CREATE POLICY "Ketua can modify qurban transactions"
ON public.transactions
FOR ALL
TO authenticated
USING (
  source = 'qurban' AND type = 'income' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'ketua')
)
WITH CHECK (
  source = 'qurban' AND type = 'income' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'ketua')
);

-- A ketua manages other accounts. Their own row is left to "Users can update
-- own profile", which keeps the role as it is. The admin-users Edge Function
-- bypasses RLS and enforces the same rule itself.
DROP POLICY IF EXISTS "Ketua can update non-admin profiles" ON public.profiles;
CREATE POLICY "Ketua can update non-admin profiles" ON public.profiles FOR UPDATE USING (
  EXISTS (SELECT 1 FROM public.profiles caller WHERE caller.id = auth.uid() AND caller.role = 'ketua')
  AND id <> auth.uid()
  AND role <> 'admin'
) WITH CHECK (
  EXISTS (SELECT 1 FROM public.profiles caller WHERE caller.id = auth.uid() AND caller.role = 'ketua')
  AND id <> auth.uid()
  AND role <> 'admin'
);

NOTIFY pgrst, 'reload schema';
