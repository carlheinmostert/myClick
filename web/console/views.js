// Pure rendering. Every function returns an HTML string and touches no DOM, so
// the whole of it is testable under Node with no browser.
//
// EVERYTHING interpolated goes through escapeHtml. Organisation names are
// operator-supplied text, invitation tokens are bearer credentials that must not
// be able to break out of an attribute, these tables carry ids that arrive from
// the database -- and since the Members table took a pasted address list, they
// carry text an administrator typed. So the escaping is not defensive habit, it
// is on the path of data nobody in this room controls.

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
// The third state is the one that is easy to miss. is_organisation_admin gates on
// the ORGANISATION's state as well as the membership's, so an admin of a suspended
// or closed Organisation still reads role 'admin' here while every admin-gated read
// returns an empty list and every admin-gated write raises. Rendering them the
// admin screen produces a page of empty tables and failed reads that blames the
// reader.
//
// The plain-member state must show NO failure notice at all: a member reading
// empty lists is the database working as designed.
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

// null is a real, chosen value here -- it is the "None" end of the three-state
// licence control -- so it is in the map rather than falling through to a label
// derived from the absence of one.
const PRODUCT_LABELS = { photographer: "Photographer", streaming: "Streaming", null: "None" };

export function productLabel(product) {
  if (product === null || product === undefined) return PRODUCT_LABELS.null;
  return PRODUCT_LABELS[product] || String(product);
}

// A timestamp shown as a plain date. No locale, no relative phrasing: an
// administrator comparing this against a database row wants the same characters
// on both screens.
function asDate(value) {
  if (!value) return "";
  return String(value).slice(0, 10);
}

// A number that came out of a Postgres numeric. At most one decimal, and no
// trailing ".0" -- "200 GB" rather than "200.00 GB". A value that is not a number
// renders as 0 rather than as NaN, which must never reach a style attribute.
function gb(value) {
  const n = Number(value);
  if (!Number.isFinite(n)) return "0";
  const rounded = Math.round(n * 10) / 10;
  return Number.isInteger(rounded) ? String(rounded) : rounded.toFixed(1);
}

function num(value, fallback = 0) {
  const n = Number(value);
  return Number.isFinite(n) ? n : fallback;
}

function clampPercent(value) {
  if (!Number.isFinite(value)) return 0;
  return Math.max(0, Math.min(100, value));
}

// The address this Organisation has on record for an account, or null. ONE lookup,
// so no screen decides for itself what "we know who this is" means.
//
// rows may be null: a failed Members read leaves it null in main.js, and every
// caller falls back to the id there rather than blanking a cell. Invitation rows
// carry a null account_id, and the guard on accountId is what keeps them out of
// this lookup rather than matching null to null.
export function recordedAddress(accountId, rows) {
  if (!accountId) return null;
  const row = (rows ?? []).find((r) => r.account_id === accountId);
  return row?.address || null;
}

// THE ONE PLACE A PERSON IS NAMED. Order: yourself, then the address on record,
// then the account id. The id is the LAST resort and appears only where nothing
// was recorded -- which is a real and permanent state, not a loading one.
export function accountLabel(accountId, viewerAccountId, rows) {
  // Guarded on viewerAccountId being truthy as well as equal: an invitation row
  // has a null account_id and a signed-out viewer has a null id, so a bare
  // equality check would label somebody else's invitation "You".
  if (viewerAccountId && accountId === viewerAccountId) return "You";
  return recordedAddress(accountId, rows) ?? accountId;
}

// WHERE THE ADDRESS CAME FROM, IN WORDS, ON EVERY ROW.
//
// "Recorded from the account" means we read it off their account and nobody proved
// anything to this Organisation. "Confirmed by invitation" means they redeemed an
// invitation addressed to it, which is proof they hold it -- and since the
// addressed-invitation slice landed, that branch has a writer.
//
// NEVER A BLANK. escapeHtml(null) returns "", so a naive interpolation would
// render an empty cell -- which reads as a rendering fault rather than as the
// truth. Every state says something.
//
// An UNRECOGNISED status renders verbatim rather than blank: something added
// server-side should look odd, not invisible.
const CONTACT_STATUS_NOTES = {
  none_recorded: "No address on record",
  account_closed: "This account has been closed",
};

