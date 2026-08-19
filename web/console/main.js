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
  renderOverviewCards,
  renderOrgCrumb,
  renderLicences,
  renderMemberRows,
  renderInviteOutcomes,
  inviteLicenceOptions,
  inviteLicenceHint,
  // A40: the ladder's one rule, imported rather than restated. What a press asks the
  // server for and what the renderer lights are the same arithmetic, and the moment
  // this file kept its own copy of it the two could drift a release apart.
  licenceLadderTarget,
  inviteMessageCount,
  renderAuditRows,
  renderConfirm,
  renderNotice,
  pendingTargets,
  rands as formatRands,
  recordedAddress,
  roleLabel,
} from "./views.js";
import { toRequestOptions, toAssertionJson } from "./webauthn.js";
import { createRain } from "./rain.js";

const SUPABASE_URL = "https://gjwsgizrruxhviuffhqj.supabase.co";
// Publishable key. Safe in client code by design -- it identifies the project
// and carries no authority of its own; every organisation table is deny-all RLS
// and every read is an enumerated SECURITY DEFINER function.
const SUPABASE_KEY = "sb_publishable_UBTV0PYsxviCGeo0kWJKEg_JE6Gb3YD";

const client = window.supabase.createClient(SUPABASE_URL, SUPABASE_KEY);
const api = makeApi(client);
// ONE CLOCK FOR EVERY STREAMING MARK ON THE PAGE, built from the window rather than
// reaching for globals of its own, so the whole of it is drivable under Node. A page
// with no requestAnimationFrame -- which is every test in tests/console -- gets a rain
// that never starts and the still frame views.js already emitted. See rain.js.
const rain = createRain(window);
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

// NAMES THE ELEMENT IT COULD NOT FIND. Every caller dereferences the result
// immediately, so a missing element throws either way -- but "Cannot set properties
// of null" says nothing, and that message is exactly what an administrator was shown
// as the reason a members read had failed. This throws a sentence somebody can act
// on instead. The static sweep in views.test.mjs is the other half: it catches a
// missing id before it ships.
const el = (id) => {
  const node = document.getElementById(id);
  if (!node) throw new Error(`the console page has no element with id "${id}"`);
  return node;
};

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
let current = {
  row: null,
  dashboard: null,
  // The Licences page's money, its orders and its Flow history. Separate reads
  // from the dashboard on purpose: get_organisation_billing is a NEW function
  // rather than a widened get_organisation_dashboard, because widening a granted
  // function's RETURNS TABLE is a drop-and-recreate and 0018 is the scar that
  // says what a recreate does to an ACL.
  billing: null,
  // A58. The proof-of-concept deadline: whether this Organisation is being billed at
  // all, and the date that changes. Its own read for the same reason billing is --
  // widening a granted RETURNS TABLE is a drop-and-recreate, and 0018 is the scar.
  terms: null,
  orders: null,
  topups: null,
  rows: null,
  auditRows: null,
  pending: null,
  // The pending order's money, and whether it belongs to what is on screen NOW.
  // "ready" only once a quote for the CURRENT targets has come back; see quoteNow.
  quote: null,
  quoteState: "ready",
};
// A23: which admin room is showing. Overview is the three cards.
let adminRoom = "overview";

// EVERY ORGANISATION THIS VIEWER IS IN, and the only thing the breadcrumb's picker
// rung paints from (A65). It is about the VIEWER rather than about the Organisation
// on screen, which is why it is here and not in `current` -- `current` is thrown away
// and rebuilt every time an Organisation is opened, and the way back out must not be.
//
// Written in exactly two places: the route that reads it at sign-in, and the
// REGION.HEADER reload, which re-reads the same function after a write. Anything that
// re-reads list_my_organisations and does not land it here leaves the rung painting a
// list one write out of date.
let myOrganisations = null;


// The invitation id carried in ?invite=, if there is one. Held in module state
// rather than only written into the input, because the ROUTE has to know about it:
// somebody already in an Organisation who opens an invitation link must still be
// shown the redemption box. It is cleared once the code has been used, so the
// route stops sending them back to it.
let pendingInvite = null;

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
  paintCrumb();
}

function paintCrumb() {
  const row = current.row;
  el("org-crumb").innerHTML = renderOrgCrumb({
    orgName: row?.name ?? "",
    room: adminRoom,
    memberCount: row?.member_count,
    seatCount: row?.seat_count,
  });
}

function paintOverview() {
  el("overview-region").innerHTML = renderOverviewCards(
    current.dashboard,
    current.rows,
  );
}

