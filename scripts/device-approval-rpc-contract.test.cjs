const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const { validateDevTarget } = require("./assert-break-glass-dev-target.cjs");

const root = path.resolve(__dirname, "..");
const frontend = fs.readFileSync(
  path.join(root, "src/app/admin/dispositivos/actions.ts"),
  "utf8",
);
const initialMigration = fs.readFileSync(
  path.join(root, "supabase/migrations/20261126005001_issue_97_device_session_audit.sql"),
  "utf8",
);
const enrollmentRoute = fs.readFileSync(
  path.join(root, "src/app/api/device-sessions/register/route.ts"),
  "utf8",
);
const loginForm = fs.readFileSync(
  path.join(root, "src/app/login/login-form.tsx"),
  "utf8",
);

test("device approval frontend matches the two-argument DEV RPC contract", () => {
  assert.ok(frontend.includes('supabase.rpc(action, args)'));
  assert.ok(
    frontend.includes("{ p_device_id: target, p_justification: justification }"),
    "approval must send only the two arguments exposed by connexa-dev",
  );
  assert.doesNotMatch(frontend, /p_ticket_reference|ticketReference/);
  assert.doesNotMatch(frontend, /ticket_reference/);
});

test("initial DEV migration exposes the incompatible two-argument function", () => {
  assert.match(
    initialMigration,
    /create or replace function public\.admin_approve_device\(p_device_id uuid, p_justification text\)/,
  );
});

test("advanced SQA migrations are excluded from the basic integration branch", () => {
  assert.equal(
    fs.existsSync(path.join(root, "supabase/migrations/20261126010200_issue_97_sqa_gates.sql")),
    false,
    "SQA-only signature changes must remain deferred",
  );
  assert.equal(
    fs.existsSync(path.join(root, "supabase/migrations/20261126010300_issue_97_revalidate_legacy_devices.sql")),
    false,
    "legacy device revalidation must remain deferred",
  );
});

test("device enrollment rejects cross-origin requests", () => {
  assert.match(enrollmentRoute, /request\.headers\.get\("origin"\)/);
  assert.match(enrollmentRoute, /request\.headers\.get\("host"\)/);
  assert.match(enrollmentRoute, /originUrl\.host\.toLowerCase\(\) === host\.toLowerCase\(\)/);
  assert.match(enrollmentRoute, /originUrl\.protocol === expectedProtocol/);
  assert.match(enrollmentRoute, /status: 403/);
});

test("revoked or invalid device credentials require a fresh login", () => {
  assert.match(enrollmentRoute, /DEVICE_REENROLLMENT_REQUIRED/);
  assert.match(enrollmentRoute, /status: 409/);
  assert.match(enrollmentRoute, /maxAge: 0/);
  assert.doesNotMatch(enrollmentRoute, /result = await register\(\)/);
  assert.match(loginForm, /enrollment\.status === 409/);
  assert.match(loginForm, /Entre novamente para cadastrá-lo como um novo dispositivo/);
});

const bootstrapMigration = fs.readFileSync(
  path.join(root, "supabase/migrations/20261202090000_issue_97_admin_device_bootstrap.sql"),
  "utf8",
);
const breakGlassWorkflow = fs.readFileSync(
  path.join(root, ".github/workflows/device-session-break-glass.yml"),
  "utf8",
);
const pendingPage = fs.readFileSync(
  path.join(root, "src/app/dispositivo-pendente/page.tsx"),
  "utf8",
);

test("break-glass RPC is restricted to service_role and a pending platform-admin device", () => {
  assert.ok(bootstrapMigration.includes("auth.jwt() ->> 'role'"));
  assert.ok(bootstrapMigration.includes("pu.role = 'platform_admin'"));
  assert.ok(bootstrapMigration.includes("d.status = 'pending'"));
  assert.ok(bootstrapMigration.includes("'device.bootstrap_approve'"));
  assert.ok(bootstrapMigration.includes("ticket_reference"));
  assert.ok(bootstrapMigration.includes("to service_role"));
  assert.ok(bootstrapMigration.includes("from public, anon, authenticated, service_role"));
  assert.ok(bootstrapMigration.includes("authorized administrator session already exists"));
  assert.ok(bootstrapMigration.includes("auth.sessions"));
  assert.match(
    bootstrapMigration,
    /bootstrap_approve_admin_device\(\s*p_device_id uuid,[\s\S]*p_operator_login text,[\s\S]*p_triggering_actor text,[\s\S]*p_run_attempt integer/s,
  );
});

test("break-glass destination accepts only the exact DEV URL and rejects unsafe targets", () => {
  assert.equal(
    validateDevTarget("https://dzsacdtolxrqgwlekzdg.supabase.co"),
    "https://dzsacdtolxrqgwlekzdg.supabase.co",
  );
  assert.equal(
    validateDevTarget("https://dzsacdtolxrqgwlekzdg.supabase.co/"),
    "https://dzsacdtolxrqgwlekzdg.supabase.co",
  );
  for (const unsafeUrl of [
    "https://uwrzrwwzkurjdhxituwq.supabase.co",
    "http://dzsacdtolxrqgwlekzdg.supabase.co",
    "https://dzsacdtolxrqgwlekzdg.supabase.co.evil.example",
    "https://user:pass@dzsacdtolxrqgwlekzdg.supabase.co",
    "https://dzsacdtolxrqgwlekzdg.supabase.co:8443",
    "https://dzsacdtolxrqgwlekzdg.supabase.co/path",
    "https://dzsacdtolxrqgwlekzdg.supabase.co/?redirect=https://example.com",
  ]) {
    assert.throws(() => validateDevTarget(unsafeUrl), /exact connexa-dev project URL/);
  }
  assert.throws(() => validateDevTarget(""), /is required/);
});

test("break-glass workflow validates destination before the privileged step and refuses redirects", () => {
  assert.ok(breakGlassWorkflow.includes("node scripts/assert-break-glass-dev-target.cjs"));
  assert.ok(breakGlassWorkflow.includes('redirect: "error"'));
  assert.ok(breakGlassWorkflow.includes("CONNEXA_DEV_SERVICE_ROLE_KEY"));
  assert.ok(breakGlassWorkflow.includes("environment: device-session-break-glass"));
  assert.ok(breakGlassWorkflow.indexOf("Validate exact DEV destination") < breakGlassWorkflow.indexOf("Approve pending administrator device"));
});

test("break-glass audit captures original actor, triggering actor and run attempt", () => {
  assert.ok(breakGlassWorkflow.includes("OPERATOR_LOGIN: ${{ github.actor }}"));
  assert.ok(breakGlassWorkflow.includes("TRIGGERING_ACTOR: ${{ github.triggering_actor }}"));
  assert.ok(breakGlassWorkflow.includes("RUN_ATTEMPT: ${{ github.run_attempt }}"));
  assert.ok(breakGlassWorkflow.includes("p_operator_login: OPERATOR_LOGIN"));
  assert.ok(breakGlassWorkflow.includes("p_triggering_actor: TRIGGERING_ACTOR"));
  assert.ok(breakGlassWorkflow.includes("p_run_attempt: Number(RUN_ATTEMPT)"));
  assert.ok(bootstrapMigration.includes("triggering_actor=%s; run_attempt=%s"));
});

test("pending-device page exposes only the device UUID, never the device secret", () => {
  assert.ok(pendingPage.includes("cookies()"));
  assert.ok(pendingPage.includes("connexa-device-id"));
  assert.ok(!pendingPage.includes("connexa-device-secret"));
});