export function contactNote(row) {
  const status = row.address_status ?? (row.address ? "on_record" : "none_recorded");
  if (status === "on_record") {
    const how =
      row.address_provenance === "confirmed"
        ? "Confirmed by invitation"
        : "Recorded from the account";
    const when = asDate(row.address_recorded_at);
    return when ? `${how} ${when}` : how;
  }
  return CONTACT_STATUS_NOTES[status] ?? status;
}

// ---------------------------------------------------------------------------
// The Members table
// ---------------------------------------------------------------------------

// THE JOINING LADDER, IN WORDS. The vocabulary is the server's -- nothing about
// the ladder is stored, and list_organisation_member_rows derives every word from
// columns that already exist -- so this maps and never infers.
//
// An unrecognised status renders VERBATIM, and a missing one says so rather than
// leaving the cell blank: a status nobody can read is a fault worth seeing.
const MEMBER_STATUS_LABELS = {
  active: "Active",
  invited: "Invited",
  invitation_expired: "Invitation expired",
  invitation_cancelled: "Cancelled",
};

export function memberStatusLabel(row) {
  const status = row.member_status;
  if (status === "removed") {
    const when = asDate(row.removed_at);
    return when ? `Removed ${when}` : "Removed";
  }
  if (status === null || status === undefined || status === "") return "No standing recorded";
  return MEMBER_STATUS_LABELS[status] ?? String(status);
}

// HOW MANY OF EACH SEAT TYPE ARE SPARE. The two types run out SEPARATELY --
// photographer can be exhausted while streaming remains -- so they are counted
// separately and never collapsed into one "seats left" number.
//
// dash is null when the dashboard read failed. That is not zero spare: it is
// "we do not know", and the licence control refuses to guess.
export function licenceAvailability(dash) {
  if (!dash) return null;
  return {
    photographer: Math.max(
      0,
      num(dash.photographer_seats_owned) - num(dash.photographer_seats_assigned),
    ),
    streaming: Math.max(0, num(dash.streaming_seats_owned) - num(dash.streaming_seats_assigned)),
  };
}

// THE LICENCE COLUMN. A three-state control -- None / Streaming / Photographer --
// and an unavailable option is DISABLED rather than refused after the press.
// Framework-first: `disabled` on an <option> is what the platform already gives us,
// so the keyboard and assistive technology behave without us reimplementing them.
//
// An option is available when it is this row's CURRENT product (keeping it costs
// no spare seat) or when that product has a spare seat. None is always available.
//
// WHEN WE CANNOT TELL, WE DO NOT OFFER. A failed dashboard read leaves availability
// unknown, and a control that might silently promise a seat that does not exist is
// worse than no control -- so the whole select is disabled and the row says why.
export function licenceControl(row, dash) {
  if (row.row_kind === "invitation") {
    return `<span class="muted">None - set one once they join</span>`;
  }
  // A REMOVED member is not an active member, and set_organisation_member_licence
  // refuses anybody who is not -- so a live control on this row could only ever be
  // refused after the press. Same rule as an exhausted seat type: if it cannot be
  // chosen, it is not offered. Removal already swept whatever they held.
  if (row.member_status !== "active") {
    return `<span class="muted">None - reinstate them first</span>`;
  }
  const label = escapeHtml(`Licence for ${accountLabel(row.account_id, null, [row]) ?? "this member"}`);
  const account = escapeHtml(row.account_id);
  const spare = licenceAvailability(dash);
  const current = row.licence_product ?? null;

  if (!spare) {
    return `<select class="licence" disabled aria-label="${label}"><option selected>${escapeHtml(
      productLabel(current),
    )}</option></select><span class="sub">We could not read your seat totals, so this cannot be changed until that read works.</span>`;
  }

  const option = (value, spareCount) => {
    const selected = current === value ? " selected" : "";
    const available = current === value || value === null || spareCount > 0;
    const suffix = available ? "" : " - none spare";
    return `<option value="${escapeHtml(value ?? "")}"${selected}${
      available ? "" : " disabled"
    }>${escapeHtml(productLabel(value))}${suffix}</option>`;
  };

  return `<select class="licence" data-act="licence" data-account="${account}" aria-label="${label}">${option(
    null,
    Infinity,
  )}${option("streaming", spare.streaming)}${option("photographer", spare.photographer)}</select>`;
}