function paintLicenses() {
  el("licenses-region").innerHTML = renderLicences({
    dash: current.dashboard,
    billing: current.billing,
    terms: current.terms,
    orders: current.orders,
    topups: current.topups,
    pending: current.pending,
    quote: current.quote,
    quoteState: current.quoteState,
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
  // AFTER THE PAINT, EVERY TIME. A repaint replaces every node in the tbody, so the
  // glyphs the clock was driving a moment ago are detached and the ones on screen are
  // new. rain.mount re-scans and re-observes; without this call the rain stops dead on
  // the first write and never starts again.
  rain.mount(el("member-rows"));
}

// A66: the Members read is no longer an input. The server resolves the actor and the
// subject of every row, so this room paints correctly even when the Members read failed.
function paintAudit() {
  el("audit-rows").innerHTML = renderAuditRows(current.auditRows ?? [], viewer.id);
}

function showAdminRoom(room) {
  adminRoom = room;
  const overview = room === "overview";
  el("overview-region").hidden = !overview;
  el("licenses-region").hidden = room !== "licenses";
  el("members-room").hidden = room !== "members";
  el("audit-room").hidden = room !== "audit";
  paintCrumb();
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
      // The breadcrumb's picker rung paints from this list and never asks the server
      // itself, so the one place that DOES re-read has to hand the result over. A
      // member removed from another Organisation between sign-in and now disappears
      // from the rung here, not on the next sign-in.
      myOrganisations = rows;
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
      // Seed the basket the first time only, and from what the Organisation owns, so
      // a stepper press followed by a repaint does not throw away what the
      // administrator just chose.
      if (current.pending === null) current.pending = seedPending(current.dashboard);
      clearNotice("dashboard-notice");
      paintOverview();
      paintLicenses();
    } catch (e) {
      current.dashboard = null;
      const notice = renderNotice({
        title: "We could not read this Organisation's totals.",
        body: `Nothing is shown rather than numbers that might be wrong, and the licence column cannot be changed until this read works. ${e.message}`,
      });
      el("overview-region").innerHTML = notice;
      el("licenses-region").innerHTML = notice;
    }

    // THE MONEY, THE ORDERS AND THE FLOW HISTORY, IN THEIR OWN TRY. A failure here
    // must not blank the overview cards, which the dashboard read above has already
    // painted successfully -- and a billing read that failed must leave `billing`
    // null rather than an object of zeros, because get_organisation_billing returns
    // exactly one row even for an Organisation that has bought nothing. An absent row
    // is a fault; zeros are a legitimate state; a page that could not tell them apart
    // would report a broken read as a school that owns nothing.
    try {
      const [billing, terms, orders, topups] = await Promise.all([
        api.getOrganisationBilling(organisationId),
        api.getOrganisationBillingTerms(organisationId),
        api.listOrganisationSeatOrders(organisationId),
        api.listOrganisationFlowTopups(organisationId),
      ]);
      current.billing = fresh.billing = billing;
      current.terms = fresh.terms = terms;
      current.orders = fresh.orders = orders;
      current.topups = fresh.topups = topups;
      // A re-read moves the standing figures, so whatever quote is on screen is now
      // about counts that may no longer exist. Re-ask rather than leave a stale
      // total under a fresh table.
      paintLicenses();
      await quoteNow();
    } catch (e) {
      current.billing = null;
      // NULLED WITH THE REST, deliberately. A page that kept a stale "you are not being
      // charged yet" over a read that has just failed would be reassuring somebody about
      // money on evidence it no longer has.
      current.terms = null;
      current.orders = null;
      current.topups = null;
      noticeInto(
        "dashboard-notice",
        "We could not read what this Organisation is paying.",
        `The seat counts above are still right. Nothing about the money is shown rather than a figure that might be wrong, and nothing can be ordered until this read works. ${e.message}`,
      );
      paintLicenses();
    }
  }

  if (regions.includes(REGION.MEMBERS)) {
    try {
      current.rows = fresh.rows = await api.listOrganisationMemberRows(organisationId);
      clearNotice("members-notice");
      paintMembers();
      // Overview Members card counts Admins from these rows.
      if (adminRoom === "overview") paintOverview();
    } catch (e) {
      current.rows = null;
      // INTO THE SIBLING NOTICE, NEVER OVER THE REGION. #member-rows lives INSIDE
      // #members-region, so writing innerHTML on the region detached the tbody every
      // later read paints into -- and one transient failure then made every later
      // SUCCESS report itself as a failure, permanently, with a raw TypeError as the
      // reason. Emptying the tbody is what "nothing is shown" has to mean: it leaves
      // the structure the next read needs.
      noticeInto(
        "members-notice",
        "We could not read the members of this Organisation.",
        `Nothing is shown rather than a list that might be wrong. ${e.message}`,
      );
      el("member-rows").innerHTML = "";
    }
  }

  if (regions.includes(REGION.AUDIT)) {
    try {
      current.auditRows = fresh.auditRows = await api.listOrganisationAuditRows(organisationId);
      clearNotice("audit-notice");
      paintAudit();
    } catch (e) {
      current.auditRows = null;
      noticeInto(
        "audit-notice",
        "We could not read this Organisation's audit log.",
        `Nothing is shown rather than a list that might be wrong. ${e.message}`,
      );
      el("audit-rows").innerHTML = "";
    }
  }

  return fresh;
}

// The basket's starting position: what the Organisation owns today, with no top-up.
//
// IT NO LONGER SEEDS FROM AN OPEN REQUEST. While the button recorded a request, the
// basket was seeded from the newest open one so an administrator could adjust what
// they had last asked for. The button now PLACES AN ORDER that provisions
// immediately, and seeding a basket from a request nobody has fulfilled would arm
// that order with seat counts nothing has agreed to -- one press away from buying
// what somebody typed weeks ago. The starting position is what is true.
function seedPending(dash) {
  return {
    photographer: Number(dash?.photographer_seats_owned ?? 0),
    streaming: Number(dash?.streaming_seats_owned ?? 0),
    topupGb: 0,
  };
}

// ---------------------------------------------------------------------------
// The pending order's money
// ---------------------------------------------------------------------------
//
// THE CONSOLE RENDERS AND DOES NOT COMPUTE, so the new total is a round trip. The
// server's rounding is CHAINED -- each line derived from the rounded line above it --
// and the same sum done in parallel in JavaScript is individually right on every line
// and out by a cent on the total at some discounts. The page would then quote one
// figure while the order recorded another.
//
// OUT-OF-ORDER ANSWERS ARE DROPPED BY TOKEN, NOT BY ARRIVAL. Pressing plus three
// times fires three quotes and they can come back in any order; the last one to
// ARRIVE is not necessarily the one for what is on screen. Every request takes a
// sequence number and only the newest may paint, so a slow answer for a basket
// nobody is looking at is discarded rather than printed.
//
// THE BUTTON WAITS FOR IT. quoteState is "ready" only when the figure on screen
// belongs to the counts on screen; "working" and "failed" both leave the button shut.
// The page's third job is to show the new commitment BEFORE committing, and a button
// that could be pressed ahead of its own figure defeats it.
let quoteToken = 0;
async function quoteNow() {
  const organisationId = current.row?.organisation_id;
  const targets = pendingTargets(current.pending, current.billing ?? current.dashboard);
  const owned = {
    photographer: Number(current.billing?.photographer_seats_owned ?? NaN),
    streaming: Number(current.billing?.streaming_seats_owned ?? NaN),
  };

  // Nothing has changed, so there is nothing to price and nothing to say. The page
  // renders "Nothing added yet" and the button is shut on that ground alone.
  const unchanged =
    targets.photographer === owned.photographer &&
    targets.streaming === owned.streaming &&
    targets.topupGb === 0;
  if (!organisationId || !current.billing || unchanged) {
    quoteToken += 1;
    current.quote = null;
    current.quoteState = "ready";
    paintLicenses();
    return;
  }

  const mine = (quoteToken += 1);
  current.quoteState = "working";
  paintLicenses();
  try {
    const quote = await api.quoteOrganisationSeatOrder({
      organisationId,
      photographerSeats: targets.photographer,
      streamingSeats: targets.streaming,
      packGb: targets.topupGb,
    });
    if (mine !== quoteToken) return;
    current.quote = quote;
    current.quoteState = "ready";
  } catch (e) {
    if (mine !== quoteToken) return;
    current.quote = null;
    current.quoteState = "failed";
    noticeInto(
      "dashboard-notice",
      "We could not work out what that would cost.",
      `Nothing has been ordered. The figures on the page are still what you are paying now. ${e.message}`,
    );
  }
  paintLicenses();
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
  current = {
    row,
    dashboard: null,
    billing: null,
    orders: null,
    topups: null,
    rows: null,
    auditRows: null,
    pending: null,
    quote: null,
    quoteState: "ready",
  };
  paintHeader(row);
  clearNotice("org-state");
  clearNotice("dashboard-notice");
  clearNotice("members-notice");
  clearNotice("audit-notice");
  el("invite-outcome").innerHTML = "";
  el("invite-addresses").value = "";
  show("screen-org");
  showAdminRoom("overview");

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

  // Overview needs dashboard metrics; members table loads with it so the People
  // count and licence controls stay consistent when a room opens.
  await reload([REGION.DASHBOARD, REGION.MEMBERS]);
}

