const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const test = require("node:test");

const root = process.cwd();
const sql = readFileSync(
  join(root, "docs/contracts/employee-provisioning-issue-92-migration-draft.sql"),
  "utf8",
);
const adapter = readFileSync(
  join(root, "src/lib/admin/employee-provisioning-database.ts"),
  "utf8",
);

test("reconciliation RPC exposes status-only fields to authenticated admins", () => {
  const start = sql.indexOf(
    "create or replace function public.admin_get_employee_provisioning_operation(",
  );
  const end = sql.indexOf(
    "\ncreate or replace function public.admin_commit_employee_provisioning(",
    start,
  );

  assert.notEqual(start, -1, "status RPC must exist in the SQL draft");
  assert.notEqual(end, -1, "status RPC must end before the domain commit RPC");

  const rpc = sql.slice(start, end);
  for (const field of [
    "operation_id uuid",
    "status text",
    "phase text",
    "has_invite_link boolean",
    "failure_code text",
  ]) {
    assert.ok(rpc.includes(field), `status RPC must expose ${field}`);
  }

  const returnTable = rpc.match(/returns\s+table\s*\(([\s\S]*?)\)\s*language/i);
  assert.ok(returnTable, "status RPC must declare its return table");

  const returnedFields = returnTable[1]
    .split(",")
    .map((field) => field.trim().replace(/\s+/g, " ").toLowerCase());
  assert.deepEqual(returnedFields, [
    "operation_id uuid",
    "status text",
    "phase text",
    "has_invite_link boolean",
    "failure_code text",
  ]);

  const projection = rpc.match(/return\s+query\s+select([\s\S]*?)\s+from\s+/i);
  assert.ok(projection, "status RPC must have a SELECT projection");
  const projectedExpressions = projection[1]
    .split(",")
    .map((expression) => expression.trim().replace(/\s+/g, " ").toLowerCase());
  assert.deepEqual(projectedExpressions, [
    "op.id",
    "op.status",
    "op.phase",
    "(op.invite_link_envelope is not null)",
    "op.failure_code",
  ]);

  assert.match(rpc, /op\.actor_user_id\s*=\s*actor_id/);
  assert.match(
    sql,
    /grant execute on function public\.admin_get_employee_provisioning_operation\(uuid\) to authenticated;/,
  );
});

test("authenticated reconciliation adapter never decrypts operational secrets", () => {
  assert.doesNotMatch(adapter, /getOperationForReconciliation/);
  assert.doesNotMatch(adapter, /decryptProvisioningEmail|decryptProvisioningInviteLink/);
  assert.match(adapter, /has_invite_link/);
  assert.doesNotMatch(adapter, /has_provider_receipt|provider_message_id|email_sent/);
});

test("claim replay does not disclose the Auth user ID", () => {
  const start = sql.indexOf(
    "create or replace function public.admin_claim_employee_provisioning(",
  );
  const end = sql.indexOf(
    "\ncreate or replace function public.admin_mark_employee_auth_creation_started(",
    start,
  );

  assert.notEqual(start, -1, "claim RPC must exist in the SQL draft");
  assert.notEqual(end, -1, "claim RPC must end before the Auth phase RPC");

  const rpc = sql.slice(start, end);
  assert.doesNotMatch(rpc, /auth_user_id/i);
});

test("first-access link reissue context is service-role-only and actor-bound", () => {
  const start = sql.indexOf(
    "create or replace function public.admin_get_employee_provisioning_reissue_context(",
  );
  const end = sql.indexOf(
    "\ncreate or replace function public.admin_replace_employee_invite_link(",
    start,
  );
  assert.notEqual(start, -1);
  assert.notEqual(end, -1);
  const rpc = sql.slice(start, end);
  assert.ok(rpc.includes("auth.jwt() ->> 'role'"));
  assert.ok(rpc.includes("<> 'service_role'"));
  assert.ok(rpc.includes("op.actor_user_id = p_actor_user_id"));
  assert.ok(rpc.includes("op.status = 'completed'"));
  assert.ok(rpc.includes("op.phase = 'completed'"));
  assert.ok(rpc.includes("op.email_envelope"));
  assert.ok(rpc.includes("op.invite_reissue_claim_id = p_reissue_claim_id"));
  assert.ok(rpc.includes("op.invite_reissue_claimed_at > now() - interval '10 minutes'"));
  assert.ok(!rpc.includes("select op.invite_link_envelope"));
  assert.ok(sql.includes("revoke all on function public.admin_get_employee_provisioning_reissue_context(uuid,uuid,uuid)"));
  assert.ok(sql.includes("grant execute on function public.admin_get_employee_provisioning_reissue_context(uuid,uuid,uuid) to service_role;"));
});