// A member holding more than one Organisation seat is legal in the schema and
// invisible in a one-seat-per-row table. A hidden seat is a billed seat nobody can
// find, so it is named rather than dropped.
export function extraLicenceNote(row) {
  const extra = num(row.extra_licence_count);
  if (extra <= 0) return "";
  const seats = extra === 1 ? "1 more seat" : `${extra} more seats`;
  return `Holds ${seats} in this Organisation; the one shown is the first.`;
}

// EACH PHOTOGRAPHER'S OWN BAR (ADR-0055 section 2.3, amended 2026-08-09).
//
// Their own 200 GB, a HARD DIVIDER, then their draw on the Organisation's shared
// prepaid pack past it. The divider is the point of the drawing: it is what says
// the first stretch is theirs alone and the second is everybody's, and no colleague
// can spend the first.
//
// It renders on EVERY photographer row, including one drawing nothing on the pack,
// so the shape of the allowance is the same object on every row and a reader learns
// it once.
//
// It returns "" for a member with NO photographer seat. The six Flow columns are
// null there, and a zero-width bar would read as "used nothing" rather than "does
// not apply".
//
// The scale is bundle + what they have ACTUALLY drawn from the pack, not bundle
// plus what they could reach: the pack share moves when anybody else publishes, and
// a track whose width changed every time a colleague uploaded would be unreadable.
export function renderFlowBar(row) {
  if (row.flow_bundled_gb === null || row.flow_bundled_gb === undefined) return "";
  const bundle = Math.max(0, num(row.flow_bundled_gb));
  const consumed = Math.max(0, num(row.flow_consumed_gb));
  const drawn = Math.max(0, num(row.flow_pack_drawn_gb));
  const scale = bundle + drawn;

  // A zero scale is reachable -- a photographer seat whose bundle resolved to zero
  // and who has drawn nothing -- so the division is guarded rather than letting NaN
  // reach a style attribute.
  const ownPercent = scale > 0 ? clampPercent((Math.min(consumed, bundle) / scale) * 100) : 0;
  const dividerPercent = scale > 0 ? clampPercent((bundle / scale) * 100) : 100;
  const packPercent = scale > 0 ? clampPercent((drawn / scale) * 100) : 0;

  const packWords =
    drawn > 0 ? ` and ${escapeHtml(gb(drawn))} GB of the shared pack` : "";

  return `<div class="flowbar">
      <div class="own" style="width: ${ownPercent}%"></div>
      <div class="pack" style="left: ${dividerPercent}%; width: ${packPercent}%"></div>
      <div class="divider" style="left: ${dividerPercent}%"></div>
    </div>
    <span class="sub">${escapeHtml(gb(consumed))} GB of their own ${escapeHtml(
      gb(bundle),
    )} GB${packWords}</span>
    <span class="sub">${escapeHtml(flowStateNote(row))}</span>`;
}

// The state word, in a sentence. grace and paused are keyed on exhausted_at rather
// than on a percentage, exactly as the server keys them, so the words cannot
// disagree with the thing that actually stops a publish.
//
// AN UNRECOGNISED STATE RENDERS VERBATIM. A state added server-side should look
// odd, not invisible.
export function flowStateNote(row) {
  switch (row.flow_state) {
    case "ok":
      return "Inside their own allowance.";
    case "warning":
      return "Past 80% of their own allowance.";
    case "critical":
      return "Past 90% of their own allowance.";
    case "grace": {
      const when = asDate(row.flow_grace_expires_at);
      return when
        ? `Over their allowance. Publishing pauses for them on ${when}. Nobody else is affected.`
        : "Over their allowance. Publishing pauses for them shortly. Nobody else is affected.";
    }
    case "paused":
      return "Publishing is paused for them. Their colleagues are unaffected.";
    case null:
    case undefined:
    case "":
      return "No Flow state recorded.";
    default:
      return String(row.flow_state);
  }
}

