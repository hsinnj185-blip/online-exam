import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";

const required = [
  "SUPABASE_URL",
  "SUPABASE_ANON_KEY",
  "TEST_USERNAME",
  "TEST_PASSWORD",
  "TEST_NEW_PASSWORD",
  "TEST_ADMIN_USERNAME",
  "TEST_ADMIN_PASSWORD",
  "TEST_ADMIN_NEW_PASSWORD",
];
for (const name of required) {
  if (!process.env[name]) throw new Error(`Missing environment variable: ${name}`);
}

const baseUrl = process.env.SUPABASE_URL.replace(/\/+$/, "");
const anonKey = process.env.SUPABASE_ANON_KEY;
const participantUsername = process.env.TEST_USERNAME;
const participantPassword = process.env.TEST_PASSWORD;
const participantTemporaryPassword = process.env.TEST_NEW_PASSWORD;
const adminUsername = process.env.TEST_ADMIN_USERNAME;
const adminPassword = process.env.TEST_ADMIN_PASSWORD;
const adminTemporaryPassword = process.env.TEST_ADMIN_NEW_PASSWORD;

for (const [label, value] of [
  ["TEST_NEW_PASSWORD", participantTemporaryPassword],
  ["TEST_ADMIN_NEW_PASSWORD", adminTemporaryPassword],
]) {
  assert.ok(value.length >= 8 && value.length <= 72, `${label} must be 8–72 characters`);
}
assert.notEqual(participantPassword, participantTemporaryPassword);
assert.notEqual(participantPassword, adminTemporaryPassword);
assert.notEqual(participantTemporaryPassword, adminTemporaryPassword);

async function invoke(slug, { token, body = {} } = {}) {
  const headers = {
    apikey: anonKey,
    "Content-Type": "application/json",
  };
  if (token) headers.Authorization = `Bearer ${token}`;
  const response = await fetch(`${baseUrl}/functions/v1/${slug}`, {
    method: "POST",
    headers,
    body: JSON.stringify(body),
  });
  const raw = await response.text();
  let data;
  try { data = JSON.parse(raw); } catch { data = { raw }; }
  return { status: response.status, data };
}

async function login(username, password) {
  const result = await invoke("login-user", { body: { username, password } });
  assert.equal(result.status, 200, `login-user HTTP ${result.status}`);
  assert.equal(result.data?.ok, true, "login-user did not return ok:true");
  assert.ok(result.data?.session?.access_token, "login-user did not return an access token");
  return result.data.session;
}

function report(name, ok, detail = "") {
  console.log(`${ok ? "PASS" : "FAIL"} ${name}${detail ? ` — ${detail}` : ""}`);
}

let participantId;
let participantSelfPasswordChanged = false;
let participantAdminPasswordChanged = false;
let adminSession;

