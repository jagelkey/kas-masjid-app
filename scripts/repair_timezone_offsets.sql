-- ONE-TIME, MANUAL data repair. Read all of this before running anything.
--
-- App builds up to 1.0.4 uploaded local wall-clock times without a timezone, so
-- Postgres stored them as if they were UTC. A 19:30 WIB activity is stored as
-- 19:30+00 and shows as 02:30 the next day on a device that downloads it.
-- Newer builds upload real UTC instants.
--
-- This script re-reads the stored wall-clock value in the mosque's timezone.
--
-- WHEN to run: once, after every device has synced its queue with the old build
-- and BEFORE any device writes with the new build. Running it twice, or on rows
-- written by the new build, shifts them in the other direction.
--
-- HOW: take a backup first. Set the timezone ('Asia/Jakarta' = WIB,
-- 'Asia/Makassar' = WITA, 'Asia/Jayapura' = WIT) and the cutoff (the moment you
-- started rolling out the new build). Run step 1, check the preview, then run
-- step 2. The updated_at triggers make devices re-download the corrected rows.

-- Step 1: preview.
WITH settings AS (
  SELECT 'Asia/Jakarta'::text AS tz, '2026-12-01 00:00:00+07'::timestamptz AS cutoff
)
SELECT 'activities' AS table_name, a.id, a.activity_date AS stored,
       (a.activity_date AT TIME ZONE 'UTC') AT TIME ZONE s.tz AS corrected
FROM public.activities a, settings s
WHERE a.created_at < s.cutoff
ORDER BY a.activity_date DESC
LIMIT 20;

-- Step 2: apply (remove the comment markers).
-- BEGIN;
-- CREATE TEMP TABLE repair ON COMMIT DROP AS
--   SELECT 'Asia/Jakarta'::text AS tz, '2026-12-01 00:00:00+07'::timestamptz AS cutoff;
--
-- UPDATE public.transactions t
--    SET transaction_date = (t.transaction_date AT TIME ZONE 'UTC') AT TIME ZONE r.tz
--   FROM repair r WHERE t.created_at < r.cutoff;
--
-- UPDATE public.activities a
--    SET activity_date = (a.activity_date AT TIME ZONE 'UTC') AT TIME ZONE r.tz
--   FROM repair r WHERE a.created_at < r.cutoff;
--
-- UPDATE public.qurban_participants p
--    SET start_month = (p.start_month AT TIME ZONE 'UTC') AT TIME ZONE r.tz
--   FROM repair r WHERE p.created_at < r.cutoff;
--
-- UPDATE public.qurban_payments q
--    SET payment_date = (q.payment_date AT TIME ZONE 'UTC') AT TIME ZONE r.tz
--   FROM repair r WHERE q.created_at < r.cutoff;
--
-- -- Audit rows carry the client's clock in created_at.
-- UPDATE public.audit_logs l
--    SET created_at = (l.created_at AT TIME ZONE 'UTC') AT TIME ZONE r.tz
--   FROM repair r WHERE l.created_at < r.cutoff;
-- COMMIT;
