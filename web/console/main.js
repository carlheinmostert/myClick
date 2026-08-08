// Wiring. The only module that touches the DOM.
//
// Everything with logic in it lives in api.js, session.js, views.js, actions.js
// and errors.js, which are testable under Node. What is left here is event
// handlers and assignment, which is the part only a real browser can exercise --
// and is exactly what the device verification in the plan covers.
//
// Each region fails on its own. A broken Flow read must not blank the seats, a
// failed write must report where the write happened, and nothing anywhere
// retries by itself: an automatic retry masks exactly the intermittency this
// console is built to make visible.

import { makeApi } from "./api.js";
import { makeSession } from "./session.js";
import { makeActions, REGION } from "./actions.js";
import {
  organisationSurface,
  renderOrganisationList,
  renderSeatRows,
  renderMemberRows,
  renderInvitationRows,
  renderAssigneeOptions,
  renderMintedToken,
  renderConfirm,
  renderFlowGauge,
  renderNotice,
  renderAddressControls,
  recordedAddress,
  seatLabel,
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
// null means "not read" and is NOT the same as an empty array. A failed seat read
// leaves seats null, and every consumer -- the removal confirmation's seat count,
// the stale-row detection in actions.js -- must treat that as unknown rather than
// as none.
let current = { row: null, seats: null, members: null, invitations: null };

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

function paintSeats() {
  const options = current.members ? renderAssigneeOptions(current.members, viewer.id) : "";
  el("seat-rows").innerHTML = renderSeatRows(current.seats ?? [], viewer.id, {
    canAdmin: true,
    assigneeOptions: options,
    // The roster is how a seat holder gets a name: list_organisation_seats returns
    // an assignee_id and nothing else.
    members: current.members,
  });
}

function paintMembers() {
  el("member-rows").innerHTML = renderMemberRows(current.members ?? [], viewer.id, {
    canAdmin: true,
  });
}

function paintInvitations() {
  el("invitation-rows").innerHTML = renderInvitationRows(current.invitations ?? [], Date.now());
}

// Re-read the named regions, repaint them, and hand the fresh rows back.
//
// It RETURNS the data as well as painting it because actions.js needs to ask
// whether the row a failed write named still exists -- and a region whose read
// itself failed is deliberately ABSENT from the returned object, so "we could not
// tell" never collapses into "it is gone".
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

  // People before seats: the seat table's assignee menu is built from the member
  // list, so reading them the other way round would offer a menu one write out of
  // date.
  if (regions.includes(REGION.PEOPLE)) {
    try {
      current.members = fresh.members = await api.listOrganisationMembers(organisationId);
      clearNotice("people-notice");
      paintMembers();
    } catch (e) {
      current.members = null;
      el("people-region").innerHTML = renderNotice({
        title: "We could not read the people in this Organisation.",
        body: `Nothing is shown rather than a list that might be wrong. ${e.message}`,
      });
    }
  }

  if (regions.includes(REGION.SEATS)) {
    try {
      current.seats = fresh.seats = await api.listOrganisationSeats(organisationId);
      clearNotice("seats-notice");
      paintSeats();
    } catch (e) {
      current.seats = null;
      el("seats-region").innerHTML = renderNotice({
        title: "We could not read your seats.",
        body: `Nothing is shown rather than a list that might be wrong. ${e.message}`,
      });
    }

    // The Flow allowance is bundled per ASSIGNED seat, so every seat write moves
    // this gauge. It rides with the seat region rather than having a region of
    // its own, because there is no write that moves one without the other.
    try {
      const pool = await api.getOrganisationFlowPool(organisationId);
      el("flow-region").innerHTML = renderFlowGauge(pool);
    } catch (e) {
      el("flow-region").innerHTML = renderNotice({
        title: "We could not read your Flow allowance.",
        body: `Nothing is shown rather than a number that might be wrong. ${e.message}`,
      });
    }
  }

  if (regions.includes(REGION.INVITATIONS)) {
    try {
      current.invitations = fresh.invitations =
        await api.listOrganisationInvitations(organisationId);
      clearNotice("invitations-notice");
      paintInvitations();
    } catch (e) {
      current.invitations = null;
      el("invitations-region").innerHTML = renderNotice({
        title: "We could not read this Organisation's invitations.",
        body: `Nothing is shown rather than a list that might be wrong. ${e.message}`,
      });
    }
  }

  return fresh;
}

const actions = makeActions({ api, confirm: confirmWrite, reload });

// ---------------------------------------------------------------------------
// Screens
// ---------------------------------------------------------------------------

const MEMBER_STATE = (name) => [
  `You are a member of ${name}.`,
  "Seats, people, invitations and Flow belong to the Organisation's admins, so there is nothing here for you to manage. Nothing has gone wrong.",
];

const INACTIVE_STATE = (name, state) => [
  `${name} is ${state}.`,
  "You are an admin, but while the Organisation is not active the database returns nothing to every management read and refuses every change. The controls are hidden rather than shown broken. Talk to us to put it back.",
];

async function openOrganisation(row) {
  current = { row, seats: null, members: null, invitations: null };
  paintHeader(row);
  clearNotice("org-state");
  clearNotice("seats-notice");
  clearNotice("people-notice");
  clearNotice("invitations-notice");
  el("minted-region").innerHTML = "";
  // Every surface, admin or not. The erasure right this feature leans on for its
  // whole privacy argument has to be reachable by the people it is for, and
  // everything below the admin region is hidden from them.
  el("address-region").innerHTML = renderAddressControls(row.name);
  clearNotice("address-notice");
  show("screen-org");

  // Three surfaces, decided from list_my_organisations alone. The plain-member
  // one shows no failure of any kind: a member reading empty lists is the
  // database working as designed, and the Flow gauge failure they used to see was
  // this console reporting correct behaviour as a fault.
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

  await reload([REGION.PEOPLE, REGION.SEATS, REGION.INVITATIONS]);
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
  await runAction(button, button.dataset.act);
});

