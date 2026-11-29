-- Disposable PostgreSQL fixture for parsing/creating the Issue #92 draft.
-- This runs only inside an ephemeral GitHub Actions PostgreSQL service.
create role anon nologin;
create role authenticated nologin;
create role service_role nologin;

create schema auth;
create table auth.users (
  id uuid primary key,
  email text,
  email_confirmed_at timestamptz,
  raw_app_meta_data jsonb not null default '{}'::jsonb
);
-- Test-only actor context for exercising the admin RPC in this disposable database.
create function auth.uid() returns uuid language sql stable as $
  select nullif(current_setting('connexa.test_actor_id', true), '')::uuid
$;
-- The disposable fixture invokes only the service-role reissue RPCs.
create function auth.jwt() returns jsonb language sql stable as $$ select '{"role":"service_role"}'::jsonb $$;

create schema extensions;
create function extensions.digest(text, text) returns bytea
language sql immutable as $$ select decode(md5($1), 'hex') $$;

create table public.platform_users (user_id uuid, role text);
-- Test-only authorization stub. No real Supabase project is connected.
create function public.device_session_is_authorized() returns boolean
language sql stable as $ select true $;
create table public.organizations (id uuid primary key);
create table public.profiles (id uuid primary key, full_name text);
create table public.organization_members (
  organization_id uuid, user_id uuid, role text, status text
);
create table public.administrative_audit_logs (
  id bigint generated always as identity primary key,
  actor_user_id uuid,
  action text not null check (action ~ '^[a-z][a-z0-9_.]{1,79}
),
  target_type text not null check (target_type in (
    'device', 'session', 'support_ticket', 'it_support_assignment',
    'department', 'organization'
  )),
  target_id text not null check (length(target_id) between 1 and 100),
  target_user_id uuid,
  organization_id uuid,
  ticket_reference text,
  justification text check (justification is null or length(justification) <= 500),
  outcome text not null check (outcome in ('allowed', 'denied')),
  occurred_at timestamptz not null default now()
);

alter table public.administrative_audit_logs enable row level security;
create policy administrative_audit_logs_deny_direct_access
  on public.administrative_audit_logs for all to anon, authenticated
  using (false) with check (false);
revoke all on public.administrative_audit_logs from public, anon, authenticated, service_role;
grant insert on public.administrative_audit_logs to service_role;
grant usage on sequence public.administrative_audit_logs_id_seq to service_role;

create function public.prevent_audit_log_mutation()
returns trigger language plpgsql as $
begin
  raise exception 'administrative audit log is append-only';
end;
$;
create trigger administrative_audit_logs_append_only
  before update or delete on public.administrative_audit_logs
  for each row execute function public.prevent_audit_log_mutation();

create function public.prevent_audit_log_truncate()
returns trigger language plpgsql as $
begin
  raise exception 'administrative audit log cannot be truncated';
end;
$;
create trigger administrative_audit_logs_prevent_truncate
  before truncate on public.administrative_audit_logs
  for each statement execute function public.prevent_audit_log_truncate();

-- Controlled failure injection for the atomicity test; disabled by default.
create function public.issue92_reject_employee_created_audit()
returns trigger language plpgsql as $$
begin
  if new.action = 'employee.created'
     and current_setting('connexa.reject_employee_created_audit', true) = 'true' then
    raise exception 'synthetic audit sink failure';
  end if;
  return new;
end;
$$;
create trigger issue92_reject_employee_created_audit
  before insert on public.administrative_audit_logs
  for each row execute function public.issue92_reject_employee_created_audit();
