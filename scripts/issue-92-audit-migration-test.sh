#!/usr/bin/env bash
set -euo pipefail

: "${PGPASSWORD:?PGPASSWORD is required}"
PGHOST="${PGHOST:-127.0.0.1}"
PGPORT="${PGPORT:-5432}"
PGUSER="${PGUSER:-postgres}"
PGDATABASE="${PGDATABASE:-postgres}"
export PGHOST PGPORT PGUSER PGDATABASE

psql -X -v ON_ERROR_STOP=1 <<'SQL'
do $verify_constraints$
declare
  rejected boolean;
  accepted_type text;
begin
  -- NULL remains valid for historical rows; object JSON is valid.
  insert into public.administrative_audit_logs(action,target_type,target_id,metadata,outcome)
  values ('issue92.metadata_null','device','metadata-null',null,'allowed'),
         ('issue92.metadata_object','profile','metadata-object','{"source":"issue92"}'::jsonb,'allowed');

  rejected := false;
  begin
    insert into public.administrative_audit_logs(action,target_type,target_id,metadata,outcome)
    values ('issue92.metadata_scalar','profile','metadata-scalar','"not-an-object"'::jsonb,'allowed');
  exception when check_violation then rejected := true;
  end;
  if not rejected then raise exception 'metadata scalar unexpectedly accepted'; end if;

  rejected := false;
  begin
    insert into public.administrative_audit_logs(action,target_type,target_id,metadata,outcome)
    values ('issue92.metadata_array','profile','metadata-array','[]'::jsonb,'allowed');
  exception when check_violation then rejected := true;
  end;
  if not rejected then raise exception 'metadata array unexpectedly accepted'; end if;

  foreach accepted_type in array array[
    'device','session','support_ticket','it_support_assignment',
    'department','organization','profile'
  ] loop
    insert into public.administrative_audit_logs(action,target_type,target_id,outcome)
    values ('issue92.target_type_test',accepted_type,'target-' || accepted_type,'allowed');
  end loop;

  rejected := false;
  begin
    insert into public.administrative_audit_logs(action,target_type,target_id,outcome)
    values ('issue92.target_type_invalid','employee','target-invalid','allowed');
  exception when check_violation then rejected := true;
  end;
  if not rejected then raise exception 'unsupported target_type unexpectedly accepted'; end if;
end;
$verify_constraints$;

do $verify_security$
declare
  blocked boolean;
  retained integer;
begin
  if not (select c.relrowsecurity from pg_class c
           where c.oid = 'public.administrative_audit_logs'::regclass) then
    raise exception 'RLS was disabled by the #92 migration';
  end if;
  if not exists (
    select 1 from pg_policy
     where polrelid = 'public.administrative_audit_logs'::regclass
       and polname = 'administrative_audit_logs_no_direct_access'
  ) then
    raise exception 'Official #97 no_direct_access policy was not preserved';
  end if;

  if has_table_privilege('anon','public.administrative_audit_logs','SELECT')
     or has_table_privilege('anon','public.administrative_audit_logs','INSERT')
     or has_table_privilege('authenticated','public.administrative_audit_logs','SELECT')
     or has_table_privilege('authenticated','public.administrative_audit_logs','INSERT') then
    raise exception 'Migration broadened anon/authenticated audit table privileges';
  end if;

  -- Match #97's actual sequence: GRANT ALL to service_role, then revoke
  -- UPDATE/DELETE/TRUNCATE in migration 20261126005949.
  if not has_table_privilege('service_role','public.administrative_audit_logs','SELECT')
     or not has_table_privilege('service_role','public.administrative_audit_logs','INSERT') then
    raise exception 'Official #97 service_role SELECT/INSERT grants were not preserved';
  end if;
  if has_table_privilege('service_role','public.administrative_audit_logs','UPDATE')
     or has_table_privilege('service_role','public.administrative_audit_logs','DELETE')
     or has_table_privilege('service_role','public.administrative_audit_logs','TRUNCATE') then
    raise exception 'Official #97 append-only service_role revocations were not preserved';
  end if;
  if not has_sequence_privilege('service_role','public.administrative_audit_logs_id_seq','USAGE')
     or not has_sequence_privilege('service_role','public.administrative_audit_logs_id_seq','SELECT') then
    raise exception 'Official #97 service_role sequence grants were not preserved';
  end if;

  insert into public.administrative_audit_logs(action,target_type,target_id,outcome)
  values ('issue92.append_only_probe','device','append-only-probe','allowed');

  blocked := false;
  begin
    update public.administrative_audit_logs
       set justification = 'must fail'
     where target_id = 'append-only-probe';
  exception when others then blocked := true;
  end;
  if not blocked then raise exception 'UPDATE was not blocked by append-only protection'; end if;

  blocked := false;
  begin
    delete from public.administrative_audit_logs where target_id = 'append-only-probe';
  exception when others then blocked := true;
  end;
  if not blocked then raise exception 'DELETE was not blocked by append-only protection'; end if;

  blocked := false;
  begin
    execute 'truncate table public.administrative_audit_logs';
  exception when others then blocked := true;
  end;
  if not blocked then raise exception 'TRUNCATE was not blocked by append-only protection'; end if;

  select count(*) into retained from public.administrative_audit_logs
   where target_id = 'append-only-probe';
  if retained <> 1 then raise exception 'Append-only probe row was not retained'; end if;
