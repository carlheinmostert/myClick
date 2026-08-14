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
  // A20: live addressed invitations await the email journey (was "Invited").
  awaiting_email_verification: "Awaiting email verification",
  // A28: minted, and NOTHING has been emailed, because the licence this invitation
  // promises has no seat yet. The word names the product because the administrator's
  // next act is to give them one.
  awaiting_photographer_seat: "Waiting for a photographer seat",
  awaiting_streaming_seat: "Waiting for a streaming seat",
  awaiting_seat: "Waiting for a seat",
  invitation_expired: "Invitation expired",
  invitation_cancelled: "Cancelled",
};

// THE THREE A28 STANDINGS ARE LIVE INVITATIONS, and every place that used to ask
// `member_status !== 'awaiting_email_verification'` meant "is this invitation still
// live", not "is it awaiting an email". Left as an inequality against one word, each
// of those places would have started treating a held row as cancelled: the licence
// control would disappear from the one row whose whole problem is that it has no
// licence, and the Cancel button would go with it.
//
// A SET RATHER THAN FOUR INEQUALITIES, so the next standing added to the server's
// vocabulary is a one-line change here instead of a hunt through the file.
const LIVE_INVITATION_STATUSES = new Set([
  "awaiting_email_verification",
  "awaiting_photographer_seat",
  "awaiting_streaming_seat",
  "awaiting_seat",
]);

export function isLiveInvitationStatus(status) {
  return LIVE_INVITATION_STATUSES.has(status);
}

// Held for want of a seat, and therefore emailed NOTHING. Distinct from "live",
// because the two facts drive different controls: Cancel applies to both, Re-send
// applies only to a row that has actually been sent something.
const AWAITING_SEAT_STATUSES = new Set([
  "awaiting_photographer_seat",
  "awaiting_streaming_seat",
  "awaiting_seat",
]);

export function isAwaitingSeatStatus(status) {
  return AWAITING_SEAT_STATUSES.has(status);
}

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
// SPARE IS OWNED MINUS ASSIGNED MINUS HELD (0117). A seat reserved for somebody who
// has been invited and has not arrived is OUT OF THE POOL immediately -- it must be,
// or an admin can over-allocate and the "no seats left" rule this whole console is
// built on becomes a lie. This mirrors the server's own definition exactly:
// _seat_is_spare is "assigned to nobody AND not held for a live invitation", and
// _take_spare_seat raises when nothing is spare by that same test -- which is the
// backstop for a seat that moved between this read and the press, not the way an
// administrator is meant to find out.
//
// Subtracting held is what stops the control offering a seat that is already spoken
// for. Without it the console would cheerfully present Photographer as available,
// the administrator would choose it, and the server would refuse the press -- which
// is the exact failure mode the disabled option exists to prevent.
//
// dash is null when the dashboard read failed. That is not zero spare: it is
// "we do not know", and the licence control refuses to guess.
export function licenceAvailability(dash) {
  if (!dash) return null;
  return {
    photographer: Math.max(
      0,
      num(dash.photographer_seats_owned) -
        num(dash.photographer_seats_assigned) -
        num(dash.photographer_seats_held),
    ),
    streaming: Math.max(
      0,
      num(dash.streaming_seats_owned) -
        num(dash.streaming_seats_assigned) -
        num(dash.streaming_seats_held),
    ),
  };
}

// ---------------------------------------------------------------------------
// A28 — THE INVITE MODAL'S LICENCE PICKER.
//
// TWO OPTIONS AND NO None. Founder decision, 2026-08-14: inviting somebody with no
// licence is meaningless, so the picker offers the two products and nothing else. The
// Members table's control still has None; it is a different control, acting on
// somebody already invited, and it did not change.
//
// NEITHER OPTION IS EVER DISABLED, WHICH IS THE OPPOSITE OF licenceControl AND IS THE
// POINT. There, a product with no spare seat is greyed out because the press would be
// refused. Here it is a legitimate act with a defined outcome: forty addresses against
// twelve seats mints forty, reserves twelve, and holds the rest unsent until seats
// exist. Greying an option out would remove the shortfall path the founder asked for.
//
// SO THE COUNT IS INFORMATION, NOT A GATE. It is on the option itself rather than in a
// sentence underneath because the number that matters is the one for the product the
// administrator is actually looking at.
//
// A FAILED DASHBOARD READ PRINTS NO NUMBERS AT ALL. "0 spare" and "we could not tell"
// are different facts and this console never renders the second as the first.
export function inviteLicenceOptions(dash, selected = "streaming") {
  const spare = licenceAvailability(dash);
  const option = (value, count) => {
    const suffix = spare ? ` - ${count} spare` : "";
    return `<option value="${value}"${value === selected ? " selected" : ""}>${escapeHtml(
      productLabel(value) + suffix,
    )}</option>`;
  };
  return option("streaming", spare?.streaming ?? 0) + option("photographer", spare?.photographer ?? 0);
}

// The sentence under the picker. It exists because the shortfall is the one thing
// about this modal that would otherwise surprise somebody: a press that invites forty
// people and emails twelve is correct, and it must not be a discovery.
export function inviteLicenceHint(dash, selected = "streaming") {
  const spare = licenceAvailability(dash);
  if (!spare) {
    return "We could not read your seat totals, so we cannot say how many seats are spare. Anyone we cannot seat is still invited - their invitation waits, unsent, until you give them a seat.";
  }
  const count = selected === "photographer" ? spare.photographer : spare.streaming;
  const label = productLabel(selected).toLowerCase();
  if (count === 0) {
    return `No ${label} seats are spare. Everyone in this list is still invited, and every invitation waits unsent until you give them a seat from their Members row - we never email a licence nobody is holding.`;
  }
  return `${count} ${label} ${count === 1 ? "seat is" : "seats are"} spare. Paste more addresses than that and the rest are still invited - their invitations wait, unsent, until you give them a seat from their Members row.`;
}

