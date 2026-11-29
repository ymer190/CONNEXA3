-- Disposable PostgreSQL 17 fixture reproducing the official #97 audit chain
-- required by the official Issue #92 migration. This runs only in ephemeral CI.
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
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('connexa.test_actor_id', true), '')::uuid
$$;
create function auth.jwt() returns jsonb language sql stable as $$
  select '{"role":"service_role"}'::jsonb
$$;

create schema extensions;
create function extensions.digest(text, text) returns bytea
language sql immutable as $$ select decode(md5($1), 'hex') $$;

create table public.platform_users (user_id uuid, role text);
create function public.device_session_is_authorized() returns boolean
language sql stable as $$ select true $$;
create table public.organizations (id uuid primary key);
create table public.profiles (id uuid primary key, full_name text);
create table public.organization_members (
  organization_id uuid, user_id uuid, role text, status text
);

-- #97 migration 20261126005001: original central audit table and grants.
create table public.administrative_audit_logs (
  id bigint generated always as identity primary key,
  actor_user_id uuid,
  action text not null check (action ~ '^[a-z][a-z0-9_.]{1,79}$'),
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
revoke all on public.administrative_audit_logs from anon, authenticated;
revoke all on sequence public.administrative_audit_logs_id_seq from anon, authenticated;
grant all on public.administrative_audit_logs to service_role;
grant usage, select on sequence public.administrative_audit_logs_id_seq to service_role;

-- #97 migration 20261126005334: exact policy name from the official migration.
create policy administrative_audit_logs_no_direct_access
  on public.administrative_audit_logs for all to anon, authenticated
  using (false) with check (false);

-- #97 migration 20261126005949: append-only trigger and service_role hardening.
create function public.prevent_audit_log_mutation()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'Administrative audit records are append-only'
    using errcode = '42501';
end;
$$;
create trigger administrative_audit_logs_append_only
  before update or delete on public.administrative_audit_logs
  for each row execute function public.prevent_audit_log_mutation();
create trigger administrative_audit_logs_no_truncate
  before truncate on public.administrative_audit_logs
  for each statement execute function public.prevent_audit_log_mutation();
revoke update, delete, truncate on public.administrative_audit_logs from service_role;
revoke all on function public.prevent_audit_log_mutation()
  from public, anon, authenticated, service_role;

-- Controlled failure injection for atomicity testing; disabled by default.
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