// THE ORGANISATION PICKER, painted from rows already in hand.
//
// Two callers, and the second one is why this is a function rather than the tail of
// the route: sign-in reaches it when somebody is in more than one Organisation, and
// the breadcrumb's picker rung reaches it at any time afterwards -- INCLUDING when
// they are in exactly one. Nothing in here is conditional on the count, so a list of
// one paints and behaves like a list of nine.
//
// The per-row listeners are bound after the paint rather than delegated, because this
// list is written once and not repainted under itself the way the tables are.
function paintPicker(rows) {
  el("orglist").innerHTML = renderOrganisationList(rows);
  for (const button of el("orglist").querySelectorAll("button[data-organisation-id]")) {
    button.addEventListener("click", () => {
      const row = rows.find((r) => r.organisation_id === button.dataset.organisationId);
      if (row) openOrganisation(row);
    });
  }
  show("screen-picker");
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
  // The breadcrumb's picker rung paints from this and never reads for itself, so the
  // list is landed here the moment it is known -- before the routing below, because
  // one of those branches opens an Organisation and the way back out of it has to
  // already exist by then.
  myOrganisations = rows;

  // The redemption screen. This is the one place an invitation code can be used, so
  // it is its own screen rather than a notice bolted onto sign-in.
  //
  // TWO WAYS TO LAND HERE, and the second one is why this is not just
  // rows.length === 0. Somebody already in an Organisation can be invited to
  // ANOTHER: membership is keyed (organisation, account) and
  // accept_organisation_invitation gates only on the membership of the Organisation
  // being joined. While this was gated on belonging nowhere, that person opened the
  // link they were sent and were routed straight past it into their existing
  // Organisation, with nothing anywhere on the page mentioning the invitation.
  if (rows.length === 0 || pendingInvite) {
    el("join-error").innerHTML = "";
    // The heading is a claim about the reader, and it is false for somebody who
    // already belongs somewhere and is being invited elsewhere.
    el("join-title").textContent =
      rows.length === 0
        ? "You are not in an Organisation yet"
        : "You have been invited to another Organisation";
    // A way back, for the person who has one to go back to (A65). The nav and the
    // rung inside it are ONE statement and are set from one value: hide only the rung
    // and a bare "/" is left under the heading; hide only the nav and the control is
    // still in the page for anything that goes looking for it.
    const somewhereToGoBack = rows.length > 0;
    el("join-crumb").hidden = !somewhereToGoBack;
    el("join-back").hidden = !somewhereToGoBack;
    show("screen-join");
    return;
  }

  // One Organisation is the common case, so the picker is not shown on the way IN.
  // A65: it is still REACHABLE afterwards, from the breadcrumb's first rung, and it
  // lists one Organisation perfectly well -- skipping it here is a decision about not
  // making somebody choose from a list of one, not a claim that the screen is only
  // for people in several.
  if (rows.length === 1) {
    await openOrganisation(rows[0]);
    return;
  }

  paintPicker(rows);
}

// ---------------------------------------------------------------------------
// Writes
// ---------------------------------------------------------------------------

// One dispatcher for every control in the admin region. Delegated, because the
// tables are repainted after every write and per-row listeners would have to be
// rebound each time.
el("admin-region").addEventListener("click", async (event) => {
  // THE HINTS FIRST, AND THEY ARE NOT ACTS. A hint mark carries data-tip rather than
  // data-act deliberately: it must not reach runAction, which clears the notice slot
  // on the way in -- reading an explanation would then erase a write failure that is
  // still true.
  //
  // Any other press inside this region closes whatever is open, which is what stands
  // in for a document-level listener. There is no listener on the document because
  // one open popover is not worth a handler that fires on every click on the page.
  const mark = event.target.closest?.("button[data-tip]");
  const wasOpen = mark?.getAttribute?.("aria-expanded") === "true";
  closeHints();
  if (mark) {
    // Written explicitly rather than left to closeHints above. A second tap on the
    // SAME mark has to shut it, and leaving that to the sweep makes the toggle
    // depend on the sweep having reached this particular node -- which it does
    // today and need not tomorrow, for a mark that has just been repainted.
    mark.setAttribute("aria-expanded", String(!wasOpen));
    return;
  }
  // A PRESS ON A LICENCE TOGGLE IS THE COMMIT, and it is taken before the generic
  // button[data-act] branch below because a licence toggle IS a button carrying
  // data-act -- runAction would otherwise swallow it. See "THE LICENCE TOGGLES COMMIT
  // ON THE PRESS" below.
  const toggle = licenceToggle(event.target);
  if (toggle) {
    await commitLicence(toggle, event);
    return;
  }
  const button = event.target.closest("button[data-act]");
  if (!button) return;
  const act = button.dataset.act;
  // A23 room navigation — local, no RPC.
  if (act === "open-room") {
    const room = button.dataset.room;
    showAdminRoom(room);
    if (room === "audit") await reload([REGION.AUDIT]);
    return;
  }
  if (act === "back-overview") {
    goOverview();
    return;
  }
  // The steppers and the basket reset change what is being ASKED for. They write
  // nothing, so they must not go through runAction, which disables the control while
  // it awaits an RPC. They do reach the server for a quote -- adjustBasket paints
  // first and asks second, so the stepped figure moves under the finger and only the
  // money waits.
  //
  // "pack" IS GONE, and there is no third case hiding behind it. Flow used to be
  // bought from a row of round-size buttons with their own act; it is a stepped line
  // item on the invoice now, so it arrives here as an ordinary "step" on the topupGb
  // field (the invoice fold, 2026-08-18; ADR-0042 section 2.6 amendment).
  if (act === "step" || act === "clear-basket") {
    await adjustBasket(act, button);
    return;
  }
  // Copying a link touches no database either, so it does not go through runAction
  // for the same reason the steppers do not.
  if (act === "copy-invite") {
    await copyInviteLink(button);
    return;
  }
  await runAction(button, act);
});