el("mint-button").addEventListener("click", async (event) => {
  await runAction(event.currentTarget, "mint");
});

// The address block is OUTSIDE the admin region -- deliberately, so a plain member
// can reach it -- so it needs its own delegated listener rather than riding on the
// admin one.
el("address-region").addEventListener("click", async (event) => {
  const button = event.target.closest("button[data-act]");
  if (!button) return;
  await runAction(button, button.dataset.act);
});

// Disable while it runs. Not a retry guard and not a lock -- it stops the same
// press landing twice, which on assign_licence is the one write where two
// identical calls are not the same as one.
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
      return;
    }
    noticeInto(noticeFor(act), result.failure.title, result.failure.body);
  } finally {
    button.disabled = false;
  }
}

const NOTICE_BY_ACT = {
  mint: "invitations-notice",
  "revoke-invitation": "invitations-notice",
  role: "people-notice",
  remove: "people-notice",
  reinstate: "people-notice",
  "forget-my-email": "address-notice",
  "record-my-email": "address-notice",
};
const noticeFor = (act) => NOTICE_BY_ACT[act] ?? "seats-notice";

function seatFor(licenceId) {
  const index = (current.seats ?? []).findIndex((s) => s.licence_id === licenceId);
  return { seat: current.seats?.[index] ?? null, index };
}

// Never "You" for somebody else and never a bare null. A seat whose holder we
// cannot name says so rather than rendering the word "null" into a sentence about
// taking something away from them.
//
// Lower-case "you" because this lands mid-sentence -- accountLabel's "You" is a
// table cell, not prose -- and everything after the self case is the same one
// decision every table makes.
function labelFor(accountId) {
  if (!accountId) return "nobody";
  if (viewer.id && accountId === viewer.id) return "you";
  return recordedAddress(accountId, current.members) ?? accountId;
}

function chosenAssignee(button) {
  const select = button.closest("tr")?.querySelector("select.assignee");
  if (!select || !select.value) return null;
  return { id: select.value, label: select.selectedOptions[0]?.textContent ?? select.value };
}

async function dispatch(button, act) {
  const row = current.row;
  const licenceId = button.dataset.licence;
  const accountId = button.dataset.account;

  if (act === "mint") {
    const usesRaw = el("mint-uses").value;
    const days = Number(el("mint-expiry").value);
    return actions.mintInvitation({
      organisationId: row.organisation_id,
      organisationName: row.name,
      role: el("mint-role").value,
      // Computed from the browser clock. Minutes of skew are immaterial against a
      // window measured in days, and passing it explicitly keeps what the console
      // asked for visible rather than hidden in a SQL default.
      expiry: new Date(Date.now() + days * 24 * 60 * 60 * 1000).toISOString(),
      maxUses: usesRaw === "" ? null : Number(usesRaw),
    });
  }

  if (act === "revoke-invitation") {
    return actions.revokeInvitation({ invitationToken: button.dataset.token });
  }

  if (act === "forget-my-email" || act === "record-my-email") {
    // Only repaint People when the viewer really is an admin of an ACTIVE
    // Organisation: a plain member's People read comes back empty and the reload
    // would set current.members = null, which two other call sites read as
    // "unknown, not none".
    const isAdmin = organisationSurface(row) === "admin";
    return actions.myAddress({
      forget: act === "forget-my-email",
      organisationId: row.organisation_id,
      organisationName: row.name,
      repaintPeople: isAdmin,
    });
  }

  if (act === "assign" || act === "sponsor") {
    const { seat, index } = seatFor(licenceId);
    const assignee = chosenAssignee(button);
    if (!assignee) {
      noticeInto(
        "seats-notice",
        "Nobody is selected.",
        "Pick who the seat is for, then press the button again.",
      );
      return null;
    }
    if (act === "sponsor") {
      return actions.sponsorSeat({
        licenceId,
        seatLabel: seatLabel(index),
        accountId: assignee.id,
        assigneeLabel: assignee.label,
        organisationName: row.name,
      });
    }
    return actions.assignSeat({
      licenceId,
      seatLabel: seatLabel(index),
      assigneeAccountId: assignee.id,
      assigneeLabel: assignee.label,
      currentHolderLabel: seat?.assignee_id ? labelFor(seat.assignee_id) : null,
    });
  }

  if (act === "revoke") {
    const { seat, index } = seatFor(licenceId);
    return actions.revokeSeat({
      licenceId,
      seatLabel: seatLabel(index),
      product: seat?.product,
      holderLabel: labelFor(seat?.assignee_id),
    });
  }

  if (act === "withdraw") {
    const { seat, index } = seatFor(licenceId);
    return actions.withdrawSponsorship({
      licenceId,
      seatLabel: seatLabel(index),
      holderLabel: labelFor(seat?.assignee_id),
    });
  }

  if (act === "remove") {
    return actions.removeMember({
      organisationId: row.organisation_id,
      organisationName: row.name,
      accountId,
      memberLabel: labelFor(accountId),
      // null, not zero, when the seat list could not be read -- the dialog says
      // "we cannot tell you" rather than the reassuring lie.
      seatsHeld: current.seats
        ? current.seats.filter((s) => s.assignee_id === accountId).length
        : null,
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
