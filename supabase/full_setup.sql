-- =====================================================================
-- supabase/full_setup.sql — GENERATED, DO NOT EDIT BY HAND.
-- Concatenation of every supabase/migrations/*.sql in filename order.
-- Each migration is idempotent, so this is safe on a NEW project and on
-- an EXISTING one (it never rolls back later security fixes).
-- Regenerate: node scripts/build_full_setup.mjs
-- =====================================================================


-- ---------------------------------------------------------------------
-- 20260601000000_init.sql
-- ---------------------------------------------------------------------

-- Supabase Full Setup Script
-- Run this in the Supabase SQL Editor to set up the entire backend for a new project/account.

-- 1. Enable UUID extension
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- 2. Create Tables

-- PROFILES (Users)
CREATE TABLE IF NOT EXISTS public.profiles (
  id uuid references auth.users on delete cascade not null primary key,
  email text,
  username text,
  full_name text,
  role text default 'viewer', -- 'admin', 'ketua', 'bendahara', 'sekretaris', 'viewer'
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- TRANSACTIONS
CREATE TABLE IF NOT EXISTS public.transactions (
  id uuid default uuid_generate_v4() primary key,
  type text not null, -- 'income', 'expense'
  amount numeric not null,
  category text not null,
  description text,
  transaction_date timestamptz not null,
  proof_url text[], -- Array of URLs
  source text not null default 'manual',
  source_ref text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- ACTIVITIES
CREATE TABLE IF NOT EXISTS public.activities (
  id uuid default uuid_generate_v4() primary key,
  title text not null,
  description text,
  type text not null,
  activity_date timestamptz not null,
  pic_name text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- MOSQUE PROFILES
CREATE TABLE IF NOT EXISTS public.mosque_profiles (
  id uuid default uuid_generate_v4() primary key,
  name text not null,
  address text,
  logo_url text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- AUDIT LOGS
CREATE TABLE IF NOT EXISTS public.audit_logs (
  id uuid default uuid_generate_v4() primary key,
  user_id text, -- Changed from uuid to text to support offline/local user IDs (e.g. 'system', 'offline_user')
  action text not null,
  table_name text,
  record_id text,
  description text,
  created_at timestamptz default now(),
  -- Server-stamped, unforgeable. user_id above is the app's (spoofable) guess at
  -- the actor; created_by is who actually uploaded the row (auth.uid()), enforced
  -- by the INSERT policy below. Trust created_by for audit integrity.
  created_by uuid default auth.uid()
);

-- QURBAN PACKAGES
CREATE TABLE IF NOT EXISTS public.qurban_packages (
  id uuid default uuid_generate_v4() primary key,
  name text not null,
  monthly_amount numeric not null,
  is_active boolean not null default true,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- QURBAN PARTICIPANTS
CREATE TABLE IF NOT EXISTS public.qurban_participants (
  id uuid default uuid_generate_v4() primary key,
  name text not null,
  phone text,
  address text,
  notes text,
  start_month timestamptz not null,
  monthly_amount numeric not null,
  total_months integer not null default 10,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- QURBAN PAYMENTS
CREATE TABLE IF NOT EXISTS public.qurban_payments (
  id uuid default uuid_generate_v4() primary key,
  participant_id uuid references public.qurban_participants(id) on delete cascade not null,
  transaction_id uuid references public.transactions(id) on delete set null,
  amount numeric not null,
  payment_date timestamptz not null,
  note text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

ALTER TABLE public.transactions
ADD COLUMN IF NOT EXISTS source text not null default 'manual';

ALTER TABLE public.transactions
ADD COLUMN IF NOT EXISTS source_ref text;

-- 3. Enable Row Level Security (RLS)
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.activities ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mosque_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.qurban_packages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.qurban_participants ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.qurban_payments ENABLE ROW LEVEL SECURITY;

-- 3b. Data API grants
-- Supabase projects created with the newer secure default require explicit grants
-- before tables in public are visible to PostgREST/supabase-flutter. RLS policies
-- below still decide which rows/actions are allowed.
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

REVOKE ALL ON TABLE
  public.profiles,
  public.transactions,
  public.activities,
  public.audit_logs,
  public.qurban_packages,
  public.qurban_participants,
  public.qurban_payments
FROM anon;

GRANT SELECT ON TABLE public.mosque_profiles TO anon;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
  public.profiles,
  public.transactions,
  public.activities,
  public.mosque_profiles,
  public.audit_logs,
  public.qurban_packages,
  public.qurban_participants,
  public.qurban_payments
TO authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
  public.profiles,
  public.transactions,
  public.activities,
  public.mosque_profiles,
  public.audit_logs,
  public.qurban_packages,
  public.qurban_participants,
  public.qurban_payments
TO service_role;

-- 4. Triggers & Functions

-- Function to handle new user creation (Auth -> Public Profile)
-- SECURITY: role is intentionally NEVER read from client-supplied signup
-- metadata -- every new account starts as 'viewer'. Elevated roles are
-- granted afterwards by an existing admin, or via claim_first_admin() for
-- the very first mosque admin. Trusting raw_user_meta_data->>'role' here
-- previously let anyone sign up requesting role=admin directly.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger AS $$
BEGIN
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

-- One-time, atomic "become the first admin" claim used by the mosque
-- registration screen. Succeeds only if no admin exists yet anywhere in
-- this project, so it can never be used to create a second admin account.
CREATE OR REPLACE FUNCTION public.claim_first_admin()
RETURNS void AS $$
BEGIN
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

-- Public, side-effect-free check so the registration screen can show a
-- friendly "already registered" message before the user fills the form,
-- without needing SELECT access to public.profiles itself (anon has none).
CREATE OR REPLACE FUNCTION public.mosque_admin_exists()
RETURNS boolean AS $$
  SELECT EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin');
$$ LANGUAGE sql SECURITY DEFINER SET search_path = public STABLE;

GRANT EXECUTE ON FUNCTION public.mosque_admin_exists() TO anon, authenticated;

-- Trigger for new user
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE PROCEDURE public.handle_new_user();

-- Function to update 'updated_at' column automatically
CREATE OR REPLACE FUNCTION public.handle_updated_at()
RETURNS trigger AS $$
BEGIN
  new.updated_at = now();
  RETURN new;
END;
$$ LANGUAGE plpgsql;

-- Triggers for updated_at
DROP TRIGGER IF EXISTS on_profiles_updated ON public.profiles;
CREATE TRIGGER on_profiles_updated BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS on_transactions_updated ON public.transactions;
CREATE TRIGGER on_transactions_updated BEFORE UPDATE ON public.transactions
  FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS on_activities_updated ON public.activities;
CREATE TRIGGER on_activities_updated BEFORE UPDATE ON public.activities
  FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS on_mosque_profiles_updated ON public.mosque_profiles;
CREATE TRIGGER on_mosque_profiles_updated BEFORE UPDATE ON public.mosque_profiles
  FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS on_qurban_packages_updated ON public.qurban_packages;
CREATE TRIGGER on_qurban_packages_updated BEFORE UPDATE ON public.qurban_packages
  FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS on_qurban_participants_updated ON public.qurban_participants;
CREATE TRIGGER on_qurban_participants_updated BEFORE UPDATE ON public.qurban_participants
  FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS on_qurban_payments_updated ON public.qurban_payments;
CREATE TRIGGER on_qurban_payments_updated BEFORE UPDATE ON public.qurban_payments
  FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

-- 5. RLS Policies

-- PROFILES
-- Read access for authenticated users
DROP POLICY IF EXISTS "Read access for authenticated users" ON public.profiles;
CREATE POLICY "Read access for authenticated users" ON public.profiles FOR SELECT USING (auth.role() = 'authenticated');

-- Users can update their own profile, but never their own `role` column
-- (WITH CHECK pins role to its current value; without this, USING alone
-- only restricts which row can change, not which columns).
DROP POLICY IF EXISTS "Users can update own profile" ON public.profiles;
CREATE POLICY "Users can update own profile" ON public.profiles FOR UPDATE USING (auth.uid() = id)
WITH CHECK (
  auth.uid() = id
  AND role = (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid())
);

-- Admins and Ketua can update any profile (User Management)
DROP POLICY IF EXISTS "Admins and Ketua can update any profile" ON public.profiles;
CREATE POLICY "Admins and Ketua can update any profile" ON public.profiles FOR UPDATE USING (
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua'))
) WITH CHECK (
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua'))
);

-- TRANSACTIONS
DROP POLICY IF EXISTS "Enable all access for authenticated users" ON public.transactions;

-- Read: Authenticated (Everyone can view)
DROP POLICY IF EXISTS "Authenticated can read transactions" ON public.transactions;
CREATE POLICY "Authenticated can read transactions" ON public.transactions FOR SELECT USING (auth.role() = 'authenticated');

-- Modify: Admin and Bendahara only
DROP POLICY IF EXISTS "Admin and Bendahara can modify transactions" ON public.transactions;
CREATE POLICY "Admin and Bendahara can modify transactions" ON public.transactions FOR ALL USING (
  auth.role() = 'authenticated' AND 
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'bendahara'))
) WITH CHECK (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'bendahara'))
);

-- ACTIVITIES
DROP POLICY IF EXISTS "Enable all access for authenticated users" ON public.activities;

-- Read: Authenticated (Everyone can view)
DROP POLICY IF EXISTS "Authenticated can read activities" ON public.activities;
CREATE POLICY "Authenticated can read activities" ON public.activities FOR SELECT USING (auth.role() = 'authenticated');

-- Modify: Admin and Sekretaris only
DROP POLICY IF EXISTS "Admin and Sekretaris can modify activities" ON public.activities;
CREATE POLICY "Admin and Sekretaris can modify activities" ON public.activities FOR ALL USING (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'sekretaris'))
) WITH CHECK (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'sekretaris'))
);

-- MOSQUE PROFILES
DROP POLICY IF EXISTS "Enable all access for authenticated users" ON public.mosque_profiles;

-- Read: Public (Everyone can view, even without login) - Required for login page check
DROP POLICY IF EXISTS "Public can read mosque profile" ON public.mosque_profiles;
CREATE POLICY "Public can read mosque profile" ON public.mosque_profiles FOR SELECT USING (true);

-- Update: Admin and Ketua only (Settings access)
DROP POLICY IF EXISTS "Admin and Ketua can update mosque profile" ON public.mosque_profiles;
CREATE POLICY "Admin and Ketua can update mosque profile" ON public.mosque_profiles FOR UPDATE USING (
  auth.role() = 'authenticated' AND 
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua'))
);

DROP POLICY IF EXISTS "Admin and Ketua can insert mosque profile" ON public.mosque_profiles;
CREATE POLICY "Admin and Ketua can insert mosque profile" ON public.mosque_profiles FOR INSERT WITH CHECK (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua'))
);

-- AUDIT LOGS
DROP POLICY IF EXISTS "Allow authenticated select audit_logs" ON public.audit_logs;
DROP POLICY IF EXISTS "Allow authenticated insert audit_logs" ON public.audit_logs;

-- Read: Admin and Ketua only
DROP POLICY IF EXISTS "Admin and Ketua can read logs" ON public.audit_logs;
CREATE POLICY "Admin and Ketua can read logs" ON public.audit_logs FOR SELECT USING (
  auth.role() = 'authenticated' AND 
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua'))
);

-- Insert: authenticated users can insert logs, but created_by must equal the
-- caller (auth.uid()). The client never sends created_by, so the column default
-- stamps it automatically and this check passes; an attempt to forge it as
-- someone else is rejected. Trust created_by, not the free-form user_id.
DROP POLICY IF EXISTS "Authenticated can insert logs" ON public.audit_logs;
CREATE POLICY "Authenticated can insert logs" ON public.audit_logs FOR INSERT WITH CHECK (auth.role() = 'authenticated' AND created_by = auth.uid());

-- QURBAN
DROP POLICY IF EXISTS "Authenticated can read qurban packages" ON public.qurban_packages;
CREATE POLICY "Authenticated can read qurban packages" ON public.qurban_packages FOR SELECT USING (auth.role() = 'authenticated');

DROP POLICY IF EXISTS "Admin Ketua Bendahara can modify qurban packages" ON public.qurban_packages;
CREATE POLICY "Admin Ketua Bendahara can modify qurban packages" ON public.qurban_packages FOR ALL USING (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
) WITH CHECK (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
);

DROP POLICY IF EXISTS "Authenticated can read qurban participants" ON public.qurban_participants;
CREATE POLICY "Authenticated can read qurban participants" ON public.qurban_participants FOR SELECT USING (auth.role() = 'authenticated');

DROP POLICY IF EXISTS "Admin Ketua Bendahara can modify qurban participants" ON public.qurban_participants;
CREATE POLICY "Admin Ketua Bendahara can modify qurban participants" ON public.qurban_participants FOR ALL USING (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
) WITH CHECK (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
);

DROP POLICY IF EXISTS "Authenticated can read qurban payments" ON public.qurban_payments;
CREATE POLICY "Authenticated can read qurban payments" ON public.qurban_payments FOR SELECT USING (auth.role() = 'authenticated');

DROP POLICY IF EXISTS "Admin Ketua Bendahara can modify qurban payments" ON public.qurban_payments;
CREATE POLICY "Admin Ketua Bendahara can modify qurban payments" ON public.qurban_payments FOR ALL USING (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
) WITH CHECK (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
);

-- 6. Storage Buckets Setup (Optional - Best effort via SQL)
-- Note: Usually done via UI, but this SQL attempts to create them if supported.

insert into storage.buckets (id, name, public)
values ('proofs', 'proofs', true)
on conflict (id) do nothing;

insert into storage.buckets (id, name, public)
values ('logos', 'logos', true)
on conflict (id) do nothing;

-- Storage Policies

-- Proofs
DROP POLICY IF EXISTS "Public Access Proofs" ON storage.objects;
create policy "Public Access Proofs"
  on storage.objects for select
  using ( bucket_id = 'proofs' );

DROP POLICY IF EXISTS "Authenticated Upload Proofs" ON storage.objects;
DROP POLICY IF EXISTS "Auth Upload Proofs" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Upload Own Proofs" ON storage.objects;
create policy "Authenticated Upload Own Proofs"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'proofs'
    and auth.role() = 'authenticated'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

DROP POLICY IF EXISTS "Authenticated Update Proofs" ON storage.objects;
DROP POLICY IF EXISTS "Auth Update Proofs" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Update Own Proofs" ON storage.objects;
create policy "Authenticated Update Own Proofs"
  on storage.objects for update
  to authenticated
  using (
    bucket_id = 'proofs'
    and auth.role() = 'authenticated'
    and (storage.foldername(name))[1] = auth.uid()::text
  )
  with check (
    bucket_id = 'proofs'
    and auth.role() = 'authenticated'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

DROP POLICY IF EXISTS "Authenticated Delete Own Proofs" ON storage.objects;
create policy "Authenticated Delete Own Proofs"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'proofs'
    and auth.role() = 'authenticated'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

-- Logos
DROP POLICY IF EXISTS "Public Access Logos" ON storage.objects;
create policy "Public Access Logos"
  on storage.objects for select
  using ( bucket_id = 'logos' );

DROP POLICY IF EXISTS "Authenticated Upload Logos" ON storage.objects;
DROP POLICY IF EXISTS "Auth Upload Logos" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Upload Own Logos" ON storage.objects;
create policy "Authenticated Upload Own Logos"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'logos'
    and auth.role() = 'authenticated'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

DROP POLICY IF EXISTS "Authenticated Update Logos" ON storage.objects;
DROP POLICY IF EXISTS "Auth Update Logos" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Update Own Logos" ON storage.objects;
create policy "Authenticated Update Own Logos"
  on storage.objects for update
  to authenticated
  using (
    bucket_id = 'logos'
    and auth.role() = 'authenticated'
    and (storage.foldername(name))[1] = auth.uid()::text
  )
  with check (
    bucket_id = 'logos'
    and auth.role() = 'authenticated'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

DROP POLICY IF EXISTS "Authenticated Delete Own Logos" ON storage.objects;
create policy "Authenticated Delete Own Logos"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'logos'
    and auth.role() = 'authenticated'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

-- 7. Indexes & Constraints
CREATE UNIQUE INDEX IF NOT EXISTS idx_profiles_email_unique
ON public.profiles(lower(email))
WHERE email IS NOT NULL AND email <> '';

CREATE UNIQUE INDEX IF NOT EXISTS idx_profiles_username_unique
ON public.profiles(lower(username))
WHERE username IS NOT NULL AND username <> '';

CREATE INDEX IF NOT EXISTS idx_transactions_updated_at
ON public.transactions(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_transactions_source
ON public.transactions(source, source_ref);

CREATE INDEX IF NOT EXISTS idx_activities_updated_at
ON public.activities(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_audit_logs_created_at
ON public.audit_logs(created_at DESC);

CREATE UNIQUE INDEX IF NOT EXISTS idx_qurban_packages_name_unique
ON public.qurban_packages(lower(name));

CREATE INDEX IF NOT EXISTS idx_qurban_packages_updated_at
ON public.qurban_packages(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_qurban_participants_updated_at
ON public.qurban_participants(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_qurban_payments_participant_id
ON public.qurban_payments(participant_id);

CREATE INDEX IF NOT EXISTS idx_qurban_payments_updated_at
ON public.qurban_payments(updated_at DESC);

INSERT INTO public.qurban_packages (id, name, monthly_amount, is_active)
VALUES
  ('00000000-0000-4000-8000-000000250000', 'Paket Qurban 250K', 250000, true),
  ('00000000-0000-4000-8000-000000275000', 'Paket Qurban 275K', 275000, true)
-- DO NOTHING: re-running setup must not overwrite packages the mosque edited.
ON CONFLICT (id) DO NOTHING;

-- 8. Amount/duration sanity CHECK constraints -- previously only enforced
-- in the Flutter UI, so any other writer (bulk import, a direct API call,
-- a future admin tool) could still store 0/negative amounts. NOT VALID
-- skips validating pre-existing rows (safe to run against a live project
-- that may already have data), while still enforcing the check on every
-- future insert/update; run VALIDATE CONSTRAINT separately once you've
-- confirmed existing data is clean.
ALTER TABLE public.qurban_packages
  DROP CONSTRAINT IF EXISTS qurban_packages_monthly_amount_positive;
ALTER TABLE public.qurban_packages
  ADD CONSTRAINT qurban_packages_monthly_amount_positive
  CHECK (monthly_amount > 0) NOT VALID;

ALTER TABLE public.qurban_participants
  DROP CONSTRAINT IF EXISTS qurban_participants_monthly_amount_positive;
ALTER TABLE public.qurban_participants
  ADD CONSTRAINT qurban_participants_monthly_amount_positive
  CHECK (monthly_amount > 0) NOT VALID;

ALTER TABLE public.qurban_participants
  DROP CONSTRAINT IF EXISTS qurban_participants_total_months_positive;
ALTER TABLE public.qurban_participants
  ADD CONSTRAINT qurban_participants_total_months_positive
  CHECK (total_months > 0) NOT VALID;

ALTER TABLE public.qurban_payments
  DROP CONSTRAINT IF EXISTS qurban_payments_amount_positive;
ALTER TABLE public.qurban_payments
  ADD CONSTRAINT qurban_payments_amount_positive
  CHECK (amount > 0) NOT VALID;


-- ---------------------------------------------------------------------
-- 20260604_add_qurban_module.sql
-- ---------------------------------------------------------------------

-- Add Qurban module tables and transaction source metadata.
-- Safe to run multiple times on an existing Supabase project.

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

ALTER TABLE public.transactions
ADD COLUMN IF NOT EXISTS source text not null default 'manual';

ALTER TABLE public.transactions
ADD COLUMN IF NOT EXISTS source_ref text;

CREATE TABLE IF NOT EXISTS public.qurban_packages (
  id uuid default uuid_generate_v4() primary key,
  name text not null,
  monthly_amount numeric not null,
  is_active boolean not null default true,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

CREATE TABLE IF NOT EXISTS public.qurban_participants (
  id uuid default uuid_generate_v4() primary key,
  name text not null,
  phone text,
  address text,
  notes text,
  start_month timestamptz not null,
  monthly_amount numeric not null,
  total_months integer not null default 10,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

CREATE TABLE IF NOT EXISTS public.qurban_payments (
  id uuid default uuid_generate_v4() primary key,
  participant_id uuid references public.qurban_participants(id) on delete cascade not null,
  transaction_id uuid references public.transactions(id) on delete set null,
  amount numeric not null,
  payment_date timestamptz not null,
  note text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

ALTER TABLE public.qurban_packages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.qurban_participants ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.qurban_payments ENABLE ROW LEVEL SECURITY;

GRANT USAGE ON SCHEMA public TO authenticated, service_role;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
  public.transactions,
  public.qurban_packages,
  public.qurban_participants,
  public.qurban_payments
TO authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
  public.transactions,
  public.qurban_packages,
  public.qurban_participants,
  public.qurban_payments
TO service_role;

DROP TRIGGER IF EXISTS on_qurban_packages_updated ON public.qurban_packages;
CREATE TRIGGER on_qurban_packages_updated BEFORE UPDATE ON public.qurban_packages
  FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS on_qurban_participants_updated ON public.qurban_participants;
CREATE TRIGGER on_qurban_participants_updated BEFORE UPDATE ON public.qurban_participants
  FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP TRIGGER IF EXISTS on_qurban_payments_updated ON public.qurban_payments;
CREATE TRIGGER on_qurban_payments_updated BEFORE UPDATE ON public.qurban_payments
  FOR EACH ROW EXECUTE PROCEDURE public.handle_updated_at();

DROP POLICY IF EXISTS "Authenticated can read qurban packages" ON public.qurban_packages;
CREATE POLICY "Authenticated can read qurban packages" ON public.qurban_packages FOR SELECT USING (auth.role() = 'authenticated');

DROP POLICY IF EXISTS "Admin Ketua Bendahara can modify qurban packages" ON public.qurban_packages;
CREATE POLICY "Admin Ketua Bendahara can modify qurban packages" ON public.qurban_packages FOR ALL USING (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
) WITH CHECK (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
);

DROP POLICY IF EXISTS "Authenticated can read qurban participants" ON public.qurban_participants;
CREATE POLICY "Authenticated can read qurban participants" ON public.qurban_participants FOR SELECT USING (auth.role() = 'authenticated');

DROP POLICY IF EXISTS "Admin Ketua Bendahara can modify qurban participants" ON public.qurban_participants;
CREATE POLICY "Admin Ketua Bendahara can modify qurban participants" ON public.qurban_participants FOR ALL USING (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
) WITH CHECK (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
);

DROP POLICY IF EXISTS "Authenticated can read qurban payments" ON public.qurban_payments;
CREATE POLICY "Authenticated can read qurban payments" ON public.qurban_payments FOR SELECT USING (auth.role() = 'authenticated');

DROP POLICY IF EXISTS "Admin Ketua Bendahara can modify qurban payments" ON public.qurban_payments;
CREATE POLICY "Admin Ketua Bendahara can modify qurban payments" ON public.qurban_payments FOR ALL USING (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
) WITH CHECK (
  auth.role() = 'authenticated' AND
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua', 'bendahara'))
);

CREATE INDEX IF NOT EXISTS idx_transactions_source
ON public.transactions(source, source_ref);

CREATE UNIQUE INDEX IF NOT EXISTS idx_qurban_packages_name_unique
ON public.qurban_packages(lower(name));

CREATE INDEX IF NOT EXISTS idx_qurban_packages_updated_at
ON public.qurban_packages(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_qurban_participants_updated_at
ON public.qurban_participants(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_qurban_payments_participant_id
ON public.qurban_payments(participant_id);

CREATE INDEX IF NOT EXISTS idx_qurban_payments_updated_at
ON public.qurban_payments(updated_at DESC);

INSERT INTO public.qurban_packages (id, name, monthly_amount, is_active)
VALUES
  ('00000000-0000-4000-8000-000000250000', 'Paket Qurban 250K', 250000, true),
  ('00000000-0000-4000-8000-000000275000', 'Paket Qurban 275K', 275000, true)
-- DO NOTHING: re-running setup must not overwrite packages the mosque edited.
ON CONFLICT (id) DO NOTHING;


-- ---------------------------------------------------------------------
-- 20260605_repair_data_api_grants_and_policies.sql
-- ---------------------------------------------------------------------

-- Repair Data API exposure and remove legacy over-broad policies.
-- Safe to run repeatedly on existing Supabase projects.

GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

REVOKE ALL ON TABLE
  public.profiles,
  public.transactions,
  public.activities,
  public.audit_logs,
  public.qurban_packages,
  public.qurban_participants,
  public.qurban_payments
FROM anon;

GRANT SELECT ON TABLE public.mosque_profiles TO anon;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
  public.profiles,
  public.transactions,
  public.activities,
  public.mosque_profiles,
  public.audit_logs,
  public.qurban_packages,
  public.qurban_participants,
  public.qurban_payments
TO authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
  public.profiles,
  public.transactions,
  public.activities,
  public.mosque_profiles,
  public.audit_logs,
  public.qurban_packages,
  public.qurban_participants,
  public.qurban_payments
TO service_role;

DROP POLICY IF EXISTS "Enable all access for authenticated users" ON public.transactions;
DROP POLICY IF EXISTS "Enable all access for authenticated users" ON public.activities;
DROP POLICY IF EXISTS "Enable all access for authenticated users" ON public.mosque_profiles;
DROP POLICY IF EXISTS "Allow authenticated select audit_logs" ON public.audit_logs;
DROP POLICY IF EXISTS "Allow authenticated insert audit_logs" ON public.audit_logs;

DROP POLICY IF EXISTS "Admin and Bendahara can modify transactions" ON public.transactions;
CREATE POLICY "Admin and Bendahara can modify transactions"
ON public.transactions
FOR ALL
USING (
  auth.role() = 'authenticated' AND
  EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND role IN ('admin', 'bendahara')
  )
)
WITH CHECK (
  auth.role() = 'authenticated' AND
  EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND role IN ('admin', 'bendahara')
  )
);

DROP POLICY IF EXISTS "Admin and Sekretaris can modify activities" ON public.activities;
CREATE POLICY "Admin and Sekretaris can modify activities"
ON public.activities
FOR ALL
USING (
  auth.role() = 'authenticated' AND
  EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND role IN ('admin', 'sekretaris')
  )
)
WITH CHECK (
  auth.role() = 'authenticated' AND
  EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND role IN ('admin', 'sekretaris')
  )
);

DROP POLICY IF EXISTS "Authenticated Upload Proofs" ON storage.objects;
DROP POLICY IF EXISTS "Auth Upload Proofs" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Upload Own Proofs" ON storage.objects;
CREATE POLICY "Authenticated Upload Own Proofs"
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'proofs'
  AND auth.role() = 'authenticated'
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "Authenticated Update Proofs" ON storage.objects;
DROP POLICY IF EXISTS "Auth Update Proofs" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Update Own Proofs" ON storage.objects;
CREATE POLICY "Authenticated Update Own Proofs"
ON storage.objects
FOR UPDATE
TO authenticated
USING (
  bucket_id = 'proofs'
  AND auth.role() = 'authenticated'
  AND (storage.foldername(name))[1] = auth.uid()::text
)
WITH CHECK (
  bucket_id = 'proofs'
  AND auth.role() = 'authenticated'
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "Authenticated Delete Own Proofs" ON storage.objects;
CREATE POLICY "Authenticated Delete Own Proofs"
ON storage.objects
FOR DELETE
TO authenticated
USING (
  bucket_id = 'proofs'
  AND auth.role() = 'authenticated'
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "Authenticated Upload Logos" ON storage.objects;
DROP POLICY IF EXISTS "Auth Upload Logos" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Upload Own Logos" ON storage.objects;
CREATE POLICY "Authenticated Upload Own Logos"
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'logos'
  AND auth.role() = 'authenticated'
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "Authenticated Update Logos" ON storage.objects;
DROP POLICY IF EXISTS "Auth Update Logos" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Update Own Logos" ON storage.objects;
CREATE POLICY "Authenticated Update Own Logos"
ON storage.objects
FOR UPDATE
TO authenticated
USING (
  bucket_id = 'logos'
  AND auth.role() = 'authenticated'
  AND (storage.foldername(name))[1] = auth.uid()::text
)
WITH CHECK (
  bucket_id = 'logos'
  AND auth.role() = 'authenticated'
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "Authenticated Delete Own Logos" ON storage.objects;
CREATE POLICY "Authenticated Delete Own Logos"
ON storage.objects
FOR DELETE
TO authenticated
USING (
  bucket_id = 'logos'
  AND auth.role() = 'authenticated'
  AND (storage.foldername(name))[1] = auth.uid()::text
);

NOTIFY pgrst, 'reload schema';


-- ---------------------------------------------------------------------
-- 20260708_fix_role_escalation_and_admin_claim.sql
-- ---------------------------------------------------------------------

-- Closes two privilege-escalation paths found in a production-readiness audit:
-- 1. public.profiles.role could be self-updated by ANY authenticated user,
--    because "Users can update own profile" had no WITH CHECK restricting
--    which columns may change -- only which row. A viewer could call
--    supabase.from('profiles').update({'role':'admin'}).eq('id', myId)
--    directly and successfully grant themselves admin.
-- 2. handle_new_user() trusted the client-supplied `role` in signup
--    metadata, so anyone could sign up requesting role=admin directly with
--    no exploit needed at all.
--
-- Safe to run repeatedly on an existing Supabase project.

-- 1. Lock down profile self-update so `role` can never change through it.
DROP POLICY IF EXISTS "Users can update own profile" ON public.profiles;
CREATE POLICY "Users can update own profile" ON public.profiles FOR UPDATE USING (auth.uid() = id)
WITH CHECK (
  auth.uid() = id
  AND role = (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid())
);

-- 2. Make the admin/ketua "update any profile" policy's WITH CHECK explicit
--    instead of relying on the USING-doubles-as-WITH-CHECK fallback.
DROP POLICY IF EXISTS "Admins and Ketua can update any profile" ON public.profiles;
CREATE POLICY "Admins and Ketua can update any profile" ON public.profiles FOR UPDATE USING (
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua'))
) WITH CHECK (
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('admin', 'ketua'))
);

-- 3. Never trust client-supplied role at signup; new accounts always start
--    as 'viewer'. Elevated roles are granted afterwards by an existing admin
--    (via the admin-users Edge Function) or via claim_first_admin() below.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger AS $$
BEGIN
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

-- 4. One-time, atomic "become the first admin" claim used by the mosque
--    registration screen. Succeeds only if no admin exists yet anywhere in
--    this project, so it can never be used to create a second admin.
CREATE OR REPLACE FUNCTION public.claim_first_admin()
RETURNS void AS $$
BEGIN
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

-- 5. Public, side-effect-free check so the registration screen can show a
--    friendly "already registered" message before the user fills the form,
--    without needing SELECT access to public.profiles itself (anon has none).
CREATE OR REPLACE FUNCTION public.mosque_admin_exists()
RETURNS boolean AS $$
  SELECT EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin');
$$ LANGUAGE sql SECURITY DEFINER SET search_path = public STABLE;

GRANT EXECUTE ON FUNCTION public.mosque_admin_exists() TO anon, authenticated;

NOTIFY pgrst, 'reload schema';


-- ---------------------------------------------------------------------
-- 20260709_add_qurban_amount_check_constraints.sql
-- ---------------------------------------------------------------------

-- Adds DB-level sanity CHECK constraints for Qurban amounts/durations.
-- Previously only enforced in the Flutter UI, so any other writer (bulk
-- import, a direct API call, a future admin tool) could still store
-- 0/negative amounts uncontested.
--
-- NOT VALID skips validating pre-existing rows, so this is safe to run
-- against a live project that may already have data -- it still enforces
-- the check on every future insert/update. Once you've confirmed existing
-- data is clean (e.g. via the SELECT checks below), you can tighten it
-- with: ALTER TABLE ... VALIDATE CONSTRAINT <name>;
--
-- Safe to run repeatedly.

-- Sanity check before applying (should return 0 rows on a healthy project):
--   SELECT * FROM public.qurban_packages WHERE monthly_amount <= 0;
--   SELECT * FROM public.qurban_participants WHERE monthly_amount <= 0 OR total_months <= 0;
--   SELECT * FROM public.qurban_payments WHERE amount <= 0;

ALTER TABLE public.qurban_packages
  DROP CONSTRAINT IF EXISTS qurban_packages_monthly_amount_positive;
ALTER TABLE public.qurban_packages
  ADD CONSTRAINT qurban_packages_monthly_amount_positive
  CHECK (monthly_amount > 0) NOT VALID;

ALTER TABLE public.qurban_participants
  DROP CONSTRAINT IF EXISTS qurban_participants_monthly_amount_positive;
ALTER TABLE public.qurban_participants
  ADD CONSTRAINT qurban_participants_monthly_amount_positive
  CHECK (monthly_amount > 0) NOT VALID;

ALTER TABLE public.qurban_participants
  DROP CONSTRAINT IF EXISTS qurban_participants_total_months_positive;
ALTER TABLE public.qurban_participants
  ADD CONSTRAINT qurban_participants_total_months_positive
  CHECK (total_months > 0) NOT VALID;

ALTER TABLE public.qurban_payments
  DROP CONSTRAINT IF EXISTS qurban_payments_amount_positive;
ALTER TABLE public.qurban_payments
  ADD CONSTRAINT qurban_payments_amount_positive
  CHECK (amount > 0) NOT VALID;

NOTIFY pgrst, 'reload schema';


-- ---------------------------------------------------------------------
-- 20260711_audit_log_created_by.sql
-- ---------------------------------------------------------------------

-- Audit-log actor forgery fix.
--
-- Before this, audit_logs.user_id was the only record of "who did it", and it
-- is a free-form text column written entirely by the client. Any authenticated
-- user could therefore insert a log entry attributed to anyone else (verified
-- live via role impersonation during the 2026-07-11 audit).
--
-- created_by is server-stamped from auth.uid() and cannot be forged: the client
-- never sends it (the column default fills it in), and the tightened INSERT
-- policy rejects any row whose created_by is not the caller. user_id is kept
-- as-is for backward compatibility and offline/local actor display, but audit
-- integrity should rely on created_by.
--
-- Idempotent and safe to run on a project that already has data: existing rows
-- get created_by = NULL (they predate the column), which is fine -- they are
-- simply the historical rows written before the guarantee existed.

ALTER TABLE public.audit_logs
  ADD COLUMN IF NOT EXISTS created_by uuid DEFAULT auth.uid();

DROP POLICY IF EXISTS "Authenticated can insert logs" ON public.audit_logs;
CREATE POLICY "Authenticated can insert logs" ON public.audit_logs
  FOR INSERT
  WITH CHECK (auth.role() = 'authenticated' AND created_by = auth.uid());


-- ---------------------------------------------------------------------
-- 20260712_add_soft_delete_tombstones.sql
-- ---------------------------------------------------------------------

-- Cross-device delete reconciliation via soft-delete tombstones.
--
-- Problem: a hard DELETE on one device never reached other devices. The app's
-- pull logic only inserts/updates rows the server returns; it can't learn that
-- a row disappeared. So a transaction or qurban payment deleted on phone A
-- stayed on phone B forever, leaving B's balances and qurban totals
-- permanently wrong.
--
-- Fix: the client no longer hard-DELETEs these rows. It stamps a nullable
-- deleted_at, which every device observes on its next incremental pull and then
-- mirrors by deleting its local copy. The existing handle_updated_at() BEFORE
-- UPDATE trigger bumps updated_at when deleted_at is set, so the pull cursor
-- picks the tombstone up. RLS is unchanged: the same FOR ALL role-gated
-- policies that previously authorized the DELETE authorize this UPDATE (none of
-- them pin columns).
--
-- Existing rows default to deleted_at = NULL (not deleted). Non-breaking.

alter table public.transactions        add column if not exists deleted_at timestamptz;
alter table public.activities          add column if not exists deleted_at timestamptz;
alter table public.qurban_packages     add column if not exists deleted_at timestamptz;
alter table public.qurban_participants add column if not exists deleted_at timestamptz;
alter table public.qurban_payments     add column if not exists deleted_at timestamptz;


-- ---------------------------------------------------------------------
-- 20260713_restrict_ketua_admin_management.sql
-- ---------------------------------------------------------------------

-- Restrict admin-account management to admins only.
--
-- Previously "Admins and Ketua can update any profile" let a ketua directly
-- (via the client SDK, bypassing the admin-users Edge Function) promote anyone
-- -- including themselves -- to admin, and modify/demote the bootstrap admin.
-- Combined with the Edge Function's admin-OR-ketua gate, a subordinate role
-- held full super-admin power, defeating the single-bootstrap-admin model that
-- claim_first_admin() is meant to guarantee.
--
-- Split the "update any profile" policy so:
--   * admins may update any profile (any role change);
--   * ketua may update only NON-admin profiles, and may NOT set role='admin'.
-- Postgres evaluates permissive policies as OR for USING and OR for WITH CHECK,
-- so a ketua setting role='admin' fails every WITH CHECK (rejected), and a
-- ketua targeting an existing admin row fails every USING (rejected).
--
-- The matching admin-users Edge Function change additionally blocks a ketua
-- from CREATE/DELETE of admin accounts (those have no client RLS path).
--
-- Safe to run repeatedly on an existing Supabase project.

DROP POLICY IF EXISTS "Admins and Ketua can update any profile" ON public.profiles;
-- Also drop the new names so a re-run is truly idempotent (Postgres has no
-- CREATE POLICY IF NOT EXISTS; without these, a second run errors).
DROP POLICY IF EXISTS "Admins can update any profile" ON public.profiles;
DROP POLICY IF EXISTS "Ketua can update non-admin profiles" ON public.profiles;

CREATE POLICY "Admins can update any profile" ON public.profiles FOR UPDATE USING (
  EXISTS (SELECT 1 FROM public.profiles caller WHERE caller.id = auth.uid() AND caller.role = 'admin')
) WITH CHECK (
  EXISTS (SELECT 1 FROM public.profiles caller WHERE caller.id = auth.uid() AND caller.role = 'admin')
);

CREATE POLICY "Ketua can update non-admin profiles" ON public.profiles FOR UPDATE USING (
  EXISTS (SELECT 1 FROM public.profiles caller WHERE caller.id = auth.uid() AND caller.role = 'ketua')
  AND role <> 'admin'
) WITH CHECK (
  EXISTS (SELECT 1 FROM public.profiles caller WHERE caller.id = auth.uid() AND caller.role = 'ketua')
  AND role <> 'admin'
);

NOTIFY pgrst, 'reload schema';


-- ---------------------------------------------------------------------
-- 20260720_audit_fixes.sql
-- ---------------------------------------------------------------------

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


-- ---------------------------------------------------------------------
-- 20260721_audit_log_inserted_at.sql
-- ---------------------------------------------------------------------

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


-- ---------------------------------------------------------------------
-- 20261210_fix_admin_provisioning.sql
-- ---------------------------------------------------------------------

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


-- ---------------------------------------------------------------------
-- 20261211_claim_first_admin_authenticated_only.sql
-- ---------------------------------------------------------------------

-- 20261211: claim_first_admin() is only meant for a signed-in user who just
-- registered the mosque. PostgreSQL grants EXECUTE to PUBLIC by default, so
-- the anon role (the key inside every APK) could call it too. It fails today
-- (auth.uid() is NULL, so no profile row matches), but it should not be
-- reachable at all. Ported from the parallel audit (PR #3).
-- Idempotent.

REVOKE EXECUTE ON FUNCTION public.claim_first_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_first_admin() TO authenticated;


-- ---------------------------------------------------------------------
-- 20261229_validate_cash_rows_and_roles.sql
-- ---------------------------------------------------------------------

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


-- ---------------------------------------------------------------------
-- 20261230_restrict_ketua_cash_accounts.sql
-- ---------------------------------------------------------------------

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
