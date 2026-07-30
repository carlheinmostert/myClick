// Wiring. The only module that touches the DOM.
//
// Everything with logic in it lives in api.js, session.js and views.js, which
// are testable under Node. What is left here is event handlers and assignment,
// which is the part only a real browser can exercise -- and is exactly what the
// device verification in the plan covers.

import { makeApi } from "./api.js";
import { makeSession } from "./session.js";
import {
  renderOrganisationList,
  renderSeatRows,
  renderFlowGauge,
  renderNotice,
} from "./views.js";
import { toRequestOptions, toAssertionJson } from "./webauthn.js";

const SUPABASE_URL = "https://gjwsgizrruxhviuffhqj.supabase.co";
// Publishable key. Safe in client code by design -- it identifies the project
// and carries no authority of its own; every organisation table is deny-all RLS
// and every read is an enumerated SECURITY DEFINER function.
const SUPABASE_KEY = "sb_publishable_UBTV0PYsxviCGeo0kWJKEg_JE6Gb3YD";

const client = window.supabase.createClient(SUPABASE_URL, SUPABASE_KEY);
const api = makeApi(client);
const session = makeSession({
  client,
  functionsUrl: `${SUPABASE_URL}/functions/v1`,
  fetchFn: (...args) => fetch(...args),
  webauthn: {
    get: async (optionsJson) => {
      if (!window.PublicKeyCredential) {
        throw new Error("this browser does not support passkeys");
      }
      // The server sends base64url strings; the API needs binary. Prefer the
      // native conversions where the browser has them.
      const options =
        typeof PublicKeyCredential.parseRequestOptionsFromJSON === "function"
          ? PublicKeyCredential.parseRequestOptionsFromJSON(optionsJson)
          : toRequestOptions(optionsJson);

      const credential = await navigator.credentials.get({ publicKey: options });
      if (!credential) return null;

      // And back again: a PublicKeyCredential stringifies to "{}".
      return typeof credential.toJSON === "function"
        ? credential.toJSON()
        : toAssertionJson(credential);
    },
  },
});

const el = (id) => document.getElementById(id);

// Show which build is on screen, so a stale page is visible rather than
// suspected. version.js is written at deploy time and git-ignored, so it is
// absent when the page is served locally.
(() => {
  const b = window.__CONSOLE_BUILD;
  el("build-stamp").textContent = b ? `build ${b.build} · ${b.sha} · ${b.deployed}` : "dev";
})();
const show = (id) => {
  for (const s of ["screen-signin", "screen-picker", "screen-org"]) {
    el(s).hidden = s !== id;
  }
  // The session bar belongs to every signed-in screen and to none of the
  // signed-out one.
  el("session-bar").hidden = id === "screen-signin";
};

// Who is signed in. Read off the session itself rather than kept separately, so
// it cannot drift from the session actually authorising the reads.
let viewer = { id: null, email: null };

function setViewer(session) {
  viewer = { id: session?.user?.id ?? null, email: session?.user?.email ?? null };
  el("session-who").textContent = viewer.email ? `Signed in as ${viewer.email}` : "";
}

// The four sign-in failures read differently to a person, and "exchange" is the
// one this slice exists to detect -- so it says so, rather than hiding behind a
// generic message that would make the finding invisible.
const SIGNIN_MESSAGES = {
  begin: {
    title: "No passkey is registered for this device.",
    body: "If you have an account, sign in on the device that holds your passkey. If you do not, ask whoever runs your Organisation to invite you.",
  },
  assert: {
    title: "Your device did not complete the request.",
    body: "The prompt was cancelled or timed out. Try again.",
  },
  finish: {
    title: "We could not verify your device.",
    body: "Your passkey was not accepted. Try again.",
  },
  exchange: {
    title: "Your device was verified, but we could not finish signing you in.",
    body: "The sign-in ticket was refused. Nothing is wrong with your passkey. Try again - if it keeps happening, tell us, because this is the step we are still proving.",
  },
};

async function openOrganisation(row) {
  el("org-name").textContent = row.name;
  el("org-role").textContent = row.role;
  el("org-sub").textContent = `${row.member_count} members - ${row.seat_count} seats`;
  show("screen-org");

  // Each region fails on its own. A broken Flow read must not blank the seats,
  // and neither may render a plausible-looking zero.
  try {
    const seats = await api.listOrganisationSeats(row.organisation_id);
    el("seat-rows").innerHTML = renderSeatRows(seats, viewer.id);
  } catch (e) {
    el("seats-region").innerHTML = renderNotice({
      title: "We could not read your seats.",
      body: `Nothing is shown rather than a list that might be wrong. ${e.message}`,
    });
  }

  try {
    const pool = await api.getOrganisationFlowPool(row.organisation_id);
    el("flow-region").innerHTML = renderFlowGauge(pool);
  } catch (e) {
    el("flow-region").innerHTML = renderNotice({
      title: "We could not read your Flow allowance.",
      body: `Nothing is shown rather than a number that might be wrong. ${e.message}`,
    });
  }
}

async function afterSignIn() {
  let rows;
  try {
    rows = await api.listMyOrganisations();
  } catch (e) {
    el("signin-error").innerHTML = renderNotice({
      title: "We signed you in but could not read your Organisations.",
      body: e.message,
    });
    show("screen-signin");
    return;
  }

  if (rows.length === 0) {
    el("signin-error").innerHTML = renderNotice({
      title: "You are not a member of any Organisation.",
      body: "Ask whoever runs your Organisation to invite you.",
    });
    show("screen-signin");
    return;
  }

  // One Organisation is the common case, so the picker is skipped entirely.
  if (rows.length === 1) {
    await openOrganisation(rows[0]);
    return;
  }

  el("orglist").innerHTML = renderOrganisationList(rows);
  for (const button of el("orglist").querySelectorAll("button[data-organisation-id]")) {
    button.addEventListener("click", () => {
      const row = rows.find((r) => r.organisation_id === button.dataset.organisationId);
      if (row) openOrganisation(row);
    });
  }
  show("screen-picker");
}

el("signin-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const button = el("signin-button");
  el("signin-error").innerHTML = "";
  button.disabled = true;
  button.innerHTML = `<span class="spinner"></span>Waiting for your device`;
  try {
    setViewer(await session.signIn(el("email").value));
    await afterSignIn();
  } catch (e) {
    // Always append the underlying cause. The first live run reported
    // "cancelled or timed out" for what was actually a type error, and the real
    // message was discarded -- on a slice whose entire purpose is producing a
    // diagnosis, that made the failure unreadable.
    const known = SIGNIN_MESSAGES[e.step];
    el("signin-error").innerHTML = renderNotice(
      known
        ? { title: known.title, body: `${known.body} (${e.message})` }
        : { title: "We could not sign you in.", body: e.message },
    );
  } finally {
    button.disabled = false;
    button.textContent = "Continue";
  }
});

el("signout-button").addEventListener("click", async () => {
  try {
    await session.signOut();
  } finally {
    setViewer(null);
    el("email").value = "";
    el("signin-error").innerHTML = "";
    show("screen-signin");
  }
});

// A refresh must not demand Face ID again.
(async () => {
  try {
    const existing = await session.getSession();
    if (existing) {
      setViewer(existing);
      await afterSignIn();
    }
  } catch {
    show("screen-signin");
  }
})();
