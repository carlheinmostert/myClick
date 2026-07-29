// Passkey sign-in for the browser.
//
// Steps 1-4 exercise machinery the iOS app runs daily -- the same edge
// functions, the same challenge handling, the same sign-counter clone
// detection. Step 5, redeeming the one-time ticket that passkey-login-finish
// returns, has NEVER run outside iOS. That is the step this whole slice exists
// to prove, so its failure is reported under its own step name rather than
// folded into a generic sign-in error: a school administrator seeing "your
// device was verified but we could not finish" is a finding, and seeing
// "sign-in failed" is noise.
//
// passkey-login-begin requires an email: it uses the address to look up which
// credentials to allow. There is no bare "continue with a passkey" button
// available without changing the edge function.
//
// Everything the module talks to is injected, so the whole of it is testable
// under Node with no browser and no network.

class SignInError extends Error {
  constructor(step, message) {
    super(message);
    this.name = "SignInError";
    this.step = step;
  }
}

async function postJson(fetchFn, url, body, step) {
  let response;
  try {
    response = await fetchFn(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
  } catch (cause) {
    throw new SignInError(step, `could not reach the server: ${cause.message}`);
  }
  if (!response.ok) {
    throw new SignInError(step, `the server refused the request (${response.status})`);
  }
  return response.json();
}

export function makeSession({ client, functionsUrl, fetchFn, webauthn }) {
  return {
    async signIn(rawEmail) {
      const email = String(rawEmail ?? "").trim().toLowerCase();
      if (!email) throw new SignInError("begin", "enter your email address");

      // 1-2. Ask which credentials this address may use.
      const options = await postJson(
        fetchFn,
        `${functionsUrl}/passkey-login-begin`,
        { email },
        "begin",
      );
      // An unknown address returns well-formed options with an EMPTY credential
      // list, deliberately, so the page cannot be used to discover who has an
      // account. That is why this is a client-side check rather than a server
      // error we could just surface.
      if (!options.allowCredentials || options.allowCredentials.length === 0) {
        throw new SignInError("begin", "no passkey is registered for this device");
      }

      // 3. The authenticator signs the challenge.
      let assertion;
      try {
        assertion = await webauthn.get(options);
      } catch (cause) {
        throw new SignInError("assert", `your device did not complete the request: ${cause.message}`);
      }
      if (!assertion) {
        throw new SignInError("assert", "your device did not complete the request");
      }

      // 4. The server verifies it and hands back a one-time ticket.
      const finished = await postJson(
        fetchFn,
        `${functionsUrl}/passkey-login-finish`,
        { assertion },
        "finish",
      );
      if (!finished.token_hash) {
        throw new SignInError(
          "finish",
          "the server verified your device but returned no sign-in ticket",
        );
      }

      // 5. Redeem the ticket for a real, refreshable session. NEVER DONE OUTSIDE
      // iOS. If this fails, that IS the result of this slice -- see the design's
      // open risks: the ticket is a magic-link token normally consumed within
      // seconds of being emailed, and it may not survive a slow authenticator
      // prompt on a poor connection. The fallback, if it bites, is signing a
      // short-lived JWT directly instead, which is a design change rather than a
      // patch.
      const { data, error } = await client.auth.verifyOtp({
        type: "email",
        token_hash: finished.token_hash,
      });
      if (error) {
        throw new SignInError("exchange", `the sign-in ticket was refused: ${error.message}`);
      }
      if (!data || !data.session) {
        throw new SignInError("exchange", "the sign-in ticket was accepted but no session came back");
      }
      return data.session;
    },

    async signOut() {
      const { error } = await client.auth.signOut();
      if (error) throw new Error(`sign out failed: ${error.message}`);
    },

    async getSession() {
      const { data, error } = await client.auth.getSession();
      if (error) throw new Error(`could not read the session: ${error.message}`);
      return data.session;
    },
  };
}