// WHAT A HELD SEAT SAYS ON THE ROW OF THE PERSON IT IS HELD FOR.
//
// It must say two things a member's row never has to. First that the seat is ALREADY
// OUT OF THE POOL -- an admin who allocates forty seats in one sitting is entitled to
// know they are spent, not pencilled in. Second that it does nothing yet: the
// entitlement is written at redemption, so nothing has been lit and nobody has been
// told.
//
// THE PHOTOGRAPHER LINE NAMES THE FLOW BUNDLE, because its absence is otherwise
// unexplained. A reserved seat has no photographer yet -- so the Flow column on this
// row is deliberately empty, and a reader looking at a Photographer seat with no Flow
// bar beside it deserves the reason rather than a blank cell.
//
// AND IT NAMES THE SEAT'S 200 GB RATHER THAN THE PERSON'S (ADR-0055 section 2.3,
// corrected 2026-08-12). This line used to promise "their own 200 GB of Flow starts
// when they arrive, not now", which was the pre-correction reading -- the allowance as
// a property of whoever holds the seat. A photographer licence funds 200 GB per
// calendar month IN TOTAL, however many accounts hold it, so a seat spent by a
// departed colleague and then RESERVED for somebody new has nothing left to start with
// this month. Measured on a from-zero database: a seat revoked after its holder had
// been granted its 200 GB, then reserved for an addressed invitation, has granted
// 200.00 GB this month and has 0.00 GB remaining -- while that row printed the old
// sentence. 0117's own case E already noted such a seat "would read 0"; the copy was
// not brought with it. It says the seat's rule and the arrival's share, which is true
// whether the seat is fresh or spent.
// A28 — WAITING IS NOT THE SAME AS "NO SEAT HELD", and this row is the only place
// that difference can be seen. Both render a null product. One is an administrator
// who chose None; the other is an invitation minted PROMISING a licence, sitting
// unsent because there was no seat for it, and it is the only row on this table where
// the invitee has been told nothing at all. Saying "No seat held for them yet" over
// that state would hide the one thing the admin has to act on.
export function awaitingSeatNote(status) {
  const product =
    status === "awaiting_photographer_seat"
      ? "photographer"
      : status === "awaiting_streaming_seat"
        ? "streaming"
        : null;
  const wanted = product ? `a ${product} seat` : "a seat";
  return `<span class="sub">Nothing has been emailed to them yet - this invitation is waiting for ${wanted}. Pick one here and the email goes straight out; pick None to send the invitation with no licence.</span>`;
}

