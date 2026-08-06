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

// The label an administrator sees for an account that is not them. There is no
// name and no email reachable from an Organisation context, so it is the id.
// Ugly and honest; a placeholder would be worse.
function holderLabel(accountId, viewerAccountId) {
  // Guarded on viewerAccountId being truthy as well as equal: an unassigned seat
  // has a null assignee, and a signed-out or unknown viewer has a null id, so a
  // bare equality check would label an EMPTY seat "You".
  if (viewerAccountId && accountId === viewerAccountId) return "You";
  return accountId;
}

export function seatLabel(index) {
  return `Seat ${index + 1}`;
}

// viewerAccountId lets the caller's own seat read "You" instead of a raw id. It
// discloses nothing -- the browser already knows who it is signed in as. Every
// OTHER holder still shows as an id, because an Organisation has no readable
// name for its members and no email is reachable from an Organisation context.
// That gap closes when the member-email read ships, not here.
//
// options.canAdmin adds the action column. A plain member sees the same table
// with no controls rather than a different table, so what they are looking at is
// the same thing their admin is.
export function renderSeatRows(seats, viewerAccountId, options = {}) {
  const { canAdmin = false, assigneeOptions = "" } = options;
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
        held = `<td class="id">${escapeHtml(s.assignee_id)}</td>`;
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
          holderLabel(m.account_id, viewerAccountId),
        )}</option>`,
    )
    .join("");
}

// The People table. Members other than the signed-in admin render as ids: an
// Organisation membership carries no name column, encrypted or otherwise, and no
// email is reachable from an Organisation context. The screen says so in copy
// rather than inventing a placeholder.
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
      const who = isYou
        ? `<td class="you">You</td>`
        : `<td class="id">${escapeHtml(m.account_id)}</td>`;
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

export function renderNotice({ title, body }) {
  return `<div class="notice"><div class="mark">!</div><div>
      <strong>${escapeHtml(title)}</strong>
      <p>${escapeHtml(body)}</p>
    </div></div>`;
}