// Every hint in the admin region, shut. Written through the region rather than the
// document so it cannot reach a hint on a screen this one does not own.
function closeHints() {
  for (const open of el("admin-region").querySelectorAll?.(`button[data-tip]`) ?? []) {
    open.setAttribute("aria-expanded", "false");
  }
}

// THE COPY BUTTON ON AN INVITATION ROW. The link is what an administrator falls
// back to when the email does not arrive, so a copy that silently fails is worse
// than no button: the failure puts the URL itself into the members notice, where it
// can still be read and selected by hand.
async function copyInviteLink(button) {
  const link = button.dataset.link ?? "";
  const say = (text) => {
    const line = button.parentElement?.querySelector?.(".tip-line");
    if (!line) return;
    line.textContent = text;
    setTimeout(() => {
      line.textContent = "Copy the invitation link";
    }, 3000);
  };
  try {
    const clipboard = globalThis.navigator?.clipboard;
    if (!clipboard?.writeText) throw new Error("this browser offers no clipboard to write to.");
    await clipboard.writeText(link);
    say("Link copied");
  } catch (e) {
    noticeInto(
      "members-notice",
      "We could not copy that link.",
      `${e.message} The link is ${link} - select it here and copy it by hand.`,
    );
  }
}

// THE LICENCE TOGGLES COMMIT ON THE PRESS (A35), AND THE ARMING DANCE IS GONE.
//
// WHAT WAS HERE, AND WHY IT WAS HERE. The column was a three-state RADIO GROUP, and a
// radio group fires `change` on EVERY ARROW KEY -- not on a commit, the way the
// <select> before it did. Wired to the write, one ArrowRight on an admin's panel sent
// None -> Streaming, which setMemberLicence classes as neither a reduction nor a
// photographer grant, so it took no confirmation and allocated a billed streaming seat
// out of the Organisation pool in silence. `click` was no escape either: measured in
// Chromium on the shipped markup, one ArrowRight produced keydown, then a PointerEvent
// `click` with detail 0, then `change`. So the fix was a dance -- a pointer press
// (click with a click COUNT) armed the option node, the `change` behind it spent the
// arming and issued the write, Enter and Space were taken on keydown because neither
// produces a change on a radio at all, a focusout put a half-arrowed panel back, and
// refocusLicence carried the keyboard across the repaint.
//
// WHY ALL OF IT EXCEPT THE LAST PIECE IS DELETED RATHER THAN PORTED. Two independent
// toggle buttons have no roving focus and fire no `change`. Tab moves between them, so
// no key moves a selection without activating it; a button activates on a real press
// or on Enter/Space while focused, and on nothing else. There is no uncommitted state
// to restore on focusout, because a button's aria-pressed is only ever written by the
// renderer -- the screen cannot get ahead of the database in the first place. The
// hazard is not mitigated here, it is absent.
//
// RE-MEASURED GONE, the same way it was measured present: real CDP key events against
// the real console, counting the RPCs each fires. Tab between the two buttons: 0.
// ArrowRight: 0. Enter: 1. Space: 1. The two that must write, write once; the two that
// must not, write nothing.
//
// WHAT SURVIVES, AND WHY. refocusLicence stays load-bearing and is NOT part of the
// radio machinery: it exists because a licence write RE-READS the Members region and
// repaints the tbody, which detaches the very button that was pressed and drops focus
// to <body>. That is true of a button exactly as it was of a radio. So does
// runLicenceChange's disable-while-writing, for the same reason it always did.
//
// TWO ACTS, ONE HANDLER. A member's row writes through
// set_organisation_member_licence and names an ACCOUNT; an invited row writes through
// set_organisation_invitation_licence and names an INVITATION. The control looks
// identical because it IS the same decision -- which seat this person gets -- so the
// selector takes both and runLicenceChange branches once, rather than two near-copies
// of the same disable / confirm / re-read dance.

// Any toggle of a licence group: wired, blocked, barred for want of a spare seat, or
// (A45) the lit floor, which is wired to nothing on purpose. data-licence is on all of
// them, which is why one selector does what three did.
function licenceToggle(target) {
  return target?.closest?.(`button[data-licence]`) ?? null;
}

async function commitLicence(toggle, event) {
  // A SCRIPTED CLICK IS NOT A PRESS. The arrow-key hazard is gone, but the property
  // the old isPointerPress guard also held is worth keeping: nothing on this page
  // should be able to allocate a billed seat without a person doing it. `isTrusted`
  // is the platform's own answer and the only one left -- a keyboard activation of a
  // button carries detail 0 exactly as a scripted dispatchEvent does, so the click
  // count cannot tell them apart and must not be asked to.
  if (event && event.isTrusted === false) return;
  // A BLOCKED PAIR IS LIVE AND SAYS WHY, rather than dead and silent. When the seat
  // totals could not be read the buttons carry no write wiring at all, so nothing can
  // reach either RPC -- and this is what stops the press being a no-op the
  // administrator has to guess at. It says so in place, into an aria-live region that
  // was already on the page: repainting the table to say it would mint that region in
  // the same task as the message (which is not reliably announced) and throw the
  // keyboard user's focus to <body>.
  if (toggle.dataset.blocked) {
    sayTransient(toggle.dataset.licence, toggle.dataset.blocked);
    return;
  }
  // AND A BARRED ONE EXPLAINS ITSELF ON PRESS, which is the whole reason it is
  // aria-disabled rather than `disabled`. A disabled button is not focusable, so its
  // reason is unreachable by keyboard: an administrator Tabs past a control that did
  // nothing and is never told why. This is the same transient the blocked pair uses.
  if (toggle.dataset.unavailable) {
    sayTransient(toggle.dataset.licence, toggle.dataset.unavailable);
    return;
  }
  // A45 -- NO ACT MEANS NO WRITE, AND UNTIL NOW THAT WAS ONLY TRUE BY LUCK.
  //
  // The lit floor toggle carries no wiring at all: at rung 0 there is nowhere below to
  // go, so the press must reach nothing. Withholding the act was already this file's
  // idiom for that -- but the blocked pair, the only case that had ever used it, was
  // caught by the data-blocked branch above rather than by the missing act, and the
  // ternary in runLicenceChange treats "not the invitation act" as the MEMBER act. So
  // a wiring-less toggle falling through here would have gone to setMemberLicence with
  // no account and to = null, where `losesSomething` is true: a "Take nobody's seat
  // back?" dialog in front of a write that could not have worked. The guard makes the
  // idiom mean what it has always been read as meaning.
  if (!toggle.dataset.act) return;
  await runLicenceChange(toggle);
}