export function heldSeatNote(product) {
  if (product === null || product === undefined) {
    return `<span class="sub">No seat held for them yet.</span>`;
  }
  const tail =
    product === "photographer"
      ? "The seat carries 200 GB of Flow a month. They get what is left of this month's when they arrive, and a full 200 GB from next month."
      : "It goes live when they arrive.";
  return `<span class="sub">${escapeHtml(
    productLabel(product),
  )} seat held for them. It is out of the pool already. ${tail}</span>`;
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
//
// A SEAT IS ASSIGNABLE IN EVERY JOINING STATE (founder decision, 2026-08-09):
// "The license should be assignable to a user in any state." An admin inviting forty
// staff allocates every seat in one sitting and never comes back. So an INVITED row
// carries the same three-state control a member's does, writing through
// set_organisation_invitation_licence, which reserves the seat against the INVITATION
// rather than against an account -- an invited person has no membership row to point
// a seat at, which was the whole of the difficulty and is a data-model problem rather
// than a policy one.
export function licenceControl(row, dash) {
  const invitation = row.row_kind === "invitation";

  // WHICH ROWS CANNOT TAKE ONE, AND WHY NOT. The rule is the same on both kinds and
  // it is the rule this control has always followed: if the write would be refused,
  // the control is not offered -- a refusal after the press is not how an
  // administrator should find out.
  if (invitation) {
    // set_organisation_invitation_licence refuses a cancelled, expired or already
    // redeemed invitation, because holding a seat for somebody who can no longer
    // arrive is the pool leak the whole design exists to avoid. Those rows are
    // exactly the ones whose member_status is not 'awaiting_email_verification': the server's status CASE
    // and _organisation_invitation_is_live ask the same three questions of the same
    // row in the same transaction, and the list already filters used_count = 0.
    //
    // Their licence_product is null here too, and correctly so -- the server's `held`
    // CTE is gated on the same liveness predicate, so a cancelled invitation's seat
    // has already gone back to the pool and naming a product beside "Cancelled" would
    // promise a seat nobody holds.
    //
    // A28: the three awaiting-a-seat standings are LIVE and MUST keep this control.
    // It is the only way a held invitation's email is ever released -- picking a
    // product reserves the seat and sends it, picking None withdraws the promise and
    // sends it anyway. Testing against one word would have hidden the control on
    // exactly the rows that need it.
    if (!isLiveInvitationStatus(row.member_status)) {
      return `<span class="muted">None - this invitation is no longer live</span>`;
    }
  } else if (row.member_status !== "active") {
    // A REMOVED member is not an active member, and set_organisation_member_licence
    // refuses anybody who is not. Removal already swept whatever they held.
    return `<span class="muted">None - reinstate them first</span>`;
  }

  // An invitation names an ADDRESS and has no account, so accountLabel would fall all
  // the way through to null on it. The label also says HELD rather than "Licence
  // for", because that is what the control on this row actually does.
  const who = invitation
    ? row.address || "this invitation"
    : accountLabel(row.account_id, null, [row]) ?? "this member";
  const label = escapeHtml(`${invitation ? "Seat held for" : "Licence for"} ${who}`);
  const spare = licenceAvailability(dash);
  const current = row.licence_product ?? null;

  if (!spare) {
    // The held framing survives the failed read. Without it an invited row would show
    // a bare "Photographer" with no control and no context, which reads as a live
    // seat -- the one thing this row must never imply about somebody who has not
    // arrived.
    const heldWhenUnknown = invitation
      ? isAwaitingSeatStatus(row.member_status)
        ? awaitingSeatNote(row.member_status)
        : heldSeatNote(current)
      : "";
    return `<select class="licence" disabled aria-label="${label}"><option selected>${escapeHtml(
      productLabel(current),
    )}</option></select><span class="sub">We could not read your seat totals, so this cannot be changed until that read works.</span>${heldWhenUnknown}`;
  }

  // A21: photographer includes streaming (ADR-0042) — holding BOTH Organisation
  // seats is forbidden. That is not the same as refusing a downgrade. Photographer
  // → Streaming is a replace (set_organisation_member_licence drops photographer,
  // then assigns streaming). Keep Streaming choosable when a streaming seat is
  // spare; only "none spare" greys it. The server still refuses add-on-top paths
  // that would leave both seats assigned.
  const option = (value, spareCount) => {
    const selected = current === value ? " selected" : "";
    const available = current === value || value === null || spareCount > 0;
    const suffix = available ? "" : " - none spare";
    return `<option value="${escapeHtml(value ?? "")}"${selected}${
      available ? "" : " disabled"
    }>${escapeHtml(productLabel(value))}${suffix}</option>`;
  };

  // TWO DIFFERENT WRITES BEHIND ONE CONTROL, so the row says which one it is and what
  // it acts on. A member's seat is resolved by ACCOUNT; a reservation by INVITATION.
  // They are separate RPCs server-side for the same reason they are separate acts
  // here -- one takes an account and is entirely about a member's active state.
  const wiring = invitation
    ? `data-act="invitation-licence" data-invitation="${escapeHtml(row.invitation_id)}"`
    : `data-act="licence" data-account="${escapeHtml(row.account_id)}"`;

  // Only an invited row explains itself. On a member's row the seat simply IS what
  // it says, and a sentence saying so would be noise on every line of the table.
  const heldNote = invitation
    ? isAwaitingSeatStatus(row.member_status)
      ? awaitingSeatNote(row.member_status)
      : heldSeatNote(current)
    : "";

  return `<select class="licence" ${wiring} aria-label="${label}">${option(
    null,
    Infinity,
  )}${option("streaming", spare.streaming)}${option(
    "photographer",
    spare.photographer,
  )}</select>${heldNote}`;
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

// EACH PHOTOGRAPHER'S OWN BAR (ADR-0055 section 2.3, amended 2026-08-09, corrected
// 2026-08-12).
//
// Their own allowance, a HARD DIVIDER, then their draw on the Organisation's shared
// prepaid pack past it. The divider is the point of the drawing: it is what says
// the first stretch is theirs alone and the second is everybody's, and no colleague
// can spend the first.
//
// THE FIRST STRETCH IS THE ALLOWANCE THE ROW RECORDED, WHICH IS USUALLY 200 GB AND IS
// NOT ALWAYS. This header used to open "their own 200 GB", written when the 200 GB was
// a property of the person. A photographer licence funds 200 GB per calendar month in
// total however many accounts hold it, so a second holder of a seat already spent this
// month whose signup trial has also lapsed records an allowance of ZERO -- the case the
// zero-denominator branch below exists for. The in-function block was corrected when
// that branch was written; this header was not, and a stale sentence eight lines above
// a branch that contradicts it is how a reader concludes the branch is dead code.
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

  // A ZERO DENOMINATOR IS NOT A BUG AND MUST NOT READ AS ONE (ADR-0055 section 2.3,
  // corrected 2026-08-12). A photographer licence funds 200 GB per calendar month IN
  // TOTAL, however many accounts hold it, so somebody handed a seat whose 200 GB was
  // already spent on a departed colleague is granted nothing by that seat -- and once
  // their own signup trial has lapsed too, which is the only way the bundle actually
  // reaches zero, they are metered against nothing and are in overflow from their
  // first byte. "250 GB of their own 0 GB" is true and useless:
  // an administrator reads it as a broken row rather than as the thing they can act
  // on, which is buying a second seat or topping up the pack. The row already carries
  // licence_product, so the PRODUCT can be gated on without a new server column.
  //
  // WHAT THIS SENTENCE CANNOT SEE, MEASURED 2026-08-12 AND OPEN. It keys on the
  // allowance the period RECORDED, and calls that the seat's -- but the row is a
  // record of the month so far and the seat can have changed since. Move a
  // photographer whose month recorded zero onto a wholly unspent seat and
  // list_organisation_member_rows still returns 0 (its coalesce takes the stored
  // zero and never reaches the live figure), so this line goes on saying the seat's
  // 200 GB is used up while the seat they now hold has granted nobody anything.
  // Measured on a from-zero database: live grant 200 GB, console 0 GB. It corrects
  // itself on their next delivery. Saying it truthfully needs the seat's LIVE
  // remainder beside the recorded allowance and a third sentence for the state in
  // between -- new user-facing copy, and a founder call rather than a defect fix, so
  // it is recorded here rather than guessed at.
  const ownWords =
    bundle <= 0 && row.licence_product === "photographer"
      ? `${escapeHtml(gb(consumed))} GB${packWords}, with none of their own: ` +
        `this seat's 200 GB for this month was already used`
      : `${escapeHtml(gb(consumed))} GB of their own ${escapeHtml(gb(bundle))} GB${packWords}`;

  return `<div class="flowbar">
      <div class="own" style="width: ${ownPercent}%"></div>
      <div class="pack" style="left: ${dividerPercent}%; width: ${packPercent}%"></div>
      <div class="divider" style="left: ${dividerPercent}%"></div>
    </div>
    <span class="sub">${ownWords}</span>
    <span class="sub">${escapeHtml(flowStateNote(row))}</span>`;
}

// The state word, in a sentence. grace and paused are keyed on exhausted_at rather
// than on a percentage, exactly as the server keys them, so the words cannot
// disagree with the thing that actually stops a publish.
//
// "THEIR OWN ALLOWANCE" WAS THE WRONG DENOMINATOR, in all three of ok, warning and
// critical. Everywhere else in this console "their own" means the private 200 GB no
// colleague can spend -- and the server does not compute the state word against that.
// list_organisation_member_rows:
//
//     fr.bundled_gb + greatest(p.avail - fr.funded_before, 0)  as allowance
//     ... when consumed * 100 / allowance >= 90 then 'critical'
//
// The percentage counts their own bundle PLUS what is left of the shared pack for
// them, and _organisation_flow_reconcile_exhaustion keys the pause off the same sum.
// So a photographer at 250 GB against a 200 GB bundle with a live pack is 43% of 580
// -- state 'ok' -- and the bar rendered "250 GB of their own 200 GB" directly above
// "Inside their own allowance." grace and paused already said "their allowance"
// without "own" and are unchanged.
//
// THE PACK IS NAMED ONLY WHERE THE ROW PROVES THERE IS ONE. A reader told merely
// "inside their allowance" beside a larger number one line above is owed the reason
// the two figures differ -- but the row carries no pack availability, only what this
// photographer has actually DRAWN, and an Organisation with no pack at all is an
// ordinary state where the allowance really is just their own bundle. Naming a
// shared pack on that row would be this same defect pointing the other way: a
// sentence promising something the read cannot back up. So the clause is conditional
// on a draw that has happened, which is the only pack fact this row can support.
//
// AN UNRECOGNISED STATE RENDERS VERBATIM. A state added server-side should look
// odd, not invisible.
export function flowStateNote(row) {
  // A draw is proof a pack exists and is funding them. Zero is not proof of the
  // opposite, so the clause is omitted rather than denied.
  const drawing = num(row.flow_pack_drawn_gb) > 0 ? ", the shared pack included" : "";
  switch (row.flow_state) {
    case "ok":
      return `Inside their allowance${drawing}.`;
    case "warning":
      return `Past 80% of their allowance${drawing}.`;
    case "critical":
      return `Past 90% of their allowance${drawing}.`;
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

// A20: the journey link is the org-invite landing page (email + app download).
// Console ?invite= remains a working accept path for an existing console session
// (see main.js) but is no longer what the Members row advertises.
export function invitationLink(invitationId) {
  return `https://myclick.camera/org-invite?invite=${encodeURIComponent(invitationId ?? "")}`;
}

export function consoleInvitationLink(invitationId) {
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
// THE STRANDED INVITATION, AND WHY THE CONSOLE CAN SEE IT WITHOUT BEING TOLD.
//
// accept_organisation_invitation binds the held seat to the token ACTUALLY REDEEMED.
// So if the person an addressed invitation was written for joins on the COHORT LINK
// instead, their addressed invitation is untouched: used_count stays 0, revoked_at
// stays null, expiry stays in the future. _organisation_invitation_is_live therefore
// stays TRUE, the seat it holds stays out of the pool until the invitation runs out
// -- fourteen days by default -- and nothing sweeps it, because 0117 releases by
// predicate and no cron, trigger or stamp fires at expiry. The same mechanism puts
// the person on this table twice: list_organisation_member_rows drops a redeemed
// addressed invitation on `used_count = 0`, which cohort-link redemption never trips.
//
// IT IS MADE VISIBLE, NOT SELF-HEALING, and that is a deliberate choice rather than
// the cheaper one. A cohort-link join records contact_email_provenance = 'snapshot':
// the address is read off the account and was never proven to THIS Organisation.
// Cancelling or releasing an invitation on an unproven address would be an
// availability attack -- point an account's address at somebody else's, join on the
// open cohort link, and their invitation dies and their seat moves. The addressed
// path is the only proven one, and it is the one path where this never happens. So
// there is no safe trigger for a self-heal, and the admin gets a sentence and the
// Cancel button that is already on the row.
//
// NO SERVER CHANGE IS NEEDED FOR THIS. Both arms of list_organisation_member_rows
// already carry `address` -- the member arm from organisation_membership.contact_email
// and the invitation arm from organisation_invitation.addressee_email -- and both
// arms are in the SAME array this function is mapping. The duplicate is therefore
// already on screen; all that was missing was a sentence saying what it means.
//
// WHAT IT DELIBERATELY DOES NOT CLAIM. It does not say they joined on a join link,
// because the console cannot know that -- it can see two rows, not a route. It does
// not name a seat unless licence_product actually names one. Both would be the
// failure this branch keeps repeating: a sentence asserting more than the data.
function normaliseAddress(value) {
  // lower(btrim()) is what the server normalises with everywhere an address is
  // compared -- _organisation_account_for_address and
  // invite_organisation_members_by_email both -- so matching any other way here
  // would make the console disagree with the rule that produced these rows.
  return typeof value === "string" ? value.trim().toLowerCase() : "";
}

function strandedInvitationNote(row, rows) {
  // Only a LIVE invitation strands anything. A cancelled or expired one is already
  // out of _organisation_invitation_is_live, so its seat is back in the pool and
  // there is nothing to tell anybody. A28's awaiting-a-seat standings ARE live -- the
  // invitation is perfectly good, it just has not been emailed -- so they belong here
  // too, and the "It holds no seat" arm below is the true one for them.
  if (!isLiveInvitationStatus(row.member_status)) return null;
  const address = normaliseAddress(row.address);
  if (!address) return null;

  const alreadyAMember = rows.some(
    (other) =>
      other.row_kind !== "invitation" &&
      other.member_status === "active" &&
      normaliseAddress(other.address) === address,
  );
  if (!alreadyAMember) return null;

  // The server refuses to mint an addressed invitation for somebody who is already
  // an active member, so this pair can only exist if the membership happened AFTER
  // the invitation was written -- which is the stranded case exactly.
  // WHAT THIS SENTENCE ADDS, AND WHAT IT DELIBERATELY LEAVES TO ANOTHER COLUMN. The
  // licence cell already says "<Product> seat held for them. It is out of the pool
  // already." (heldSeatNote), so repeating the seat's status here would be two
  // copies of one fact on one row. The NEW fact is that the addressee is already in,
  // which is what makes this reservation pointless rather than pending.
  //
  // THE REMEDIES ARE NAMED EXACTLY, and both earlier drafts of them were wrong. "the
  // seat stays out of the pool until you cancel it or it runs out" ignored the
  // licence control sitting on this very row -- setting it to None frees the seat
  // and leaves the invitation alone, which is verified against the database. And
  // "cancel the invitation to clear the row as well" was simply false: a cancelled
  // addressed invitation is still returned by list_organisation_member_rows (the
  // dedupe is on used_count, not on revoked_at) and still renders, labelled
  // "Cancelled". Nothing an admin can press makes this row disappear.
  const product = row.licence_product ?? null;
  if (product === "photographer" || product === "streaming") {
    return `Somebody with this address is already a member here, so this invitation can no longer let anybody in - it is only holding the seat. Set its licence to None to free the seat and leave the invitation alone, or cancel the invitation, which frees the seat too and marks this row Cancelled.`;
  }
  return "Somebody with this address is already a member here, so this invitation can no longer let anybody in. It holds no seat. Cancelling it marks this row Cancelled; it does not remove it.";
}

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
        const stranded = strandedInvitationNote(row, rows);
        if (stranded) notes.push(stranded);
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
    if (!isLiveInvitationStatus(row.member_status)) return `<span class="muted">Nothing to do</span>`;
    const token = escapeHtml(row.invitation_id);
    const cancel = `<button type="button" class="btn small quiet" data-act="cancel-invitation" data-token="${token}">Cancel</button>`;
    // A28: NO Re-send on a row that was never sent. There is no second copy of an
    // email nobody got, and the server refuses it in its own words -- offering the
    // button anyway would be the console inviting a refusal, which is exactly what
    // every other disabled control on this screen exists to avoid. The way to send
    // this one is the licence menu on the same row.
    if (isAwaitingSeatStatus(row.member_status)) return cancel;
    return `<button type="button" class="btn small quiet" data-act="resend-invitation" data-invitation="${token}">Re-send invite</button>
    ${cancel}`;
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
  // A28. Minted, and nothing emailed: the licence this invitation promises had no
  // seat. Its own word rather than a shade of "Invited", because the administrator
  // has something to do about it and the person has heard nothing.
  invited_awaiting_seat: "Invited, waiting for a seat",
  already_a_member: "Already a member",
  previously_removed: "Previously removed",
  already_invited: "Already invited",
  duplicate_in_request: "Repeated in your list",
  not_an_address: "Not an address",
  // A20 retired no_account_yet as a refusal; keep the label so a stale client
  // word still renders rather than blanking.
  no_account_yet: "No myClick account yet",
};

export function outcomeLabel(outcome) {
  if (outcome === null || outcome === undefined || outcome === "") return "No outcome recorded";
  return OUTCOME_LABELS[outcome] ?? String(outcome);
}

// A28 — THREE COUNTS, NOT TWO, BECAUSE THERE ARE NOW THREE THINGS THAT CAN HAPPEN TO
// A PASTED ADDRESS. Folding "invited and emailed" together with "invited and waiting
// for a seat" would be the console telling an administrator forty people were invited
// on a day when twenty-eight of them have heard nothing, and folding the waiting ones
// in with "skipped" would be worse still: their invitation exists and their Members
// row is there. So the headline says all three, in the founder's own framing of the
// shortfall - mint everything, send what has a seat, say plainly which is which.
export function renderInviteOutcomes(rows) {
  const list = rows ?? [];
  if (list.length === 0) return "";
  const invited = list.filter((r) => r.outcome === "invited").length;
  const waiting = list.filter((r) => r.outcome === "invited_awaiting_seat").length;
  const skipped = list.length - invited - waiting;
  const parts = [`${invited} invited`];
  if (waiting > 0) parts.push(`${waiting} minted but not emailed yet - no seat`);
  if (skipped > 0) parts.push(`${skipped} skipped`);
  const headline =
    waiting === 0 && skipped === 0
      ? `${invited} invited.`
      : `${parts.join(", ")}. Every address you pasted is below.`;

  const items = list
    .map((row) => {
      const link =
        row.invitation_id &&
        (row.outcome === "invited" ||
          row.outcome === "invited_awaiting_seat" ||
          row.outcome === "already_invited")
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
// The floor is the number of seats OUT OF THE POOL, not the number owned, and it is
// applied here rather than only in the markup so the figure on screen, the basket
// sentence and the payload sent to the database are the same three numbers. A seat
// assigned by a colleague between two presses raises the floor under a target that
// was legal when it was chosen; clamping up is what stops the console asking for
// something the database will refuse.
//
// OUT OF THE POOL IS ASSIGNED PLUS HELD (0117). A seat reserved for somebody invited
// who has not arrived is spent, so asking to own fewer seats than assigned + held is
// asking us to destroy a reservation an admin deliberately made.
//
// request_organisation_seat_change counts exactly the same two -- its floor is
// `not _seat_is_spare(assignee_id, held_for_invitation_id)` -- and raises below it.
// So a floor that counted only `assigned` would let this console send a request the
// database then refuses, and the whole point of clamping here is that it never does.
export function pendingTargets(pending, dash) {
  const p = pending ?? {};
  return {
    photographer: Math.max(
      num(p.photographer, num(dash?.photographer_seats_owned)),
      num(dash?.photographer_seats_assigned) + num(dash?.photographer_seats_held),
    ),
    streaming: Math.max(
      num(p.streaming, num(dash?.streaming_seats_owned)),
      num(dash?.streaming_seats_assigned) + num(dash?.streaming_seats_held),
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
//
// THE 200 GB IS SAID OF THE SEAT AND THE OVERFLOW OF THE PERSON (ADR-0055 section 2.3,
// corrected 2026-08-12). Two of these bodies used to read "Photographers still have
// their own 200 GB each", and a third "whoever runs past their own 200 GB first" --
// all three the pre-correction reading, in which the 200 GB belonged to every person
// who held a seat. It belongs to the SEAT, for a calendar month, however many accounts
// hold it. A second holder of a seat already spent this month has an allowance of
// nothing once their own signup trial has lapsed (measured), so "their own 200 GB" is
// false of that person while "each seat carries 200 GB a month" stays true of the
// school's inventory. The sentences now say the seat where they mean the seat and
// "their own Flow" where they mean whatever this person was actually granted --
// which is the same denominator the member row and the flow bar already print.
export function packStatement(dash, nowMs) {
  const balance = num(dash?.pack_settled_balance_gb);
  const available = num(dash?.pack_available_gb);
  const expires = dash?.pack_expires_at ?? null;
  const expired =
    expires && nowMs !== undefined && nowMs !== null && Date.parse(expires) < nowMs;

  if (!expires && balance <= 0) {
    return {
      headline: "No prepaid Flow pack",
      body: "Top one up below · each seat still carries its own 200 GB",
    };
  }
  if (expired) {
    return {
      headline: `Your prepaid pack ran out on ${asDate(expires)}`,
      body: `${gb(balance)} GB on the pack · no longer funding overflow · top up to restart`,
    };
  }
  if (available <= 0) {
    return {
      headline: "The shared pack is spent",
      body: `All ${gb(balance)} GB drawn · seats still carry 200 GB each`,
    };
  }
  return {
    headline: `${gb(available)} GB left in the shared pack`,
    // Quiet tool: one short control-line, not a pack essay.
    body: `Of ${gb(balance)} GB${
      expires ? ` · good until ${asDate(expires)}` : ""
    } · first past their own Flow draws first`,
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

// WHAT IS OUT OF THE POOL, IN TWO CLAUSES, BECAUSE IT IS TWO FACTS.
//
// A seat HANDED OUT belongs to somebody who is here. A seat HELD belongs to an
// invitation for somebody who is not. Both are equally gone from the pool -- that is
// the whole point of the reservation, and the stepper floor and the availability
// count both add them -- but calling a held seat "handed out" would describe a person
// who has not arrived, and get_organisation_dashboard keeps them as separate columns
// for exactly that reason (0116's lesson, applied by 0117).
//
// The second clause is OMITTED when nothing is held, and the first is left WORD FOR
// WORD as it was, so the ordinary Organisation with nobody mid-invitation reads
// exactly the sentence it always read rather than a reworded one.
function seatsOutLine(assigned, held, owned) {
  if (held <= 0) return `${assigned} of ${owned} handed out.`;
  const who = held === 1 ? "somebody who has" : "people who have";
  return `${assigned} of ${owned} handed out, and ${held} more held for ${who} not arrived yet.`;
}

function seatDelta(noun, from, to) {
  const diff = to - from;
  if (diff === 0) return null;
  const word = diff > 0 ? "more" : "fewer";
  const n = Math.abs(diff);
  return `${n} ${word} ${noun}${n === 1 ? "" : "s"}: ${from} becomes ${to}`;
}

// THE HEADLINE FLOW LINE COUNTS CROSSINGS, NOT 200 GB (ADR-0055 section 2.3,
// corrected 2026-08-12). photographers_over_bundle is `count(*) where
// overflow_started_at is not null` -- how many photographers are past THE ALLOWANCE
// THEIR OWN ROW RECORDED. That number is right and is not changed here; the sentence
// wrapped around it was not. It read "past their own 200 GB", which is the
// pre-correction reading in which every holder of a seat had 200 GB of their own.
//
// MEASURED ON A FROM-ZERO DATABASE: one seat, holder one publishes 10 GB inside its
// 200, the seat moves to holder two whose signup trial has lapsed, and holder two
// publishes ONE BYTE. Their own Flow for the month is 0.00 GB -- the seat's 200 GB
// went to holder one and is not re-funded -- so one byte crosses it,
// overflow_started_at is stamped, and the dashboard counted them. The screen then told
// an administrator that somebody was "past their own 200 GB" who had published a
// single byte. "Their own Flow" is true of a 200 GB row and of a 0 GB one, and it is
// the same denominator renderFlowBar and the member row already print, so the
// headline and the table can no longer describe different quantities.
//
// AND IT DOES NOT SAY "ALLOWANCE", DELIBERATELY. dashboard.test.mjs asserts that the
// word appears NOWHERE in this render, because an organisation-wide allowance is the
// pooled reading ADR-0055 section 2.3's amendment reverses and a denominator is how it
// would come back. The guard is blunt on purpose and cannot tell a per-photographer
// "allowance" from a pooled one, so this copy stays inside the console's existing
// vocabulary -- Flow, seats, pack -- rather than narrowing the guard to admit a
// fourth noun.
// A23 OVERVIEW (quiet lock): three cards. Metrics only — no fourth stats band.
// Licenses: used / available (assigned+held / owned). Never spare, never "remaining".
// Flow: GB used / pack GB (settled − available) / settled.
// Members card: Members (in + invited), Admins, Awaiting — not "People".
export function renderOverviewCards(dash, memberRows = null) {
  const photoOwned = num(dash?.photographer_seats_owned);
  const photoUsed =
    num(dash?.photographer_seats_assigned) + num(dash?.photographer_seats_held);
  const streamOwned = num(dash?.streaming_seats_owned);
  const streamUsed =
    num(dash?.streaming_seats_assigned) + num(dash?.streaming_seats_held);
  const packGb = num(dash?.pack_settled_balance_gb);
  const packAvailable = num(dash?.pack_available_gb);
  const flowUsed = Math.max(0, packGb - packAvailable);
  const members = num(dash?.member_count) + num(dash?.invited_count);
  const awaiting = num(dash?.invited_count);
  const rows = memberRows ?? [];
  const admins = rows.filter(
    (r) => r.role === "admin" && (r.member_status === "active" || r.member_status == null),
  ).length;

  return `<div class="nav-cards">
      <button class="nav-card" type="button" data-act="open-room" data-room="licenses">
        <strong>Licenses</strong>
        <ul class="metrics">
          <li><span class="label">Photographer</span><span class="value">${escapeHtml(photoUsed)} / ${escapeHtml(photoOwned)}</span></li>
          <li><span class="label">Streaming</span><span class="value">${escapeHtml(streamUsed)} / ${escapeHtml(streamOwned)}</span></li>
          <li><span class="label">Flow</span><span class="value">${escapeHtml(gb(flowUsed))} / ${escapeHtml(gb(packGb))} GB</span></li>
        </ul>
      </button>
      <button class="nav-card" type="button" data-act="open-room" data-room="members">
        <strong>Members</strong>
        <ul class="metrics">
          <li><span class="label">Members</span><span class="value">${escapeHtml(members)}</span></li>
          <li><span class="label">Admins</span><span class="value">${escapeHtml(admins)}</span></li>
          <li><span class="label">Awaiting</span><span class="value">${escapeHtml(awaiting)}</span></li>
        </ul>
      </button>
      <button class="nav-card" type="button" data-act="open-room" data-room="audit">
        <strong>Audit log</strong>
        <ul class="metrics">
          <li><span class="label">Last change</span><span class="value">Open</span></li>
        </ul>
      </button>
    </div>`;
}

// Quiet breadcrumb. Overview: "Org · N members · M seats". Room: "Org / Room"
// with Org linking back. No "Back to dashboard".
export function renderOrgCrumb({ orgName, room, memberCount, seatCount }) {
  const name = escapeHtml(orgName ?? "");
  if (!room || room === "overview") {
    const meta = [];
    if (memberCount != null && memberCount !== "") meta.push(`${escapeHtml(memberCount)} members`);
    if (seatCount != null && seatCount !== "") meta.push(`${escapeHtml(seatCount)} seats`);
    const metaHtml = meta.length
      ? `<span class="meta">· ${meta.join(" · ")}</span>`
      : "";
    return `<span class="here">${name}</span>${metaHtml}`;
  }
  const roomLabel =
    room === "licenses" ? "Licenses" : room === "members" ? "Members" : room === "audit" ? "Audit log" : String(room);
  return `<button type="button" class="crumb-link" data-act="back-overview">${name}</button><span class="sep">/</span><span class="here">${escapeHtml(roomLabel)}</span>`;
}

// A23 LICENSES ROOM. Was the page-opening dashboard: seat steppers, pack, basket,
// outstanding request, and the org-delivered meter. Member count lives on the
// Members card, not here.
export function renderDashboard(dash, pending, options = {}) {
  const { nowMs = null } = options;
  const targets = pendingTargets(pending, dash);
  const pack = packStatement(dash, nowMs);

  const overBundle = num(dash?.photographers_over_bundle);
  const paused = num(dash?.photographers_paused);
  const photographerLine =
    overBundle === 0
      ? "Every photographer is inside their own Flow."
      : `${overBundle} ${
          overBundle === 1 ? "photographer is" : "photographers are"
        } past their own Flow and drawing on the shared pack${
          paused > 0
            ? `, and ${paused} ${paused === 1 ? "has" : "have"} been paused. A paused photographer stops publishing; their colleagues do not.`
            : "."
        }`;

  const photographerOwned = num(dash?.photographer_seats_owned);
  const photographerAssigned = num(dash?.photographer_seats_assigned);
  const photographerHeld = num(dash?.photographer_seats_held);
  const streamingOwned = num(dash?.streaming_seats_owned);
  const streamingAssigned = num(dash?.streaming_seats_assigned);
  const streamingHeld = num(dash?.streaming_seats_held);

  // Quiet card metas — one short line on the control, not room essays.
  const photoMeta =
    photographerHeld > 0
      ? `${photographerAssigned} of ${photographerOwned} handed out · ${photographerHeld} held · 200 GB each`
      : `${photographerAssigned} of ${photographerOwned} handed out · 200 GB each`;
  const streamMeta =
    streamingHeld > 0
      ? `${streamingAssigned} of ${streamingOwned} handed out · ${streamingHeld} held · receive only`
      : `${streamingAssigned} of ${streamingOwned} handed out · receive only`;
  const packMeta =
    num(dash?.pack_available_gb) > 0
      ? "Top-up only · unused rolls over"
      : "Top-up only";

  const cards = `<div class="cards">
      <div class="card">
        <strong>Photographer</strong>
        <p class="meta">${escapeHtml(photoMeta)}</p>
        ${stepper("photographer", targets.photographer, {
          canDecrease: targets.photographer > photographerAssigned + photographerHeld,
          decreaseLabel: "One fewer photographer seat",
          increaseLabel: "One more photographer seat",
        })}
      </div>
      <div class="card">
        <strong>Streaming</strong>
        <p class="meta">${escapeHtml(streamMeta)}</p>
        ${stepper("streaming", targets.streaming, {
          canDecrease: targets.streaming > streamingAssigned + streamingHeld,
          decreaseLabel: "One fewer streaming seat",
          increaseLabel: "One more streaming seat",
        })}
      </div>
      <div class="card">
        <strong>Flow pack</strong>
        <p class="meta">${escapeHtml(packMeta)}</p>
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
          <p class="note">Adjust the steppers, then send. Nothing is charged until we settle with you.</p>
          <div class="actions">
            <button type="button" class="btn" data-act="request-seats" disabled>Request these changes</button>
          </div>
        </div>`
      : `<div class="basket">
          <strong>You are asking for</strong>
          <ul>${lines.map((l) => `<li>${escapeHtml(l)}</li>`).join("")}</ul>
          <p class="note">Nothing is charged until we settle with you.</p>
          <div class="actions">
            <button type="button" class="btn" data-act="request-seats">Request these changes</button>
            <button type="button" class="btn quiet small" data-act="clear-basket">Start again</button>
          </div>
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

  return `<div class="dash pack-strip">
      <div class="stat hero">
        <div class="big">${escapeHtml(pack.headline)}</div>
        <p>${escapeHtml(pack.body)}</p>
      </div>
      <div class="stat">
        <div class="big">${escapeHtml(gb(dash?.org_consumed_gb))} GB delivered</div>
        <!-- DELIVERED, NOT PUBLISHED (ADR-0042 §2.3). A23: Licenses room only. -->
        <p>This period · one photo to ten people is ten deliveries</p>
      </div>
    </div>
    <p class="status-line">${escapeHtml(photographerLine)}</p>
    ${cards}
    ${outstanding}
    ${basket}`;
}

// A24 AUDIT LOG ROOM. Monetary-impact rows only; invoice empty until billing.
const AUDIT_ACTION_LABELS = {
  "organisation.members_invited": "Invited members",
  "organisation.licence_set": "Changed a licence",
  "organisation.seat_reserved": "Held a seat for an invitation",
  "organisation.seat_reservation_released": "Released a held seat",
  "organisation.seat_change_requested": "Basket request",
  "organisation.seat_change_withdrawn": "Withdrew a basket request",
  "organisation.seat_change_fulfilled": "Basket request settled",
  "organisation.role_set": "Changed a role",
  "organisation.member_removed": "Removed a member",
  "organisation.member_reinstated": "Reinstated a member",
  "organisation.invitation_revoked": "Cancelled an invitation",
};

export function auditActionLabel(action) {
  if (action === null || action === undefined || action === "") return "No action recorded";
  return AUDIT_ACTION_LABELS[action] ?? String(action);
}

export function renderAuditDetail(detail) {
  if (!detail || typeof detail !== "object") return "";
  const parts = [];
  for (const [key, value] of Object.entries(detail)) {
    if (value === null || value === undefined || value === "") continue;
    parts.push(`${key}: ${value}`);
  }
  return parts.join("; ");
}

export function renderAuditRows(rows, viewerAccountId, memberRows) {
  return (rows ?? [])
    .map((row) => {
      const when = escapeHtml(String(row.created_at ?? "").replace("T", " ").slice(0, 19));
      const who = escapeHtml(accountLabel(row.actor_id, viewerAccountId, memberRows) ?? "Unknown");
      const what = escapeHtml(auditActionLabel(row.action));
      const detail = escapeHtml(renderAuditDetail(row.detail));
      const invoice = escapeHtml(row.invoice_number || "—");
      return `<tr><td class="when">${when}</td><td>${who}</td><td>${what}</td><td class="muted">${detail}</td><td class="when">${invoice}</td></tr>`;
    })
    .join("");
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