end;
$verify_security$;

do $verify_atomicity$
declare
  actor uuid := '92000000-0000-4000-8000-000000000101';
  employee_ok uuid := '92000000-0000-4000-8000-000000000102';
  employee_fail uuid := '92000000-0000-4000-8000-000000000103';
  org uuid := '92000000-0000-4000-8000-000000000104';
  op_ok uuid := '92000000-0000-4000-8000-000000000105';
  op_fail uuid := '92000000-0000-4000-8000-000000000106';
  claim_ok uuid := '92000000-0000-4000-8000-000000000107';
  claim_fail uuid := '92000000-0000-4000-8000-000000000108';
  failed boolean := false;
begin
  perform set_config('connexa.test_actor_id', actor::text, true);
  insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data)
  values
    (actor,'issue92-actor@example.invalid',now(),'{}'::jsonb),
    (employee_ok,'issue92-positive@example.invalid',null,
      jsonb_build_object('first_access_pending',true,'employee_provisioning_operation_id',op_ok)),
    (employee_fail,'issue92-audit-failure@example.invalid',null,
      jsonb_build_object('first_access_pending',true,'employee_provisioning_operation_id',op_fail));
  insert into public.platform_users(user_id,role) values (actor,'platform_admin');
  insert into public.organizations(id) values (org);

  insert into private.employee_provisioning_operations(
    id,actor_user_id,idempotency_key_hash,payload_hash,email_envelope,
    status,phase,auth_user_id,claim_id
  ) values
    (op_ok,actor,decode(repeat('a1',32),'hex'),'sha256:' || repeat('a',64),
      'v1.positive-envelope','pending','auth_created',employee_ok,claim_ok),
    (op_fail,actor,decode(repeat('a2',32),'hex'),'sha256:' || repeat('b',64),
      'v1.failure-envelope','pending','auth_created',employee_fail,claim_fail);

  if public.admin_commit_employee_provisioning(op_ok,claim_ok,employee_ok,'Positive employee',org) is not true then
    raise exception 'Positive provisioning transaction did not commit';
  end if;
  if not exists (select 1 from public.profiles where id = employee_ok)
     or not exists (select 1 from public.organization_members where user_id = employee_ok)
     or not exists (select 1 from public.administrative_audit_logs
       where action = 'employee.created' and target_user_id = employee_ok) then
    raise exception 'Profile, membership and employee.created audit were not committed together';
  end if;

  perform set_config('connexa.reject_employee_created_audit','true',true);
  begin
    perform public.admin_commit_employee_provisioning(op_fail,claim_fail,employee_fail,'Must rollback',org);
  exception when others then
    failed := true;
  end;
  perform set_config('connexa.reject_employee_created_audit','false',true);
  if not failed then raise exception 'Synthetic audit failure did not abort provisioning'; end if;

  if exists (select 1 from public.profiles where id = employee_fail)
     or exists (select 1 from public.organization_members where user_id = employee_fail)
     or exists (select 1 from public.administrative_audit_logs
       where action = 'employee.created' and target_user_id = employee_fail) then
    raise exception 'Audit failure left a partial employee profile or membership';
  end if;
  if not exists (
    select 1 from private.employee_provisioning_operations
     where id = op_fail and phase = 'auth_created'
  ) then
    raise exception 'Audit failure unexpectedly advanced the provisioning operation';
  end if;
end;
$verify_atomicity$;

select 'PASS: #97 official audit fixture, metadata/target_type constraints, RLS/grants, append-only and atomic employee.created transaction' as result;
SQL