// A link an administrator copies and sends themselves. There is no email rail yet
// and this console does not pretend there is one -- so the link has to be visible
// and copyable, the way a minted code is.
export function invitationLink(invitationId) {
  return `https://myclick.camera/console?invite=${encodeURIComponent(invitationId ?? "")}`;
}

export function renderInviteLink(invitationId) {
  return `<code class="joinlink">${escapeHtml(invitationLink(invitationId))}</code>`;
}

// ONE TABLE. Seats and people were two tables and are now one: a member is
// identified by their ADDRESS, and the seat they hold is a COLUMN on their row
// rather than a row of its own.
//
// Load-bearing behaviours carried over from the two tables this replaces:
//   * the account id stays on every member row as a title, because the audit trail
//     speaks in ids and an admin has to be able to cross the two;
//   * every row says where its address came from, or why there is none -- an empty
//     cell reads as a rendering fault rather than as the truth;
//   * REMOVED rows are shown, not filtered, because reinstatement is only reachable
//     from here;
//   * NOTHING DESTRUCTIVE is offered on your own row. The database refuses to strand
//     an Organisation with no admin, but one admin of two can remove themselves out
//     of the console with a single press and there is no self-service way back.
//
// A PLAIN MEMBER HAS NO SURFACE ANYWHERE showing the address their Organisation
// holds for them. list_organisation_member_rows is admin-gated and main.js hides
// #admin-region outright on the member surface. ADR-0057 section 8 records that as
// an owed transparency obligation, and this wave widens it rather than paying it:
// addresses are now CONFIRMED for people whose only surface is this console. Do not
// read this comment as though a member can already see any of it.
export function renderMemberRows(rows, viewerAccountId, options = {}) {
  const { canAdmin = false, dash = null } = options;
  return rows
    .map((row) => {
      const invitation = row.row_kind === "invitation";
      const isYou = Boolean(viewerAccountId) && row.account_id === viewerAccountId;
      const primary = invitation
        ? row.address || "No address on the invitation"
        : accountLabel(row.account_id, viewerAccountId, rows);
      const whoClass = isYou ? "you" : row.address ? "email" : "id";
      // On YOUR OWN row the primary slot is taken by "You", so the recorded address
      // moves into the sub-line. Without that it would appear nowhere, and the one
      // drift case this console can detect would be the one case it refuses to show.
      const notes = [];
      if (invitation) {
        const invited = asDate(row.invited_at);
        const expires = asDate(row.invitation_expiry);
        notes.push(
          expires
            ? `Invited ${invited}, the invitation runs out ${expires}`
            : `Invited ${invited}`,
        );
      } else {
        notes.push(isYou && row.address ? `${row.address} - ${contactNote(row)}` : contactNote(row));
        if (row.member_status === "active" && row.has_identity_key === false) {
          notes.push("No device yet - nothing will reach them.");
        }
        const extra = extraLicenceNote(row);
        if (extra) notes.push(extra);
      }
      const sub = notes
        .map((note) => `<span class="sub">${escapeHtml(note)}</span>`)
        .join("");
      const title = invitation ? "" : ` title="${escapeHtml(row.account_id)}"`;
      const who = `<td class="${whoClass}"${title}>${escapeHtml(primary)}${sub}${
        invitation ? renderInviteLink(row.invitation_id) : ""
      }</td>`;

      const standing = `<td class="when">${escapeHtml(memberStatusLabel(row))}</td>`;
      const licence = `<td>${canAdmin ? licenceControl(row, dash) : escapeHtml(
        productLabel(row.licence_product ?? null),
      )}</td>`;
      const flow = `<td class="flow">${renderFlowBar(row)}</td>`;
      const role = `<td>${escapeHtml(roleLabel(row.role))}</td>`;
      const actions = canAdmin
        ? `<td class="actions">${memberActions(row, isYou)}</td>`
        : "";
      return `<tr>${who}${standing}${licence}${flow}${role}${actions}</tr>`;
    })
    .join("");
}