test("reissued links are replaced only by service role and produce a central audit event", () => {
  const start = sql.indexOf(
    "create or replace function public.admin_replace_employee_invite_link(",
  );
  const end = sql.indexOf(
    "\ncreate or replace function public.admin_mark_employee_compensation_pending(",
    start,
  );
  assert.notEqual(start, -1);
  assert.notEqual(end, -1);
  const rpc = sql.slice(start, end);
  assert.ok(rpc.includes("auth.jwt() ->> 'role'"));
  assert.ok(rpc.includes("<> 'service_role'"));
  assert.ok(rpc.includes("op.actor_user_id = p_actor_user_id"));
  assert.ok(rpc.includes("op.status = 'completed'"));
  assert.ok(rpc.includes("op.phase = 'completed'"));
  assert.ok(rpc.includes("from auth.users au"));
  assert.ok(rpc.includes("op.invite_reissue_claim_id = p_reissue_claim_id"));
  assert.ok(rpc.includes("op.invite_reissue_claimed_at > now() - interval '10 minutes'"));
  assert.ok(rpc.includes("au.email_confirmed_at is null"));
  assert.ok(rpc.includes("au.raw_app_meta_data ->> 'first_access_pending' = 'true'"));
  assert.ok(rpc.includes("au.raw_app_meta_data ->> 'employee_provisioning_operation_id' = p_operation_id::text"));
  assert.match(rpc, /from auth\.users au[\s\S]*?for update;/);
  assert.ok(rpc.includes("Auth identity is no longer pending first access for this operation"));
  assert.ok(rpc.includes("'employee.first_access_link_reissued'"));
  assert.ok(rpc.includes("jsonb_build_object"));
  assert.ok(sql.includes("grant execute on function public.admin_replace_employee_invite_link(uuid,uuid,uuid,text) to service_role;"));
});

test("first-access link generation is centrally audited without bearer material", () => {
  const start = sql.indexOf(
    "create or replace function public.admin_persist_employee_invite_link(",
  );
  const end = sql.indexOf(
    "\ncreate or replace function public.admin_get_employee_provisioning_reissue_context(",
    start,
  );
  assert.notEqual(start, -1);
  assert.notEqual(end, -1);
  const rpc = sql.slice(start, end);
  assert.ok(rpc.includes("'employee.first_access_link_generated'"));
  assert.ok(rpc.includes("'provisioning_operation_id'"));
  assert.ok(rpc.includes("'delivery_channel', 'manual'"));
});


test("reissue token generation is protected by an expiring per-operation lease", () => {
  const claimStart = sql.indexOf(
    "create or replace function public.admin_claim_employee_invite_link_reissue(",
  );
  const claimEnd = sql.indexOf(
    "\ncreate or replace function public.admin_release_employee_invite_link_reissue(",
    claimStart,
  );
  assert.notEqual(claimStart, -1);
  assert.notEqual(claimEnd, -1);
  const claimRpc = sql.slice(claimStart, claimEnd);
  assert.ok(claimRpc.includes("auth.jwt() ->> 'role'"));
  assert.ok(claimRpc.includes("<> 'service_role'"));
  assert.ok(claimRpc.includes("invite_reissue_claim_id = p_reissue_claim_id"));
  assert.ok(claimRpc.includes("interval '10 minutes'"));

  const adapterSource = readFileSync(
    join(root, "src/lib/admin/supabase-employee-invite.ts"),
    "utf8",
  );
  const reissueStart = adapterSource.indexOf("export async function reissueEmployeeFirstAccessLink(");
  const reissueBody = adapterSource.slice(reissueStart);
  assert.ok(reissueBody.indexOf("admin_claim_employee_invite_link_reissue") < reissueBody.indexOf("generateLink("));
  assert.ok(reissueBody.includes("p_reissue_claim_id: reissueClaimId"));
  assert.ok(reissueBody.includes("admin_release_employee_invite_link_reissue"));
});

test("definitive duplicate Auth email rejection is terminal and actor/claim-bound", () => {
  assert.match(sql, /status in \([^)]*'rejected'[^)]*\)/);
  assert.match(sql, /'rejected'\s*\n\s*\)\)/);
  const start = sql.indexOf("create or replace function public.admin_reject_employee_provisioning(");
  const end = sql.indexOf("\\ncreate or replace function public.admin_mark_employee_provisioning_manual_reconciliation(", start);
  assert.notEqual(start, -1);
  assert.notEqual(end, -1);
  const rpc = sql.slice(start, end);
  assert.ok(rpc.includes("private.assert_employee_provisioning_admin()"));
  assert.ok(rpc.includes("op.claim_id = p_claim_id"));
  assert.ok(rpc.includes("op.phase = 'auth_creation_started'"));
  assert.ok(rpc.includes("op.auth_user_id is null"));
  assert.ok(rpc.includes("status = 'rejected'"));
  assert.ok(sql.includes("grant execute on function public.admin_reject_employee_provisioning(uuid,uuid,text) to authenticated;"));
});
