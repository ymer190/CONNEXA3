#!/usr/bin/env bash
set -euo pipefail

: "${PGPASSWORD:?PGPASSWORD is required}"
PGHOST="${PGHOST:-127.0.0.1}"
PGPORT="${PGPORT:-5432}"
PGUSER="${PGUSER:-postgres}"
PGDATABASE="${PGDATABASE:-postgres}"
export PGHOST PGPORT PGUSER PGDATABASE

operation_id="92000000-0000-4000-8000-000000000001"
actor_id="92000000-0000-4000-8000-000000000002"
auth_user_id="92000000-0000-4000-8000-000000000003"
organization_id="92000000-0000-4000-8000-000000000004"
claim_a="92000000-0000-4000-8000-00000000000a"
claim_b="92000000-0000-4000-8000-00000000000b"
workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

psql -X -v ON_ERROR_STOP=1 <<SQL
insert into auth.users(id, email, email_confirmed_at, raw_app_meta_data)
values (
  '$actor_id',
  'issue-92-admin@example.invalid',
  now(),
  '{}'::jsonb
), (
  '$auth_user_id',
  'issue-92-concurrency@example.invalid',
  null,
  jsonb_build_object(
    'first_access_pending', true,
    'employee_provisioning_operation_id', '$operation_id'
  )
);
insert into public.organizations(id) values ('$organization_id');
insert into public.organization_members(organization_id, user_id, role, status)
values ('$organization_id', '$auth_user_id', 'member', 'active');
insert into private.employee_provisioning_operations(
  id, actor_user_id, idempotency_key_hash, payload_hash, email_envelope,
  invite_link_envelope, status, phase, auth_user_id, completed_at
) values (
  '$operation_id', '$actor_id', decode(repeat('92', 32), 'hex'),
  'sha256:' || repeat('a', 64), 'v1.synthetic-email-envelope',
  'v1.initial-synthetic-link-envelope', 'completed', 'completed',
  '$auth_user_id', now()
);
SQL

worker() {
  local label="$1" claim="$2"
  touch "$workdir/ready-$label"
  while [[ ! -f "$workdir/go" ]]; do sleep 0.02; done

  local acquired
  acquired="$(psql -X -At -v ON_ERROR_STOP=1 -c \
    "select public.admin_claim_employee_invite_link_reissue('$operation_id', '$actor_id', '$claim')")"
  printf '%s\n' "$acquired" > "$workdir/acquired-$label"

  if [[ "$acquired" == "t" ]]; then
    # Synthetic envelope only: this stands in for generateLink and never sends email.
    printf '%s\n' "$claim" > "$workdir/generated-by"
    local persisted
    persisted="$(psql -X -At -v ON_ERROR_STOP=1 -c \
      "select public.admin_replace_employee_invite_link('$operation_id', '$actor_id', '$claim', 'v1.synthetic-$claim')")"
    printf '%s\n' "$persisted" > "$workdir/persisted-$label"
  fi
}

worker A "$claim_a" &
pid_a=$!
worker B "$claim_b" &
pid_b=$!

for attempt in $(seq 1 200); do
  [[ -f "$workdir/ready-A" && -f "$workdir/ready-B" ]] && break
  sleep 0.02
done
if [[ ! -f "$workdir/ready-A" || ! -f "$workdir/ready-B" ]]; then
  echo "FAIL: concurrent workers did not reach the start barrier"
  exit 1
fi
touch "$workdir/go"
wait "$pid_a"
wait "$pid_b"

a="$(cat "$workdir/acquired-A")"
b="$(cat "$workdir/acquired-B")"
if [[ "$a" == "t" && "$b" == "f" ]]; then
  winner="$claim_a"; loser="$claim_b"; persisted="$(cat "$workdir/persisted-A")"
elif [[ "$a" == "f" && "$b" == "t" ]]; then
  winner="$claim_b"; loser="$claim_a"; persisted="$(cat "$workdir/persisted-B")"
else
  echo "FAIL: expected exactly one lease winner; got A=$a B=$b"
  exit 1
fi

if [[ "$persisted" != "t" ]]; then
  echo "FAIL: winning claim did not persist its synthetic replacement"
  exit 1
fi

if [[ "$(cat "$workdir/generated-by")" != "$winner" ]]; then
  echo "FAIL: synthetic link generation was not exclusive to the lease winner"
  exit 1
fi

# A request that lost the claim must not overwrite the winner's envelope.
stale_result="$(psql -X -At -v ON_ERROR_STOP=1 -c \
  "select public.admin_replace_employee_invite_link('$operation_id', '$actor_id', '$loser', 'v1.synthetic-stale-loser')")"
if [[ "$stale_result" != "f" ]]; then
  echo "FAIL: losing claim was able to persist a replacement"
  exit 1
fi

psql -X -v ON_ERROR_STOP=1 <<SQL
do \$verify\$
declare
  audit_count integer;
  stored_envelope text;
begin
  select count(*) into audit_count
    from public.administrative_audit_logs
   where action = 'employee.first_access_link_reissued'
     and target_id = '$auth_user_id';
  if audit_count <> 1 then
    raise exception 'Expected exactly one reissue audit event, got %', audit_count;
  end if;

  select invite_link_envelope into stored_envelope
    from private.employee_provisioning_operations
   where id = '$operation_id';
  if stored_envelope <> 'v1.synthetic-$winner' then
    raise exception 'Stored envelope does not belong to winning claim';
  end if;
end;
\$verify\$;
SQL

echo "PASS: two concurrent RPC callers; one lease winner; one synthetic generation/persist; one audit event; stale loser rejected; no email sent."