function memberActions(row, isYou) {
  if (row.row_kind === "invitation") {
    // A cancelled or expired invitation has nothing left to do to it. Re-inviting
    // is done from the panel above, which is also where the address is typed.
    if (row.member_status !== "invited") return `<span class="muted">Nothing to do</span>`;
    const token = escapeHtml(row.invitation_id);
    return `<button type="button" class="btn small quiet" data-act="cancel-invitation" data-token="${token}">Cancel</button>`;
  }
  const id = escapeHtml(row.account_id);
  if (row.member_status === "removed") {
    return `<button type="button" class="btn small" data-act="reinstate" data-account="${id}">Reinstate</button>`;
  }
  if (isYou) {
    return `<span class="muted">Change your own role from another admin's account</span>`;
  }
  const nextRole = row.role === "admin" ? "member" : "admin";
  const buttonLabel = row.role === "admin" ? "Make a Member" : "Make a Seat Admin";
  return `<button type="button" class="btn small quiet" data-act="role" data-account="${id}" data-role="${nextRole}">${buttonLabel}</button>
    <button type="button" class="btn small quiet" data-act="remove" data-account="${id}">Remove</button>`;
}

// ---------------------------------------------------------------------------
// The pasted invitation list
// ---------------------------------------------------------------------------

// ONE LINE PER ADDRESS, IN INPUT ORDER, and never a dropped one. The whole point of
// the bulk invite is that a messy class list SENDS THE GOOD ONES and then says what
// it skipped and why -- so this renders every row the server handed back, including
// the ones nothing happened to.
//
// The word is ours and the sentence is the server's: the outcome vocabulary is
// closed and pinned here so the console is the one place it is read, while `detail`
// carries the server's own explanation rather than a second, drifting copy of it.
//
// NOTHING HERE IS RED OR GREEN. A skipped address is explained in words on the same
// tinted notice every other message in this console uses.
const OUTCOME_LABELS = {
  invited: "Invited",
  already_a_member: "Already a member",
  previously_removed: "Previously removed",
  already_invited: "Already invited",
  duplicate_in_request: "Repeated in your list",
  not_an_address: "Not an address",
  no_account_yet: "No myClick account yet",
};

export function outcomeLabel(outcome) {
  if (outcome === null || outcome === undefined || outcome === "") return "No outcome recorded";
  return OUTCOME_LABELS[outcome] ?? String(outcome);
}

export function renderInviteOutcomes(rows) {
  const list = rows ?? [];
  if (list.length === 0) return "";
  const invited = list.filter((r) => r.outcome === "invited").length;
  const skipped = list.length - invited;
  const headline =
    skipped === 0
      ? `${invited} invited.`
      : `${invited} invited, ${skipped} skipped. Every address you pasted is below.`;

  const items = list
    .map((row) => {
      const link =
        row.invitation_id && (row.outcome === "invited" || row.outcome === "already_invited")
          ? renderInviteLink(row.invitation_id)
          : "";
      const detail = row.detail ? `<span class="why">${escapeHtml(row.detail)}</span>` : "";
      return `<li><span class="addr">${escapeHtml(row.address)}</span><span class="word">${escapeHtml(
        outcomeLabel(row.outcome),
      )}</span>${detail}${link}</li>`;
    })
    .join("");

  return `<div class="notice"><div class="mark">!</div><div>
      <strong>${escapeHtml(headline)}</strong>
      <ul class="outcomes">${items}</ul>
    </div></div>`;
}

// ---------------------------------------------------------------------------
// The dashboard
// ---------------------------------------------------------------------------