try {
  // Read-only authentication rejection checks. No user password or profile data is changed.
  const noToken = await invoke("change-password");
  assert.equal(noToken.status, 401, `missing-token expected 401, received ${noToken.status}`);
  report("change-password rejects a request without a token", true, "HTTP 401");

  const invalidToken = await invoke("change-password", { token: "invalid-test-token" });
  assert.equal(invalidToken.status, 401, `invalid-token expected 401, received ${invalidToken.status}`);
  report("change-password rejects an invalid token", true, "HTTP 401");

  const participantSession = await login(participantUsername, participantPassword);
  participantId = participantSession.user?.id;
  assert.ok(participantId, "Participant login response did not contain a user id");

  // A valid session with an incorrect current password must be rejected without mutation.
  const wrongCurrent = await invoke("change-password", {
    token: participantSession.access_token,
    body: {
      current_password: `invalid-${randomUUID()}`,
      new_password: participantTemporaryPassword,
    },
  });
  assert.equal(wrongCurrent.status, 400, `wrong-current-password expected 400, received ${wrongCurrent.status}`);
  report("change-password rejects a wrong current password", true, "HTTP 400");

  // Self-service password change, verification, then immediate restoration.
  participantSelfPasswordChanged = true;
  const selfChange = await invoke("change-password", {
    token: participantSession.access_token,
    body: {
      current_password: participantPassword,
      new_password: participantTemporaryPassword,
    },
  });
  assert.equal(selfChange.status, 200, `self password change expected 200, received ${selfChange.status}`);
  assert.equal(selfChange.data?.success, true);
  report("change-password accepts a valid password change", true);

  const changedSession = await login(participantUsername, participantTemporaryPassword);
  const selfRestore = await invoke("change-password", {
    token: changedSession.access_token,
    body: {
      current_password: participantTemporaryPassword,
      new_password: participantPassword,
    },
  });
  assert.equal(selfRestore.status, 200, `self password restore expected 200, received ${selfRestore.status}`);
  assert.equal(selfRestore.data?.success, true);
  participantSelfPasswordChanged = false;
  report("participant password restored to original value", true);

  // Admin reset: only the dedicated participant test account is targeted.
  adminSession = await login(adminUsername, adminPassword);
  participantAdminPasswordChanged = true;
  const adminReset = await invoke("admin-reset-user-password", {
    token: adminSession.access_token,
    body: {
      user_id: participantId,
      new_password: adminTemporaryPassword,
    },
  });
  assert.equal(adminReset.status, 200, `admin reset expected 200, received ${adminReset.status}`);
  assert.equal(adminReset.data?.success, true);
  assert.equal(adminReset.data?.audit_logged, true, "admin reset did not confirm audit_logged:true");
  report("admin-reset-user-password changes the test participant password and records audit", true, "audit_logged:true");

  const adminChangedSession = await login(participantUsername, adminTemporaryPassword);
  assert.ok(adminChangedSession.access_token, "Participant could not log in with admin-reset password");

  const adminRestore = await invoke("admin-reset-user-password", {
    token: adminSession.access_token,
    body: {
      user_id: participantId,
      new_password: participantPassword,
    },
  });
  assert.equal(adminRestore.status, 200, `admin restore expected 200, received ${adminRestore.status}`);
  assert.equal(adminRestore.data?.success, true);
  assert.equal(adminRestore.data?.audit_logged, true, "restoration audit was not recorded");
  participantAdminPasswordChanged = false;
  report("participant password restored after admin-reset test", true);
} catch (error) {
  report("integration suite", false, error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
} finally {
  // Best-effort recovery if an assertion or network failure occurs after a password was changed.
  if (participantId && participantSelfPasswordChanged) {
    try {
      try {
        await login(participantUsername, participantPassword);
        report("cleanup verified participant password was already original", true);
      } catch {
        const session = await login(participantUsername, participantTemporaryPassword);
        const restored = await invoke("change-password", {
          token: session.access_token,
          body: {
            current_password: participantTemporaryPassword,
            new_password: participantPassword,
          },
        });
        assert.equal(restored.status, 200);
        assert.equal(restored.data?.success, true);
        report("cleanup restored participant password after self-change", true);
      }
    } catch (error) {
      report("CRITICAL cleanup failure: restore participant password", false, error instanceof Error ? error.message : String(error));
      process.exitCode = 1;
    }
  }

  if (participantId && participantAdminPasswordChanged && adminSession?.access_token) {
    try {
      try {
        await login(participantUsername, participantPassword);
        report("cleanup verified participant password was already original after admin test", true);
      } catch {
        const restored = await invoke("admin-reset-user-password", {
          token: adminSession.access_token,
          body: {
            user_id: participantId,
            new_password: participantPassword,
          },
        });
        assert.equal(restored.status, 200);
        assert.equal(restored.data?.success, true);
        report("cleanup restored participant password after admin reset", true);
      }
    } catch (error) {
      report("CRITICAL cleanup failure: restore participant password after admin reset", false, error instanceof Error ? error.message : String(error));
      process.exitCode = 1;
    }
  }
}
