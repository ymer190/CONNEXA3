import assert from "node:assert/strict";
import test from "node:test";
import { createEmployeeInviteReissuePostHandler } from "./employee-invite-reissue-handler.ts";

const operationId = "550e8400-e29b-41d4-a716-446655440000";
const actorUserId = "650e8400-e29b-41d4-a716-446655440000";

function makeRequest() {
  return new Request("https://connexa.example/api/admin/employees/reissue-link", {
    method: "POST",
    headers: {
      origin: "https://connexa.example",
      "content-type": "application/json",
    },
    body: JSON.stringify({ operationId }),
  });
}

test("concurrent HTTP POST requests return one link and one unavailable response", async () => {
  let leaseClaimed = false;
  let generationCount = 0;
  let persistenceCount = 0;
  let auditCount = 0;

  const handler = createEmployeeInviteReissuePostHandler({
    authorize: async () => ({ authorized: true, userId: actorUserId }),
    reissue: async (receivedOperationId, receivedActorUserId) => {
      assert.equal(receivedOperationId, operationId);
      assert.equal(receivedActorUserId, actorUserId);

      // Mirrors the atomic claim boundary: only the first request owns the lease.
      if (leaseClaimed) {
        throw new Error("reissue already in progress");
      }
      leaseClaimed = true;

      generationCount += 1;
      await Promise.resolve();
      persistenceCount += 1;
      auditCount += 1;
      leaseClaimed = false;
      return "https://first-access.example/synthetic-one-time-link";
    },
  });

  const [first, second] = await Promise.all([
    handler(makeRequest()),
    handler(makeRequest()),
  ]);
  const responses = [first, second];
  const successful = responses.filter((response) => response.status === 200);
  const unavailable = responses.filter((response) => response.status === 503);

  assert.equal(successful.length, 1);
  assert.equal(unavailable.length, 1);
  assert.equal(generationCount, 1);
  assert.equal(persistenceCount, 1);
  assert.equal(auditCount, 1);

  const successBody = await successful[0].json();
  assert.equal(successBody.success, true);
  assert.equal(
    successBody.data.firstAccessLink,
    "https://first-access.example/synthetic-one-time-link",
  );
  const unavailableBody = await unavailable[0].json();
  assert.equal(unavailableBody.error.code, "LINK_REISSUE_UNAVAILABLE");
});

test("rejects cross-origin HTTP requests before authorization or reissue", async () => {
  let authorizationCalls = 0;
  let reissueCalls = 0;
  const handler = createEmployeeInviteReissuePostHandler({
    authorize: async () => {
      authorizationCalls += 1;
      return { authorized: true, userId: actorUserId };
    },
    reissue: async () => {
      reissueCalls += 1;
      return null;
    },
  });
  const request = new Request(
    "https://connexa.example/api/admin/employees/reissue-link",
    {
      method: "POST",
      headers: {
        origin: "https://attacker.invalid",
        "content-type": "application/json",
      },
      body: JSON.stringify({ operationId }),
    },
  );

  const response = await handler(request);
  assert.equal(response.status, 403);
  assert.equal(authorizationCalls, 0);
  assert.equal(reissueCalls, 0);
});