// WHAT THE STEPPERS ACTUALLY MEAN. The request records ABSOLUTE TARGET COUNTS, not
// deltas: a delta recorded against a moving inventory goes stale the moment a
// colleague hands a seat out. The pack is the exception -- it is a TOP-UP amount,
// because a pack cannot go down.
//
// The floor is the number of seats HANDED OUT, not the number owned, and it is
// applied here rather than only in the markup so the figure on screen, the basket
// sentence and the payload sent to the database are the same three numbers. A seat
// assigned by a colleague between two presses raises the floor under a target that
// was legal when it was chosen; clamping up is what stops the console asking for
// something the database will refuse.
export function pendingTargets(pending, dash) {
  const p = pending ?? {};
  return {
    photographer: Math.max(
      num(p.photographer, num(dash?.photographer_seats_owned)),
      num(dash?.photographer_seats_assigned),
    ),
    streaming: Math.max(
      num(p.streaming, num(dash?.streaming_seats_owned)),
      num(dash?.streaming_seats_assigned),
    ),
    topupGb: Math.max(0, num(p.topupGb, 0)),
  };
}

// THE SHARED PACK, IN WORDS. It is the hero of the dashboard because it is the only
// thing the Organisation pools: every photographer seat carries its own 200 GB that
// nobody else can spend, and the pack is what catches whoever runs past theirs.
//
// A LAPSED PACK NAMES ITS DATE rather than going blank. pack_expires_at is read raw
// off the table for exactly this reason, while every number that decides money comes
// through the helper that returns zero for a lapsed pack.
//
// TWO NUMBERS, AND THEY ARE NOT THE SAME FACT (0116). `balance` is what is ON the
// pack -- what a credit last settled it to, which survives expiry and is the only
// figure that may be described as money the Organisation holds. `available` is what
// is still there to draw THIS period. They were one column, carrying the second
// meaning under the first name, which is how a school that had paid for 500 GB came
// to be told "0 GB bought" the day its pack lapsed.
export function packStatement(dash, nowMs) {
  const balance = num(dash?.pack_settled_balance_gb);
  const available = num(dash?.pack_available_gb);
  const expires = dash?.pack_expires_at ?? null;
  const expired =
    expires && nowMs !== undefined && nowMs !== null && Date.parse(expires) < nowMs;

  if (!expires && balance <= 0) {
    return {
      headline: "No prepaid Flow pack",
      body: "Each photographer seat carries its own 200 GB. Without a pack, a photographer who runs past theirs has nothing to fall back on and pauses after the grace window. Top one up below and we will come back to you.",
    };
  }
  if (expired) {
    return {
      headline: `Your prepaid pack ran out on ${asDate(expires)}`,
      // The money is NAMED here rather than left implicit. It is still on the pack --
      // an expiry stops it funding anything, it does not spend it -- and a school
      // reading this sentence is entitled to see the figure it paid for.
      body: `The ${gb(balance)} GB on it is no longer funding anybody's overflow. Photographers still have their own 200 GB each; past that they pause. Topping it up starts it again.`,
    };
  }
  if (available <= 0) {
    return {
      headline: "The shared pack is spent",
      body: `All ${gb(balance)} GB of it has been drawn. Photographers still have their own 200 GB each; past that they pause after the grace window.`,
    };
  }
  return {
    headline: `${gb(available)} GB left in the shared pack`,
    body: `Of ${gb(balance)} GB on the pack${
      expires ? `, good until ${asDate(expires)}` : ""
    }. Whoever runs past their own 200 GB first draws on it first, and there is no per-person cap - one photographer can use the lot.`,
  };
}

// A stepper's DOWN button has three states, and the difference matters.
//
//   present and live      -- the target is above the seats already handed out
//   present and disabled  -- it is AT that floor, and the button says so by being
//                            unpressable rather than by refusing after the press
//   absent entirely       -- the prepaid pack, which cannot go down at all. A
//                            permanently disabled control on a thing that can
//                            never be reduced is furniture, not information; the
//                            card says in words that a pack only goes up.
function stepper(field, value, options) {
  const { canDecrease, showDecrease = true, decreaseLabel, increaseLabel, step = 1 } = options;
  const name = escapeHtml(field);
  const down = showDecrease
    ? `<button type="button" class="btn quiet small" data-act="step" data-field="${name}" data-delta="${-step}" aria-label="${escapeHtml(
        decreaseLabel,
      )}"${canDecrease ? "" : " disabled"}>&minus;</button>`
    : "";
  return `<div class="stepper">${down}<span class="figure">${escapeHtml(
    value,
  )}</span><button type="button" class="btn quiet small" data-act="step" data-field="${name}" data-delta="${step}" aria-label="${escapeHtml(
    increaseLabel,
  )}">+</button></div>`;
}