// Every licence toggle currently painted. Nothing here builds a selector out of a
// row's group name: that name is derived from an id the database returned, and
// interpolating it into querySelector would be the same class of injection
// escapeHtml exists to prevent, one language over.
function licenceToggles() {
  return el("member-rows").querySelectorAll?.(`button[data-licence]`) ?? [];
}

// Said only when it is needed, and then it goes away. It is positioned out of the
// table's flow, so a row that says something is not a row that changes height.
//
// EVERY MESSAGE IS TIMED. The one sticky message this ever carried said "Nothing is
// written yet. Press Enter or Space to choose this." -- the sentence an arrowed-to
// radio needed, for a state that no longer exists.
//
// TWO KINDS OF SLOT, AND THE LOOKUP IS DIFFERENT FOR EACH BECAUSE THE NAMES ARE.
// A licence toggle's group name is derived from an id the DATABASE returned, so it is
// found by WALKING the painted buttons and comparing in JavaScript -- interpolating a
// database value into querySelector would be the same class of injection escapeHtml
// exists to prevent, one language over. The Licences page's stepper slots are named
// "photographer" and "streaming", literals from this repository, so they are found by
// a static selector and compared the same way.
//
// ONE TIMER PER SLOT, AND THE SINGLE MODULE-LEVEL ONE WAS A BUG WAITING FOR THIS
// PAGE. There was one `transientTimer` for the whole console, which was harmless
// while the only transients were on member rows an administrator presses one at a
// time. The Licences page puts TWO floor messages within a few centimetres of each
// other: press the photographer floor, then the streaming floor inside four seconds,
// and the second press cleared the FIRST message's timer -- so the first sentence
// stayed on screen for good, with nothing left to remove it. A Map keyed by slot is
// the fix, and each slot's message clears its own.
const transientTimers = new Map();
function transientSlot(group) {
  for (const button of licenceToggles()) {
    if (button.dataset.licence !== group) continue;
    return button.closest?.(".lic-cell")?.querySelector?.(".transient") ?? null;
  }
  for (const slot of el("admin-region").querySelectorAll?.(".transient[data-transient]") ?? []) {
    if (slot.dataset.transient === group) return slot;
  }
  return null;
}

function sayTransient(group, message) {
  const slot = transientSlot(group);
  if (!slot) return;
  slot.textContent = message ?? "";
  slot.classList?.add("show");
  clearTimeout(transientTimers.get(group));
  transientTimers.set(
    group,
    setTimeout(() => {
      slot.classList?.remove("show");
      transientTimers.delete(group);
    }, 4000),
  );
}

function clearTransient(group) {
  const slot = transientSlot(group);
  if (!slot) return;
  clearTimeout(transientTimers.get(group));
  transientTimers.delete(group);
  slot.classList?.remove("show");
  slot.textContent = "";
}

function goOverview() {
  showAdminRoom("overview");
  paintOverview();
}

// OUT OF THE ORGANISATION ALTOGETHER (A65) -- the breadcrumb's first rung.
//
// LOCAL, AND NO RPC, for the same reason room navigation is local: `myOrganisations`
// is the list the route read to put this person here, and REGION.HEADER re-reads it
// after every write that can change it, so it is the same list the header is already
// trusting. Asking the server again on the press would hang a failure mode on the one
// control in the console whose entire job is to get somebody unstuck -- and it would
// hang it worst on exactly the reader who needs it, the one whose Organisation's
// reads are already failing.
function goPicker() {
  // NOT REACHABLE, AND SAID OUT LOUD RATHER THAN ABSORBED. screen-org is only ever
  // opened from a non-empty list, so an empty one here means the route and the state
  // have come apart. Painting "Your Organisations" over nothing would strand them on
  // an empty list with no way back in -- the exact fault this rung exists to remove --
  // so nothing is navigated and the fault is named where they are already looking.
  if (!Array.isArray(myOrganisations) || myOrganisations.length === 0) {
    noticeInto(
      "org-state",
      "We have lost track of which Organisations you are in.",
      "You are inside an Organisation, so that list cannot be empty, and it is. Nothing has " +
        "changed and nothing is at risk. Sign out and back in to read it again.",
    );
    return;
  }
  paintPicker(myOrganisations);
}

// Breadcrumb lives outside #admin-region (plain members still see org meta), so its
// rungs cannot ride the admin-region click dispatcher. Two acts, both enumerated:
// the crumb renders these and nothing else, so an unknown one is a bug in
// renderOrgCrumb rather than a case to be swallowed here.
el("org-crumb").addEventListener("click", (event) => {
  const button = event.target.closest("button[data-act]");
  if (!button) return;
  if (button.dataset.act === "back-overview") goOverview();
  if (button.dataset.act === "back-picker") goPicker();
});

// A28. The picker is repainted every time the modal opens, not once at load: the
// spare counts on its options come from the dashboard, and a colleague handing out
// seats between two openings would otherwise leave stale numbers on screen. The
// selection is deliberately NOT reset -- an administrator inviting three batches of
// photographers should not have to re-pick photographer three times.
el("open-invite-modal").addEventListener("click", () => {
  el("invite-outcome").innerHTML = "";
  paintInviteLicence();
  // A30. The counter is repainted on open for the same reason the licence picker is:
  // the box keeps whatever was typed into it last (an administrator inviting three
  // batches for one shoot should not retype the message three times), so the count
  // beside it has to be told about that rather than starting at 500 over full text.
  paintInviteMessageCount();
  el("invite-dialog").showModal();
});

el("invite-licence").addEventListener("change", () => {
  el("invite-licence-hint").textContent = inviteLicenceHint(
    current.dashboard,
    el("invite-licence").value,
  );
});

// A30. `input` rather than `keyup`: it fires on paste, on drag-drop and on the
// autocomplete menu, which is where a five-hundred-character limit actually gets hit.
el("invite-message").addEventListener("input", paintInviteMessageCount);

// THE COUNT IS A COURTESY, NOT THE ENFORCEMENT. maxlength stops the typing, 0130's
// CHECK makes an oversized message unrepresentable, and invite_organisation_members_by_email
// refuses one with a sentence. This just means nobody discovers the limit by hitting it.
function paintInviteMessageCount() {
  el("invite-message-count").textContent = inviteMessageCount(el("invite-message").value);
}

