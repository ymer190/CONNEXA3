const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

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
  assert.match(bootstrapMigration, /auth\\.jwt\\(\\)\\s*->>\\s*'role'.*service_role/s);
  assert.match(bootstrapMigration, /pu\\.role\\s*=\\s*'platform_admin'/);
  assert.match(bootstrapMigration, /d\\.status\\s*=\\s*'pending'/);
  assert.match(bootstrapMigration, /device\\.bootstrap_approve/);
  assert.match(bootstrapMigration, /ticket_reference/);
  assert.match(bootstrapMigration, /grant execute .*to service_role/is);
  assert.match(bootstrapMigration, /from public, anon, authenticated, service_role/);
  assert.match(bootstrapMigration, /authorized administrator session already exists/);
  assert.match(bootstrapMigration, /auth\\.sessions/);
});

test("break-glass workflow records the GitHub operator and requires protected DEV secrets", () => {
  assert.match(breakGlassWorkflow, /environment: device-session-break-glass/);
  assert.match(breakGlassWorkflow, /CONNEXA_DEV_SERVICE_ROLE_KEY/);
  assert.match(breakGlassWorkflow, /OPERATOR_LOGIN: \\$\\{\\{ github\\.actor \\}\\}/);
  assert.match(breakGlassWorkflow, /p_operator_login: OPERATOR_LOGIN/);
  assert.match(breakGlassWorkflow, /p_ticket_reference: TICKET_REFERENCE/);
  assert.match(breakGlassWorkflow, /p_operator_audit_reference: OPERATOR_AUDIT_REFERENCE/);
});

test("pending-device page exposes only the device UUID, never the device secret", () => {
  assert.match(pendingPage, /cookies\\(\\)/);
  assert.match(pendingPage, /connexa-device-id/);
  assert.doesNotMatch(pendingPage, /connexa-device-secret/);
});
