-- ONE-TIME, MANUAL correction for projects that ran app builds from BEFORE
-- the Dec-2026 audit fix (commit "push all business dates as UTC").
--
-- Those builds sent local wall-clock times WITHOUT an offset, so Postgres
-- stored e.g. a 19:30 WIB pengajian as 19:30 UTC (= 02:30 WIB next day), and
-- a transaction dated 9 Dec as 9 Dec 00:00 UTC (= 07:00 WIB). This script
-- re-reads every such value as wall-clock time in the mosque's time zone.
--
-- DO NOT put this in supabase/migrations: it must run exactly once, and only
-- on data written by old builds. New projects (e.g. ones onboarded after the
-- fix) must NOT run it.
--
-- How to use (Supabase SQL Editor):
--   1. Upgrade EVERY device to the fixed app version first.
--   2. Set the two values below:
--        tz      - the mosque's time zone: Asia/Jakarta (WIB),
--                  Asia/Makassar (WITA) or Asia/Jayapura (WIT)
--        cutoff  - a moment AFTER all devices were upgraded. Rows last
--                  written before it are treated as written by old builds.
--   3. Run once as-is: it only prints how many rows would change and ends
--      with ROLLBACK. Check the numbers.
--   4. Change the final ROLLBACK to COMMIT and run again.
--
-- Changing a row bumps updated_at (handle_updated_at trigger), so every
-- device pulls the corrected value on its next sync.

BEGIN;

CREATE TEMP TABLE _fix_params ON COMMIT DROP AS
SELECT
  'Asia/Jakarta'::text                     AS tz,      -- <-- set me
  timestamptz '2026-12-31 00:00:00+07'     AS cutoff;  -- <-- set me

-- Preview
SELECT 'transactions' AS tbl, count(*) AS rows_to_fix
  FROM public.transactions, _fix_params WHERE updated_at < cutoff
UNION ALL
SELECT 'qurban_participants', count(*)
  FROM public.qurban_participants, _fix_params WHERE updated_at < cutoff
UNION ALL
SELECT 'qurban_payments', count(*)
  FROM public.qurban_payments, _fix_params WHERE updated_at < cutoff
UNION ALL
SELECT 'activities', count(*)
  FROM public.activities, _fix_params WHERE updated_at < cutoff
UNION ALL
SELECT 'audit_logs', count(*)
  FROM public.audit_logs, _fix_params WHERE created_at < cutoff;

-- (ts AT TIME ZONE 'UTC') recovers the wall-clock value the old build meant;
-- (... AT TIME ZONE tz) re-interprets it in the mosque's zone.
UPDATE public.transactions t
   SET transaction_date = (t.transaction_date AT TIME ZONE 'UTC') AT TIME ZONE p.tz
  FROM _fix_params p
 WHERE t.updated_at < p.cutoff;

UPDATE public.qurban_participants t
   SET start_month = (t.start_month AT TIME ZONE 'UTC') AT TIME ZONE p.tz
  FROM _fix_params p
 WHERE t.updated_at < p.cutoff;

UPDATE public.qurban_payments t
   SET payment_date = (t.payment_date AT TIME ZONE 'UTC') AT TIME ZONE p.tz
  FROM _fix_params p
 WHERE t.updated_at < p.cutoff;

UPDATE public.activities t
   SET activity_date = (t.activity_date AT TIME ZONE 'UTC') AT TIME ZONE p.tz
  FROM _fix_params p
 WHERE t.updated_at < p.cutoff;

UPDATE public.audit_logs t
   SET created_at = (t.created_at AT TIME ZONE 'UTC') AT TIME ZONE p.tz
  FROM _fix_params p
 WHERE t.created_at < p.cutoff;

ROLLBACK;  -- <-- change to COMMIT after checking the preview