function paintInviteLicence() {
  const select = el("invite-licence");
  const chosen = select.value || "streaming";
  select.innerHTML = inviteLicenceOptions(current.dashboard, chosen);
  el("invite-licence-hint").textContent = inviteLicenceHint(current.dashboard, chosen);
}

el("invite-button").addEventListener("click", async (event) => {
  event.preventDefault?.();
  await runAction(event.currentTarget, "invite");
});

// THE FLOOR ANSWERS ON CONTACT RATHER THAN SITTING DISABLED. A minus at the floor is
// a live button whose press produces the sentence views.js put on it, and the sentence
// names both halves of what is out of the pool -- seats handed out AND seats held for
// somebody invited -- because sending an administrator to the Members page to find an
// assignee who does not exist is worse than saying nothing.
//
// THREE FIELDS STEP THROUGH HERE NOW, not two. Flow's top-up is a line item with a
// quantity rather than a row of pack buttons, so topupGb takes the same path as the
// two seat counts and gets the same live floor -- its sentence being that a pack only
// goes up. pendingTargets clamps it at zero on the way out, exactly as it clamps the
// seat counts at assigned + held.
async function adjustBasket(act, button) {
  const standing = current.billing ?? current.dashboard;
  if (!standing) return;
  if (act === "clear-basket") {
    current.pending = seedPending(standing);
  } else {
    const field = button.dataset.field;
    const delta = Number(button.dataset.delta);
    const next = { ...pendingTargets(current.pending, standing) };
    if (!(field in next) || !Number.isFinite(delta)) return;
    // AT THE FLOOR THE PRESS SAYS WHY AND MOVES NOTHING. views.js decides the words
    // and whether there are any; this only moves them into the slot beside the
    // stepper, which is the same transient the licence toggles use.
    const floor = button.dataset.floor;
    if (delta < 0 && floor) {
      sayTransient(field, floor);
      return;
    }
    next[field] = next[field] + delta;
    current.pending = next;
  }
  // Paint first, ask second. pendingTargets floors every figure again on the way out,
  // so a press that would go below the seats already out of the pool cannot move the
  // number even if the floor sentence were ever missing.
  paintLicenses();
  await quoteNow();
}

// Back to what the Organisation owns, with nothing pending. Only repaints when
// there IS a dashboard: a failed dashboard read left a notice in that region, and
// replacing it with a screen of zeros would hide the failure.
function resetBasket() {
  const standing = current.billing ?? current.dashboard;
  if (!standing) {
    current.pending = null;
    return;
  }
  current.pending = seedPending(standing);
  // Nothing is pending any more, so the quote on screen is about a basket that no
  // longer exists. quoteNow clears it rather than leaving a stale total under an
  // empty list.
  current.quote = null;
  current.quoteState = "ready";
  paintLicenses();
}

// Disable while it runs. Not a retry guard and not a lock -- it stops the same
// press landing twice.
async function runAction(button, act) {
  button.disabled = true;
  const slot = noticeFor(act);
  // What the slot is explaining RIGHT NOW, kept so a refusal can put it back. See
  // the cancelled branch below.
  const standing = el(slot).innerHTML;
  try {
    // THE STALE NOTICE GOES BEFORE THE WRITE, NOT AFTER IT. Clearing it on the way
    // out cleared the wrong thing: a write re-reads its regions, a region whose
    // re-read failed writes its own notice into this same slot, and a success path
    // that cleared afterwards wiped that fresh failure and reported nothing at all.
    // Clearing first leaves whichever message the attempt actually produced.
    clearNotice(slot);
    const result = await dispatch(button, act);
    // A REFUSED CONFIRMATION IS NOT A DECISION ABOUT THE SCREEN. dispatch runs the
    // confirm dialog, and a refusal returns before any RPC is issued and before any
    // region is re-read -- so whatever the slot was explaining is still exactly as
    // true as it was, and clearing it above left the screen with a failure erased and
    // nothing put in its place. Reachable in one sitting: a Members re-read fails,
    // the notice explains the empty table, the administrator opens a confirmation
    // and presses Escape, and now the table is empty with nothing saying why.
    //
    // RESTORING IS SAFE ONLY BECAUSE THE DIALOG IS MODAL. showModal() blocks every
    // other control on the page, so nothing can write a NEWER message into this slot
    // while we are awaiting the answer -- which is what would otherwise be clobbered
    // by putting the old one back. That modality is the browser's, and it is one more
    // reason confirmWrite uses a native <dialog> rather than an overlay of our own.
    if (result?.cancelled) {
      el(slot).innerHTML = standing;
      return;
    }
    // SEPARATE FROM THE BRANCH ABOVE, DELIBERATELY. dispatch returns null for an
    // invite with an empty address list AFTER writing "Put an address in first."
    // into this very slot. Restoring the standing notice on that path would wipe the
    // message it just wrote.
    if (!result) return;
    if (result.ok) {
      if (act === "invite" && result.outcomes) {
        // A25: outcomes live in the modal. Successful invites also appear in the
        // Members table via the re-read above — no permanent outcomes strip.
        el("invite-outcome").innerHTML = renderInviteOutcomes(result.outcomes);
        el("invite-addresses").value = "";
        paintOverview();
      }
      return;
    }
    // Mint can succeed while the email never leaves. Still show the per-address
    // outcomes so the administrator sees the Members row was created, then the
    // failure saying not to treat that as "emailed".
    if (act === "invite" && result.outcomes) {
      el("invite-outcome").innerHTML = renderInviteOutcomes(result.outcomes);
    }
    noticeInto(noticeFor(act), result.failure.title, result.failure.body);
  } finally {
    button.disabled = false;
  }
}

