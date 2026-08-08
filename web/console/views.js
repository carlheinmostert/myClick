// Pure rendering. Every function returns an HTML string and touches no DOM, so
// the whole of it is testable under Node with no browser.
//
// EVERYTHING interpolated goes through escapeHtml. Organisation names are
// operator-supplied text, invitation tokens are bearer credentials that must not
// be able to break out of an attribute, and these tables carry ids that arrive
// from the database -- so the escaping is not defensive habit, it is on the path
// of data an Organisation admin does not control.

export function escapeHtml(value) {
  if (value === null || value === undefined) return "";
  // Ampersand first: escaping it after the others would double-escape the
  // entities they produce.
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

// WHICH SURFACE AN ORGANISATION GETS. Both inputs come from
// list_my_organisations, so this costs no extra call.
//
// The third state is the one that is easy to miss and is the bug this replaces.
// is_organisation_admin gates on the ORGANISATION's state as well as the
// membership's, so an admin of a suspended or closed Organisation still reads
// role 'admin' here while every admin-gated read returns an empty list and every
// admin-gated write raises. Rendering them the admin screen produces a page of
// empty tables and failed reads that blames the reader.
//
// The plain-member state must show NO failure notice at all. Today a member sees
// a Flow gauge failure, because get_organisation_flow_pool returns zero rows to a
// non-admin and the gauge treats zero rows as a fault -- correct for an admin,
// wrong for everybody else.
export function organisationSurface(row) {
  if (!row || row.role !== "admin") return "member";
  return row.state === "active" ? "admin" : "inactive";
}

// WHAT "ADMIN" IS CALLED ON SCREEN.
//
// The database value stays `admin`; only the label changes. "Admin" in a school
// reads as broad authority over the institution, and this role grants none of
// that: no organisation function touches a Click, a person, an opt-in, a
// guardianship or a photo. What it grants is the ability to spend the
// Organisation's seats and money. "Seat Admin" says that, and stops a head
// teacher assuming the button hands somebody access to children's photos.
//
// One function, so there is one place to change it and no screen can drift.
const ROLE_LABELS = { admin: "Seat Admin", member: "Member" };

export function roleLabel(role) {
  if (role === null || role === undefined) return "";
  return ROLE_LABELS[role] || String(role);
}

export function renderOrganisationList(rows) {
  return rows
    .map(
      (r) => `<li><button type="button" data-organisation-id="${escapeHtml(r.organisation_id)}">
      <span class="name">${escapeHtml(r.name)}</span>
      <span class="meta">${escapeHtml(roleLabel(r.role))} &middot; ${escapeHtml(r.member_count)} members</span>
    </button></li>`,
    )
    .join("");
}

const PRODUCT_LABELS = { photographer: "Photographer", streaming: "Streaming" };

// A timestamp shown as a plain date. No locale, no relative phrasing: an
// administrator comparing this against a database row wants the same characters
// on both screens.
function asDate(value) {
  if (!value) return "";
  return String(value).slice(0, 10);
}

// The address this Organisation has on record for an account, or null. ONE lookup,
// so no screen decides for itself what "we know who this is" means.
//
// members may be null: a failed People read leaves it null in main.js, and every
// caller falls back to the id there rather than blanking a cell.
export function recordedAddress(accountId, members) {
  if (!accountId) return null;
  const member = (members ?? []).find((m) => m.account_id === accountId);
  return member?.contact_email || null;
}

// THE ONE PLACE A PERSON IS NAMED. Three screens used to make this decision
// separately -- the People table, the Seats table and the assignee menu -- and
// main.js made a fourth copy for the confirmation dialogs.
//
// Order: yourself, then the address on record, then the account id. The id is now
// the LAST resort rather than the default, and it appears only where nothing was
// recorded -- which is a real and permanent state, not a loading one.
export function accountLabel(accountId, viewerAccountId, members) {
  // Guarded on viewerAccountId being truthy as well as equal: an unassigned seat
  // has a null assignee and a signed-out viewer has a null id, so a bare equality
  // check would label an EMPTY seat "You".
  if (viewerAccountId && accountId === viewerAccountId) return "You";
  return recordedAddress(accountId, members) ?? accountId;
}

// WHERE THE ADDRESS CAME FROM, IN WORDS, ON EVERY ROW.
//
// "Confirmed by invitation" means this person proved they hold the address by
// redeeming an invitation sent to it. "Recorded from the account" means we read it
// off their account and nobody proved anything to this Organisation. Both are
// addresses their own account confirmed -- the difference is who verified it for
// whom, and this is the screen where somebody acts on it.
//
// NEVER A BLANK. escapeHtml(null) returns "", so a naive interpolation would
// render an empty cell -- which reads as a rendering fault rather than as the
// truth, and is exactly the "a made-up label would be worse" failure the shipped
// copy warns against. Every state says something.
//
// An UNRECOGNISED status renders verbatim rather than blank, the same instinct
// renderSeatRows applies to an unknown product: something added server-side should
// look odd, not invisible.
const CONTACT_STATUS_NOTES = {
  none_recorded: "No address on record",
  forgotten_at_member_request: "They asked us to forget it",
  account_closed: "This account has been closed",
};

export function contactNote(member) {
  const status =
    member.contact_email_status ?? (member.contact_email ? "on_record" : "none_recorded");
  if (status === "on_record") {
    const how =
      member.contact_email_provenance === "confirmed"
        ? "Confirmed by invitation"
        : "Recorded from the account";
    const when = asDate(member.contact_email_recorded_at);
    return when ? `${how} ${when}` : how;
  }
  return CONTACT_STATUS_NOTES[status] ?? status;
}

export function seatLabel(index) {
  return `Seat ${index + 1}`;
}

// viewerAccountId lets the caller's own seat read "You" instead of a raw id. It
// discloses nothing -- the browser already knows who it is signed in as.
//
// options.members is the People list, and it is how a seat holder gets a name:
// list_organisation_seats returns only an assignee_id, so the address is resolved
// client-side against the roster the console already holds. main.js reads People
// BEFORE Seats for exactly this reason. When that read failed, members is null and
// holders fall back to ids -- degraded, and visibly so.
//
// options.canAdmin adds the action column. A plain member sees the same table
// with no controls rather than a different table, so what they are looking at is
// the same thing their admin is.
export function renderSeatRows(seats, viewerAccountId, options = {}) {
  const { canAdmin = false, assigneeOptions = "", members = [] } = options;
  return seats
    .map((s, i) => {
      // An unrecognised product shows its raw label rather than a blank cell --
      // a new product added server-side should look odd, not invisible.
      const product = PRODUCT_LABELS[s.product] || s.product;
      let held;
      if (!s.assignee_id) {
        held = `<td class="spare">Spare</td>`;
      } else if (viewerAccountId && s.assignee_id === viewerAccountId) {
        held = `<td class="you">You</td>`;
      } else {
        // An address must not land in the monospace id style, so the class travels
        // with the decision rather than being chosen once for both.
        const address = recordedAddress(s.assignee_id, members);
        held = address
          ? `<td class="email" title="${escapeHtml(s.assignee_id)}">${escapeHtml(address)}</td>`
          : `<td class="id">${escapeHtml(s.assignee_id)}</td>`;
      }
      const actions = canAdmin
        ? `<td class="actions">${seatActions(s, i, assigneeOptions)}</td>`
        : "";
      return `<tr><td>${i + 1}</td><td>${escapeHtml(product)}</td>${held}${actions}</tr>`;
    })
    .join("");
}

// ONE CONTROL PER OUTCOME, and the streaming pair are deliberately not both
// offered on the same row.
//
// A spare seat is handed out by the function that matches its product:
// assign_licence refuses an Organisation streaming seat outright, because it
// would bill a seat that funds no entitlement, and sponsor_stream_seat is the
// only path that may assign one.
//
// An assigned seat is taken back by the function that AUDITS the act.
// withdraw_stream_sponsorship writes an organisation.sponsorship_withdrawn audit
// row; revoke_licence does the same lapse through the same helper and writes
// nothing. So streaming rows offer the audited control and photographer rows
// offer the plain one. An unknown product falls through to revoke_licence, which
// is the only one of the two that will accept it -- and picks up a confirmation
// on the way, because we do not know what it funds.
function seatActions(seat, index, assigneeOptions) {
  const id = escapeHtml(seat.licence_id);
  const streaming = seat.product === "streaming";
  const photographer = seat.product === "photographer";

  if (!seat.assignee_id) {
    if (!assigneeOptions) {
      return `<span class="muted">No active member to give it to</span>`;
    }
    const act = streaming ? "sponsor" : "assign";
    const label = streaming ? "Sponsor" : "Assign";
    return `<select class="assignee" data-licence="${id}" aria-label="Who gets ${escapeHtml(seatLabel(index))}">${assigneeOptions}</select>
      <button type="button" class="btn small" data-act="${act}" data-licence="${id}" data-index="${index}">${label}</button>`;
  }

  if (streaming) {
    return `<button type="button" class="btn small quiet" data-act="withdraw" data-licence="${id}" data-index="${index}">Withdraw sponsorship</button>`;
  }

  // A held photographer seat can be taken back, or moved straight onto somebody
  // else. The move is the last-writer-wins hazard, so it goes through a
  // confirmation; the control itself is ordinary.
  const move = assigneeOptions
    ? `<select class="assignee" data-licence="${id}" aria-label="Move ${escapeHtml(seatLabel(index))} to">${assigneeOptions}</select>
      <button type="button" class="btn small" data-act="assign" data-licence="${id}" data-index="${index}">Move</button>`
    : "";
  return `<button type="button" class="btn small quiet" data-act="revoke" data-licence="${id}" data-index="${index}">Take back</button>${move}`;
}

// Only ACTIVE members can hold a seat: both assign_licence and
// sponsor_stream_seat refuse an account without an active membership, so
// offering a removed one would be offering a refusal.
export function renderAssigneeOptions(members, viewerAccountId) {
  return members
    .filter((m) => m.state === "active")
    .map(
      (m) =>
        `<option value="${escapeHtml(m.account_id)}">${escapeHtml(
          accountLabel(m.account_id, viewerAccountId, members),
        )}</option>`,
    )
    .join("");
}

// The People table. A member reads as the address this Organisation has on record
// for them; where there is none, as an account id, which is where every row used to
// be. The id stays reachable on EVERY row as a title attribute, because the seat
// table and the audit trail speak in ids and an admin has to be able to cross the
// two -- and because the shipped copy's instruction to match an id against the seat
// list must stay executable.
//
// EVERY ROW SAYS WHERE ITS ADDRESS CAME FROM, or why there is none. See
// contactNote: the two provenances are different facts, and an empty cell must
// explain itself rather than look broken.
//
// YOUR OWN ROW CARRIES YOUR ADDRESS TOO. The session bar above shows the LIVE
// address from the session; this shows the SNAPSHOT. If you changed your address
// those two strings disagree on one screen -- and that disagreement IS the design,
// not a bug. This is the only place anybody can ever discover it happened.
//
// A REMOVED row is shown, not filtered out, because reinstatement is the only way
// back and this is the only place it can be reached from.
//
// NOTHING DESTRUCTIVE IS OFFERED ON YOUR OWN ROW. set_organisation_role and
// remove_organisation_member both refuse to strand an Organisation with no admin,
// so a sole admin is already protected -- but one admin of two can demote or
// remove themselves out of the console entirely with a single press, and there is
// no self-service way back. The database is the wrong place to stop that and the
// screen is the right one.
export function renderMemberRows(members, viewerAccountId, options = {}) {
  const { canAdmin = false } = options;
  return members
    .map((m) => {
      const isYou = Boolean(viewerAccountId) && m.account_id === viewerAccountId;
      const address = m.contact_email || null;
      const primary = isYou ? "You" : address || m.account_id;
      const whoClass = isYou ? "you" : address ? "email" : "id";
      // On YOUR OWN row the primary slot is taken by "You", so the recorded address
      // moves into the sub-line. Without that it would appear nowhere, and the one
      // drift case this console can detect would be the one case it refuses to
      // show.
      const note = isYou && address ? `${address} - ${contactNote(m)}` : contactNote(m);
      const who = `<td class="${whoClass}" title="${escapeHtml(m.account_id)}">${escapeHtml(
        primary,
      )}<span class="sub">${escapeHtml(note)}</span></td>`;
      const removed = m.state === "removed";
      const state = removed
        ? `<td class="spare when">Removed ${escapeHtml(asDate(m.removed_at))}</td>`
        : `<td>Active</td>`;
      const actions = canAdmin
        ? `<td class="actions">${memberActions(m, isYou, removed)}</td>`
        : "";
      return `<tr>${who}<td>${escapeHtml(roleLabel(m.role))}</td>${state}<td class="when">${escapeHtml(
        asDate(m.joined_at),
      )}</td>${actions}</tr>`;
    })
    .join("");
}

function memberActions(member, isYou, removed) {
  const id = escapeHtml(member.account_id);
  if (removed) {
    return `<button type="button" class="btn small" data-act="reinstate" data-account="${id}">Reinstate</button>`;
  }
  if (isYou) {
    return `<span class="muted">Change your own role from another admin's account</span>`;
  }
  const nextRole = member.role === "admin" ? "member" : "admin";
  const buttonLabel = member.role === "admin" ? "Make a Member" : "Make a Seat Admin";
  return `<button type="button" class="btn small quiet" data-act="role" data-account="${id}" data-role="${nextRole}">${buttonLabel}</button>
    <button type="button" class="btn small quiet" data-act="remove" data-account="${id}">Remove</button>`;
}

// THE TOKEN IS THE INVITATION ID. There is no separate secret, so this table
// renders live bearer credentials -- which is correct, because an administrator
// cannot forward a code they cannot see, and it is why every cell here is
// escaped and why the mint is the only thing on this console that stops to
// explain itself.
//
// nowMs is injected rather than read from the clock so "expired" is a decision
// this function makes from its arguments, and a test can make an invitation
// expire without waiting for one.
export function renderInvitationRows(invitations, nowMs) {
  return invitations
    .map((inv) => {
      const token = escapeHtml(inv.invitation_id);
      const uses =
        inv.max_uses === null || inv.max_uses === undefined
          ? `${escapeHtml(inv.used_count)} of unlimited`
          : `${escapeHtml(inv.used_count)} of ${escapeHtml(inv.max_uses)}`;
      const state = invitationState(inv, nowMs);
      const action =
        state === "Revoked"
          ? ""
          : `<button type="button" class="btn small quiet" data-act="revoke-invitation" data-token="${token}">Revoke</button>`;
      return `<tr><td class="id">${token}</td><td>${escapeHtml(
        inv.offered_role,
      )}</td><td class="when">${uses}</td><td class="when">${escapeHtml(
        asDate(inv.expiry),
      )}</td><td>${escapeHtml(state)}</td><td class="actions">${action}</td></tr>`;
    })
    .join("");
}

// Revoked first: a revoked invitation that has also expired is dead for the
// reason somebody chose, and that is the more useful of the two facts.
export function invitationState(inv, nowMs) {
  if (inv.revoked_at) return "Revoked";
  if (nowMs !== undefined && nowMs !== null && Date.parse(inv.expiry) < nowMs) return "Expired";
  if (
    inv.max_uses !== null &&
    inv.max_uses !== undefined &&
    Number(inv.used_count) >= Number(inv.max_uses)
  ) {
    return "Used up";
  }
  return "Live";
}

// A freshly minted token, shown from the write's own return value. It sits above
// the table rather than inside it because it is the one thing on the screen that
// a failed re-read would otherwise lose for good.
export function renderMintedToken(token) {
  return `<div class="minted">
    <strong>Your new code</strong>
    <code>${escapeHtml(token)}</code>
    <p>Copy it now and send it to the person it is for. It is also in the list below.</p>
  </div>`;
}

// The confirmation body. The dialog itself is a native <dialog> element wired in
// main.js; what it SAYS is decided in actions.js and escaped here.
export function renderConfirm({ title, body, confirmLabel }) {
  return `<form method="dialog">
    <strong>${escapeHtml(title)}</strong>
    <p>${escapeHtml(body)}</p>
    <div class="confirm-buttons">
      <button type="submit" class="btn quiet" value="cancel">Cancel</button>
      <button type="submit" class="btn" value="confirm">${escapeHtml(confirmLabel)}</button>
    </div>
  </form>`;
}

export function renderFlowGauge(pool) {
  const allowance = Number(pool.allowance_gb) || 0;
  const consumed = Number(pool.consumed_gb) || 0;
  // A zero allowance is a real state before any seat is handed out -- the bundle
  // follows the seat that has been assigned, not the one that was bought. Guard
  // the division rather than letting NaN reach a style attribute.
  const raw = allowance > 0 ? (consumed / allowance) * 100 : 0;
  const percent = Math.max(0, Math.min(100, raw));
  // Remaining leads: it is the number an administrator can act on. Utilisation
  // comes back as a two-decimal numeric from the database and is not shown.
  return `<div class="big">${escapeHtml(pool.remaining_gb)} GB remaining</div>
    <div class="track"><div class="fill" style="width: ${percent}%"></div></div>
    <div class="nums">
      <span>${escapeHtml(pool.consumed_gb)} GB used of ${escapeHtml(pool.allowance_gb)} GB</span>
      <span>${escapeHtml(pool.period_start)} to ${escapeHtml(pool.period_end)}</span>
    </div>`;
}

// YOUR OWN ADDRESS, AND IT IS NOT ADMIN-ONLY. A plain member's screen otherwise
// says "there is nothing here for you to manage", and the erasure right this
// feature leans on for its whole privacy argument would be unreachable by exactly
// the people it is for. So this block sits OUTSIDE the admin region.
//
// It carries no state read from the server: forget and record are both idempotent
// and both return how many Organisations changed, so the write reports the truth
// and there is nothing to read first. Pressing Forget when nothing is recorded is
// the valuable case -- it stamps the objection BEFORE anyone records anything.
export function renderAddressControls(organisationName) {
  const org = escapeHtml(organisationName);
  return `<div class="addressbar">
    <div>
      <strong>Your email address here</strong>
      <p>${org} sees the email address on your myClick account, so their screen names a
      person instead of an account number. Only they see it. It is not attached to any
      photo, any Click, or any child. If you tell us to forget it, they cannot record it
      again - only you can.</p>
    </div>
    <div class="addressbar-buttons">
      <button type="button" class="btn small quiet" data-act="forget-my-email">Forget my address here</button>
      <button type="button" class="btn small quiet" data-act="record-my-email">Let them have my address</button>
    </div>
  </div>`;
}

export function renderNotice({ title, body }) {
  return `<div class="notice"><div class="mark">!</div><div>
      <strong>${escapeHtml(title)}</strong>
      <p>${escapeHtml(body)}</p>
    </div></div>`;
}