function seatDelta(noun, from, to) {
  const diff = to - from;
  if (diff === 0) return null;
  const word = diff > 0 ? "more" : "fewer";
  const n = Math.abs(diff);
  return `${n} ${word} ${noun}${n === 1 ? "" : "s"}: ${from} becomes ${to}`;
}

export function renderDashboard(dash, pending, options = {}) {
  const { nowMs = null } = options;
  const targets = pendingTargets(pending, dash);
  const pack = packStatement(dash, nowMs);

  const overBundle = num(dash?.photographers_over_bundle);
  const paused = num(dash?.photographers_paused);
  const photographerLine =
    overBundle === 0
      ? "Every photographer is inside their own 200 GB."
      : `${overBundle} ${
          overBundle === 1 ? "photographer is" : "photographers are"
        } past their own 200 GB and drawing on the shared pack${
          paused > 0
            ? `, and ${paused} ${paused === 1 ? "has" : "have"} been paused. A paused photographer stops publishing; their colleagues do not.`
            : "."
        }`;

  const photographerOwned = num(dash?.photographer_seats_owned);
  const photographerAssigned = num(dash?.photographer_seats_assigned);
  const streamingOwned = num(dash?.streaming_seats_owned);
  const streamingAssigned = num(dash?.streaming_seats_assigned);

  // TWO FIGURES, SAID SEPARATELY, because they are two facts -- and printing one of
  // them under the other's word is exactly what this card used to do. The first is
  // the money on the pack; the second is how much of it is still there to draw.
  //
  // "it never goes down" is GONE from this sentence. It was false of both numbers:
  // the headroom falls as photographers draw on it, and the balance itself is
  // settled down to what is still live every time a credit lands. What IS true is
  // that nothing here can ask for less, and that is what the missing down stepper
  // already says -- so the sentence says that instead.
  const packCardLine = `${gb(dash?.pack_settled_balance_gb)} GB on the pack, ${gb(
    dash?.pack_available_gb,
  )} GB of it still to draw. A pack can only be topped up - there is no way to ask for less - and what is left rolls on into next month.`;

  const cards = `<div class="cards">
      <div class="card">
        <strong>Photographer seats</strong>
        <p>${escapeHtml(photographerAssigned)} of ${escapeHtml(
          photographerOwned,
        )} handed out. Each one carries its own 200 GB.</p>
        ${stepper("photographer", targets.photographer, {
          canDecrease: targets.photographer > photographerAssigned,
          decreaseLabel: "One fewer photographer seat",
          increaseLabel: "One more photographer seat",
        })}
      </div>
      <div class="card">
        <strong>Streaming seats</strong>
        <p>${escapeHtml(streamingAssigned)} of ${escapeHtml(
          streamingOwned,
        )} handed out. A streaming seat receives photos; it does not publish them.</p>
        ${stepper("streaming", targets.streaming, {
          canDecrease: targets.streaming > streamingAssigned,
          decreaseLabel: "One fewer streaming seat",
          increaseLabel: "One more streaming seat",
        })}
      </div>
      <div class="card">
        <strong>Prepaid Flow pack</strong>
        <p>${escapeHtml(packCardLine)}</p>
        ${stepper("topupGb", `+${gb(targets.topupGb)} GB`, {
          canDecrease: false,
          showDecrease: false,
          increaseLabel: "Add 100 GB to the prepaid pack",
          step: 100,
        })}
      </div>
    </div>`;

  const lines = [
    seatDelta("photographer seat", photographerOwned, targets.photographer),
    seatDelta("streaming seat", streamingOwned, targets.streaming),
    // NO "X BECOMES Y" FOR THE PACK, and the seat lines keep theirs. A seat line is
    // an ABSOLUTE TARGET, so "8 becomes 11" is exact. A pack line is a top-up asked
    // for, settled by an operator at some later date -- and a credit does not add to
    // the balance on screen, it adds to whatever is still live when it lands. The old
    // sentence arithmetic'd the wrong operand and then presented the result as a
    // fact. What is honest here is the amount being requested, and nothing else.
    targets.topupGb > 0
      ? `${gb(targets.topupGb)} GB added to the prepaid Flow pack`
      : null,
  ].filter(Boolean);

  const basket =
    lines.length === 0
      ? `<div class="basket">
          <strong>Nothing to request yet</strong>
          <p>Use the steppers above to say what you want, then press the button. Nothing is charged either way.</p>
          <button type="button" class="btn" data-act="request-seats" disabled>Request these changes</button>
        </div>`
      : `<div class="basket">
          <strong>You are asking for</strong>
          <ul>${lines.map((l) => `<li>${escapeHtml(l)}</li>`).join("")}</ul>
          <p>Nothing is charged and nothing changes yet. There is no payment rail for an Organisation, so this records what you want and we come back to you.</p>
          <button type="button" class="btn" data-act="request-seats">Request these changes</button>
          <button type="button" class="btn quiet small" data-act="clear-basket">Start again</button>
        </div>`;

  const outstanding = dash?.request_id
    ? `<div class="minted">
        <strong>You already asked us for this on ${escapeHtml(
          asDate(dash.request_requested_at),
        )}</strong>
        <p>${escapeHtml(
          `${num(dash.request_photographer_seats)} photographer seats, ${num(
            dash.request_streaming_seats,
          )} streaming seats${
            num(dash.request_pack_topup_gb) > 0
              ? `, and ${gb(dash.request_pack_topup_gb)} GB added to the pack`
              : ""
          }. We have not come back to you yet.`,
        )}</p>
        <button type="button" class="btn quiet small" data-act="withdraw-request" data-request="${escapeHtml(
          dash.request_id,
        )}">Withdraw the request</button>
      </div>`
    : "";

  return `<div class="dash">
      <div class="stat hero">
        <div class="big">${escapeHtml(pack.headline)}</div>
        <p>${escapeHtml(pack.body)}</p>
      </div>
      <div class="stat">
        <div class="big">${escapeHtml(num(dash?.member_count))}</div>
        <p>${escapeHtml(
          `members${
            num(dash?.invited_count) > 0
              ? `, and ${num(dash.invited_count)} invited but not yet joined`
              : ""
          }`,
        )}</p>
      </div>
      <div class="stat">
        <div class="big">${escapeHtml(gb(dash?.org_consumed_gb))} GB</div>
        <p>${escapeHtml(
          `published between ${asDate(dash?.period_start)} and ${asDate(dash?.period_end)}`,
        )}</p>
      </div>
    </div>
    <p class="hint">${escapeHtml(photographerLine)}</p>
    ${cards}
    ${outstanding}
    ${basket}`;
}

