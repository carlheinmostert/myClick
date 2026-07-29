import { test } from "node:test";
import assert from "node:assert/strict";
import { makeSession } from "../../web/console/session.js";

const OPTIONS = { challenge: "abc", rpId: "myclick.camera", allowCredentials: [{ id: "cred-1" }] };
const ASSERTION = { id: "cred-1", response: { signature: "sig" } };

function harness(overrides = {}) {
  const calls = [];
  const fetchFn = async (url, init) => {
    calls.push({ url, body: JSON.parse(init.body) });
    if (url.endsWith("/passkey-login-begin")) {
      return { ok: true, status: 200, json: async () => overrides.begin ?? OPTIONS };
    }
    if (url.endsWith("/passkey-login-finish")) {
      if (overrides.finishStatus) {
        return { ok: false, status: overrides.finishStatus, json: async () => ({}) };
      }
      return { ok: true, status: 200, json: async () => overrides.finish ?? { token_hash: "th-1", type: "email" } };
    }
    throw new Error(`unexpected url ${url}`);
  };
  const client = {
    auth: {
      verifyOtp: async (args) => {
        calls.push({ verifyOtp: args });
        return overrides.verify ?? { data: { session: { access_token: "at-1" } }, error: null };
      },
      signOut: async () => {
        calls.push({ signOut: true });
        return { error: null };
      },
      getSession: async () => ({ data: { session: overrides.current ?? null }, error: null }),
    },
  };
  const webauthn = {
    get: async () => {
      if (overrides.assertionThrows) throw new Error("NotAllowedError");
      return overrides.assertion === undefined ? ASSERTION : overrides.assertion;
    },
  };
  const session = makeSession({
    client,
    functionsUrl: "https://example.supabase.co/functions/v1",
    fetchFn,
    webauthn,
  });
  return { session, calls };
}

test("a successful sign-in walks begin, assert, finish, exchange in order", async () => {
  const { session, calls } = harness();
  const result = await session.signIn("Admin@Greenfield.Test ");
  assert.equal(result.access_token, "at-1");
  assert.ok(calls[0].url.endsWith("/passkey-login-begin"));
  assert.ok(calls[1].url.endsWith("/passkey-login-finish"));
  assert.deepEqual(calls[2].verifyOtp, { type: "email", token_hash: "th-1" });
});

test("the email is trimmed and lowercased before it is sent", async () => {
  const { session, calls } = harness();
  await session.signIn("  Admin@Greenfield.Test  ");
  assert.deepEqual(calls[0].body, { email: "admin@greenfield.test" });
});

test("an empty email never reaches the network", async () => {
  const { session, calls } = harness();
  await assert.rejects(() => session.signIn("   "), (e) => e.step === "begin");
  assert.equal(calls.length, 0);
});

test("no allowed credentials is a begin failure with a distinguishable step", async () => {
  const { session } = harness({ begin: { ...OPTIONS, allowCredentials: [] } });
  await assert.rejects(
    () => session.signIn("nobody@elsewhere.test"),
    (e) => e.step === "begin" && /no passkey/i.test(e.message),
  );
});

test("a cancelled authenticator is an assert failure, not an exchange failure", async () => {
  const { session } = harness({ assertionThrows: true });
  await assert.rejects(() => session.signIn("a@b.test"), (e) => e.step === "assert");
});

test("an authenticator returning nothing is also an assert failure", async () => {
  const { session } = harness({ assertion: null });
  await assert.rejects(() => session.signIn("a@b.test"), (e) => e.step === "assert");
});

test("a refused ticket is reported as an exchange failure -- the step this slice exists to detect", async () => {
  const { session } = harness({
    verify: { data: { session: null }, error: { message: "Token has expired" } },
  });
  await assert.rejects(
    () => session.signIn("a@b.test"),
    (e) => e.step === "exchange" && /Token has expired/.test(e.message),
  );
});

test("a ticket accepted but yielding no session is still an exchange failure", async () => {
  const { session } = harness({ verify: { data: { session: null }, error: null } });
  await assert.rejects(() => session.signIn("a@b.test"), (e) => e.step === "exchange");
});

test("a finish response with no ticket is a finish failure", async () => {
  const { session } = harness({ finish: { type: "email" } });
  await assert.rejects(() => session.signIn("a@b.test"), (e) => e.step === "finish");
});

test("an HTTP error from finish is a finish failure carrying the status", async () => {
  const { session } = harness({ finishStatus: 401 });
  await assert.rejects(
    () => session.signIn("a@b.test"),
    (e) => e.step === "finish" && /401/.test(e.message),
  );
});

test("getSession surfaces an existing session", async () => {
  const { session } = harness({ current: { access_token: "at-existing" } });
  assert.equal((await session.getSession()).access_token, "at-existing");
});

test("getSession returns null when nobody is signed in", async () => {
  const { session } = harness();
  assert.equal(await session.getSession(), null);
});
