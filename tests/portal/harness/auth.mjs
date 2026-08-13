// Sign-in for portal E2E.
//
// Chosen path: test-only auth door via token_hash + console env.js hook.
// Why not virtual authenticator as the default: passkey.ts locks
// RP_ID = "myclick.camera" and EXPECTED_ORIGIN = ["https://myclick.camera"].
// A Chromium virtual authenticator on http://127.0.0.1 cannot satisfy that
// server-side verification. Empirical leftover (Carl 2026-08-13): virtual
// authenticator vs RP remains open — set PORTAL_BASE_URL=https://myclick.camera
// and PORTAL_WEBAUTHN=1 later if a seeded credential is available.
//
// The door is honest about the session: it uses the same GoTrue verifyOtp
// exchange passkey-login-finish returns a token_hash for. It fails loud when
// the hook is missing or verifyOtp refuses.

import { mintTokenHash } from "./db.mjs";

export async function signInViaTestDoor(page, { email, baseUrl }) {
  if (!email) throw new Error("portal-e2e: signInViaTestDoor requires email");
  const tokenHash = await mintTokenHash(email);

  await page.addInitScript(() => {
    globalThis.__MYCLICK_PORTAL_E2E__ = true;
  });

  await page.goto(`${baseUrl.replace(/\/+$/, "")}/console/`, {
    waitUntil: "domcontentloaded",
  });

  // Wait for main.js to attach injectSession onto the marker env.js created.
  await page.waitForFunction(
    () =>
      globalThis.__MYCLICK_PORTAL_TEST__ &&
      typeof globalThis.__MYCLICK_PORTAL_TEST__.injectSession === "function",
    { timeout: 15_000 },
  );

  const result = await page.evaluate(async (hash) => {
    return globalThis.__MYCLICK_PORTAL_TEST__.injectSession(hash);
  }, tokenHash);

  if (!result?.userId) {
    throw new Error("portal-e2e: injectSession returned no userId — sign-in failed loud");
  }

  // Signed-in chrome: session bar or org screen / picker / join.
  await page.waitForFunction(
    () => {
      const bar = document.getElementById("session-bar");
      return bar && !bar.hidden;
    },
    { timeout: 15_000 },
  );

  return result;
}

/**
 * Optional WebAuthn path. Currently refuses with a clear sentence unless
 * PORTAL_WEBAUTHN=1 is set — so CI does not silently pretend passkeys worked.
 */
export async function signInViaVirtualAuthenticator(_page, _opts) {
  throw new Error(
    "portal-e2e: virtual authenticator path is not wired yet (RP ID myclick.camera / " +
      "EXPECTED_ORIGIN https://myclick.camera). Use the test door (default), or set " +
      "PORTAL_WEBAUTHN=1 once a seeded credential + myclick.camera origin are available.",
  );
}

export async function signIn(page, opts) {
  if (process.env.PORTAL_WEBAUTHN === "1") {
    return signInViaVirtualAuthenticator(page, opts);
  }
  return signInViaTestDoor(page, opts);
}