// ---------------------------------------------------------------------------
// Cohort links -- the one surface that still renders a live bearer credential
// ---------------------------------------------------------------------------

// THE TOKEN IS THE INVITATION ID. There is no separate secret, so this table
// renders live bearer credentials -- which is correct, because an administrator
// cannot forward a code they cannot see.
//
// Since the addressed-invitation slice landed, list_organisation_invitations
// returns ONLY unaddressed cohort links: the surface that renders a credential
// anybody can use is the surface still labelled as one. Addressed invitations are
// rows in the Members table instead.
//
// nowMs is injected rather than read from the clock so "expired" is a decision this
// function makes from its arguments, and a test can make an invitation expire
// without waiting for one.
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
      // THROUGH roleLabel, like every other role on every other screen.
      // list_organisation_invitations returns the raw enum, so interpolating it
      // printed "admin" in a row minted by a control four lines above that offers
      // "Seat Admin" -- one screen disagreeing with itself about what the thing is
      // called.
      return `<tr><td class="id">${token}</td><td>${escapeHtml(
        roleLabel(inv.offered_role),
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
    <p>Copy it now and send it to the group it is for. It is also in the list below.</p>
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

export function renderNotice({ title, body }) {
  return `<div class="notice"><div class="mark">!</div><div>
      <strong>${escapeHtml(title)}</strong>
      <p>${escapeHtml(body)}</p>
    </div></div>`;
}
