-- audit_logs.created_at is supplied by the CLIENT clock (when the action
-- happened, possibly offline long before upload), so pulling "rows with
-- created_at after my newest" silently skipped logs another device uploaded
-- late. inserted_at is stamped by the server when the row arrives and is the
-- pull cursor from app version with schema v8 on. Safe to run repeatedly.

ALTER TABLE public.audit_logs
  ADD COLUMN IF NOT EXISTS inserted_at timestamptz NOT NULL DEFAULT now();

-- Never trust a client-sent value.
CREATE OR REPLACE FUNCTION public.audit_logs_stamp_inserted_at()
RETURNS trigger AS $$
BEGIN
  NEW.inserted_at := now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = public;

DROP TRIGGER IF EXISTS audit_logs_stamp_inserted_at ON public.audit_logs;
CREATE TRIGGER audit_logs_stamp_inserted_at
  BEFORE INSERT ON public.audit_logs
  FOR EACH ROW EXECUTE PROCEDURE public.audit_logs_stamp_inserted_at();

CREATE INDEX IF NOT EXISTS idx_audit_logs_inserted_at
  ON public.audit_logs(inserted_at, id);

NOTIFY pgrst, 'reload schema';
