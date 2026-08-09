// Wiring. The only module that touches the DOM.
//
// Everything with logic in it lives in api.js, session.js, views.js, actions.js
// and errors.js, which are testable under Node. What is left here is event
// handlers and assignment, which is the part only a real browser can exercise.
//
// Each region fails on its own. A broken dashboard read must not blank the
// Members table, a failed write must report where the write happened, and nothing
// anywhere retries by itself: an automatic retry masks exactly the intermittency
// this console is built to make visible.

import { makeApi } from "./api.js";
import { makeSession } from "./session.js";
import { makeActions, REGION, parseAddressList } from "./actions.js";
import {
  organisationSurface,
  renderOrganisationList,
  renderDashboard,
  renderMemberRows,
  renderInvitationRows,
  renderInviteOutcomes,
  renderMintedToken,
  renderConfirm,
  renderNotice,
  pendingTargets,
  recordedAddress,
  roleLabel,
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

const SCREENS = ["screen-signin", "screen-join", "screen-picker", "screen-org"];
const show = (id) => {
  for (const s of SCREENS) el(s).hidden = s !== id;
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

// The Organisation on screen and everything read for it. Held in one place so a
// re-read after a write repaints from the same state the confirmations were
// written against.
//
// null means "not read" and is NOT the same as an empty array or a zero. A failed
// dashboard read leaves `dashboard` null, and every consumer -- the licence
// control's availability, the removal confirmation's seat count -- must treat that
// as unknown rather than as none.
//
// `pending` is the basket: local, unsent, and deliberately NOT re-seeded on every
// dashboard re-read, or a stepper press followed by a repaint would throw away what
// the administrator just chose.
let current = { row: null, dashboard: null, rows: null, invitations: null, pending: null };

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

// ---------------------------------------------------------------------------
// The confirmation dialog
// ---------------------------------------------------------------------------

// A native <dialog>, so the modal behaviour, the focus trap and Escape are the
// browser's. Escape closes with an empty returnValue, which is a refusal -- so
// the only way to get true out of here is to press the confirming button.
function confirmWrite(spec) {
  return new Promise((resolve) => {
    const dialog = el("confirm-dialog");
    dialog.innerHTML = renderConfirm(spec);
    dialog.returnValue = "";
    const onClose = () => {
      dialog.removeEventListener("close", onClose);
      resolve(dialog.returnValue === "confirm");
    };
    dialog.addEventListener("close", onClose);
    dialog.showModal();
  });
}

// ---------------------------------------------------------------------------
// Reading and painting
// ---------------------------------------------------------------------------

function noticeInto(id, title, body) {
  el(id).innerHTML = renderNotice({ title, body });
}

function clearNotice(id) {
  el(id).innerHTML = "";
}

function paintHeader(row) {
  el("org-name").textContent = row.name;
  el("org-role").textContent = roleLabel(row.role);
  el("org-sub").textContent = `${row.member_count} members - ${row.seat_count} seats`;
}

function paintDashboard() {
  el("dashboard-region").innerHTML = renderDashboard(current.dashboard, current.pending, {
    nowMs: Date.now(),
  });
}

function paintMembers() {
  el("member-rows").innerHTML = renderMemberRows(current.rows ?? [], viewer.id, {
    canAdmin: true,
    // null when the dashboard read failed. The licence control refuses to offer a
    // product it cannot prove is available, rather than guessing at spare seats.
    dash: current.dashboard,
  });
}

function paintInvitations() {
  el("invitation-rows").innerHTML = renderInvitationRows(current.invitations ?? [], Date.now());
}

// Re-read the named regions, repaint them, and hand the fresh rows back.
//
// A region whose read itself failed is deliberately ABSENT from the returned
// object, so "we could not tell" never collapses into "it is gone".
async function reload(regions) {
  const fresh = {};
  const organisationId = current.row?.organisation_id;

  if (regions.includes(REGION.HEADER)) {
    try {
      const rows = await api.listMyOrganisations();
      fresh.organisations = rows;
      const row = rows.find((r) => r.organisation_id === organisationId);
      if (row) {
        current.row = row;
        paintHeader(row);
      }
    } catch (e) {
      noticeInto(
        "org-state",
        "We could not refresh this Organisation's totals.",
        `The counts above may now be out of date. ${e.message}`,
      );
    }
  }

  // The dashboard before the members: the licence control's availability is
  // decided from the dashboard's owned and assigned counts, so reading them the
  // other way round would paint a control one write out of date.
  if (regions.includes(REGION.DASHBOARD)) {
    try {
      current.dashboard = fresh.dashboard = await api.getOrganisationDashboard(organisationId);
      // Seed the basket the first time only, and from any request already open, so
      // an administrator sees what they last asked for and can adjust it rather
      // than starting from the current inventory.
      if (current.pending === null) current.pending = seedPending(current.dashboard);
      clearNotice("dashboard-notice");
      paintDashboard();
    } catch (e) {
      current.dashboard = null;
      el("dashboard-region").innerHTML = renderNotice({
        title: "We could not read this Organisation's totals.",
        body: `Nothing is shown rather than numbers that might be wrong, and the licence column below cannot be changed until this read works. ${e.message}`,
      });
    }
  }

  if (regions.includes(REGION.MEMBERS)) {
    try {
      current.rows = fresh.rows = await api.listOrganisationMemberRows(organisationId);
      clearNotice("members-notice");
      paintMembers();
    } catch (e) {
      current.rows = null;
      el("members-region").innerHTML = renderNotice({
        title: "We could not read the members of this Organisation.",
        body: `Nothing is shown rather than a list that might be wrong. ${e.message}`,
      });
    }
  }

  if (regions.includes(REGION.LINKS)) {
    try {
      current.invitations = fresh.invitations =
        await api.listOrganisationInvitations(organisationId);
      clearNotice("invitations-notice");
      paintInvitations();
    } catch (e) {
      current.invitations = null;
      el("invitations-region").innerHTML = renderNotice({
        title: "We could not read this Organisation's join links.",
        body: `Nothing is shown rather than a list that might be wrong. ${e.message}`,
      });
    }
  }

  return fresh;
}

// The basket's starting position: whatever is already on an open request, else
// what the Organisation owns today with no top-up.
function seedPending(dash) {
  if (dash?.request_id) {
    return {
      photographer: Number(dash.request_photographer_seats),
      streaming: Number(dash.request_streaming_seats),
      topupGb: Number(dash.request_pack_topup_gb),
    };
  }
  return {
    photographer: Number(dash?.photographer_seats_owned ?? 0),
    streaming: Number(dash?.streaming_seats_owned ?? 0),
    topupGb: 0,
  };
}

const actions = makeActions({ api, confirm: confirmWrite, reload });

// ---------------------------------------------------------------------------
// Screens
// ---------------------------------------------------------------------------

const MEMBER_STATE = (name) => [
  `You are a member of ${name}.`,
  "Seats, members, invitations and Flow belong to the Organisation's admins, so there is nothing here for you to manage. Nothing has gone wrong.",
];

const INACTIVE_STATE = (name, state) => [
  `${name} is ${state}.`,
  "You are an admin, but while the Organisation is not active the database returns nothing to every management read and refuses every change. The controls are hidden rather than shown broken. Talk to us to put it back.",
];

async function openOrganisation(row) {
  current = { row, dashboard: null, rows: null, invitations: null, pending: null };
  paintHeader(row);
  clearNotice("org-state");
  clearNotice("dashboard-notice");
  clearNotice("members-notice");
  clearNotice("invitations-notice");
  el("invite-outcome").innerHTML = "";
  el("minted-region").innerHTML = "";
  show("screen-org");

  // Three surfaces, decided from list_my_organisations alone. The plain-member
  // one shows no failure of any kind: a member reading empty lists is the
  // database working as designed.
  const surface = organisationSurface(row);
  el("admin-region").hidden = surface !== "admin";

  if (surface === "member") {
    noticeInto("org-state", ...MEMBER_STATE(row.name));
    return;
  }
  if (surface === "inactive") {
    noticeInto("org-state", ...INACTIVE_STATE(row.name, row.state));
    return;
  }

  await reload([REGION.DASHBOARD, REGION.MEMBERS, REGION.LINKS]);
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

  // Signed in and in nothing. This is the one screen where an invitation code can
  // be redeemed, so it is its own screen rather than a notice bolted onto sign-in.
  if (rows.length === 0) {
    el("join-error").innerHTML = "";
    show("screen-join");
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

// ---------------------------------------------------------------------------
// Writes
// ---------------------------------------------------------------------------

// One dispatcher for every control in the admin region. Delegated, because the
// tables are repainted after every write and per-row listeners would have to be
// rebound each time.
el("admin-region").addEventListener("click", async (event) => {
  const button = event.target.closest("button[data-act]");
  if (!button) return;
  const act = button.dataset.act;
  // The steppers and the basket reset are LOCAL. They touch no database, so they
  // must not go through runAction, which disables the control while it awaits an
  // RPC that would never be issued.
  if (act === "step" || act === "clear-basket") {
    adjustBasket(act, button);
    return;
  }
  await runAction(button, act);
});

// The licence column is a <select>, so it fires on change rather than on click.
// Same delegation, same region, for the same reason.
el("admin-region").addEventListener("change", async (event) => {
  const select = event.target.closest(`select[data-act="licence"]`);
  if (!select) return;
  await runSelectAction(select);
});

el("invite-button").addEventListener("click", async (event) => {
  await runAction(event.currentTarget, "invite");
});

el("mint-button").addEventListener("click", async (event) => {
  await runAction(event.currentTarget, "mint");
});

function adjustBasket(act, button) {
  if (!current.dashboard) return;
  if (act === "clear-basket") {
    current.pending = seedPending({ ...current.dashboard, request_id: null });
  } else {
    const field = button.dataset.field;
    const delta = Number(button.dataset.delta);
    const next = { ...pendingTargets(current.pending, current.dashboard) };
    if (!(field in next) || !Number.isFinite(delta)) return;
    next[field] = next[field] + delta;
    current.pending = next;
  }
  // pendingTargets floors every figure again on the way out, so a press that would
  // go below the seats already handed out simply does not move.
  paintDashboard();
}

// Back to what the Organisation owns, with nothing pending. Only repaints when
// there IS a dashboard: a failed dashboard read left a notice in that region, and
// replacing it with a screen of zeros would hide the failure.
function resetBasket() {
  if (!current.dashboard) {
    current.pending = null;
    return;
  }
  current.pending = seedPending(current.dashboard);
  paintDashboard();
}

// Disable while it runs. Not a retry guard and not a lock -- it stops the same
// press landing twice.
async function runAction(button, act) {
  button.disabled = true;
  try {
    const result = await dispatch(button, act);
    if (!result || result.cancelled) return;
    if (result.ok) {
      clearNotice(noticeFor(act));
      if (act === "mint" && result.token) {
        el("minted-region").innerHTML = renderMintedToken(result.token);
      }
      if (act === "invite" && result.outcomes) {
        // Straight off the write's own return value. A failed re-read must not
        // lose the per-address report or the links inside it.
        el("invite-outcome").innerHTML = renderInviteOutcomes(result.outcomes);
        el("invite-addresses").value = "";
      }
      return;
    }
    noticeInto(noticeFor(act), result.failure.title, result.failure.body);
  } finally {
    button.disabled = false;
  }
}

async function runSelectAction(select) {
  select.disabled = true;
  try {
    const accountId = select.dataset.account;
    const row = (current.rows ?? []).find((r) => r.account_id === accountId);
    const result = await actions.setMemberLicence({
      organisationId: current.row.organisation_id,
      accountId,
      memberLabel: labelFor(accountId),
      from: row?.licence_product ?? null,
      to: select.value === "" ? null : select.value,
    });
    if (!result || result.cancelled) {
      // A refused confirmation leaves the menu showing what was chosen and not
      // written. Repaint from what we actually hold, so the screen and the
      // database agree again.
      paintMembers();
      return;
    }
    if (result.ok) {
      clearNotice("members-notice");
      return;
    }
    noticeInto("members-notice", result.failure.title, result.failure.body);
  } finally {
    select.disabled = false;
  }
}

// WHERE A FAILURE LANDS. The default must name a region that EXISTS: with an
// unlisted act resolving to a missing element, noticeInto would throw inside
// runAction's try, finally would swallow it, and the administrator would be told
// nothing at all.
const NOTICE_BY_ACT = {
  mint: "invitations-notice",
  "revoke-invitation": "invitations-notice",
  invite: "invite-outcome",
  "request-seats": "dashboard-notice",
  "withdraw-request": "dashboard-notice",
};
const noticeFor = (act) => NOTICE_BY_ACT[act] ?? "members-notice";

// Never "You" for somebody else and never a bare null. A row whose holder we
// cannot name says so rather than rendering the word "null" into a sentence about
// taking something away from them.
//
// Lower-case "you" because this lands mid-sentence -- accountLabel's "You" is a
// table cell, not prose.
function labelFor(accountId) {
  if (!accountId) return "nobody";
  if (viewer.id && accountId === viewer.id) return "you";
  return recordedAddress(accountId, current.rows) ?? accountId;
}

async function dispatch(button, act) {
  const row = current.row;
  const accountId = button.dataset.account;

  if (act === "invite") {
    const addresses = parseAddressList(el("invite-addresses").value);
    if (addresses.length === 0) {
      noticeInto(
        "invite-outcome",
        "Put an address in first.",
        "Type or paste the email addresses of the people you want to invite, separated by semicolons.",
      );
      return null;
    }
    return actions.createInvitations({
      organisationId: row.organisation_id,
      addresses,
      role: el("invite-role").value,
      // Computed from the browser clock. Minutes of skew are immaterial against a
      // window measured in days, and passing it explicitly keeps what the console
      // asked for visible rather than hidden in a SQL default.
      expiry: new Date(Date.now() + 14 * 24 * 60 * 60 * 1000).toISOString(),
    });
  }

  if (act === "cancel-invitation") {
    const token = button.dataset.token;
    const invitation = (current.rows ?? []).find((r) => r.invitation_id === token);
    return actions.cancelInvitation({
      invitationToken: token,
      addressLabel: invitation?.address ?? "that address",
    });
  }

  if (act === "request-seats") {
    const result = await actions.requestSeatChange({
      organisationId: row.organisation_id,
      organisationName: row.name,
      targets: pendingTargets(current.pending, current.dashboard),
    });
    // A sent request becomes the new starting point, so the basket stops showing a
    // change that has already been asked for. A FAILED one keeps the basket exactly
    // as it was, because that is what the administrator would have to retype.
    if (result?.ok) resetBasket();
    return result;
  }

  if (act === "withdraw-request") {
    const result = await actions.withdrawSeatChangeRequest({
      requestId: button.dataset.request,
    });
    if (result?.ok) resetBasket();
    return result;
  }

  if (act === "mint") {
    const usesRaw = el("mint-uses").value;
    const days = Number(el("mint-expiry").value);
    return actions.mintInvitation({
      organisationId: row.organisation_id,
      organisationName: row.name,
      role: el("mint-role").value,
      expiry: new Date(Date.now() + days * 24 * 60 * 60 * 1000).toISOString(),
      maxUses: usesRaw === "" ? null : Number(usesRaw),
    });
  }

  if (act === "revoke-invitation") {
    return actions.revokeInvitation({ invitationToken: button.dataset.token });
  }

  if (act === "remove") {
    return actions.removeMember({
      organisationId: row.organisation_id,
      organisationName: row.name,
      accountId,
      memberLabel: labelFor(accountId),
      // null, not zero, when the members list could not be read -- the dialog says
      // "we cannot tell you" rather than the reassuring lie.
      seatsHeld: current.rows ? seatsHeldBy(accountId) : null,
    });
  }

  if (act === "reinstate") {
    return actions.reinstateMember({
      organisationId: row.organisation_id,
      accountId,
      memberLabel: labelFor(accountId),
    });
  }

  if (act === "role") {
    return actions.setRole({
      organisationId: row.organisation_id,
      organisationName: row.name,
      accountId,
      memberLabel: labelFor(accountId),
      role: button.dataset.role,
    });
  }

  return null;
}

// The reported seat plus whatever the row says was not reported. A member holding
// two Organisation seats shows one in the table, and a removal confirmation that
// counted only that one would understate what returns.
function seatsHeldBy(accountId) {
  const row = (current.rows ?? []).find((r) => r.account_id === accountId);
  if (!row) return 0;
  return (row.licence_id ? 1 : 0) + (Number(row.extra_licence_count) || 0);
}

// ---------------------------------------------------------------------------
// Sign in, join, sign out
// ---------------------------------------------------------------------------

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

el("join-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const button = el("join-button");
  const code = el("join-code").value.trim();
  el("join-error").innerHTML = "";
  if (!code) {
    el("join-error").innerHTML = renderNotice({
      title: "Put the code in first.",
      body: "It is a long string of letters, numbers and dashes, sent to you by whoever runs the Organisation.",
    });
    return;
  }
  button.disabled = true;
  try {
    const result = await actions.joinWithCode({ invitationToken: code });
    if (result.ok) {
      el("join-code").value = "";
      await afterSignIn();
      return;
    }
    el("join-error").innerHTML = renderNotice(result.failure);
  } finally {
    button.disabled = false;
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

// An invitation is a LINK now, not a code somebody retypes. The link carries the
// invitation id in ?invite=, and this is what turns it back into the thing the
// join box wants -- without it the copyable link would be a copyable string.
(() => {
  const invite = new URLSearchParams(window.location.search).get("invite");
  if (invite) el("join-code").value = invite;
})();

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