async function runLicenceChange(control) {
  // Where to put the keyboard back. Every exit from here either repaints the tbody
  // (which detaches this very button) or disables and re-enables the control (which
  // blurs it either way), so without this a licence press dumps a keyboard user at
  // the top of the document and the next Tab starts from the top of the page.
  const place = { group: control.dataset.licence, product: control.dataset.product };
  control.disabled = true;
  const standing = el("members-notice").innerHTML;
  try {
    // Same reason as runAction: the licence write re-reads the Members region, and
    // that region reports its own read failure into this same slot.
    //
    // THIS CLEAR IS DEFENSIVE, NOT LOAD-BEARING, and saying so is more useful than
    // pretending otherwise. Every exit below writes this slot: cancelled restores the
    // standing notice, ok has already had reload's MEMBERS branch either clear it or
    // write a fresh failure into it, and not-ok overwrites it. Deleting this line
    // changes nothing observable today -- proven, not assumed: the suite stays fully
    // green with it gone.
    //
    // It stays because what makes it redundant is an invariant spanning two files
    // that nothing enforces -- every act in NOTICE_BY_ACT re-reads the region that
    // owns its notice slot, which is true of all twelve `regions:` lists in
    // actions.js today and is written down nowhere. An act added tomorrow whose
    // regions omit that region would leave a stale message standing, which is the
    // quiet wrong-information failure this console exists to prevent. One line is a
    // cheap guard against a cross-file coupling going quiet.
    clearNotice("members-notice");
    // A40 -- THE LADDER DECIDES, AND IT DECIDES FROM licence_product.
    //
    // THIS USED TO READ aria-pressed, and the ladder is what made that wrong. It was a
    // fair reading while a mark was lit if and only if the row held that exact product:
    // pressed meant release, unpressed meant take. It is not any more. Streaming is now
    // lit BENEATH a held Photographer as a display derivation -- one seat, two lit marks
    // -- so "pressed" no longer identifies what the row holds, and a press decided from
    // it would send null for a photographer row's Photographer button. That is the seat
    // handed back to the pool when the administrator asked to step DOWN to streaming:
    // silent, and indistinguishable on screen from what they meant.
    //
    // So the decision is taken from the row the console PAINTED -- the same
    // `licence_product` the renderer lit the marks from -- and licenceLadderTarget is
    // the one function that turns it into what the server is asked for. The screen and
    // the write read the same field, which is what stops them ever disagreeing.
    const row = licenceRowFor(control);
    const to = licenceLadderTarget(row?.licence_product ?? null, control.dataset.product);
    const result =
      control.dataset.act === "invitation-licence"
        ? await invitationLicenceChange(control, row, to)
        : await memberLicenceChange(control, row, to);
    if (result?.cancelled) {
      // PUT BACK WHATEVER THE SLOT WAS EXPLAINING, for runAction's reason exactly:
      // no RPC was issued and no region was re-read, so a still-true failure from an
      // earlier write must not be erased by somebody pressing a licence toggle and
      // changing their mind. Reachable in one sitting: a role change fails and lands
      // here, the administrator then presses the seat a photographer holds and
      // escapes the confirmation.
      //
      // THE REPAINT STAYS, AND IT IS NO LONGER THE POINT OF THIS BRANCH. A radio
      // moved its dot before we were asked, so the repaint was how the screen was
      // put back; a toggle's aria-pressed was never touched, so there is nothing to
      // undo. It stays because paintMembers is also what re-mounts the rain clock,
      // and because a repaint from `current.rows` is the cheapest possible statement
      // that the screen still agrees with what we hold.
      el("members-notice").innerHTML = standing;
      paintMembers();
      return;
    }
    if (!result) return;
    if (result.ok) return;
    noticeInto("members-notice", result.failure.title, result.failure.body);
  } finally {
    control.disabled = false;
    clearTransient(place.group);
    refocusLicence(place);
  }
}

// Put the keyboard back on the toggle that was pressed, after whatever repainted the
// table has finished. Matched on the row's group name and the product rather than
// kept as a node reference, because the node the administrator pressed no longer
// exists -- the write re-read the Members region and every button in the table was
// replaced.
function refocusLicence({ group, product }) {
  for (const button of licenceToggles()) {
    if (button.dataset.licence === group && button.dataset.product === product) {
      button.focus?.();
      return;
    }
  }
}

// THE ROW A LICENCE TOGGLE ACTS ON, found in what the console last painted.
//
// ONE LOOKUP FOR BOTH KINDS, because A40 gave it a second caller and a second job. It
// used to be done twice, inside each of the two change functions, purely to name the
// person in the confirmation. Now runLicenceChange needs the SAME row first, to decide
// what the press even asks for -- and a row looked up twice is a row that can be found
// twice differently. It is fetched once and handed down.
//
// A MISS IS null AND IS NOT PAPERED OVER. The callers below already say what an
// unnameable row does to their sentence; what a miss must never do is silently become
// "holds nothing", which would turn a photographer's step-down into a fresh grant.
// current.rows is what the table was drawn from, so a toggle on screen has a row here.
function licenceRowFor(control) {
  const rows = current.rows ?? [];
  return control.dataset.act === "invitation-licence"
    ? rows.find((r) => r.invitation_id === control.dataset.invitation)
    : rows.find((r) => r.account_id === control.dataset.account);
}

// A member's seat, resolved by ACCOUNT.
function memberLicenceChange(select, row, to) {
  const accountId = select.dataset.account;
  return actions.setMemberLicence({
    organisationId: current.row.organisation_id,
    accountId,
    memberLabel: labelFor(accountId),
    from: row?.licence_product ?? null,
    to,
  });
}

// A seat HELD for somebody who has not arrived, resolved by INVITATION.
//
// The label is the ADDRESS, and there is no "you" case to consider: an invitation row
// has no account_id at all, so labelFor would return the string it was given rather
// than a person. An invitation nobody can name says so, rather than putting a raw id
// into a sentence about giving somebody's seat back.
function invitationLicenceChange(select, row, to) {
  const invitationId = select.dataset.invitation;
  return actions.setInvitationLicence({
    organisationId: current.row.organisation_id,
    invitationId,
    inviteeLabel: row?.address ?? "that invitation",
    from: row?.licence_product ?? null,
    to,
  });
}

