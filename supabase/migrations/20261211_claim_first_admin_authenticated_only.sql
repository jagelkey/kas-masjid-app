-- 20261211: claim_first_admin() is only meant for a signed-in user who just
-- registered the mosque. PostgreSQL grants EXECUTE to PUBLIC by default, so
-- the anon role (the key inside every APK) could call it too. It fails today
-- (auth.uid() is NULL, so no profile row matches), but it should not be
-- reachable at all. Ported from the parallel audit (PR #3).
-- Idempotent.

REVOKE EXECUTE ON FUNCTION public.claim_first_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_first_admin() TO authenticated;