// WHERE A FAILURE LANDS. The default must name a region that EXISTS: with an
// unlisted act resolving to a missing element, noticeInto would throw inside
// runAction's try, finally would swallow it, and the administrator would be told
// nothing at all.
const NOTICE_BY_ACT = {
  invite: "invite-outcome",
  "place-order": "dashboard-notice",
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
        "Type or paste the email addresses of the people you want to invite, separated by commas, semicolons, tabs or new lines.",
      );
      return null;
    }
    // A25: always Member. No join-as picker on the invite modal.
    return actions.createInvitations({
      organisationId: row.organisation_id,
      addresses,
      // A28: one licence for the whole paste, and never None -- the picker has no
      // such option. Read straight off the control rather than remembered in module
      // state, so what is sent is what the administrator can see selected.
      product: el("invite-licence").value,
      // A30: one message for the whole paste too, and read the same way for the same
      // reason. Sent raw -- the server trims it, stores a blank as NULL, and refuses
      // a web address in it with a sentence the console shows verbatim.
      message: el("invite-message").value,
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
      // THE HELD SEAT, TAKEN FROM THE ROW RATHER THAN ASSUMED. The distinction
      // between "read the row, it holds nothing" and "could not find the row" is
      // load-bearing and is why this is not a bare optional chain: null is a fact
      // and undefined is an admission, and the confirmation says a different
      // sentence for each. Collapsing them would make the dialog claim no seat is
      // held whenever the members read had failed.
      heldProduct: invitation ? invitation.licence_product ?? null : undefined,
    });
  }

  if (act === "resend-invitation") {
    const invitationId = button.dataset.invitation;
    const invitation = (current.rows ?? []).find((r) => r.invitation_id === invitationId);
    return actions.resendInvitation({
      organisationId: row.organisation_id,
      invitationId,
      addressLabel: invitation?.address ?? "that address",
    });
  }

  if (act === "place-order") {
    // THE GUARD IS THE PAINTED PAGE, NOT A FRESH READ. These two figures are what
    // the screen was showing when the administrator decided; re-reading them here
    // would make the guard agree with itself and defeat it entirely. The server
    // refuses with 40001 if the Organisation's inventory moved in between, and the
    // failure path below re-reads and repaints so the second look is honest.
    const result = await actions.placeSeatOrder({
      organisationId: row.organisation_id,
      organisationName: row.name,
      targets: pendingTargets(current.pending, current.billing ?? current.dashboard),
      owned: {
        photographer: Number(current.billing?.photographer_seats_owned),
        streaming: Number(current.billing?.streaming_seats_owned),
      },
      // The words on the button and the words in the dialog come from the same
      // server quote, so nobody agrees to a figure they were not shown.
      quotedTotal: current.quote ? formatRands(current.quote.monthly_total_incl_vat) : "the amount shown",
      quotedOnce:
        current.quote && Number(current.quote.pack_total_incl_vat) > 0
          ? formatRands(current.quote.pack_total_incl_vat)
          : null,
    });
    // A placed order IS the new standing position, so the basket goes back to what is
    // now true. A FAILED one keeps it exactly as it was, because that is what the
    // administrator would otherwise have to re-choose.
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

  if (act === "remove") {
    return actions.removeMember({
      organisationId: row.organisation_id,
      organisationName: row.name,
      accountId,
      memberLabel: labelFor(accountId),
      // null, not zero, when the members list could not be read -- the dialog says
      // "we cannot tell you" rather than the reassuring lie.
      seatsHeld: current.rows ? seatsHeldBy(accountId) : null,
      // Same discipline: FALSE only when the row positively says no address is on
      // record, undefined when we could not read the row at all. A29's removal
      // cancels live invitations by matching that address, so an absent one is a gap
      // the dialog names -- and naming it on a guess would be the reverse failure.
      addressOnRecord: addressOnRecordFor(accountId),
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

// Does this Organisation hold an address for them? TRUE / FALSE when the row says
// so, UNDEFINED when there is no row to ask -- the members list failed to read, or
// the row went between the render and the press. The removal dialog only adds its
// "we cannot cancel an invitation we cannot find" sentence on an explicit FALSE, so
// undefined must never collapse into it.
function addressOnRecordFor(accountId) {
  if (!current.rows) return undefined;
  const row = current.rows.find((r) => r.account_id === accountId);
  if (!row) return undefined;
  return Boolean(row.address);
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
      // The code is spent, so it must stop routing anybody back here -- both in this
      // page's state and in the address bar, or a refresh would land on the
      // redemption screen again for an invitation that has already been used.
      pendingInvite = null;
      dropInviteFromUrl();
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
//
// It runs BEFORE the session restore below, so afterSignIn can route on it.
(() => {
  const invite = new URLSearchParams(window.location.search).get("invite");
  if (invite) {
    pendingInvite = invite;
    el("join-code").value = invite;
  }
})();

// Take a spent invitation back out of the address bar, so a refresh does not land
// on the redemption screen again. replaceState rather than pushState: this is not a
// place in the history anybody should be able to go Back to.
function dropInviteFromUrl() {
  const url = new URL(window.location.href);
  if (!url.searchParams.has("invite")) return;
  url.searchParams.delete("invite");
  window.history?.replaceState?.({}, "", `${url.pathname}${url.search}${url.hash}`);
}

// Leave the invitation unredeemed and go back to what they already have. Only ever
// reachable when they have something to go back to -- the rung and the nav around it
// are both hidden otherwise.
//
// A65: this wears the SAME breadcrumb rung as #org-crumb's first one, and it
// deliberately does NOT share its destination. The rung inside the console shows the
// list, because that reader is leaving an Organisation they already chose. This one
// re-runs the ARRIVAL route, which puts somebody with exactly one Organisation
// straight into it rather than making them pick from a list of one -- the same
// decision signing in makes, and the one main-invite-decline.test.mjs is named after.
// It also has to re-read: they may have redeemed something in another tab.
el("join-back").addEventListener("click", async () => {
  pendingInvite = null;
  dropInviteFromUrl();
  el("join-error").innerHTML = "";
  await afterSignIn();
});

// A19 portal E2E — attach the test door ONLY when env.js installed the marker.
// Real admins never hit this branch. The door mints a session the same way
// passkey-login-finish does (verifyOtp on a magic-link token_hash); it does not
// invent a second auth system. Virtual-authenticator passkey automation is a
// separate path the harness may attempt; this is the fail-loud fallback when
// the RP ID (myclick.camera) cannot be satisfied from a local origin.
if (globalThis.__MYCLICK_PORTAL_TEST__) {
  Object.assign(globalThis.__MYCLICK_PORTAL_TEST__, {
    async injectSession(tokenHash) {
      if (!tokenHash) throw new Error("portal test: injectSession requires a token_hash");
      const { data, error } = await client.auth.verifyOtp({
        type: "email",
        token_hash: tokenHash,
      });
      if (error) {
        throw new Error(`portal test: verifyOtp refused the ticket: ${error.message}`);
      }
      if (!data?.session) {
        throw new Error("portal test: verifyOtp accepted but returned no session");
      }
      setViewer(data.session);
      await afterSignIn();
      return {
        userId: data.session.user?.id ?? null,
        email: data.session.user?.email ?? null,
        accessToken: data.session.access_token ?? null,
      };
    },
    getViewer() {
      return { ...viewer };
    },
    getCurrent() {
      return {
        organisationId: current.row?.organisation_id ?? null,
        organisationName: current.row?.name ?? null,
        adminRoom,
        memberRowCount: Array.isArray(current.rows) ? current.rows.length : null,
      };
    },
    async refreshRoute() {
      await afterSignIn();
    },
  });
}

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
