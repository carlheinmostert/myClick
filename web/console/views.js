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

// WHAT A PLAIN MEMBER READS IN THE LICENCE COLUMN (A45, widened to invitations in A46).
//
// It used to be productLabel alone, which printed the bare word "None" over a member
// the Organisation funds nothing for -- the exact blank this whole item exists to
// remove, and worse without a control: an admin at least has three marks to read,
// while a plain member had one word conflating "nobody has decided" with "they are on
// their own". So the floor's own words go here too.
//
// AND THE SAME PREDICATE DECIDES IT, WHICH IS WHY AN INVITATION ROW MOVED WITH THE
// CONTROL. A45 left this cell reading "None" over a live invitation, for the reason it
// withheld the button: the member sentence is a claim about somebody who has arrived.
// A46 gave the invitation its own sentence instead of no sentence, so the read-only
// cell reads it too -- "No seat held" over a live invitation the Organisation is
// holding nothing for.
//
// A DEAD INVITATION AND A RESIDUE ROW STILL READ "None". Neither can take a seat at
// all, so neither has anything positive to say, and licenceFloorApplies is where that
// is settled once.
export function readOnlyLicenceLabel(row) {
  const product = row.licence_product ?? null;
  if (product !== null) return productLabel(product);
  return licenceFloorApplies(row) ? licenceFloorLabel(row) : productLabel(null);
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

// MONEY, RENDERED AND NEVER WORKED OUT. Every figure this formats arrived from
// get_organisation_billing, quote_organisation_seat_order or
// list_organisation_seat_orders already rounded to two decimals by a server that
// rounds in a CHAIN -- each line derived from the rounded line above it, so the
// printed column adds up when a bursar adds it with a pen. Nothing in this file
// multiplies a unit price by a seat count, and that is the rule the whole money
// half of this page is built on: a browser doing the same arithmetic in parallel
// gets each line individually right and the total out by a cent at some discounts,
// and the page would then quote one figure while the order recorded another.
//
// A figure that is not a number renders as an em dash rather than as "RNaN". A
// missing number is a read that failed, and the notice above the region is what
// says so; a fabricated zero on a money line would be a lie with a currency symbol
// in front of it.
const MONEY_UNKNOWN = "—";
export function rands(value) {
  // null, undefined and "" are ABSENCE and must not become zero. Number(null) is 0,
  // so a bare Number() here would print "R0.00" for a column the server did not send
  // -- a confident figure over a read that failed, which is the one failure mode this
  // page cannot afford.
  if (value === null || value === undefined || value === "") return MONEY_UNKNOWN;
  const n = Number(value);
  if (!Number.isFinite(n)) return MONEY_UNKNOWN;
  const sign = n < 0 ? "-" : "";
  const [whole, cents] = Math.abs(n).toFixed(2).split(".");
  // A PLAIN SPACE between thousands, which is the South African convention and the
  // one the school's own invoices use -- a comma would read as a decimal point to
  // half the country. It is an ASCII space and not U+2009: a typographically nicer
  // thin space is an invisible non-ASCII character in every grep, every test and
  // every copy-paste into a spreadsheet, which is a poor trade for a hairline.
  const grouped = whole.replace(/\B(?=(\d{3})+(?!\d))/g, " ");
  return `${sign}R${grouped}.${cents}`;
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

// A30 — WHAT A SWEPT INVITATION ROW SAYS WHERE ITS ADDRESS USED TO BE.
//
// Two strings, deliberately, and neither is the other's abbreviation. The Member cell
// holds ONE line and is scanned down a column, so it says the shortest true thing.
// The note has room for the reason, and the reason is the whole point: this is a
// retention promise being kept, not a row that lost its data.
//
// "No address on the invitation" WOULD HAVE BEEN A LIE. That sentence already exists on
// this table for a cohort link, which genuinely never named anybody -- and a swept row
// is the opposite: it named somebody, and we let the name go on purpose. Printing the
// same words for both would tell an administrator their invitation was never addressed.
export const ADDRESS_FORGOTTEN_LABEL = "Address removed";
export const ADDRESS_FORGOTTEN_NOTE =
  "Address removed 30 days after this invitation ended - we do not keep the addresses of dead invitations";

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
//
// A30 ADDS 'address_forgotten', WHICH IS AN INVITATION-ROW WORD. The retention sweep
// nulls an invitation's addressee_email thirty days after it was cancelled or expired,
// so that row's address really is gone -- which, unaddressed, is exactly the blank cell
// this comment forbids. An invitation row does not reach contactNote (memberNotes
// returns early for it), so the two places it is actually rendered are the Member cell
// and the invitation's own note; the entry is here as well because this table is the
// rendering of a CLOSED server-side vocabulary and a word missing from it would fall
// through to the verbatim branch and print an identifier at somebody.
const CONTACT_STATUS_NOTES = {
  none_recorded: "No address on record",
  account_closed: "This account has been closed",
  address_forgotten: ADDRESS_FORGOTTEN_NOTE,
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
//
// ONE ROW OF TEXT PER LICENCE. Every row is the same height and that height is one
// line, because an administrator reads this table by scanning a column, and a table
// whose rows are four, six and nine lines tall cannot be scanned at all. Everything
// this table used to print UNDER an address -- four notes, a Flow sentence, a
// held-seat sentence and the whole invitation URL -- now lives in a hint, a short
// word in Status, or a control's own label.
//
// AND NOTHING IS TRUNCATED THAT IDENTIFIES A PERSON. There are no display names in
// this console: accountLabel falls back address, then raw id, so the ADDRESS IS THE
// PERSON, and "marketing.departmen..." collides with "marketing.director...". The
// room for it was found by shortening the status vocabulary and widening the page,
// not by clipping the one column that says who somebody is.
// ---------------------------------------------------------------------------

// A SMALL ROUND "i" THAT OPENS A SHORT EXPLANATION, and the only place a sentence
// this table used to print is allowed to live.
//
// IT IS NOT CALLED .hint. console.css already ships a .hint -- the muted paragraph
// under the sign-in form -- and reusing the name would silently restyle a screen
// this change is not about.
//
// IT ANSWERS TO TAP AS WELL AS HOVER. aria-expanded is toggled by main.js and the
// stylesheet opens the body on either, so a phone is not locked out of every
// explanation on the page.
//
// IT MAY NEVER HOLD THE ONLY NOTICE THAT SOMETHING IS WRONG (founder rule,
// 2026-08-14). A fault gets a WORD in the Status column and its explanation in
// here. A hint carrying the fault alone would leave a broken row looking exactly
// like a healthy one -- one small mark among eleven -- and an administrator
// scanning for a person would never see it.
//
// EVERY LINE IS ESCAPED HERE rather than at the call sites, because these lines
// carry addresses an administrator typed and dates the database returned.
export function tip(lines, label) {
  const items = (Array.isArray(lines) ? lines : [lines]).filter(Boolean);
  if (items.length === 0) return "";
  const body = items.map((line) => `<span class="tip-line">${escapeHtml(line)}</span>`).join("");
  return `<span class="tip"><button type="button" class="tip-mark" data-tip aria-expanded="false" aria-label="${escapeHtml(
    label,
  )}">i</button><span class="tip-body" role="tooltip">${body}</span></span>`;
}

// ---------------------------------------------------------------------------
// The glyphs
// ---------------------------------------------------------------------------

// THE TWO MARKS COME FROM THE BEAN HANDLES (A35), which is the whole reason they
// are these two drawings and not two icons chosen for a web page. A myClick handle's
// top lobe wears its DESTINATION's glyph -- `PeanutHandle.Destination` in
// ios/MyClick/RingNavShell.swift -- and the two seats this console sells are exactly
// two of those destinations. So a Photographer seat wears the camera destination's
// mark and a Streaming seat wears the stream destination's, and somebody who has used
// the app recognises both without being told.
//
// PORTED FROM THE APP, NOT REDRAWN BY EYE. The constants below are
// StreamMatrixGlyph's own canvas: three dot-columns at 1/22, 8/22 and 15/22 of the
// width, twelve cells each, and a repeating opacity cadence of 0.25 / 0.9 / 0.55 on a
// 22x38 box, falling 58 units every 2.6s with staggered delays.
const STREAM_PERIOD = 2.6;
const STREAM_DELAYS = [0.2, 0.65, 1.0];
const STREAM_COLUMNS = [1 / 22, 8 / 22, 15 / 22];
const STREAM_CELLS = 12;

// STREAMING IS StreamMatrixGlyph, and it is a Canvas in the app rather than an SF
// Symbol -- which is exactly why `Destination.symbol` returns nil for `.stream`
// (#F11). There is no symbol to ship, so the rain is drawn here as SVG circles.
//
// IT IS DRAWN AS THREE RIGID COLUMNS, EACH IN ITS OWN <g>, and that is not a
// stylistic choice. The app's law is `y = startY + progress·travel + cell·step` --
// every cell of a column moves by the same amount, so the column translates as one
// body and rain.js writes THREE transforms per glyph per frame rather than
// thirty-six `cy` attributes. A school with forty members is 120 attribute writes a
// frame, not 1440.
//
// THE MARKUP IS THE STILL FRAME AT t = 0, which is the exact frame the app draws when
// a handle's `active` flag is false (#F11b). So a console with no clock -- reduced
// motion, no requestAnimationFrame, a server-rendered snapshot -- shows precisely what
// the app shows when its own clock is torn down, rather than a second drawing of the
// same idea. rain.js starts from here and never has to reach a "first" frame.
//
// EVERY CELL IS EMITTED, including the ones sitting outside the box at t = 0. They
// used to be dropped, which was right for a still mark and is wrong for a moving one:
// a column that only carries its visible cells has nothing to bring down from above.
// The outermost <svg> clips (UA `overflow: hidden`, pinned in console.css), so the
// still frame is pixel-identical to the one that dropped them.
export function streamGlyph(px) {
  const w = px * (22 / 38);
  const h = px;
  const dot = Math.max((1.5 * px) / 38, w * (3 / 22));
  const gap = h * (3 / 38);
  const step = dot + gap;
  const startY = -h * (42 / 38);
  const travel = h * (58 / 38);
  // data-start and data-travel carry the geometry to rain.js, so the clock does not
  // re-derive a size the renderer already knows and the two cannot drift apart.
  let out = `<svg class="glyph" data-rain data-start="${startY.toFixed(
    2,
  )}" data-travel="${travel.toFixed(2)}" width="${w.toFixed(1)}" height="${h}" viewBox="0 0 ${w.toFixed(
    2,
  )} ${h}" aria-hidden="true">`;
  for (let c = 0; c < 3; c += 1) {
    /* now = 0, which is the still frame the app itself draws. */
    const cycles = STREAM_DELAYS[c] / STREAM_PERIOD;
    const progress = cycles - Math.floor(cycles);
    const colY = startY + progress * travel;
    const x = w * STREAM_COLUMNS[c];
    out += `<g data-col="${c}" transform="translate(0 ${colY.toFixed(2)})">`;
    for (let cell = 0; cell < STREAM_CELLS; cell += 1) {
      const ordinal = cell + 1;
      const opacity = ordinal % 3 === 0 ? 0.55 : ordinal % 2 === 0 ? 0.9 : 0.25;
      out += `<circle cx="${(x + dot / 2).toFixed(2)}" cy="${(cell * step + dot / 2).toFixed(
        2,
      )}" r="${(dot / 2).toFixed(2)}" fill="currentColor" opacity="${opacity}"/>`;
    }
    out += `</g>`;
  }
  return `${out}</svg>`;
}

// PHOTOGRAPHER IS THE IRIS SHUTTER, WHICH IS THE MARK THE CAMERA DESTINATION WEARS IN
// THE APP -- the same six blades on the same pivots, breathing on the same 3s loop.
// The static SF Symbol `camera` this column used to carry is DELETED rather than left
// beside it, the way `viewfinder` was deleted when the camera replaced it: a mark
// nobody can pick is a mark nobody picks by mistake.
//
// NOT REDRAWN BY EYE. Every number below is lifted verbatim from the canonical asset,
// docs/design/iris-shutter/iris-shutter-22x38.svg on main, which is commented and is
// the source of truth: the blade path, the pivot at (9.6, 0), the six pins one per 60
// degrees, and the mechanism drawn 2.6x larger than the frame and turned 30 degrees so
// every pin lies outside it and the blades enter from the edges.
//
// FLATTENED TO MONOCHROME currentColor, AND THE POLARITY COMES FROM THE APP. The
// canonical asset is a full-colour drawing -- a white radial flood behind dark gradient
// blades, with grey bevels on every cutting edge -- and it cannot live in this column:
// the held state fills the button and sets `color: var(--bg)`, so a mark carrying its
// own colours would sit unchanged on an inverted button while the rain beside it
// flipped.
//
// WHICH LEAVES THE QUESTION OF WHAT THE INK IS, and CameraFocusGlyph has already
// answered it. Filling the blades solid and letting the aperture be a hole is the
// obvious flattening and it is WRONG: the blades cover everything the aperture does not,
// so at this size the mark becomes a near-solid tile with a dot in it -- drawn, looked
// at, and rejected. The app makes the blade bodies almost invisible (white at 0.03
// rising to 0.14 across the radial) and keeps only "the iris edge detail crisp", so what
// the eye actually reads is six cutting edges converging on an opening. That is the
// drawing, and it is what is ported here: a whisper of fill, and the two edges at full
// strength.
//
// THE EDGE FADES ARE DROPPED AND THE FILL RAMP IS FLATTENED, both for the same reason.
// The canonical fades each bevel toward its tip as it slides under its neighbour, over a
// stroke 0.16 mechanism units wide -- which at this size is 0.24 CSS pixels. A gradient
// along a sub-pixel stroke is not a fade, it is a lighter stroke, and a `currentColor`
// gradient stop is the one construction that would stop the mark inverting cleanly.
// Uniform strokes at the canonical width, and one fill-opacity.
//
// THE FRAME HAIRLINE GOES TOO. The app draws one because its glyph floats on frosted
// glass with nothing bounding it; here the button's own 1px border is that boundary, and
// a second rectangle inside it is a box drawn around a box.
//
// THE SEVENTH BLADE STAYS, AND THE MEASUREMENT IS WHY. The canonical carries a
// wedge-clipped repaint of blade 0, opacity-animated, restoring the blade overlap near
// the open pose that 2-D stacking cannot close -- real irises flex in 3-D and this one
// cannot. It was dropped from an earlier draft of this glyph on the reasoning that flat
// opaque blades tile to the same union whatever order they stack in, which is true and
// was measured true: with an opaque fill, no pixel's coverage changed and the layer was
// dead weight.
//
// That reasoning died with the opaque fill. Re-measured against the drawing that
// actually ships -- translucent bodies, so overlaps ACCUMULATE -- at 30px, 3x device
// pixel ratio, twenty points across the cycle: 5.62% of pixels differ, 2743 of them by
// more than 16/255, worst channel delta 51/255. That is a visible wedge across the open
// half of the loop, not a rounding artefact. The app draws this layer too, for the same
// reason and on the same clip. It costs a seventh of the fill work and it is earning it.
//
// THE MECHANISM IS NUDGED 1.8pt LEFT, WHICH THE CANONICAL SVG DOES NOT DO AND THE APP
// DOES. `CameraFocusGlyph.mechanismCenterOffsetX` is -1.8/22 for a reason that applies
// here word for word: at the rest pose the aperture sits about 1.8pt right of optical
// centre, so a mechanism centred in the slot draws an opening that is not. In a 34x30
// button with the mark centred, an off-centre aperture reads as a mark hung crooked.
// Same slot, same pose, same correction -- this follows the app rather than the asset,
// because the app is the mark the founder pointed at.
//
// THE MARKUP IS THE STILL FRAME AT t = 0, exactly as streamGlyph's is: the blades sit
// at -25.5 degrees of swing, which is the open pose and the frame the loop holds
// through. Reduced motion, no requestAnimationFrame, a server-rendered snapshot -- all
// of them show the mark the app draws with its clock torn down, and rain.js starts from
// here rather than having to reach a first frame.
//
// data-pivot CARRIES THE ONE NUMBER THE CLOCK NEEDS, for data-start / data-travel's
// reason: the swing is the clock's business and the mechanism is the drawing's, and the
// two files are joined by what the markup says rather than by an import that would make
// the renderer depend on the animation.
const IRIS_BLADE =
  "M8.38 -2.89 A6.8 6.8 0 0 1 -2.4 -2.42 Q-1.87 4.74 2.74 10.24 A10.6 10.6 0 0 0 10.08 -3.28 Q9.4 -3.6 8.38 -2.89 Z";
const IRIS_CUTTING_EDGE = "M8.38 -2.89 A6.8 6.8 0 0 1 -2.4 -2.42";
const IRIS_LEADING_EDGE = "M-2.4 -2.42 Q-1.87 4.74 2.74 10.24";
const IRIS_PIVOT = 9.6;
const IRIS_OPEN_SWING = -25.5;
// The app's blade bodies run 0.03 to 0.14 across their radial. One number standing in
// for that ramp, at the top of it: below this the blades stop reading as bodies at all
// and the mark becomes six loose arcs.
const IRIS_BLADE_FILL = 0.14;
// Verbatim from the canonical, and in MECHANISM units -- it is inside the scale(2.6),
// so the stroke thins with the mark exactly as the asset's does.
const IRIS_EDGE_WIDTH = 0.16;
// CameraFocusGlyph.mechanismCenterOffsetX, in the 22-wide frame's own units.
const IRIS_CENTRE_X = 11 - 1.8;
// The wedge the seam repaint is clipped to, verbatim from the canonical.
const IRIS_SEAM_CLIP = "M0 0 L12.98 -5.25 A14 14 0 0 1 10.72 9 Z";

// A DOM id IS A DOCUMENT-WIDE NAME, and this mark carries one into a table that draws
// forty of them. The `<use>` in each blade resolves against the whole document, so two
// rows sharing an id would have one row's blades quietly referencing the other row's
// defs -- and the key it is built from is a database id, which is neither guaranteed to
// be a legal id nor safe to interpolate raw.
//
// So the key is REDUCED to the characters an id may hold and a hash of the original is
// appended. The reduction keeps the id readable in devtools; the hash is what keeps two
// keys that differ only in the characters the reduction strips from colliding, and what
// makes the output safe whatever the server sent.
function irisId(key) {
  const raw = String(key ?? "");
  const safe = raw.replace(/[^A-Za-z0-9_-]/g, "").slice(0, 32);
  let hash = 5381;
  for (let i = 0; i < raw.length; i += 1) hash = ((hash * 33) ^ raw.charCodeAt(i)) >>> 0;
  return `iris-${safe}-${hash.toString(36)}`;
}

// `px` is the HEIGHT, and the width follows the canonical 22:38 frame -- the same
// contract streamGlyph has, so the two marks are optically the same size in the pair
// and neither has to be nudged against the other.
export function irisGlyph(px, key) {
  const id = irisId(key);
  const w = px * (22 / 38);
  const swung = (blade) =>
    `<g data-blade="${blade}" transform="rotate(${IRIS_OPEN_SWING} ${IRIS_PIVOT} 0)">` +
    `<use href="#${id}-blade"/></g>`;
  let blades = "";
  for (let blade = 0; blade < 6; blade += 1) {
    blades += `<g transform="rotate(${blade * 60})">${swung(blade)}</g>`;
  }
  // The seam repaint, last so it lands over blade 5's tip. It sits at blade 0's pin
  // rather than on a rotated one -- that is the single overlap 2-D stacking cannot
  // close -- and it fades out as the iris shuts, on its own keyTimes, which rain.js
  // writes. data-seam is how the clock finds it.
  blades += `<g clip-path="url(#${id}-seam)" data-seam opacity="1">${swung(6)}</g>`;
  return (
    `<svg class="glyph" data-iris data-pivot="${IRIS_PIVOT}" width="${w.toFixed(
      1,
    )}" height="${px}" viewBox="0 0 22 38" aria-hidden="true">` +
    `<defs><g id="${id}-blade">` +
    `<path d="${IRIS_BLADE}" fill="currentColor" fill-opacity="${IRIS_BLADE_FILL}"/>` +
    `<path d="${IRIS_CUTTING_EDGE}" fill="none" stroke="currentColor" stroke-width="${IRIS_EDGE_WIDTH}" stroke-linecap="round"/>` +
    `<path d="${IRIS_LEADING_EDGE}" fill="none" stroke="currentColor" stroke-width="${IRIS_EDGE_WIDTH}" stroke-linecap="round"/>` +
    `</g><clipPath id="${id}-seam"><path d="${IRIS_SEAM_CLIP}"/></clipPath></defs>` +
    `<g transform="translate(${IRIS_CENTRE_X} 19) rotate(30) scale(2.6)">${blades}</g>` +
    `</svg>`
  );
}

// THE FLOOR'S MARK (A45, redrawn in A46), and the only one of the three that does not
// draw a product -- because at this rung there is no product. The other two rungs draw
// what the Organisation is paying for; this one has to draw where the person gets it
// instead, which is the App Store.
//
// IT WAS A PERSON AND IT IS NOW A DOWNLOAD ARROW: a shaft, a chevron head, and a tray
// under it. A45 drew the head and shoulders of somebody standing alone, reading the
// rung as "they are here on their own". Founder rejection, 2026-08-19. A bust says
// SOLITUDE, and solitude is not the fact -- the fact is that the licence comes from
// somewhere else and they fetch it themselves. An arrow into a tray says what an App
// STORE DOES rather than what it is called, which is the one drawing that survives
// having no words next to it.
//
// APPLE'S OWN MARK WAS CONSIDERED AND IS RULED OUT ON THREE SEPARATE GROUNDS, written
// down so this is not reopened:
//
//   1. IT IS A BADGE WITH TEXT, NOT AN ICON. Apple ships "Download on the App Store"
//      as a lockup with a minimum size measured in tens of points wide. This control
//      is a 34x30 button in a width-pinned column. The badge cannot be drawn here at
//      any size that is still the badge.
//   2. IT IS A COLOUR MARK IN A MONOCHROME CONSOLE. Every mark on this page is
//      currentColor and inverts with its button. A brand mark recoloured to fit is no
//      longer the brand mark, and one left in colour breaks the page.
//   3. IT IS LICENSED FOR LINKING, NOT FOR MEANING. Apple's guidelines grant the badge
//      to point at YOUR app on the store. This button points at nothing; it states
//      what the Organisation is funding. Using the badge as a semantic icon is outside
//      the grant, and this is the surface where borrowing somebody's artwork would be
//      read as an endorsement of a school's billing.
//
// SO THE APP STORE IS IN THE WORDS AND THE MECHANISM IS IN THE MARK. The button is a
// DECLARATION of what the Organisation is doing, never an INDICATOR that anybody has
// bought anything -- this console cannot see a member's App Store account and must
// never look as though it can. A downloaded-from-somewhere-else arrow claims no
// purchase; a receipt-shaped mark would.
//
// SAME FRAME AND SAME INK AS THE OTHER TWO. `px` is the HEIGHT and the width follows
// the canonical 22:38 frame, exactly as streamGlyph and irisGlyph do, so all three
// marks are optically one size in the group and none has to be nudged against the
// others. Everything is `currentColor` at full strength, so the mark inverts with the
// button when `aria-pressed="true"` fills it and sets `color: var(--bg)`.
//
// STROKED RATHER THAN FILLED, and the attributes sit on a `<g>` exactly as strokeIcon
// does it -- one wrapper the three paths inherit from, rather than the same five
// attributes written out three times. currentColor is on the stroke now instead of the
// fill, so the inversion above still holds.
//
// BOTH STRUCTURAL PROPERTIES OF THE OLD MARK SURVIVE, AND THEY ARE THE REASON THE
// REDRAW IS THREE LINES RATHER THAN A DISCUSSION:
//
//   NO DEFS AND NO PER-INSTANCE id. irisGlyph has to mint one because its blade is
//   drawn once and `<use>`d seven times, and a `<use>` resolves against the WHOLE
//   DOCUMENT -- forty rows sharing one name would have thirty-nine of them referencing
//   the first row's path. This mark is three open paths and references nothing, so it
//   carries no document-wide name to collide on and needs no key. An arrow satisfies
//   that by being an arrow; it was not arranged.
//
//   NO `<circle>`, STILL DELIBERATELY. The rain owns every `<circle>` in this cell,
//   which is what makes "36 dots and nothing else" a testable invariant. The bust had
//   to draw its head as a path to avoid costing the suite that; a shaft, a chevron and
//   a tray have no round part to be tempted by.
//
// IT IS STILL BUILT TO BE SWAPPED. The geometry is three named constants and the
// drawing is five lines -- if a later eye reads something else more clearly at 34x30,
// this is the whole of what changes.
const DOWNLOAD_SHAFT = "M11 7 V23";
const DOWNLOAD_HEAD = "M5 17 L11 23 L17 17";
const DOWNLOAD_TRAY = "M4 27 V32 H18 V27";

export function downloadGlyph(px) {
  const w = px * (22 / 38);
  return (
    `<svg class="glyph" data-download width="${w.toFixed(1)}" height="${px}" viewBox="0 0 22 38" aria-hidden="true">` +
    `<g fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round">` +
    `<path d="${DOWNLOAD_SHAFT}"/>` +
    `<path d="${DOWNLOAD_HEAD}"/>` +
    `<path d="${DOWNLOAD_TRAY}"/>` +
    `</g>` +
    `</svg>`
  );
}

// THE CHANGE COLUMN'S MARKS. Line drawings on a 22x20 box, monochrome, inheriting
// the button's colour so hover and focus move them with everything else.
//
// THE ROLE BUTTON IS ONE CONTROL WHOSE MEANING INVERTS PER ROW, and that is the
// hard one to draw. It is not two acts: it is one axis -- Member below, Seat Admin
// above -- so the PERSON stays put and only the arrow flips. Two unrelated icons
// would make one row's button look like a different control from the next row's,
// which is exactly what an admin scanning a column must not have to re-read. The
// words are still said: aria-label and the hint both carry "Make a Seat Admin" or
// "Make a Member" verbatim.
const ICON_PERSON = `<circle cx="8" cy="6.5" r="3.2"/><path d="M2.5 17c0-3 2.5-4.6 5.5-4.6 1 0 1.9.2 2.7.5"/>`;
const ICONS = {
  promote: `${ICON_PERSON}<path d="M16 17.5V9.5"/><path d="M13 12.5l3-3 3 3"/>`,
  demote: `${ICON_PERSON}<path d="M16 9.5v8"/><path d="M13 14.5l3 3 3-3"/>`,
  remove: `${ICON_PERSON}<path d="M13 13.5h6"/>`,
  cancel: `<path d="M6 6l10 10"/><path d="M16 6L6 16"/>`,
  resend: `<rect x="2.5" y="4.5" width="17" height="12" rx="2.5"/><path d="M2.8 6.6l8.2 5.4 8.2-5.4"/>`,
  copy: `<rect x="8" y="8" width="9.5" height="9.5" rx="2"/><path d="M13 4.5H5a2 2 0 0 0-2 2v8"/>`,
};

function strokeIcon(name) {
  return `<svg class="glyph" width="22" height="20" viewBox="0 0 22 20" aria-hidden="true"><g fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round">${ICONS[name]}</g></svg>`;
}

// A glyph button and the words for it, in one piece: the mark for the eye, the
// aria-label for assistive technology, and a hint on hover and focus for anybody
// who does not recognise the mark. The hint here does NOT answer to tap, and
// cannot: a tap on this control performs the act. That is why the two destructive
// ones both stop for a confirmation dialog that names the act in full sentences.
function iconButton({ act, data, label, icon }) {
  const attrs = Object.entries(data)
    .map(([key, value]) => ` data-${key}="${escapeHtml(value)}"`)
    .join("");
  return `<span class="tip tip-act"><button type="button" class="iconbtn" data-act="${act}"${attrs} aria-label="${escapeHtml(
    label,
  )}">${strokeIcon(icon)}</button><span class="tip-body" role="tooltip"><span class="tip-line">${escapeHtml(
    label,
  )}</span></span></span>`;
}

// THE JOINING LADDER, IN WORDS. The vocabulary is the server's -- nothing about
// the ladder is stored, and list_organisation_member_rows derives every word from
// columns that already exist -- so this maps and never infers.
//
// THE WORDS ARE SHORT, AND THAT IS THE POINT. "Awaiting email verification" is 27
// characters under white-space: nowrap and cost this column about 185px -- more
// than the address column it sat beside. The detail did not disappear: the date and
// the journey it names moved into the Comment column and the Status hint, which are
// where a reader goes for detail rather than where they scan for state.
//
// An unrecognised status renders VERBATIM, and a missing one says so rather than
// leaving the cell blank: a status nobody can read is a fault worth seeing.
const MEMBER_STATUS_LABELS = {
  active: "Active",
  // A32 shortened these two: the email journey is Comment-column detail, not a word
  // to scan for. A20's long "Awaiting email verification" is what it replaced.
  awaiting_email_verification: "Invited",
  invitation_expired: "Expired",
  // A28: minted, and NOTHING has been emailed, because the licence this invitation
  // promises has no seat yet. The word names the product because the administrator's
  // next act is to give them one. These three stay long against A32's short register
  // deliberately: they are the only standings where the reader must be told WHICH
  // seat to go and buy, and they are rare rows rather than the roster.
  awaiting_photographer_seat: "Waiting for a photographer seat",
  awaiting_streaming_seat: "Waiting for a streaming seat",
  awaiting_seat: "Waiting for a seat",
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
  if (status === "removed") return "Removed";
  if (status === null || status === undefined || status === "") return "No status recorded";
  return MEMBER_STATUS_LABELS[status] ?? String(status);
}

// The date behind a status word, for the Status hint. A word alone is the state; a
// reader who wants to know WHEN asks for it.
export function memberStatusDetail(row) {
  if (row.member_status === "removed") {
    const when = asDate(row.removed_at);
    return when ? `Removed ${when}.` : null;
  }
  return null;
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

// A30 — THE COUNT UNDER THE MESSAGE BOX.
//
// THE LIMIT IS 500 AND IT IS THE SERVER'S. maxlength on the textarea stops the typing,
// 0130's CHECK makes an oversized message unrepresentable however it arrives, and the
// mint refuses one with a sentence. This function exists so nobody DISCOVERS the limit
// by hitting it mid-sentence.
//
// IT COUNTS WHAT WILL BE STORED, not what is in the box. The server trims before it
// stores, so trailing whitespace is not spent characters and reporting it as spent
// would make the counter disagree with the thing it is counting. A box holding only
// whitespace is an empty box, and says so rather than reading "3 of 500 used".
//
// THE PHRASING TURNS OVER AT THE END. Counting up is the right reading almost all the
// time ("42 of 500"); it is only in the last stretch that "how much is left" is the
// question, and that is where somebody is deciding whether to finish the sentence.
export const INVITE_MESSAGE_LIMIT = 500;

export function inviteMessageCount(value) {
  const used = typeof value === "string" ? value.trim().length : 0;
  if (used === 0) {
    return `Optional. Up to ${INVITE_MESSAGE_LIMIT} characters, no web addresses.`;
  }
  const left = INVITE_MESSAGE_LIMIT - used;
  if (left <= 50) {
    return left === 1
      ? "1 character left."
      : left <= 0
        ? "No characters left."
        : `${left} characters left.`;
  }
  return `${used} of ${INVITE_MESSAGE_LIMIT} characters.`;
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
// IT IS A SENTENCE, NOT MARKUP, since A30: it goes into the licence control's hint
// rather than onto a sub-line of its own, and the hint escapes what it is given.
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
  // PLAIN PROSE, NOT MARKUP. A33 moved every sentence this cell prints into
  // licenceWords, and tip() escapes each line -- a <span> here would render as
  // literal angle brackets inside the hint.
  //
  // A45 -- IT NAMES CANCEL, BECAUSE "RELEASE BOTH" WAS AN ACT THIS ROW CANNOT DO.
  // The line used to end "release both and the invitation goes with no licence",
  // written when A33 replaced the three-way select with two toggles. On an awaiting
  // row BOTH TOGGLES ARE ALREADY DARK -- that is what awaiting means, licence_product
  // is null -- so there is nothing on this row to release, and neither toggle sends
  // null from the bottom rung. It was pointing at a way out that does not exist.
  //
  // A46 -- THE ROW HAS A FLOOR NOW, AND IT IS THE ONE ROW WHERE THE FLOOR EXPLAINS
  // ITSELF RATHER THAN OFFERING ITSELF. licenceFloorApplies gives every live
  // invitation the bottom rung, and an awaiting row sits AT that rung -- licence_product
  // is null -- so its floor is LIT, and a lit floor carries no act (see licenceControl).
  // The mark is therefore a statement and not a way out: nothing is held, so there is
  // nothing to give back. Saying so is the point -- without it, "No seat held" lit
  // beside a Status column reading "Awaiting photographer seat" looks like a
  // contradiction, and an administrator is left deciding which of the two to believe.
  //
  // SO CANCEL IS STILL THE OTHER WAY OUT, and this line still names it. The server has
  // a third path -- set_organisation_invitation_licence with no product releases a HELD
  // email and sends the invitation naming no licence -- and no button on this row
  // reaches it, because the only press that would is the one at the rung the floor
  // lights. That gap is recorded rather than papered over: giving a lit floor an act
  // would put "Give back the seat held for them?" in front of somebody holding no seat,
  // which is exactly the lie the floor's missing wiring exists to prevent.
  return `Nothing has been emailed to them yet - this invitation is waiting for ${wanted}. ${LICENCE_FLOOR_LABEL_INVITATION} is lit because none is held yet - the promise stands and the seat does not. Give them one here and the email goes straight out; cancel it instead and the promise is withdrawn.`;
}

export function heldSeatNote(product) {
  if (product === null || product === undefined) return "No seat held for them yet.";
  const tail =
    product === "photographer"
      ? "The seat carries 200 GB of Flow a month. They get what is left of this month's when they arrive, and a full 200 GB from next month."
      : "It goes live when they arrive.";
  return `${productLabel(product)} seat held for them. It is out of the pool already. ${tail}`;
}

// WHETHER THE SERVER WOULD ACCEPT A LICENCE WRITE ON THIS ROW AT ALL. Asked in one
// place, because the licence control and the Status column's fault words have to
// agree about it: a row that can never take a seat must not be marked "seats
// unknown" when the totals fail to read, because nothing was going to be changed
// on it either way.
//
// set_organisation_invitation_licence refuses a cancelled, expired or already
// redeemed invitation, because holding a seat for somebody who can no longer arrive
// is the pool leak the whole design exists to avoid. Those are exactly the rows that
// are NOT live: the server's status CASE and _organisation_invitation_is_live ask the
// same three questions of the same row in the same transaction, and the list already
// filters used_count = 0.
//
// A28 — LIVENESS IS A SET, AND ON THIS FUNCTION IT MATTERS MOST. Asked as
// `member_status === 'awaiting_email_verification'`, this would answer FALSE for the
// three awaiting-a-seat standings and take the licence control off the only rows
// whose entire problem is that they have no seat -- and the control is the only way
// a held invitation's email is ever released. The predicate that hides a control must
// know about every standing that needs one.
//
// set_organisation_member_licence requires an ACTIVE membership. A29 made that arm
// residue rather than deleting it: removal now deletes the membership row, so a
// removed person is not on this table at all, and a row that somehow reaches here is
// residue that must not be handed a control the server would refuse.
export function licenceIsWritable(row) {
  return row.row_kind === "invitation"
    ? isLiveInvitationStatus(row.member_status)
    : row.member_status === "active";
}

export const SEAT_TOTALS_UNREAD =
  "We could not read your seat totals, so this cannot be changed until that read works.";

// WHY AN OPTION CANNOT BE TAKEN. Said in one place because it is said in three: the
// button's own accessible name carries it, the cell's hint carries it in words that
// answer to tap, and main.js flashes it under the cell when the button is pressed.
export function noSpareSentence(product) {
  return `${productLabel(product)} cannot be chosen: no seat of that kind is spare.`;
}

// AND WHY PHOTOGRAPHER CANNOT BE PUT DOWN, which is a different sentence for a
// different act and needs to be, or it would read as a refusal to hand a seat back.
// Under the ladder, turning Photographer off does not release anything: it ASSIGNS the
// streaming seat the row is left holding, and that seat has to come from the
// Organisation's streaming pool like any other. With the pool empty the press cannot
// be honoured, so it is barred rather than allowed and refused.
//
// IT NAMES THE WAY OUT, because there is one and an administrator who is not told it
// concludes the seat is stuck. Releasing outright costs nothing, whichever button
// does it.
//
// A45 -- WHICH BUTTON THAT IS NOW DEPENDS ON THE ROW, so the sentence takes the row
// rather than pointing everybody at Streaming. A member's row has a floor button under
// Streaming and it is the one that SAYS what the press does.
//
// A46 -- AND NOW BOTH KINDS HAVE ONE, SO THE "Streaming" ARM IS GONE RATHER THAN LEFT
// STANDING. A45 kept it for the invitation row, which had no floor; every row that can
// reach this sentence has one now -- licenceControl returns before it on a row that
// cannot take a seat, and licenceWords returns before it on the same rows -- so the arm
// had become unreachable, and an unreachable arm beside a live one is how a reader
// concludes the wrong branch is the live one.
//
// WHAT SURVIVES IS THE SHAPE, AND IT IS THE POINT: the sentence still takes the ROW,
// because the floor's NAME differs by row kind. A member is told to press Their own; an
// invitation is told to press No seat held. One sentence naming the wrong control on
// half the table would be worse than the two it replaces.
export function noStepDownSentence(row) {
  const release = licenceFloorLabel(row);
  return (
    "Photographer cannot be turned off here: stepping down leaves them on a streaming " +
    `seat and no streaming seat is spare. Press ${release} to take the seat back ` +
    "altogether, which costs nothing."
  );
}

// THE LADDER (A40, given its bottom rung a button in A45). One axis, three rungs --
// their own, then streaming, then photographer -- and since A45 a member's row draws
// a button for each of the three. The bottom rung was always in this array; what it
// lacked was somewhere to press.
//
// A PHOTOGRAPHER LICENCE INCLUDES STREAMING (ADR-0042: R99 includes R49), and until A40
// this column said the opposite with its shape. Two mutually exclusive toggles drew
// Photographer and Streaming as rival choices, so the one fact the pricing rests on --
// that the dear seat contains the cheap one -- was the one fact the control denied.
// Lighting both is how the containment becomes visible.
const LADDER = [null, "streaming", "photographer"];
const rungOf = (product) => {
  const rung = LADDER.indexOf(product ?? null);
  return rung < 0 ? 0 : rung;
};

// THE FLOOR RUNG'S NAME, IN THE DOM AND IN PROSE (A45).
//
// WHAT IT IS: a positive statement that this person is a member of the Organisation
// and funds themselves. Both marks dark used to say that by saying nothing, which
// left an administrator to infer the App Store from an absence -- and left the same
// blank standing for "we have not decided yet".
//
// WHAT IT IS NOT: an indicator that anybody has actually subscribed. It is a
// DECLARATION of admin intent and nothing else. It is lit by default for every
// member the Organisation funds nothing for, which is correct precisely because it
// says what the ORGANISATION is doing rather than what the member has done -- reading
// a member's App Store account would leak their private purchasing to their
// Organisation, and this console cannot and must not see it.
//
// THE DOM TOKEN IS DELIBERATELY NOT ON THE LADDER. licenceLadderTarget does
// `LADDER.indexOf(product)` and guards `rung < 1`, so "own" resolves to -1 and the
// press targets null -- the same answer rung 0 gives, and the only answer this button
// can ever have. It is not spelled "null" because a data attribute holding the string
// "null" is the kind of thing that reads as a bug in devtools.
export const LICENCE_FLOOR_PRODUCT = "own";
export const LICENCE_FLOOR_LABEL = "Their own";

// AND THE INVITATION'S NAME FOR THE SAME RUNG (A46).
//
// THE STATE IS IDENTICAL AND THE HONEST SENTENCE IS NOT. Both rows hold no licence.
// "Their own" says the person funds themselves through the App Store, which is a claim
// about somebody who has ARRIVED -- on an address nobody has answered from it asserts
// something unknowable, and that is the objection A45 raised. It was an objection to the
// WORDING and it decided the SEMANTICS, which is the thing this constant undoes: the
// invitation gets the rung, with words that are true of it.
//
// "No seat held" IS A STATEMENT ABOUT THE ORGANISATION, not about the invitee. It is
// true whether or not they have an Apple account, a device, or any intention of
// joining -- the only party it describes is the one reading the screen. It deliberately
// matches heldSeatNote's "No seat held for them yet", so the mark and the sentence
// underneath it say the same thing in the same words.
//
// AND IT IS STILL NOT "None". The bare word is what A35 deleted and what A45 refused to
// bring back under a new name: it conflates "nobody has decided" with a decision.
export const LICENCE_FLOOR_LABEL_INVITATION = "No seat held";

// WHICH OF THE TWO NAMES THIS ROW'S FLOOR CARRIES. Asked in one place because it is
// read in four: the button's title and aria-label, the read-only cell, the no-step-down
// sentence, and the awaiting-seat note.
export function licenceFloorLabel(row) {
  return row.row_kind === "invitation" ? LICENCE_FLOOR_LABEL_INVITATION : LICENCE_FLOOR_LABEL;
}

// WHOSE ROW GETS THE FLOOR, asked in one place because the control and the plain
// member's read-only cell have to agree about it.
//
// A46 -- AN INVITATION GETS IT NOW, AND THE QUESTION COLLAPSED INTO licenceIsWritable.
//
// A45 withheld it: "this person is a member of the Organisation and funds themselves"
// is a claim about somebody who has ARRIVED, and on an address nobody has answered from
// it asserts something nobody can know. That reasoning was sound and it was about the
// WORDING -- the underlying state is identical, no licence held -- so it should never
// have decided which rows get the rung. Founder decision, 2026-08-18: the invitation
// gets the control, with its own words. See LICENCE_FLOOR_LABEL_INVITATION.
//
// WHAT IS LEFT IS EXACTLY "would the server take a licence write on this row", which
// licenceIsWritable already answers for both kinds -- an active membership, or a live
// invitation. So it DELEGATES rather than restating the same two clauses: a floor press
// IS a licence write, and two predicates with the same body are two predicates that
// drift. This one keeps its own name because the call sites ask a different question
// with it, and one of them -- the plain member's read-only cell -- draws no control at
// all and would read strangely asking about writability.
//
// RESIDUE AND DEAD INVITATIONS STILL GET NOTHING. Neither can take a seat, so neither
// has a positive statement to make, and both fall through to "None".
export function licenceFloorApplies(row) {
  return licenceIsWritable(row);
}

// WHAT THE FLOOR SAYS ON HOVER AND TO A SCREEN READER (A45).
//
// IT NAMES THE RUNG, NOT THE CURRENT TRUTH, which is the rule the other two toggles
// already follow: "Streaming for alice@..." is the name of that rung whether the mark
// is lit or dark, and aria-pressed is what says which way it is set. A declarative
// "the Organisation funds nothing for them" as the whole name would contradict itself
// the moment the button was dark.
//
// AND THE APP STORE IS IN THE WORDS RATHER THAN IN THE MARK, WHICH A46 MADE PLAIN.
//
// It used to read "whatever they use, they pay for themselves through the App Store" --
// careful about claiming no purchase, and vague about the one thing an administrator
// has to understand before pressing this. Founder instruction, 2026-08-19: the hint
// must say that they will have to BUY THEIR OWN LICENCE FROM THE APP STORE. So it says
// exactly that, in those words.
//
// SAYING "buy" HERE IS NOT THE THING THE CONSOLE'S OWN GUARD FORBIDS, and the two are
// worth telling apart because they look identical from a distance.
// views.test.mjs bans buy / purchase / checkout from this file, because the
// Organisation is INVOICED and never charged: seats go live, an invoice follows on
// thirty-day terms, and a word implying a card at a till would send an administrator
// looking for a payment field this console does not have. That rule is about what the
// ORGANISATION does HERE. This sentence is about what a MEMBER does SOMEWHERE ELSE --
// on the App Store, with their own Apple account, on Apple's terms, in a transaction
// this console has no part in and cannot see. The guard is narrowed to exactly this
// sentence rather than dropped, so a "buy seats" anywhere in the console still fails
// it.
//
// AND IT STILL CLAIMS NO PURCHASE. "They buy their own licence" is what they must do,
// not something the table is reporting they have done -- which is why the member
// sentence ends by saying outright that this console cannot see whether they have. A
// lit mark is a DECLARATION of what the Organisation is funding, never a receipt.
//
// TWO SENTENCES FOR ONE STATE, BECAUSE ONE OF THEM WOULD BE A GUESS ON THE OTHER ROW.
// The rung is the same on both kinds and the honest sentence is not.
//
// A MEMBER is told the Organisation funds nothing for them and that they buy their own
// licence. They are here, so "they fund themselves" is a fact about somebody the table
// can see.
//
// AN INVITATION is told first what the ORGANISATION is doing: nothing is held for them.
// That is the part A45 was right about -- it says nothing about the invitee's Apple
// account, their device, or whether they will ever arrive, none of which this console
// knows. The App Store follows in the FUTURE tense: they arrive with no seat, and buy
// their own licence if they want one. A thing they would have to do is knowable; a
// thing they have done is not, and the sentence never says the second.
export function licenceFloorWords(row, who) {
  return `${licenceFloorLabel(row)}, for ${who} - ${licenceFloorReason(row)}`;
}

// THE SAME SENTENCE WITHOUT THE ADDRESS, BECAUSE IT IS SAID IN TWO PLACES AND ONLY ONE
// OF THEM NEEDS TO NAME WHO (A46).
//
// The button's title and aria-label name the person, because a screen reader arriving
// at a bare button has no row around it. The CELL'S HINT is already on the row, beside
// that person's address, so repeating it there would be the only line in the tip that
// does -- heldSeatNote says "No seat held for them yet", not "for alice@...". Splitting
// the sentence is what keeps the two from drifting into two slightly different claims
// about the App Store, which is the failure worth engineering against here.
export function licenceFloorReason(row) {
  if (row.row_kind === "invitation") {
    return (
      "this Organisation is holding nothing for them. The invitation still stands; " +
      "they simply arrive with no seat, and buy their own licence from the App Store " +
      "if they want one."
    );
  }
  // THE CLAUSE IS KEPT WHOLE INSIDE ONE STRING LITERAL, on both arms, and that is a
  // requirement rather than a formatting preference. views.test.mjs bans "buy" from
  // this file and exempts exactly this clause by removing it from the SOURCE before the
  // ban runs -- so a line break through the middle of it leaves a bare "buy" behind and
  // fails the guard. Reflow the sentence around it, never through it.
  return (
    "this Organisation funds nothing for them. They " +
    "buy their own licence from the App Store, and this console cannot see whether " +
    "they have."
  );
}

// WHAT A PRESS ASKS THE SERVER FOR. Each button owns a rung: pressing it while the row
// is AT OR ABOVE that rung steps down to the rung below, and pressing it from below
// climbs to it. That one rule is every case the founder settled --
//
//   Photographer from nothing or from streaming  -> photographer  (both light up)
//   Photographer while held                      -> streaming     (a REAL seat, kept)
//   Streaming while held, at either rung         -> null          (both go dark)
//   Streaming from nothing                       -> streaming
//   Their own, from either rung above            -> null          (the release)
//
// A45 -- THE FLOOR NEEDED NO CODE HERE AND STILL DOES NOT. Its data-product is "own",
// which is not on the LADDER, so `indexOf` answers -1 and the `rung < 1` guard below
// returns null: the release, free, whatever the row holds and whatever is spare. The
// guard was already the floor's arithmetic; A45 only gave the rung a button.
//
// -- and it INVERTS what the two buttons used to send, deliberately. The pressed
// Photographer sent null and now sends streaming; Streaming on a photographer row sent
// streaming and now sends null.
//
// THE SECOND LINE IS THE ONE THAT COSTS MONEY. Streaming lit UNDER a held Photographer
// is a pure display derivation -- one licence row, one seat. Streaming lit after
// Photographer is turned off is a licence the Organisation is paying R49 a month for,
// drawn from its streaming pool, because `licence.assignee_id` is the schema's only
// truth and there is no "lit but not held" column to fake it with. The confirmation in
// actions.js says so in words before the write goes out.
export function licenceLadderTarget(current, product) {
  const rung = LADDER.indexOf(product);
  if (rung < 1) return null;
  return rungOf(current) >= rung ? LADDER[rung - 1] : product;
}

// THE LICENCE COLUMN (A35, made a LADDER in A40, given its floor a button in A45).
// THREE TOGGLES ON A MEMBER'S ROW AND STILL NO None BUTTON -- Their own, Streaming and
// Photographer, each one `<button type="button" aria-pressed>` inside a `role="group"`.
//
// A45 -- THE BOTTOM RUNG IS A POSITIVE STATEMENT, WHICH IS WHY IT IS NOT None. Both
// marks dark used to mean "the Organisation funds nothing for this person", said by
// saying nothing -- and an administrator was left to infer the App Store from an
// absence, with the same blank standing for "we have not decided yet". The floor says
// it: this person is a member here and funds themselves. It is a DECLARATION of what
// the Organisation is doing, never an INDICATOR that anybody has bought anything --
// see LICENCE_FLOOR_PRODUCT.
//
// AND SINCE A46 IT IS ON INVITATION ROWS TOO, WITH ITS OWN WORDS. A45 kept the rung
// off them because "they fund themselves" is unknowable about an address nobody has
// answered from -- true of the WORDING, and it should not have decided the SEMANTICS.
// The state is identical on both kinds (no licence held) and the honest sentence
// differs, so the invitation gets the rung and gets told "No seat held", which is a
// statement about what the ORGANISATION is doing and is true whether or not the person
// has ever signed in. See licenceFloorApplies and LICENCE_FLOOR_LABEL_INVITATION.
//
// WITHOUT IT AN ADMINISTRATOR WHO CHANGED THEIR MIND COULD NOT SAY SO IN THE OBVIOUS
// PLACE. Streaming on a held row does release outright -- the ladder always answered
// null there -- but the button that says "hold nothing" is the one an administrator
// looks for, and the sentence that had to point at Streaming instead was explaining a
// control rather than naming it.
//
// THEY ARE A LADDER, NOT A PAIR OF RIVALS, AND THAT IS THE MODEL RATHER THAN THE
// WIDGET. A paid Photographer licence already INCLUDES Streaming (ADR-0042 -- the R99
// seat contains the R49 one), so a photographer row lights BOTH marks: the containment
// is the product's central fact and a control that drew the two as alternatives was
// denying it on every row. See licenceLadderTarget for what each press sends.
//
// LIT IS NOT THE SAME AS HELD, IN EXACTLY ONE DIRECTION. Streaming lit BENEATH a held
// Photographer is derived for the eye only -- one licence row, one seat, one charge.
// Nothing is written twice and nothing is billed twice. What is NOT derived is what
// happens when Photographer is turned off: the row is left holding a real streaming
// licence out of the Organisation's streaming pool, because `licence.assignee_id` is
// the schema's only truth and there is no column for a seat that is lit and not held.
// The console must not draw a state the database cannot be in, so it does not pretend:
// the step down is an assignment, it needs a spare streaming seat, and it says so.
//
// THIS FUNCTION IS PURE RENDER AND THE SCHEMA DID NOT MOVE. Both facts below come off
// `licence_product` alone -- what is pressed, and what a press would ask for -- and
// set_organisation_member_licence already does drop-then-assign atomically inside one
// transaction under the Organisation lock. No migration, no second row, no new column.
//
// A RADIO GROUP CANNOT BE UN-CHOSEN, WHICH IS WHY THE RADIOS ARE GONE. That is the
// single thing radios do not do, and "press the one you hold to hand it back" is
// exactly that. The framework-first rule still applies and still points here: a
// toggle button IS the platform's control for a two-state thing you press, and
// `aria-pressed` IS how the platform says which way it is set.
//
// AND THE WHOLE ARROW-KEY HAZARD GOES WITH THEM (A34, now dead). A roving radio focus
// WRITES on an arrow key -- measured in Chromium on the shipped markup: one ArrowRight
// fires keydown, then a PointerEvent `click` with detail 0, then `change`. That took
// an arming dance in main.js: a pointer press armed the option node, the `change` that
// followed spent the arming, Enter and Space were taken on keydown because neither
// produces a change at all, and a focusout put the dot back. Two independent buttons
// have no roving focus and no `change`: Tab moves between them, and a button activates
// on a real press or on Enter/Space while focused and on nothing else. The dance is
// removed rather than ported, and re-measured gone. See main.js.
//
// THE HELD STATE IS FILLED, NOT BLUE (founder answer, 2026-08-14). The licence
// somebody holds is DATA. Blue on this console means "this is the thing you press",
// and a blue mark on every row would make eleven settled facts look like eleven
// pending actions.
//
// AN OPTION WITH NO SEAT BEHIND IT IS aria-disabled AND STILL FOCUSABLE, which is a
// deliberate departure from the `disabled` attribute the radios carried. A
// `<button disabled>` is not focusable at all, so its reason becomes unreachable by
// keyboard -- a keyboard user Tabs straight past the control and is never told why it
// did nothing. `aria-disabled` announces the same state, keeps the button in the tab
// order, and main.js explains on press through the transient this console already
// uses.
//
// A40 -- AVAILABILITY IS A QUESTION ABOUT THE PRESS, NOT ABOUT THE BUTTON. It used to
// ask "does the product on this button have a spare seat", which was the same question
// while every press either took that product or released. Under the ladder a press can
// take a DIFFERENT product from the one under the finger: turning Photographer off
// assigns streaming. So each button is gated on the seat its own press would consume,
// which is licenceLadderTarget's answer, and the only free press is the one that
// targets nothing.
//
// THAT IS WHY THE PHOTOGRAPHER TOGGLE NOW CONSULTS spare.streaming. With no streaming
// seat spare it greys OUT rather than letting the press through to a refusal, and the
// reason it gives is not "no photographer seat" -- there may be plenty -- but that the
// seat it would leave them on does not exist. Handing the seat back entirely is still
// free and still one press away, on Streaming, and the sentence says so.
//
// WHEN WE CANNOT TELL, THE CONTROL STAYS LIVE AND SAYS SO ON PRESS. A failed
// dashboard read leaves availability unknown, and a control that might silently
// promise a seat that does not exist must not write -- but a control that is dead
// and silent teaches an administrator that the console is broken. So both buttons
// stay, they carry no write wiring at all, and each carries the sentence main.js
// flashes under the cell when one is pressed.
//
// A SEAT IS ASSIGNABLE IN EVERY JOINING STATE (founder decision, 2026-08-09):
// "The license should be assignable to a user in any state." An admin inviting forty
// staff allocates every seat in one sitting and never comes back. So an INVITED row
// carries the same pair of toggles a member's does, writing through
// set_organisation_invitation_licence, which reserves the seat against the INVITATION
// rather than against an account -- an invited person has no membership row to point
// a seat at, which was the whole of the difficulty and is a data-model problem rather
// than a policy one.
export function licenceControl(row, dash) {
  const invitation = row.row_kind === "invitation";

  // A ROW THAT CANNOT TAKE ONE SAYS "None" AND EXPLAINS ITSELF IN THE HINT. The
  // sentence is unchanged and is still on the row -- it was simply the widest thing
  // in this column and wrapped to two lines on every dead invitation, which is the
  // objective lost to a state nobody acts on. What is written in a hint here is an
  // EXPLANATION and not a notice of a fault: the Status column already says
  // Cancelled or Expired in its own words.
  //
  // A28: the three awaiting-a-seat standings are LIVE and MUST keep this control. It
  // is the only way a held invitation's email is ever released -- picking a product
  // reserves the seat and sends it. licenceIsWritable asks that question as a SET for
  // exactly this reason.
  //
  // A45 corrected the second half of that sentence, which used to read "releasing
  // both withdraws the promise and sends it anyway". An awaiting row holds nothing,
  // so both its marks are already dark and there is nothing on it to release --
  // awaitingSeatNote now names Cancel, which is the act that row actually has.
  if (!licenceIsWritable(row)) return `<span class="muted">None</span>`;

  // An invitation names an ADDRESS and has no account, so accountLabel would fall all
  // the way through to null on it. The label also says HELD rather than "Licence
  // for", because that is what the control on this row actually does.
  const who = invitation
    ? row.address || "this invitation"
    : accountLabel(row.account_id, null, [row]) ?? "this member";
  const label = `${invitation ? "Seat held for" : "Licence for"} ${who}`;
  const spare = licenceAvailability(dash);
  const current = row.licence_product ?? null;

  // TWO DIFFERENT WRITES BEHIND ONE CONTROL, so the row says which one it is and what
  // it acts on. A member's seat is resolved by ACCOUNT; a reservation by INVITATION.
  // They are separate RPCs server-side for the same reason they are separate acts
  // here -- one takes an account and is entirely about a member's active state.
  //
  // WITH THE TOTALS UNREAD THERE IS NO WIRING AT ALL, so a press cannot reach either
  // write. data-blocked is what main.js reads instead, to say why.
  const wiring = !spare
    ? ` data-blocked="${escapeHtml(SEAT_TOTALS_UNREAD)}"`
    : invitation
      ? ` data-act="invitation-licence" data-invitation="${escapeHtml(row.invitation_id)}"`
      : ` data-act="licence" data-account="${escapeHtml(row.account_id)}"`;

  // THE ROW'S OWN NAME FOR ITS PAIR. Nothing arrows between them any more, so this is
  // no longer a radio group name -- it is how main.js finds this row's transient slot
  // and puts the keyboard back on the right button after a repaint has replaced every
  // node in the table.
  //
  // A28's held/awaiting sentences are NOT built here any more. A33 moved every
  // sentence this cell used to print into licenceWords, which is where they now live
  // for both kinds of invitation row.
  const group = escapeHtml(`licence-${invitation ? row.invitation_id : row.account_id}`);

  const toggle = (product, mark) => {
    // LIT MEANS "AT OR ABOVE THIS RUNG", which is what makes a photographer row light
    // both. It is the same arithmetic the press uses, so what the eye reads and what
    // the button sends can never disagree.
    const lit = rungOf(current) >= LADDER.indexOf(product);
    const target = licenceLadderTarget(current, product);
    const spareForTarget = target === "photographer" ? spare?.photographer : spare?.streaming;
    const available = !spare || target === null || spareForTarget > 0;
    // THE BARRED SENTENCE NAMES THE SEAT THE PRESS WOULD HAVE TAKEN, which is not
    // always the product on the button: a barred Photographer on a photographer row is
    // short of a STREAMING seat.
    const stepDown = target !== null && target !== product;
    const why = stepDown ? noStepDownSentence(row) : noSpareSentence(product);
    // THE NAME IS THE THING, NOT THE VERB. aria-pressed already says which way this
    // is set, so an accessible name of "Release Photographer" would say it twice and
    // disagree with itself the moment the state changed.
    const optionLabel = available
      ? `${productLabel(product)} for ${who}`
      : stepDown
        ? `${productLabel(product)} for ${who} - no streaming seat is spare to step down to`
        : `${productLabel(product)} for ${who} - no seat is spare`;
    // FOCUSABLE AND REFUSED, rather than skipped and silent. See the aria-disabled
    // paragraph above; data-unavailable is the sentence main.js flashes on press.
    const barred = available ? "" : ` aria-disabled="true" data-unavailable="${escapeHtml(why)}"`;
    // THE MARK IS NOT SELF-EXPLANATORY AND IS NOT ASKED TO BE. `title` is the
    // platform's own tooltip -- no CSS, no layout, no second popover competing with
    // the cell's hint -- and it names the product for anybody who does not know the
    // rain from the iris. aria-label says the same thing to a screen reader, where
    // a title is not reliably announced.
    return `<button type="button" class="lic" data-licence="${group}" data-product="${product}"${wiring}${barred} aria-pressed="${lit}" title="${escapeHtml(
      optionLabel,
    )}" aria-label="${escapeHtml(optionLabel)}">${mark}</button>`;
  };

  // THE FLOOR (A45), AND IT IS NOT BUILT BY toggle(). Two of the four things toggle()
  // decides -- what is lit, and what wiring goes on -- are different at the bottom rung,
  // and both of them are load-bearing.
  //
  // LIT IS `rungOf(current) === 0`, NOT THE SHARED `>=`. toggle() asks "is this row at
  // or above this rung", which is exactly right for the two rungs above and catches
  // fire at the bottom: LADDER.indexOf(null) is 0, and `rungOf(anything) >= 0` is true
  // of every row in the table. Reusing that expression here would light the floor on
  // a photographer's row and on a streaming row alike, which is the one thing this
  // button may never do.
  //
  // AND A LIT FLOOR CARRIES NO WIRING AT ALL, which is what stops a press that means
  // nothing from LOOKING like it means something. With the shared `wiring` attached, a
  // press at rung 0 reaches commitLicence, then runLicenceChange, then
  // setMemberLicence with from = null and to = null -- where `losesSomething` is
  // `to === null` and therefore TRUE. The administrator gets "Take Alice's seat back?"
  // over somebody who holds no seat, and confirming it fires a no-op RPC. The server
  // is safe and the dialog is a lie, which is worse. Withholding the act is this
  // console's own idiom for "this press reaches nothing" -- it is how a blocked pair
  // already refuses to write -- and main.js returns on a toggle with no act.
  //
  // A46 -- THE SAME RULE ON AN INVITATION, AND THE LIE IT AVOIDS IS ITS OWN. The
  // wiring withheld here is the INVITATION act, so a lit floor that kept it would reach
  // setInvitationLicence with to = null and open "Give back the seat held for them?"
  // over an invitation holding no seat. Same shape, same falsehood, one row-kind over.
  //
  // AND ON AN AWAITING ROW THE WITHHELD PRESS IS THE ONE THING THE SERVER STILL OFFERS
  // NOWHERE ELSE, which is worth writing down rather than discovering.
  // set_organisation_invitation_licence with no product releases a HELD invitation
  // email -- A28's escape hatch, the way an invitation promised a seat that never came
  // goes out naming no licence. An awaiting row sits at rung 0, so its floor is lit, so
  // no button reaches that path. Wiring it would mean lighting a mark that is also an
  // act and dressing an email release as a seat release; it wants its own control, not
  // this one. awaitingSeatNote says what the row CAN do instead of implying this.
  //
  // IT IS NOT aria-disabled. Nothing is barred here: the press simply has nowhere to
  // go, exactly as clicking the radio you already hold had nowhere to go. A greyed
  // mark would say "this option is unavailable to you", which is the opposite of what
  // a lit floor means.
  //
  // WHEN IT IS DARK IT TAKES THE ORDINARY WIRING, including data-blocked when the seat
  // totals could not be read: from a held rung it is a real release, and a release is
  // still a write.
  const floor = () => {
    const lit = rungOf(current) === 0;
    const words = licenceFloorWords(row, who);
    return `<button type="button" class="lic" data-licence="${group}" data-product="${LICENCE_FLOOR_PRODUCT}"${
      lit ? "" : wiring
    } aria-pressed="${lit}" title="${escapeHtml(words)}" aria-label="${escapeHtml(
      words,
    )}">${downloadGlyph(22)}</button>`;
  };

  // The iris is keyed on the row, because its blades reference a def by id and forty
  // rows in one document would otherwise share one name. Same key the group uses. The
  // floor's mark needs no key at all -- it references nothing.
  //
  // licenceFloorApplies IS STILL ASKED, even though it now answers the same question
  // licenceIsWritable answered at the top of this function and every row reaching here
  // has passed that guard. It is asked because the read-only cell asks it too, and a
  // control that decided the floor for itself is a control that can disagree with the
  // cell a non-admin reads on the same row.
  return `<span class="licence" role="group" aria-label="${escapeHtml(label)}">${
    licenceFloorApplies(row) ? floor() : ""
  }${toggle("streaming", streamGlyph(22))}${toggle(
    "photographer",
    irisGlyph(22, invitation ? row.invitation_id : row.account_id),
  )}</span>`;
}

// WHAT THE LICENCE CELL'S HINT SAYS, in the order a reader needs it: what this seat
// IS on this row, then why it cannot be changed if it cannot, then this
// photographer's Flow position, then anything that is greyed out and why.
//
// Every sentence that used to print under the licence column is in here. A cell
// with nothing to add renders no hint at all rather than an empty one.
export function licenceWords(row, dash) {
  const words = [];
  if (!licenceIsWritable(row)) {
    return [
      row.row_kind === "invitation"
        ? "None - this invitation is no longer live, so no seat can be held against it."
        : "None - this person is no longer a member, so no seat can be assigned to them.",
    ];
  }
  const spare = licenceAvailability(dash);

  // Only an INVITED row explains its seat. On a member's row the seat simply IS what
  // the control says, and a sentence saying so would be noise on every line.
  //
  // The held framing survives a failed read, and has to: without it an invited row
  // shows a filled Photographer mark with no context, which reads as a live seat --
  // the one thing this row must never imply about somebody who has not arrived.
  //
  // A28 — WAITING IS NOT "NO SEAT HELD", and this sentence is the only place the
  // difference can be seen. Both render a null product: one is an administrator who
  // gave the held seat back, the other an invitation minted PROMISING a licence and
  // sitting unsent for want of a seat. "No seat held for them yet" over that state
  // would hide the one thing on this row the admin has to act on.
  if (row.row_kind === "invitation") {
    words.push(
      isAwaitingSeatStatus(row.member_status)
        ? awaitingSeatNote(row.member_status)
        : heldSeatNote(row.licence_product ?? null),
    );
  }

  // A46 -- THE FLOOR'S SENTENCE IN THE CELL'S OWN HINT, WHICH IS WHERE THE FOUNDER'S
  // "clear pop-up hint" ALREADY LIVES ON THIS CELL.
  //
  // THE CONSOLE HAS TWO HINT MECHANISMS AND THIS CELL ALREADY MOUNTS THE BETTER ONE.
  // The floor button carries a native `title`, which the browser reveals after about a
  // second, in the OS's own box, unstyleable, and never on a phone at all. Beside the
  // control sits tip(licenceWords(...)) -- the house `.tip` popover: styled, instant on
  // hover, opened by main.js on TAP through aria-expanded, and out of the layout when
  // shut because .tip-body is display:none. The App Store sentence goes in THERE.
  //
  // A SECOND POPOVER ON THE BUTTON ITSELF WAS THE OTHER OPTION AND IS WRONG TWICE. The
  // pattern for it exists -- .tip-act, which iconButton uses in the Change column --
  // but (1) it wraps its button in a `<span class="tip">`, an inline-block inside this
  // group's inline-flex, and this group is pinned at 110px across three 34px buttons
  // and two 4px gaps with member-row-density asserting it; and (2) .tip-act
  // deliberately does NOT open on tap, because a tap on a glyph button PERFORMS the
  // act -- so on a phone the App Store sentence would be unreachable in the one place
  // it was put. The cell's hint has neither problem, and one cell with two competing
  // hints would be worse than either.
  //
  // THE title AND aria-label STAY ON THE BUTTON REGARDLESS. A screen reader landing on
  // the control needs the whole sentence from the control, not from a sibling popover
  // it may never reach.
  //
  // ONLY WHEN THE FLOOR IS LIT, because that is when the cell otherwise says nothing
  // about who is paying. With a seat held, the lit marks and heldSeatNote already say
  // what the Organisation is funding, and the floor is then an OFFER rather than a
  // description -- the button's own title is the right place for an offer.
  //
  // AND NEVER ON AN AWAITING ROW. Its floor is lit for the ordinary reason (nothing is
  // held) but the Organisation is actively trying to hold something, so "they buy their
  // own if they want one" would contradict the row. awaitingSeatNote above already
  // reconciles the lit mark with the promise, in that row's own words.
  //
  // BEFORE THE SEAT-TOTALS BAIL-OUT, deliberately: whether we could read the seat
  // totals has nothing to do with who pays for a licence we are not buying.
  if (
    licenceFloorApplies(row) &&
    (row.licence_product ?? null) === null &&
    !isAwaitingSeatStatus(row.member_status)
  ) {
    words.push(`${licenceFloorLabel(row)} - ${licenceFloorReason(row)}`);
  }

  if (!spare) {
    words.push(SEAT_TOTALS_UNREAD);
    return words;
  }
  words.push(...flowWords(row));

  // A40 -- THE SAME QUESTION licenceControl ASKS, IN THE SAME ORDER, so the hint and
  // the greyed button can never give different reasons. It is asked of the PRESS
  // rather than of the product: turning Photographer off assigns streaming, so a row
  // with photographer seats to spare and no streaming seat still has a barred
  // Photographer, and the sentence for it names the streaming seat.
  const current = row.licence_product ?? null;
  for (const product of ["streaming", "photographer"]) {
    const target = licenceLadderTarget(current, product);
    if (target === null) continue;
    const count = target === "photographer" ? spare.photographer : spare.streaming;
    if (count > 0) continue;
    words.push(target === product ? noSpareSentence(product) : noStepDownSentence(row));
  }
  return words;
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
// not apply". The cell reserves the strip's height on EVERY row all the same, so a
// table of eleven people is eleven identical heights whether or not they hold one.
//
// The scale is bundle + what they have ACTUALLY drawn from the pack, not bundle
// plus what they could reach: the pack share moves when anybody else publishes, and
// a track whose width changed every time a colleague uploaded would be unreadable.
//
// A30: THE BAR KEEPS A FIGURE AND LOSES ITS SENTENCES. It renders UNDER the licence
// control in the same cell, and at 6px it adds no line of text -- but a bar with no
// number is a shape nobody can read, so the one number that says where they stand
// sits BESIDE it on the same strip rather than under it, where it would be the
// second line this table is not allowed. The three sentences that used to sit under
// the bar are in the cell's hint, through flowWords.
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

  // THE FIGURE BESIDE THE BAR. Consumed against their own allowance, and consumed
  // ALONE where the allowance is zero -- "250/0 GB" is the same useless denominator
  // the sentence below refuses to print, in four characters instead of forty.
  const figure =
    bundle > 0 ? `${gb(consumed)}/${gb(bundle)} GB` : `${gb(consumed)} GB`;

  return `<div class="flowbar">
      <div class="own" style="width: ${ownPercent}%"></div>
      <div class="pack" style="left: ${dividerPercent}%; width: ${packPercent}%"></div>
      <div class="divider" style="left: ${dividerPercent}%"></div>
    </div><span class="flowfigure">${escapeHtml(figure)}</span>`;
}

// THE BAR'S SENTENCES, WHICH NOW LIVE IN THE LICENCE CELL'S HINT (A30). They are
// returned as plain strings rather than markup, because the hint escapes what it is
// handed -- and one of them interpolates figures the database produced.
//
// It returns nothing at all for a row with no bar, for renderFlowBar's reason
// exactly: the six Flow columns are null on a member with no photographer seat, and
// a Flow sentence about somebody who cannot publish would be an invention.
export function flowWords(row) {
  if (row.flow_bundled_gb === null || row.flow_bundled_gb === undefined) return [];
  const bundle = Math.max(0, num(row.flow_bundled_gb));
  const consumed = Math.max(0, num(row.flow_consumed_gb));
  const drawn = Math.max(0, num(row.flow_pack_drawn_gb));

  const packWords = drawn > 0 ? ` and ${gb(drawn)} GB of the shared pack` : "";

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
      ? `${gb(consumed)} GB${packWords}, with none of their own: ` +
        `this seat's 200 GB for this month was already used`
      : `${gb(consumed)} GB of their own ${gb(bundle)} GB${packWords}`;

  return [ownWords, flowStateNote(row)];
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

// THE INVITE-OUTCOME REPORT'S COPY OF THE LINK, in the invite modal. It is a block
// of selectable text there because that report is a list of results an admin reads
// once, immediately after pasting, and there is room for it.
//
// THE MEMBERS TABLE NO LONGER RENDERS THIS. One invitation URL wrapped to four or
// six monospace lines and was by a distance the largest single cause of row height;
// on that table the link is a COPY BUTTON in the Change column, with the URL in its
// hint. See inviteCopyButton.
export function renderInviteLink(invitationId) {
  return `<code class="joinlink">${escapeHtml(invitationLink(invitationId))}</code>`;
}

// COPY, RATHER THAN A BLOCK OF TEXT TO SELECT BY HAND. `user-select: all` was only
// ever a workaround for not having this button.
//
// AND THE LINK IS NOT DROPPED, WHICH IS THE POINT. Deliverability to iCloud is
// what two recent commits were fighting, and this is the out-of-band recovery path
// when a mail bounces: the admin copies the link and sends it themselves. The URL
// is in the hint so it can still be read without being copied.
export function inviteCopyButton(invitationId) {
  const link = invitationLink(invitationId);
  return `<span class="tip tip-act"><button type="button" class="iconbtn" data-act="copy-invite" data-invitation="${escapeHtml(
    invitationId,
  )}" data-link="${escapeHtml(link)}" aria-label="Copy the invitation link">${strokeIcon(
    "copy",
  )}</button><span class="tip-body" role="tooltip"><span class="tip-line">Copy the invitation link</span><span class="tip-line link">${escapeHtml(
    link,
  )}</span></span></span>`;
}

// ONE TABLE. Seats and people were two tables and are now one: a member is
// identified by their ADDRESS, and the seat they hold is a COLUMN on their row
// rather than a row of its own.
//
// Load-bearing behaviours carried over from the two tables this replaces:
//   * the account id stays on every member row as a title, because the audit trail
//     speaks in ids and an admin has to be able to cross the two;
//   * every row says where its address came from, or why there is none -- an empty
//     cell reads as a rendering fault rather than as the truth. Since A30 that
//     sentence is the first note in the Comment column rather than a sub-line under
//     the address, and it is still said on every row;
//   * NOTHING DESTRUCTIVE is offered on your own row. The database refuses to strand
//     an Organisation with no admin, but one admin of two can remove themselves out
//     of the console with a single press and there is no self-service way back.
//
// A30 — SIX COLUMNS: Member, Status, Comment, Licence, Role, Change. "Their Flow"
// is gone as a column of its own and lives under the licence control in the Licence
// cell; Comment is new and holds the notes that used to hang under the address.
//
// A29 — THERE ARE NO REMOVED ROWS ON THIS TABLE. This list used to carry them, shown
// rather than filtered, because Reinstate was only reachable from a removed row.
// Removal now DELETES the membership record, so a removed person leaves the table
// entirely, there is no Reinstate control, and bringing somebody back is an ordinary
// invitation typed into the panel above. Nothing is filtered client-side to achieve
// that: list_organisation_member_rows simply has nothing to return.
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

// EVERY NOTE THIS ROW HAS, IN THE ORDER IT WAS CREATED (founder answer,
// 2026-08-14: not sorted by severity). That order is exactly why a fault also gets a
// WORD in Status -- a fault will not reliably be the note the Comment column has
// room to show, so the Comment column can never be where a fault is announced.
export function memberNotes(row, rows, viewerAccountId) {
  const isYou = Boolean(viewerAccountId) && row.account_id === viewerAccountId;
  const notes = [];
  if (row.row_kind === "invitation") {
    const invited = asDate(row.invited_at);
    const expires = asDate(row.invitation_expiry);
    notes.push(
      expires ? `Invited ${invited}, the invitation runs out ${expires}` : `Invited ${invited}`,
    );
    // A30. Why the Member cell says "Address removed" rather than an address. The
    // Member cell has room for two words; this is where the reason lives.
    if (row.address_status === "address_forgotten") notes.push(ADDRESS_FORGOTTEN_NOTE);
    const stranded = strandedInvitationNote(row, rows);
    if (stranded) notes.push(stranded);
    return notes;
  }
  // On YOUR OWN row the Member column is taken by "You", so the recorded address
  // comes in here. Without that it would appear nowhere, and the one drift case this
  // console can detect would be the one case it refuses to show.
  notes.push(isYou && row.address ? `${row.address} - ${contactNote(row)}` : contactNote(row));
  if (row.member_status === "active" && row.has_identity_key === false) {
    notes.push("No device yet - nothing will reach them.");
  }
  const extra = extraLicenceNote(row);
  if (extra) notes.push(extra);
  // The removal date is NOT here. It is detail behind a status word, so it belongs to
  // the Status hint; putting it in both would print one fact twice on one row.
  return notes;
}

// THE FAULT-SHAPED NOTES, AND THE SHORT WORD EACH ONE PUTS IN STATUS.
//
// A hint may hold an EXPLANATION. It may never hold the only notice that something
// is wrong (founder rule, 2026-08-14). Without a word in the Status column a broken
// row looks exactly like a healthy one -- one small mark among eleven -- and an
// administrator scanning for a person never sees it.
//
// There are nine, not one:
//
//   seat stuck           a live addressed invitation whose addressee is already a
//                        member. Nothing an admin can press makes this row disappear,
//                        and the seat stays billed and unassignable for up to
//                        fourteen days.
//   not delivered        (A48) an invitation email that did not arrive -- refused
//                        before it was shaped, abandoned after five failed attempts,
//                        or bounced off the recipient's server afterwards. Until A48
//                        all three rendered as a healthy "Invited", because nothing
//                        downstream of the send looked at email_state.
//   delivery unknown     (A48) an invitation row whose delivery state is missing,
//                        blank, or a word this console has never heard of -- including
//                        a server too old to return the column at all. Same rule as
//                        "Flow unknown" below: the one row whose standing we cannot
//                        read must not be the one row that looks healthy.
//   no device            an ACTIVE member with no identity key. They receive nothing,
//                        and nothing about the rest of the row says so.
//   extra seat(s)        a second Organisation seat this one-seat-per-row table
//                        cannot show -- a billed seat nobody can find.
//   over Flow            a photographer past their allowance and inside the grace
//                        window. Publishing stops for them on a date the hint names.
//   paused               a photographer whose grace window has run out. They cannot
//                        publish at all.
//   Flow unknown         a photographer row whose flow_state is null, blank or a word
//                        this console does not know. The server cannot produce it
//                        (list_organisation_member_rows returns a state for every
//                        photographer seat), which is exactly why it is a fault
//                        rather than a silent fallback.
//   seats unknown        the seat-totals read failed, so the licence control cannot
//                        be used. The sentence saying why moved into a hint, and a
//                        hint is not allowed to be the only notice.
//
// THE THREE FLOW WORDS WERE ADDED ON 2026-08-14, and they are here for the reason
// the other four are. The Flow sentences moved out of the visible Flow cell and into
// the licence cell's hint when the bar lost its two lines of text -- so a
// photographer who cannot publish at all rendered with Status reading "Active" and
// nothing else on the row saying otherwise. The 6px bar carries no state class, so
// paused, grace and ok draw identically; the only other notice is the org-level
// count in the Licenses room, which names no person and which an administrator
// standing in the Members room never sees.
//
// warning and critical are NOT faults. They are a photographer using what they were
// given, the bar and its figure show exactly where they stand, and a word on every
// busy photographer's row is a word worth nothing.
//
// AND THEY ARE SHORT, BECAUSE THIS COLUMN IS PAID FOR IN PIXELS. td.status is
// nowrap, so every character is table width. "publishing paused" was the first draft
// and took the worst realistic row -- a paused photographer holding a hidden second
// seat, beside the longest address the bench carries -- to a natural 1270px against
// a 1232px region: a sideways scrollbar, which is the failure this whole change was
// written to remove. "paused" is 1211. The word is the NOTICE and the hint is the
// explanation ("Publishing is paused for them. Their colleagues are unaffected."),
// which is the division the fault rule already sets out.
//
// The order is the order the notes are created in, so Status and Comment tell the
// same story in the same sequence. "seats unknown" comes last because it is a fact
// about this render rather than about this person.
export function memberFaults(row, rows, options = {}) {
  const { dash = null, canAdmin = false } = options;
  const faults = [];
  if (row.row_kind === "invitation") {
    const stranded = strandedInvitationNote(row, rows);
    if (stranded) faults.push({ word: "seat stuck", why: stranded });
    // A48. AFTER "seat stuck", because that one is about a seat nobody can recover and
    // this one is about a message nobody got: the more expensive fault reads first, and
    // the order here is the order the words and the hint lines both come out in.
    const delivery = deliveryFault(row);
    if (delivery) faults.push(delivery);
  } else {
    if (row.member_status === "active" && row.has_identity_key === false) {
      faults.push({ word: "no device", why: "No device yet - nothing will reach them." });
    }
    const extra = extraLicenceNote(row);
    if (extra) {
      faults.push({ word: num(row.extra_licence_count) === 1 ? "extra seat" : "extra seats", why: extra });
    }
    const flow = flowFault(row);
    if (flow) faults.push(flow);
  }
  if (canAdmin && !dash && licenceIsWritable(row)) {
    faults.push({ word: "seats unknown", why: SEAT_TOTALS_UNREAD });
  }
  return faults;
}

// A48 — WHAT BECAME OF THE INVITATION EMAIL, and the fault word for a row nobody got.
//
// THIS IS THE MISSING HALF OF A TEST THAT PASSED. A-T34 proved the reserved-domain guard
// refuses an undeliverable address before a request is shaped -- terminally, no retries.
// It proved nothing about the rows that get PAST that guard and fail afterwards, because
// nothing downstream looked: list_organisation_member_rows had no branch on email_state,
// so a failed invitation fell through to 'awaiting_email_verification' and rendered
// identically to a healthy one. An administrator who mistyped an address saw "Invited"
// forever, and the reason -- sitting in email_last_error the whole time -- was reachable
// by no RPC and named nowhere in this file.
//
// THE WORD GOES IN STATUS BECAUSE THAT IS WHERE AN ADMINISTRATOR ALREADY LOOKS, and
// because the founder rule of 2026-08-14 leaves it nowhere else: a hint may hold an
// explanation, and may never hold the only notice that something is wrong. A bad row
// reads "Invited - not delivered"; a healthy one still reads "Invited".
//
// IT WARNS AND IT DOES NOT BLOCK (Carl, A48). Most bounces are transient -- a full
// mailbox, a mail server misconfigured for a week -- and blocking a re-send would strand a
// real parent behind a machine's judgement. The never-deliverable case is already refused
// at the builder. Nothing here touches memberActions, which gates Re-send on
// isLiveInvitationStatus(member_status) alone, and a bounce moves neither member_status
// nor email_state; the sentence below tells the administrator so in as many words.
//
// 'accepted' AND 'delivered' ARE BOTH HEALTHY AND BOTH READ "Invited". The server keeps
// them apart because only the second is evidence anything reached a mail server, which is
// what A58's fail-closed billing rule will have to stand on. That distinction is worth
// nothing to somebody scanning a roster for a person, so it costs this column no pixels.
const DELIVERY_STATUSES_WITHOUT_FAULT = new Set([
  // Nothing has been emailed. member_status already says why in full ("Waiting for a
  // photographer seat"), and a second word for one state would be the same notice twice.
  "not_sent",
  "in_flight",
  "accepted",
  "delivered",
]);

const DELIVERY_STILL_RESENDABLE =
  "Re-sending is still open - most bounces are temporary, and the addresses that could never work are refused before we try.";

export function deliveryFault(row) {
  if (row.row_kind !== "invitation") return null;
  const status = row.delivery_status;

  // A status this console cannot read is a fault, exactly as flowFault and
  // memberStatusLabel treat their own unreadable states: the one row whose standing we
  // cannot determine must not be the one row that looks healthy. `undefined` reaches here
  // when the server is older than this console and its function returns no such column --
  // a real deployment fault, and the sentence names it rather than leaving somebody to
  // guess why every invitation lit up at once.
  if (status === undefined) {
    return {
      word: "delivery unknown",
      why: "This console asked what became of the invitation email and the server did not answer, which usually means it is running an older version of the Members read. The invitation itself is unaffected.",
    };
  }
  if (status === null || status === "") {
    return {
      word: "delivery unknown",
      why: "No delivery state was recorded for this invitation, so we cannot tell you whether it arrived.",
    };
  }
  if (DELIVERY_STATUSES_WITHOUT_FAULT.has(status)) return null;
  if (status === "not_delivered") {
    return { word: "not delivered", why: deliveryFailureReason(row) };
  }
  // 'unknown' from the server, or a word added there that this console has never heard
  // of. Both mean the same thing to a reader and get the same honest answer.
  return {
    word: "delivery unknown",
    why: `The server reported a delivery state this console does not recognise ("${status}"), so we cannot tell you whether the invitation arrived.`,
  };
}

// THE SENTENCE BEHIND THE WORD. delivery_detail is the receiving mail server's own verdict
// (as Resend worded it) when the mail bounced, or our note of a send that never got out.
// It is often absent -- a bounce with no message, a failure recorded before A48 -- and a
// reason we do not have is not a reason to invent, so the fallback says only what is
// certainly true and then says what can be done about it.
export function deliveryFailureReason(row) {
  const detail = typeof row.delivery_detail === "string" ? row.delivery_detail.trim() : "";
  if (detail) return `The invitation did not reach them: ${detail} ${DELIVERY_STILL_RESENDABLE}`;
  return `The invitation did not reach them, and no reason was recorded. ${DELIVERY_STILL_RESENDABLE}`;
}

// The Flow states that are faults, gated on the row HAVING a Flow position at all.
//
// The gate is flow_bundled_gb, exactly as renderFlowBar and flowWords gate: all six
// Flow columns are null for a member with no photographer seat, and a Flow word
// about somebody who cannot publish in the first place would be an invention.
export function flowFault(row) {
  if (row.flow_bundled_gb === null || row.flow_bundled_gb === undefined) return null;
  switch (row.flow_state) {
    case "ok":
    case "warning":
    case "critical":
      return null;
    case "grace":
      return { word: "over Flow", why: flowStateNote(row) };
    case "paused":
      return { word: "paused", why: flowStateNote(row) };
    default:
      // Null, blank, or a state added server-side that this console has never heard
      // of. member_status gets a visible "No status recorded" for the identical
      // condition (memberStatusLabel); the Flow state is owed the same, or the one
      // row whose state we cannot read is the one row that looks healthy.
      return { word: "Flow unknown", why: flowStateNote(row) };
  }
}

// The Status cell: the state word, then every fault word, then a hint carrying the
// explanations. A row with nothing wrong and nothing to add is a single word.
function statusCell(row, rows, options) {
  const faults = memberFaults(row, rows, options);
  const words = [memberStatusLabel(row), ...faults.map((f) => f.word)];
  const detail = [...faults.map((f) => f.why), memberStatusDetail(row)].filter(Boolean);
  return `<td class="status">${escapeHtml(words.join(" - "))}${tip(
    detail,
    `Why this row says ${words.join(" - ")}`,
  )}</td>`;
}

export function renderMemberRows(rows, viewerAccountId, options = {}) {
  const { canAdmin = false, dash = null } = options;
  return rows
    .map((row) => {
      const invitation = row.row_kind === "invitation";
      const isYou = Boolean(viewerAccountId) && row.account_id === viewerAccountId;
      // A30. THREE STATES, NOT TWO. An invitation row can now have an address, have
      // NEVER had one (a cohort link), or have HAD one that the retention sweep let go
      // thirty days after it died -- and the last two must not share a sentence. See
      // ADDRESS_FORGOTTEN_LABEL.
      const primary = invitation
        ? row.address ||
          (row.address_status === "address_forgotten"
            ? ADDRESS_FORGOTTEN_LABEL
            : "No address on the invitation")
        : accountLabel(row.account_id, viewerAccountId, rows);
      const whoClass = isYou ? "you" : row.address ? "email" : "id";

      // THE ADDRESS, ALONE, AND NEVER SHORTENED. Every sub-line this cell used to
      // carry is in the Comment column or the Status hint now.
      const title = invitation ? "" : ` title="${escapeHtml(row.account_id)}"`;
      const who = `<td class="${whoClass}"${title}>${escapeHtml(primary)}</td>`;

      const status = statusCell(row, rows, { dash, canAdmin });

      // ONE LINE, CLIPPED, WITH THE WHOLE OF IT IN THE HINT. The notes are joined
      // rather than picked between: the first one is what there is room for, and a
      // reader who wants the rest asks for it.
      const notes = memberNotes(row, rows, viewerAccountId);
      const comment = `<td class="comment">${
        notes.length === 0
          ? ""
          : `<span class="line">${escapeHtml(notes.join(" · "))}</span>${tip(
              notes,
              "Everything recorded about this row",
            )}`
      }</td>`;

      // THE LICENCE COLUMN ABSORBED "THEIR FLOW". The bar renders UNDER the control
      // in the same cell, and the strip is reserved on every row -- including rows
      // that have no bar -- so eleven rows are eleven identical heights.
      const licence = `<td class="lic"><span class="lic-cell">${
        canAdmin ? licenceControl(row, dash) : escapeHtml(readOnlyLicenceLabel(row))
      }${tip(licenceWords(row, dash), "About this licence")}<span class="flowstrip">${renderFlowBar(
        row,
      )}</span>${
        canAdmin ? `<span class="transient" aria-live="polite"></span>` : ""
      }</span></td>`;

      // NOT class="role". console.css already ships a .role -- the uppercase muted
      // badge beside the Organisation name -- and a table cell wearing that name
      // would silently take its 12px uppercase treatment.
      const role = `<td class="role-cell">${escapeHtml(roleLabel(row.role))}</td>`;
      const actions = canAdmin ? `<td class="actions">${memberActions(row, isYou)}</td>` : "";
      return `<tr>${who}${status}${comment}${licence}${role}${actions}</tr>`;
    })
    .join("");
}

// GLYPHS, WITH HINTS SAYING WHAT THEY DO (founder answer, 2026-08-14). Words in
// this column cost about 240px of a budget that has none to spare, and every act
// here is one an admin performs rarely and reads never.
//
// The data-act values are UNCHANGED and must stay so: the delegation in main.js
// reads data-act and never the label, so the wiring did not move when the labels
// became marks.
function memberActions(row, isYou) {
  if (row.row_kind === "invitation") {
    // A cancelled or expired invitation has nothing left to do to it. Re-inviting
    // is done from the panel above, which is also where the address is typed.
    // A28: A SET, NOT AN INEQUALITY AGAINST ONE WORD. The three awaiting-a-seat
    // standings are live invitations, and testing `!== awaiting_email_verification`
    // here would have taken Cancel away from the only rows nobody has been emailed.
    if (!isLiveInvitationStatus(row.member_status)) {
      return `<span class="muted">Nothing to do</span>`;
    }
    const token = row.invitation_id;
    const cancel = iconButton({
      act: "cancel-invitation",
      data: { token },
      label: "Cancel the invitation",
      icon: "cancel",
    });
    // A28: NO Re-send on a row that was never sent. There is no second copy of an
    // email nobody got, and the server refuses it in its own words -- offering the
    // button anyway would be the console inviting a refusal, which is exactly what
    // every other disabled control on this screen exists to avoid. The way to send
    // this one is the licence control on the same row.
    //
    // Copy-the-link goes with it: the link is the invitation and it exists, but
    // handing it over privately would route around the seat the row is waiting for.
    if (isAwaitingSeatStatus(row.member_status)) return cancel;
    return `${inviteCopyButton(token)}${iconButton({
      act: "resend-invitation",
      data: { invitation: token },
      label: "Re-send invite",
      icon: "resend",
    })}${cancel}`;
  }
  // A29: there is no Reinstate control, because there is nothing to reinstate.
  // Removal deletes the membership row, so a removed person is not on this table at
  // all and coming back is an ordinary invitation typed into the panel above.
  if (isYou) {
    // The sentence is unchanged and now sits in a hint, because on the one row that
    // offers nothing to press it was the widest thing in the column.
    return `<span class="muted">&mdash;</span>${tip(
      ["Change your own role from another admin's account."],
      "Why there is nothing to press on your own row",
    )}`;
  }
  const nextRole = row.role === "admin" ? "member" : "admin";
  const label = row.role === "admin" ? "Make a Member" : "Make a Seat Admin";
  return `${iconButton({
    act: "role",
    data: { account: row.account_id, role: nextRole },
    label,
    icon: row.role === "admin" ? "demote" : "promote",
  })}${iconButton({
    act: "remove",
    data: { account: row.account_id },
    label: "Remove from the Organisation",
    icon: "remove",
  })}`;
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

  // IT NO LONGER POINTS ANYWHERE. This body used to read "Top one up below", which was
  // true while the top-up controls were a region under the pack. The pack now sits
  // INSIDE the invoice, directly beneath the Flow line that tops it up -- so "below"
  // was pointing backwards -- and the same sentence is also printed on the fallback
  // that renders when the billing read failed, where there is nothing to top up with
  // at all. A statement that is true in both places is worth more than a direction
  // that is wrong in one of them.
  if (!expires && balance <= 0) {
    return {
      headline: "No prepaid Flow pack",
      body: "Each seat still carries its own 200 GB",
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

// THE MINUS BUTTON STAYS LIVE AT THE FLOOR AND SAYS WHY (founder decision,
// 2026-08-14). It used to be `disabled` there, and that is the dead end this page
// replaces.
//
// A greyed-out control tells an administrator that something is wrong and refuses to
// say what, so they press it again, then look for a setting, then write to us. A live
// control that answers on contact turns the same constraint into an instruction and
// names the place to go and fix it: "7 are in use: 5 handed out, 2 held for
// invitations. Take a seat back on the Members page to go lower." The message appears
// on the press and fades, because it is an answer to an action rather than a standing
// condition -- the standing fact ("7 in use") is always visible under the figure.
//
// This is the same reasoning that made the licence toggles aria-disabled rather than
// disabled: a `disabled` button is not focusable, so its reason is unreachable by
// keyboard entirely. Here the button is not even aria-disabled -- at the floor it is
// an ordinary live button whose press produces a sentence instead of a decrement.
//
// data-floor CARRIES THE SENTENCE and data-transient NAMES THE SLOT IT GOES IN.
// main.js decides nothing about the words; it only moves them.
//
// THE PACK NOW HAS A MINUS TOO (2026-08-18, the invoice fold). It used to have no
// decrease control at all, because a pack was bought from a row of round-size buttons
// and a permanently dead minus would have been furniture rather than information. A
// pack is a LINE ITEM on this invoice now, and a line item has a quantity you step --
// so it gets the same control as the seats, with the same live floor. Its floor is
// nothing to add, because a pack rolls over and cannot be given back, and the press
// says exactly that. See the 2026-08-18 amendment to ADR-0042 section 2.6.
//
// THE STEPPED FIGURE IS THE ONE NUMBER ON THIS PAGE ALLOWED THE ACTION COLOUR, and it
// is allowed it only while it is NOT YET TRUE. `stepping` is set when the target
// differs from what the Organisation actually holds; console.css turns that value
// blue on it, and it goes back to fg the moment the order is placed. The floor
// marker, the line amounts and every total stay fg or muted -- see the exception
// recorded above the Licences block in console.css.
//
// THE FLOOR MARKER RIDES INSIDE THE CAPTION rather than appearing beneath it. A
// sentence that appears and disappears under a stepper changes the height of its row,
// and this table is scanned down a column -- so the marker goes into a line that is
// always there. It is fg rather than the action colour: a floor is a standing fact
// about the data, it is not pressable, and a reader who tried to press it would have
// been told a small lie.
function stepper(field, value, options) {
  const {
    caption = "",
    floor = null,
    atFloor = false,
    decreaseLabel,
    increaseLabel,
    step = 1,
    stepping = false,
  } = options;
  const name = escapeHtml(field);
  const floorAttr = floor ? ` data-floor="${escapeHtml(floor)}"` : "";
  const mark = atFloor ? ` <span class="atfloor">— the floor</span>` : "";
  const under = caption ? `<small>${escapeHtml(caption)}${mark}</small>` : "";
  return `<div class="stepper${
    stepping ? " stepping" : ""
  }"><button type="button" class="btn quiet small" data-act="step" data-field="${name}" data-delta="${-step}"${floorAttr} aria-label="${escapeHtml(
    decreaseLabel,
  )}">&minus;</button><span class="figure"><b class="val">${escapeHtml(
    value,
  )}</b>${under}</span><button type="button" class="btn quiet small" data-act="step" data-field="${name}" data-delta="${step}" aria-label="${escapeHtml(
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

// Quiet breadcrumb, and the FIRST rung is the way out of the Organisation (A65):
//
//   overview   Your Organisations / Greenfield Preparatory · 12 members · 48 seats
//   room       Your Organisations / Greenfield Preparatory / Members
//
// THE PICKER RUNG IS UNCONDITIONAL, and this function is deliberately not told how
// many Organisations the reader is in. A rung that appears on somebody's second
// Organisation and not on their first is a rung nobody learns is there, and the
// picker lists one Organisation perfectly well. The full reasoning, and the older
// rule it replaced, is recorded against #org-crumb in index.html.
//
// Both rungs are BUTTONS carrying data-act, dispatched by the listener on #org-crumb
// in main.js: the crumb sits outside #admin-region -- a plain member gets a header
// and a crumb and nothing else -- so it cannot ride the admin region's dispatcher.
export function renderOrgCrumb({ orgName, room, memberCount, seatCount }) {
  const name = escapeHtml(orgName ?? "");
  const picker =
    `<button type="button" class="crumb-link" data-act="back-picker">Your Organisations</button>` +
    `<span class="sep">/</span>`;
  if (!room || room === "overview") {
    const meta = [];
    if (memberCount != null && memberCount !== "") meta.push(`${escapeHtml(memberCount)} members`);
    if (seatCount != null && seatCount !== "") meta.push(`${escapeHtml(seatCount)} seats`);
    const metaHtml = meta.length
      ? `<span class="meta">· ${meta.join(" · ")}</span>`
      : "";
    return `${picker}<span class="here">${name}</span>${metaHtml}`;
  }
  const roomLabel =
    room === "licenses" ? "Licenses" : room === "members" ? "Members" : room === "audit" ? "Audit log" : String(room);
  return `${picker}<button type="button" class="crumb-link" data-act="back-overview">${name}</button><span class="sep">/</span><span class="here">${escapeHtml(roomLabel)}</span>`;
}

// ---------------------------------------------------------------------------
// THE LICENCES PAGE
// ---------------------------------------------------------------------------
//
// Three jobs, in this order, and nothing else
// (docs/organisation-licences-page-design.md §1):
//
//   1. show clearly what licensing the Organisation owns;
//   2. show what their current financial commitment is -- one number, arrived at
//      honestly, that a bursar can put in a budget;
//   3. give an easy way to add to it, and immediately see what the NEW commitment
//      would be, before committing rather than after.
//
// WHAT THIS REPLACES. The room used to be two stat tiles, three stepper cards and a
// basket ending in "Request these changes", under the line "Nothing is charged and
// nothing changes yet. There is no payment rail for an Organisation, so this records
// what you want and we come back to you." That was an accurate description of what
// the code did, and it is the wrong thing to show a person spending money: nobody
// buying anything anywhere else recognises the gesture. A school administrator adding
// three teacher seats expects to add three teacher seats. So the page is an ORDER --
// you add to what you own, you see the new monthly figure, you place it, and it is
// invoiced.
//
// The copy and the provisioning shipped together, deliberately and necessarily: the
// old RPC's own header instructed the console never to imply a purchase over a
// function that records an intention, which was correct, and made "Seats go live at
// once" unshippable until place_organisation_seat_order existed to make it true.
//
// THE CONSOLE RENDERS, AND IT DOES NOT COMPUTE. Every rand on this page arrives from
// the server already worked out -- the standing lines from get_organisation_billing,
// the pending line from quote_organisation_seat_order, the top-up prices from
// list_organisation_flow_topups. Nothing here multiplies a seat count by a price. The
// server rounds in a CHAIN, each line from the rounded line above it, so a browser
// doing the same sum in parallel gets every line individually right and the total out
// by a cent at some discounts -- and the page would then quote one figure while the
// order recorded another, on the one screen in the product built for somebody
// spending money.
//
// AND SINCE 2026-08-18 IT IS ONE INVOICE RATHER THAN THREE BLOCKS. What you own,
// Flow, and Add to it were three regions describing one purchase; they are now one
// heading, one table and one Update licences at its foot. renderInvoice's header
// carries the reasoning, the column order and what the Available column's removal
// bought.
//
// EXPLANATIONS LIVE IN TIPS, NOT PARAGRAPHS. Carl's instruction: avoid masses of text
// explaining things on the page directly. Every explanation here sits behind the
// shared tip() mark, which answers to tap as well as hover -- a school administrator
// on an iPad is not an edge case.

// A money line at the foot of a group. The discount and the tax rows are each
// RENDERED ONLY WHEN THEY APPLY, and that is the same rule for the same reason:
// a row reading "Discount R0.00" invites "how do I get one?", which is a sales
// conversation rather than a console, and a row reading "VAT R0.00" is a question
// about our tax registration that no screen should be asking on our behalf.
//
// FOUR COLUMNS OF LABEL AND ONE OF MONEY. The invoice is five columns wide
// (Description, Used, Owned, Each, Amount), and a foot line is a label spanning
// everything but the money.
function footRow(label, amount, options = {}) {
  const { first = false, total = false, tipLines = null, tipLabel = "", was = null } = options;
  const classes = ["foot", first ? "first" : "", total ? "total" : ""].filter(Boolean).join(" ");
  const mark = tipLines ? tip(tipLines, tipLabel) : "";
  const wasLine = was ? `<small class="was">${escapeHtml(was)}</small>` : "";
  return `<tr class="${classes}"><td colspan="4">${escapeHtml(label)}${mark}</td><td class="num">${escapeHtml(
    amount,
  )}${wasLine}</td></tr>`;
}

// THE SHARED PACK, DRAWN. The bar, the balance and the runway, as one block, so the
// invoice's Flow line and the no-money fallback below cannot describe the same pack
// in two different shapes.
//
// ONE BALANCE AND ONE DATE, because that is what the data model holds and pretending
// otherwise would be a screen inventing a ledger. organisation_flow_pack is one row
// per Organisation; every credit accumulates the balance and REPLACES the expiry,
// because a balance has one runway and the newest purchase sets it.
//
// THE ROLLOVER SENTENCE IS TRUE OF A LIVE PACK AND FALSE BESIDE A LAPSED ONE, so it
// is not printed beside a lapsed one. Top-ups really do merge into one balance and
// the newest really does carry the whole balance with it -- but only while you keep
// topping up. A balance allowed to run past its date is gone, and telling a school
// that nothing it has bought expires, on the very screen saying its pack ran out,
// would be the console contradicting itself.
//
// Expiry is decided from the clock the CALLER supplied, exactly as packStatement
// decides it, so the headline and the runway line cannot disagree. With no clock
// neither of them guesses.
function packBlock(dash, nowMs) {
  const pack = packStatement(dash, nowMs);
  const balance = num(dash?.pack_settled_balance_gb);
  const available = num(dash?.pack_available_gb);
  const percent = balance > 0 ? clampPercent((available / balance) * 100) : 0;
  const expires = dash?.pack_expires_at ?? null;
  const expired =
    expires && nowMs !== undefined && nowMs !== null && Date.parse(expires) < nowMs;

  let runway;
  if (!expires) {
    runway = `of ${gb(balance)} GB`;
  } else if (expired) {
    runway = `of ${gb(balance)} GB · runway ended ${asDate(expires)}${tip(
      [
        "A balance allowed to run past its date is gone. The next top-up starts from what was still live at the time, not from everything ever bought.",
      ],
      "About the runway",
    )}`;
  } else {
    runway = `of ${gb(balance)} GB · runway ends ${asDate(expires)}${tip(
      [
        "Top-ups merge into one balance, and the newest carries the whole balance with it — so nothing you have bought expires while you keep topping up.",
        "That holds while you keep topping up. A balance allowed to run past its date is gone, and the next top-up starts from what was still live at the time.",
      ],
      "About the runway",
    )}`;
  }

  return `<div class="packbar"><i style="width:${percent}%"></i></div>
    <div class="packline"><b>${escapeHtml(pack.headline)}</b> <span class="runway">${runway}</span></div>`;
}

// WHAT WAS BOUGHT AND WHEN. The label beside the accumulator, and nothing here
// computes an entitlement from it.
function flowHistory(topups) {
  const list = Array.isArray(topups) ? topups : [];
  if (list.length === 0) return "";
  return `<div class="topups">
      <table>
        <thead><tr><th>Top-up</th><th class="num">Size</th><th class="num">Paid</th><th>Runway ran to</th></tr></thead>
        <tbody>${list
          .map(
            (t) => `<tr>
              <td>${escapeHtml(asDate(t.credited_at))}</td>
              <td class="num">${escapeHtml(gb(t.gb))} GB</td>
              <td class="num">${escapeHtml(rands(t.amount_incl_vat))}</td>
              <td>${escapeHtml(asDate(t.expires_at))}</td>
            </tr>`,
          )
          .join("")}</tbody>
      </table>
    </div>`;
}

// FIFTY GIGABYTES A PRESS. ADR-0042 section 2.6 priced Flow flat and proportional at
// R0.50/GB and sold it as round packs of 100, 250, 500 and 1000; the 2026-08-18
// amendment keeps the rate and drops the round sizes, because a pack that cannot be
// stepped cannot be a line item on an invoice. Fifty is the step because it is the
// largest number that still reaches every one of the old pack sizes exactly, so
// nothing an Organisation could buy before is now unreachable.
const PACK_STEP_GB = 50;

// THE INVOICE. One heading, one table, two groups -- what recurs every month, and
// what is charged once.
//
// WHAT THIS REPLACES, AND WHY (Carl, 2026-08-18). The room used to be three blocks:
// a "What you own" table, a separate Flow region, and an "Add to it" panel of
// steppers and pack buttons under them. Every one of those blocks was about the same
// purchase, and an administrator comparing "what am I paying" against "what would I
// pay" had to hold two tables in their head and scroll between them. So it is ONE
// invoice: a line item per thing bought, a quantity you step in place, a price each,
// a line amount, and a total that sums them. The instruction was that it should read
// like the invoice somebody would actually receive, and an invoice does not have an
// order form stapled to the back of it.
//
// THE AVAILABLE COLUMN IS GONE. Owned minus Used is a subtraction the eye does on
// its own, and a third number spending a column to say it made the row harder to
// scan rather than easier. The same fact is now structural instead of arithmetic:
// Used IS the floor the stepper cannot go below, and it is said in the Used cell's
// hint.
//
// USED COMES BEFORE OWNED. What is in use is the fact an administrator arrives with;
// what is owned is the thing they are about to change. Read left to right, the row
// now says "four are in use, you own eight, they cost R99 each, that is R792".
//
// USED IS ASSIGNED PLUS HELD (0117). A seat reserved for somebody who has been
// invited is out of the pool exactly as an assigned one is, so a Used that counted
// only assignees would offer a seat that cannot be handed to anybody. The Used cell's
// hint names BOTH halves, because sending somebody to the Members page to find an
// assignee who does not exist is worse than saying nothing.
//
// THE MONTHLY FIGURE IS COMPUTED FROM WHAT IS OWNED, NOT FROM WHAT IS HANDED OUT. An
// Organisation pays for the seat it bought whether or not a person is sitting in it.
//
// THE QUANTITY MOVES AT ONCE AND THE MONEY DOES NOT, AND THAT SPLIT IS THE DESIGN.
// Carl asked for the totals to recompute in real time as you step, and they do -- but
// the recomputation is the SERVER'S. The stepped figure updates under the finger,
// in the action colour, because it is a request rather than a holding; every rand
// beside it waits for quote_organisation_seat_order to answer for exactly the counts
// on screen. The server rounds in a CHAIN, each line from the rounded line above it,
// so a browser doing the same sum in parallel gets every line individually right and
// the total out by a cent at some discounts -- and the page would then quote one
// figure while the order recorded another, on the one screen in the product built for
// somebody spending money. A round trip per press is the cost, and it is paid
// knowingly (quote_organisation_seat_order's own header says so).
//
// AT REST THE ONCE-OFF GROUP IS EM DASHES, NOT ZEROS. Nothing has been added, so
// there is no figure -- and "R0.00" on four lines of an invoice reads as a charge of
// nothing rather than as an absence. rands(null) already yields the em dash the rest
// of the console uses for a figure that is not there.
export function renderInvoice(billing, options = {}) {
  const b = billing ?? {};
  const {
    dash = null,
    targets = null,
    quote = null,
    quoteState = "ready",
    nowMs = null,
    photographerLine = "",
  } = options;

  // With no basket the target IS what is owned, which is what pendingTargets returns
  // for an untouched one.
  const t = targets ?? pendingTargets(null, b);

  const pOwned = num(b.photographer_seats_owned);
  const sOwned = num(b.streaming_seats_owned);
  const pUsed = num(b.photographer_seats_assigned) + num(b.photographer_seats_held);
  const sUsed = num(b.streaming_seats_assigned) + num(b.streaming_seats_held);
  const packGb = num(t.topupGb);

  // A QUOTE IS ONLY EVER FOR WHAT IS ON SCREEN. main.js clears it the moment a press
  // changes the counts and only lets the newest answer paint, so "there is a quote
  // and it is ready" is the whole of the test: while one is in flight the standing
  // figures stay up, because they are still what the Organisation is paying.
  const priced = quoteState === "ready" && quote != null;
  const m = priced ? quote : b;

  // What a line used to cost, under what it would cost. Rendered only when the two
  // actually differ -- an unchanged line with "was R1 960.00" beneath it is noise.
  const wasOf = (key) => {
    if (!priced) return null;
    const now = Number(quote[key]);
    const before = Number(b[key]);
    if (!Number.isFinite(now) || !Number.isFinite(before) || now === before) return null;
    return `was ${rands(before)}`;
  };

  // THE FLOOR NAMES BOTH HALVES OF WHAT IS OUT OF THE POOL. A seat handed out
  // belongs to somebody who is here; a seat held belongs to an invitation for
  // somebody who is not. Both are equally gone, but a message that said only
  // "handed out" would send an administrator to the Members page hunting an
  // assignee who does not exist -- and the remedy for the second half is a
  // different act, so the sentence names it.
  const floorSentence = (assigned, held) => {
    const used = assigned + held;
    // NOBODY HOLDS ONE AND THE TARGET IS ALREADY ZERO. The other two sentences both
    // tell the administrator to go and take a seat back, which here would send them
    // to the Members page to undo something nobody has done. A seat count cannot be
    // negative, and saying so is the whole of the answer.
    if (used === 0) {
      return "Nobody is holding one, and a seat count cannot go below zero.";
    }
    if (held <= 0) {
      return `${used} ${used === 1 ? "seat is" : "seats are"} in use, all handed out. Take one back on the Members page to go lower.`;
    }
    return `${used} in use: ${assigned} handed out, ${held} held for ${
      held === 1 ? "an invitation" : "invitations"
    }. Take a seat back or cancel an invitation on the Members page to go lower.`;
  };

  // Every line row is the same five cells, so a reader scans a column rather than
  // decoding a layout. The transient sits INSIDE the quantity cell, absolutely
  // positioned, so a row that has something to say is not a row that changes height.
  const lineRow = (r) => `<tr>
      <td class="name">${escapeHtml(r.label)}${tip(r.tip, r.tipLabel)}</td>
      <td class="num">${escapeHtml(r.used)}${tip(r.usedTip, r.usedTipLabel)}</td>
      <td class="qty">${r.stepper}<p class="floor transient" data-transient="${escapeHtml(
        r.key,
      )}" aria-live="polite"></p></td>
      <td class="num">${escapeHtml(r.each)}<small>${escapeHtml(r.eachNote)}</small></td>
      <td class="num">${escapeHtml(rands(r.amount))}${
        r.was ? `<small class="was">${escapeHtml(r.was)}</small>` : ""
      }</td>
    </tr>`;

  const seatRow = (key, label, owned, used, assigned, held, unit, amount, target) =>
    lineRow({
      key,
      label,
      tip:
        key === "photographer"
          ? [
              "Shoot and publish. Includes Streaming, and 200 GB of Flow per calendar month.",
              // THE 200 GB BELONGS TO THE SEAT, and the sentence must not reach for
              // the word "allowance" to say so -- the blunt guard in the test file
              // cannot tell a per-seat allowance from an Organisation-wide one, and an
              // Organisation-wide one is the pooled reading ADR-0055 section 2.3's
              // amendment reverses. This console's vocabulary is Flow, seats and pack.
              "The 200 GB belongs to the seat, not to whoever is holding it, so moving a seat mid-month does not fund it twice.",
            ]
          : ["Receive photos. Never metered for Flow."],
      tipLabel: `About the ${label} licence`,
      used,
      usedTip: [
        seatsOutLine(assigned, held, owned),
        "Used is the floor: Owned cannot be stepped below it.",
      ],
      usedTipLabel: `What ${label} seats are in use`,
      stepper: stepper(key, target, {
        caption: `${used} in use`,
        floor: target <= used ? floorSentence(assigned, held) : null,
        atFloor: target <= used,
        stepping: target !== owned,
        decreaseLabel: `One fewer ${label} seat`,
        increaseLabel: `One more ${label} seat`,
      }),
      each: rands(unit),
      // "BEFORE VAT" IS SAID ONLY WHERE THERE IS VAT. It is the same rule the tax
      // foot line follows and it is here for the same reason: on an invoice with no
      // tax line, "before VAT" beside every price is a question about our tax
      // registration that no screen should be asking on our behalf.
      eachNote: num(b.vat_rate_percent) > 0 ? "a month, before VAT" : "a month",
      amount: amount,
      was: wasOf(`${key}_monthly_ex_vat`),
    });

  const monthly = `${seatRow(
    "photographer",
    "Photographer",
    pOwned,
    pUsed,
    num(b.photographer_seats_assigned),
    num(b.photographer_seats_held),
    b.photographer_unit_ex_vat,
    m.photographer_monthly_ex_vat,
    t.photographer,
  )}${seatRow(
    "streaming",
    "Streaming",
    sOwned,
    sUsed,
    num(b.streaming_seats_assigned),
    num(b.streaming_seats_held),
    b.streaming_unit_ex_vat,
    m.streaming_monthly_ex_vat,
    t.streaming,
  )}`;

  const feet = [footRow("Subtotal", rands(m.monthly_subtotal_ex_vat), { first: true })];
  if (b.discount_applies) {
    feet.push(
      footRow(`Discount, ${gb(b.discount_percent)}%`, rands(-num(m.monthly_discount_ex_vat)), {
        tipLines: [
          "Agreed with myClick. It cannot be changed from this console — ask your contact if it needs to.",
        ],
        tipLabel: "About this discount",
      }),
    );
  }
  // The rate is the server's, never typed here. When it is zero the line is not
  // rendered at all and the total equals the discounted subtotal -- the same rule
  // the discount line follows, for the same reason.
  if (num(b.vat_rate_percent) > 0) {
    feet.push(
      footRow(`VAT, ${gb(b.vat_rate_percent)}%`, rands(m.monthly_vat_amount), {
        tipLines: [
          "Charged on the discounted amount, not on the list price.",
          // "school" is deliberately not the word: an Organisation is the noun, and a
          // school is one kind of one. The guard in views.test.mjs is what keeps that
          // true in copy rather than only in the documents.
          "It is on its own line because you reclaim it, and a finance office needs to see it separately.",
        ],
        tipLabel: "About this tax",
      }),
    );
  }
  // THE ONE LINE THAT SAYS WHAT THE MONEY IS DOING RIGHT NOW. A quote in flight and a
  // quote that failed are both states an administrator is entitled to see ON the
  // figure they are watching, not only in the block below the table -- and the slot
  // is the same one the "was" line uses, so nothing moves when it fills.
  const totalNote =
    quoteState === "working"
      ? "working out the new total…"
      : quoteState === "failed"
        ? "we could not price that — this is still what you are paying"
        : wasOf("monthly_total_incl_vat");
  feet.push(
    footRow("Total a month", rands(m.monthly_total_incl_vat), { total: true, was: totalNote }),
  );

  // THE SOFT CAP, ON THE LINE IT IS ABOUT. It appears under Total a month the moment a
  // step crosses the cap and goes again if a step comes back under. The order still
  // goes through, so nothing is disabled and no figure turns red -- a cap that blocked
  // would be a limit, and this is a phone call.
  if (priced && quote.exceeds_soft_cap) {
    feet.push(
      `<tr class="foot capnote-row"><td colspan="5">This takes you past ${escapeHtml(
        rands(quote.soft_cap_amount_incl_vat),
      )} a month. The order still goes through and your seats still go live — we are told about it, and somebody here will be in touch.</td></tr>`,
    );
  }

  // FLOW IS A LINE ITEM ON THE SAME INVOICE, in its own group because it is charged
  // once rather than every month. It used to be a region of its own with a row of
  // round-size buttons under it, which is why the page read as two purchases.
  //
  // WHAT IS "USED" ON A PACK IS WHAT HAS BEEN DRAWN OFF IT, which is the settled
  // balance less what is still there -- the same subtraction the overview card's Flow
  // metric prints, so the two cannot disagree. With no dashboard read it is the
  // console's em dash for a figure that is not there, exactly as an absent rand is:
  // a confident "0 GB" over a read that did not happen would be the honest-looking
  // zero this page refuses everywhere else.
  const packDrawn = dash
    ? `${gb(Math.max(0, num(dash.pack_settled_balance_gb) - num(dash.pack_available_gb)))} GB`
    : MONEY_UNKNOWN;
  const packRow = lineRow({
    key: "topupGb",
    label: "Flow top-up",
    tip: [
      "Each Photographer licence carries 200 GB a month, private to its holder.",
      "A pack is bought once, shared across the Organisation, and drawn on only after a photographer has spent their own 200 GB.",
    ],
    tipLabel: "About Flow",
    used: packDrawn,
    usedTip: [
      "Drawn from the shared pack this period.",
      "A pack only goes up, so the floor here is nothing to add.",
    ],
    usedTipLabel: "What Flow has been drawn",
    stepper: stepper("topupGb", packGb, {
      caption: "GB to add",
      floor:
        packGb <= 0
          ? "A pack only goes up. Nothing you have already bought can be given back."
          : null,
      atFloor: packGb <= 0,
      stepping: packGb > 0,
      step: PACK_STEP_GB,
      decreaseLabel: `${PACK_STEP_GB} GB less Flow`,
      increaseLabel: `${PACK_STEP_GB} GB more Flow`,
    }),
    // THE FLAT RATE IS PUBLISHED, NOT COMPUTED. R0.50 a GB is ADR-0042 section 2.6's
    // price and get_organisation_billing does not return it, so it is written here
    // exactly as it was written in the block this replaces. Nothing multiplies it:
    // the Amount beside it is the server's quote or it is an em dash.
    each: "R0.50",
    eachNote: num(b.vat_rate_percent) > 0 ? "a GB, flat, before VAT" : "a GB, flat",
    amount: priced && packGb > 0 ? quote.pack_subtotal_ex_vat : null,
    was: null,
  });

  const packFeet = [
    footRow("Subtotal", rands(priced && packGb > 0 ? quote.pack_subtotal_ex_vat : null), {
      first: true,
    }),
  ];
  if (num(b.vat_rate_percent) > 0) {
    packFeet.push(
      footRow(
        `VAT, ${gb(b.vat_rate_percent)}%`,
        rands(priced && packGb > 0 ? quote.pack_vat_amount : null),
      ),
    );
  }
  packFeet.push(
    footRow("Total once off", rands(priced && packGb > 0 ? quote.pack_total_incl_vat : null), {
      total: true,
    }),
  );

  // The pack's own state, under the line that adds to it: what is left, the runway,
  // and how many photographers are actually drawing on it. It is the context for
  // "how much should I add", so it sits with the control rather than a screenful away.
  const packState = `<tr class="packcap"><td colspan="5">${packBlock(dash, nowMs)}${
    photographerLine ? `<p class="status-line">${escapeHtml(photographerLine)}</p>` : ""
  }</td></tr>`;

  return `<h2>Licences and Flow${tip(
    [
      "A licence is the right to a role, never the grant of it.",
      "Assigning one does not make somebody a photographer of anyone's children — they still ask, and the Click's admin still approves.",
    ],
    "About licences",
  )}</h2>
    <div class="inv">
      <table>
        <!-- AN INVOICE IS READ RIGHT TO LEFT ONCE THE EYE HAS THE DESCRIPTION. The
             description takes the width and the four numeric columns are held narrow
             and together on the right, so Used, Owned and Amount can be compared
             without the eye crossing the page between them. -->
        <colgroup>
          <col style="width:42%" />
          <col style="width:10%" />
          <col style="width:20%" />
          <col style="width:14%" />
          <col style="width:14%" />
        </colgroup>
        <thead>
          <tr>
            <th>Description</th>
            <th class="num">Used</th>
            <th class="qty">Owned</th>
            <th class="num">Each</th>
            <th class="num">Amount</th>
          </tr>
        </thead>
        <tbody>
          <tr class="group first"><td colspan="5">Every month</td></tr>
          ${monthly}${feet.join("")}
          <tr class="group"><td colspan="5">Once off</td></tr>
          ${packRow}${packState}${packFeet.join("")}
        </tbody>
      </table>
    </div>`;
}

// FLOW WITH NO MONEY BESIDE IT. The billing read failed, so there is no invoice to
// draw -- but the pack is a different read that succeeded, and blanking it as well
// would hide a fact we hold. Nothing here can be bought: the steppers and the button
// live on the invoice, and the invoice is what is missing.
export function renderFlowRegion(dash, topups, nowMs) {
  return `<h2>Flow${tip(
    [
      "Each Photographer licence carries 200 GB a month, private to its holder.",
      "A pack is bought once, shared across the Organisation, and drawn on only after a photographer has spent their own 200 GB.",
    ],
    "About Flow",
  )}</h2>
    ${packBlock(dash, nowMs)}
    ${flowHistory(topups)}`;
}

// THE FOOT OF THE INVOICE, AND THE ONE PLACE ANYTHING IS APPLIED. Every line steps in
// place; this is where the whole invoice is committed, once, as an order.
//
// A CART ON THE SURFACE, ABSOLUTE TARGETS UNDERNEATH. The stepper's value IS the
// total the server will receive; these lines render the DIFFERENCE, with the target
// in brackets so nothing is hidden -- "+3 Photographer seats (8 to 11)". An
// administrator adding three seats is thinking "three more teachers", not "eleven",
// and the bracket is what makes the two readings visibly the same fact rather than
// two facts they have to trust are consistent.
//
// THE PENDING MONEY COMES FROM THE SERVER AND THE BUTTON WAITS FOR IT. quoteState is
// "ready" only when a quote for the counts CURRENTLY on screen has come back. While
// it is "working" the line says so and the button cannot be pressed -- because the
// page's third job is to show the new commitment BEFORE committing, and a button that
// could be pressed ahead of its own figure defeats it. When the quote failed the line
// says that too, in words, and the button stays shut: a page that offered to spend
// money it could not price would be worse than one that offered nothing.
function invoiceFoot(billing, targets, quote, quoteState) {
  const b = billing ?? {};
  const pOwned = num(b.photographer_seats_owned);
  const sOwned = num(b.streaming_seats_owned);

  const lines = [];
  const seatLine = (label, from, to) => {
    const d = to - from;
    if (d === 0) return;
    const n = Math.abs(d);
    lines.push(
      `${d > 0 ? "+" : "−"}${n} ${label} seat${n === 1 ? "" : "s"}  (${from} to ${to})`,
    );
  };
  seatLine("Photographer", pOwned, targets.photographer);
  seatLine("Streaming", sOwned, targets.streaming);
  if (num(targets.topupGb) > 0) {
    // The pack's own price rides on the quote, so this line names the size and the
    // money comes from the same server figure as everything else.
    lines.push(
      `${gb(targets.topupGb)} GB Flow top-up  ·  ${rands(quote?.pack_total_incl_vat)} once`,
    );
  }

  const changed = lines.length > 0;
  let pendingBody;
  if (!changed) {
    pendingBody = `<div class="newtotal muted">Nothing added yet.</div>`;
  } else if (quoteState === "working") {
    pendingBody = `<div class="newtotal muted">Working out the new total…</div>`;
  } else if (quoteState === "failed") {
    pendingBody = `<div class="newtotal muted">We could not work out what this would cost, so there is nothing to place yet. The figures above are still what you are paying now.</div>`;
  } else {
    const once =
      num(targets.topupGb) > 0
        ? `, plus <span>${escapeHtml(rands(quote?.pack_total_incl_vat))}</span> once`
        : "";
    pendingBody = `<div class="newtotal">New total <span>${escapeHtml(
      rands(quote?.monthly_total_incl_vat),
    )}</span> a month incl. VAT${once}</div>`;
  }

  const canPlace = changed && quoteState === "ready";

  return `<div class="pending">
      <ul class="lines">${lines.map((l) => `<li>${escapeHtml(l)}</li>`).join("")}</ul>
      ${pendingBody}
      <div class="actions">
        <button type="button" class="btn" data-act="place-order"${
          canPlace ? "" : " disabled"
        }>Update licences</button>
        ${
          changed
            ? `<button type="button" class="btn quiet small" data-act="clear-basket">Start again</button>`
            : ""
        }
        <p class="terms">Seats go live at once. We invoice afterwards, payable in 30 days.</p>
      </div>
    </div>`;
}

// THE ORDERS. The newest is the placed-order block the design describes; the rest is
// history. Two facts, deliberately separated: the seats are live NOW -- that is what
// the administrator needs in order to go and assign them -- and the invoice is a
// separate, later, slower thing. Saying so plainly is what stops somebody waiting for
// a payment step that is not coming.
//
// OVERDUE IS THE SERVER'S WORD, NOT A DATE THIS FILE COMPARES. is_overdue and
// days_overdue are derived in list_organisation_seat_orders from the invoice date; a
// browser that decided it from its own clock would disagree with the invoice on any
// machine whose time is off.
//
// AND OVERDUE IS ALL IT SAYS. Non-payment does not suspend an Organisation here or
// anywhere: is_organisation_admin requires an active Organisation, so suspending a
// school would blank the very console showing the invoice being chased.
export function renderOrders(orders) {
  const list = Array.isArray(orders) ? orders : [];
  if (list.length === 0) return "";

  const stateLine = (o) => {
    if (o.state === "paid") return `Paid${o.invoice_number ? ` · ${o.invoice_number}` : ""}.`;
    if (o.state === "invoiced") {
      const ref = o.invoice_number ? ` ${o.invoice_number}` : "";
      return o.is_overdue
        ? `Invoice${ref} is ${num(o.days_overdue)} ${num(o.days_overdue) === 1 ? "day" : "days"} past its date.`
        : `Invoice${ref} sent — awaiting payment.`;
    }
    return "Invoice to follow — nothing to pay yet.";
  };

  const what = (o) => {
    const parts = [];
    const seat = (label, delta, after) => {
      if (delta === 0) return;
      const n = Math.abs(delta);
      parts.push(
        `${delta > 0 ? "+" : "−"}${n} ${label} seat${n === 1 ? "" : "s"} (now ${after})`,
      );
    };
    seat("Photographer", num(o.photographer_seats_delta), num(o.photographer_seats_after));
    seat("Streaming", num(o.streaming_seats_delta), num(o.streaming_seats_after));
    if (num(o.flow_pack_topup_gb) > 0) parts.push(`${gb(o.flow_pack_topup_gb)} GB of Flow`);
    return parts.length ? parts.join(" · ") : "No change to what you hold";
  };

  const [newest, ...rest] = list;
  const head = `<div class="placed">
      <strong>Updated ${escapeHtml(asDate(newest.placed_at))}. Your new seats are live.</strong>
      <p>${escapeHtml(what(newest))} · ${escapeHtml(
        rands(newest.monthly_total_incl_vat),
      )} a month incl. VAT${
        num(newest.pack_total_incl_vat) > 0
          ? ` · ${escapeHtml(rands(newest.pack_total_incl_vat))} once`
          : ""
      }</p>
      <div class="state">${escapeHtml(stateLine(newest))}</div>
    </div>`;

  const earlier = rest.length
    ? `<div class="orders">
        <table>
          <thead><tr><th>Order</th><th>What changed</th><th class="num">A month</th><th>State</th></tr></thead>
          <tbody>${rest
            .map(
              (o) => `<tr>
                <td>${escapeHtml(asDate(o.placed_at))}</td>
                <td>${escapeHtml(what(o))}</td>
                <td class="num">${escapeHtml(rands(o.monthly_total_incl_vat))}</td>
                <td>${escapeHtml(stateLine(o))}</td>
              </tr>`,
            )
            .join("")}</tbody>
        </table>
      </div>`
    : "";

  return `${head}${earlier}`;
}

// ---------------------------------------------------------------------------
// The proof-of-concept deadline (A58)
// ---------------------------------------------------------------------------

// WHAT EACH WARNING'S STATE MEANS TO A PERSON. A closed server vocabulary rendered
// into words here, the same disposition address_status and member_status have: the
// server decides the state, the console decides the sentence, and neither invents the
// other's half.
//
// 'sent' AND 'delivered' ARE TWO ENTRIES AND NOT ONE, because they are two facts and
// only the second one lets a school be charged. Collapsing them would hide from a
// bursar the exact distinction their invoice turns on.
const WARNING_WORDS = {
  queued: "is on its way",
  sending: "is on its way",
  sent: "has been sent",
  delivered: "reached you",
  failed: "could not be sent",
  bounced: "came back undelivered",
};

// "in 42 days", and the three cases where a number is the wrong word. A countdown is
// not printed at all once the date has passed -- that is the held case, and it has its
// own sentence.
export function daysWord(days) {
  // null, undefined and "" are ABSENCE and must not become zero. Number(null) is 0, so
  // a bare Number() here prints "today" for an Organisation that has no deadline at
  // all -- the same trap rands() carries its own paragraph about, three lines from a
  // sentence about when somebody starts being charged.
  if (days === null || days === undefined || days === "") return "";
  const n = Number(days);
  if (!Number.isFinite(n) || n < 0) return "";
  if (n === 0) return "today";
  if (n === 1) return "tomorrow";
  return `in ${n} days`;
}

// THE SCHOOL SEES ITS DEADLINE AND CANNOT MOVE IT. The date, what happens on it, who
// set it, and where we write about it -- and no control anywhere in the block, because
// set_organisation_billing_terms is granted to nobody. This is the same shape the
// discount line has on the invoice below: a negotiated term the customer reads and
// verifies rather than one they are silently subject to.
//
// A PAYING CUSTOMER GETS NOTHING HERE, deliberately. Almost every Organisation is
// billing_exempt = false with no date, and a block telling them they are being billed
// normally, above a table that says exactly what they pay, is noise on every page load
// for the sake of a state nobody needs told.
//
// NULL IS A FAILED READ AND RENDERS NOTHING, because main.js has already put a notice
// above this region saying so. get_organisation_billing_terms returns exactly one row
// even for an Organisation on no arrangement at all, so an absent row is never "no
// arrangement" -- and a block that guessed "you are being billed normally" from a read
// that failed would be the worst sentence on a page about money.
export function renderBillingTerms(terms) {
  if (!terms) return "";

  const exempt = terms.billing_exempt === true;
  const starts = terms.billing_starts_on ? asDate(terms.billing_starts_on) : "";
  const held = terms.billing_start_held === true;
  const email = terms.billing_email ? String(terms.billing_email) : "";

  // The ordinary customer. Nothing to say.
  if (!exempt && !starts) return "";

  // A PROOF OF CONCEPT THAT CONVERTED. One quiet line, not a tinted block: the date is
  // history now and the table below is the live fact.
  if (!exempt) {
    return `<p class="status-line">${escapeHtml(
      `Your proof of concept ended on ${starts}. What follows is what you pay.`,
    )}</p>`;
  }

  // THE SEVEN-DAY WARNING IS THE ONE THAT DECIDES, so it is the one reported when it
  // exists. Before it is raised the thirty-day one is all there is to report.
  const which =
    terms.seven_day_warning_state && terms.seven_day_warning_state !== "not-raised"
      ? {
          label: "Our seven-day reminder",
          state: terms.seven_day_warning_state,
          to: terms.seven_day_warning_sent_to,
        }
      : terms.thirty_day_warning_state && terms.thirty_day_warning_state !== "not-raised"
        ? {
            label: "Our thirty-day reminder",
            state: terms.thirty_day_warning_state,
            to: terms.thirty_day_warning_sent_to,
          }
        : null;

  // WE WILL WRITE BEFORE *WHAT*. An exemption with no deadline has nothing for the two
  // reminders to be measured against, and the sentence "we will write thirty days
  // before" then names no event at all. It is only offered where there is a date, which
  // is also the only case in which the sweep would ever compose either warning.
  const mailLine = which
    ? `${which.label} to ${which.to || email} ${
        WARNING_WORDS[which.state] ?? `is in state ${which.state}`
      }.`
    : email && starts
      ? `We will write to ${email} thirty days before, and again seven days before.`
      : "";

  // BILLING IS HELD. It is held because we could not prove the reminder reached
  // anybody, which is the one thing on this page the school can actually fix -- so the
  // sentence names the address and says nothing is being charged meanwhile.
  if (held) {
    return `<div class="minted">
        <strong>${escapeHtml(`Billing was due to start on ${starts}, and we have held it.`)}</strong>
        <p>${escapeHtml(
          `${mailLine} Nothing is being charged while we cannot reach you. Tell us which address to use and we will start again from there.`,
        )}</p>
      </div>`;
  }

  const when = starts
    ? `Billing starts on ${starts}${
        daysWord(terms.days_until_billing_starts)
          ? `, ${daysWord(terms.days_until_billing_starts)}`
          : ""
      }.`
    : "There is no date on which that changes.";

  // "YET" IS A PROMISE THAT SOMETHING IS COMING, and with no deadline nothing is. The
  // word is dropped rather than left to sit one clause above a sentence that flatly
  // contradicts it.
  return `<div class="minted">
      <strong>${escapeHtml(starts ? "You are not being charged yet." : "You are not being charged.")}</strong>
      <p>${escapeHtml(
        `${when}${starts ? " This date was agreed with us and cannot be changed from this console." : ""}${
          mailLine ? ` ${mailLine}` : ""
        }`,
      )}</p>
      <p>${escapeHtml(
        starts
          ? "What follows is what you will pay from that date."
          : "What follows is what you would pay.",
      )}</p>
    </div>`;
}

// THE PAGE. One invoice, the control that applies it, then what has already been
// bought: the top-up history and the orders.
//
// THIS USED TO BE FOUR REGIONS -- what you own, Flow, Add to it, and the orders --
// and Carl's instruction on 2026-08-18 was to fold the first three into one thing
// that reads like the invoice somebody would receive. See renderInvoice's header for
// what that cost and what it bought.
//
// A FAILED BILLING READ SHOWS NOTHING RATHER THAN ZEROS, and the notice above the
// region is what says why. get_organisation_billing returns exactly one row for an
// admin of an active Organisation INCLUDING one that has bought nothing, so an absent
// row is a fault and never an empty state -- a screen of honest-looking zeros over a
// read that failed is the worst answer available on a page about money. The Flow half
// still renders, because that read succeeded.
export function renderLicences(options = {}) {
  const {
    dash = null,
    billing = null,
    // A58. Its own read, so a proof-of-concept deadline still shows on a page whose
    // money read failed, and a failed terms read does not blank the invoice.
    terms = null,
    orders = null,
    topups = null,
    pending = null,
    quote = null,
    quoteState = "ready",
    nowMs = null,
  } = options;

  // THE DEADLINE COMES FIRST, ABOVE EVERY FIGURE. "You are not being charged yet"
  // changes what every number under it means, so a reader who stops after one block
  // has read the one that matters.
  const poc = renderBillingTerms(terms);

  const targets = pendingTargets(pending, billing ?? dash);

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

  // A REQUEST FROM BEFORE THE PAGE BECAME AN ORDER. Nothing on this console creates
  // one any more, and placing an order supersedes any still open -- but a school
  // that asked under the old framing and has not ordered since would otherwise be
  // left looking at nothing, with a request open in the database that it cannot
  // clear. So the block is rendered when there is one, it says plainly that it is
  // not an order, and it offers the way out.
  const outstanding = dash?.request_id
    ? `<div class="minted">
        <strong>You asked us for seats on ${escapeHtml(asDate(dash.request_requested_at))}, before this page could sell them.</strong>
        <p>${escapeHtml(
          `${num(dash.request_photographer_seats)} photographer seats, ${num(
            dash.request_streaming_seats,
          )} streaming seats${
            num(dash.request_pack_topup_gb) > 0
              ? `, and ${gb(dash.request_pack_topup_gb)} GB of Flow`
              : ""
          }. Nothing was charged and nothing changed. Order it below instead, which does both — or withdraw it.`,
        )}</p>
        <button type="button" class="btn quiet small" data-act="withdraw-request" data-request="${escapeHtml(
          dash.request_id,
        )}">Withdraw the request</button>
      </div>`
    : "";

  if (!billing) {
    return `${poc}<p class="status-line">${escapeHtml(photographerLine)}</p>
      ${renderFlowRegion(dash, topups, nowMs)}`;
  }

  // WHAT HAS ALREADY HAPPENED COMES LAST, IN ONE RUN. The placed order sits directly
  // under the button that places one, because that is where an administrator looks
  // the second after pressing it; the earlier orders and the top-up history follow as
  // two ledgers of things already bought. The top-up history used to sit under the
  // Flow heading, which no longer exists -- putting it between the button and its own
  // outcome would have separated the press from the receipt.
  return `${poc}${outstanding}
    ${renderInvoice(billing, { dash, targets, quote, quoteState, nowMs, photographerLine })}
    ${invoiceFoot(billing, targets, quote, quoteState)}
    ${renderOrders(orders)}
    ${flowHistory(topups)}`;
}

// A24 AUDIT LOG ROOM. Invoice empty until billing. This was "monetary-impact rows only"
// when A24 fed the room from a table of its own; A41 (0133) merged that table into the one
// audit log and promoted the Organisation's pre-A24 history in, which brought joins,
// creation and sponsorship onto the surface as well. The room is the Organisation's audit,
// not its billing history.
//
// EXPORTED so tests/console/audit-action-labels.test.mjs can hold it against the set of
// codes that can actually land on this surface, which that file derives by reading every
// _audit_append call site in supabase/schema/functions and supabase/migrations. Nothing in
// web/ imports it -- auditActionLabel below is the only reader in the shipped console. The
// export exists so a new writer arrives labelled or arrives red, rather than arriving as a
// raw identifier on a school's own page, which is how the two entries at the foot of this
// map were found.
export const AUDIT_ACTION_LABELS = {
  "organisation.members_invited": "Invited members",
  "organisation.licence_set": "Changed a licence",
  "organisation.seat_reserved": "Held a seat for an invitation",
  "organisation.seat_reservation_released": "Released a held seat",
  // The order actions. The three seat_change_* entries below them stay: requests
  // recorded before the Licences page became an order are real rows, and
  // auditActionLabel falls through to the raw action string for anything it does not
  // know -- so deleting them would turn every historic row into
  // "organisation.seat_change_requested" on screen.
  "organisation.seat_order_placed": "Placed an order",
  "organisation.seat_order_settled": "Order invoiced or paid",
  "organisation.seat_order_over_soft_cap": "Order over the monthly cap",
  "organisation.flow_pack_credited": "Topped up Flow",
  "organisation.seat_change_requested": "Basket request",
  "organisation.seat_change_withdrawn": "Withdrew a basket request",
  "organisation.seat_change_fulfilled": "Basket request settled",
  "organisation.role_set": "Changed a role",
  "organisation.member_removed": "Removed a member",
  // A29 retired reinstate_organisation_member, and this label deliberately stays.
  // Historic rows still carry the action, and auditActionLabel falls through to the
  // raw string for anything it does not know -- so deleting the entry would turn
  // every one of those rows into "organisation.member_reinstated" on screen. An act
  // nobody can perform any more is not an act that never happened.
  "organisation.member_reinstated": "Reinstated a member",
  "organisation.invitation_revoked": "Cancelled an invitation",

  // A48. THE ONE ROW A MACHINE WRITES INTO THIS ROOM, and it needed the founder's
  // overrule to get here: the recommendation was that a bounce is infrastructure
  // reporting rather than somebody doing something. Carl: an audit log records facts
  // people later RELY on, and a failed delivery of a document that creates an obligation
  // is exactly that -- "we invoiced them" is unsupportable if the invoice never arrived.
  // The rule holds in general and not only for invoices.
  //
  // It is worded in the PASSIVE and names no actor, because none of the other labels'
  // implied "somebody pressed a thing" is true here. A mail server refused a message
  // hours after an administrator did the only act they performed.
  "organisation.invitation_email_bounced": "An invitation email bounced",

  // JOINING, which a Seat-Admin can see from here on rather than only in history.
  // A41 (0133) promoted this Organisation's past joins into this room but left the
  // writer operator-side, so the room showed the joins that had already happened and
  // none after. accept_organisation_invitation now writes at audience 'organisation'
  // and this is the label those rows have always needed.
  "organisation.member_joined": "Joined the Organisation",

  // THE REST OF WHAT A41'S BACKFILL PUT ON SCREEN. These five writers never paired
  // with the retired table, so 0133 promoted their historical rows into this room --
  // and without an entry here auditActionLabel falls through to the raw action string
  // and a school reads "organisation.sponsorship_withdrawn" off its own audit page.
  // The same rule the reinstated entry above is kept under: a row a Seat-Admin can
  // see needs words, whether or not the act can still happen.
  //
  // Their AUDIENCE was a separate question and has since been answered per action, on
  // Carl's test: does the event answer a question a school admin will actually ask
  // about their own people? So these five split three ways, and the split is why the
  // comment is here rather than one blanket sentence.
  //
  // ONGOING, because "why did this parent stop getting photos?" is that question and
  // the audit log used to be silent on it. Both writers now name audience
  // 'organisation' AND organisation_id — list_organisation_audit_log filters on both.
  "organisation.receive_sponsored": "Sponsored streaming for a member",
  "organisation.sponsorship_withdrawn": "Ended a streaming sponsorship",

  // HISTORY ONLY, operator-side going forward. "When was my Organisation created?" is
  // not a question about the school's people, so these two keep the audience they had.
  "organisation.created": "Created the Organisation",
  "organisation.subscription_synced": "Reconciled the seat counts",

  // HISTORY ONLY, and still operator-side PENDING A DECISION rather than settled —
  // their detail is the reason. displaced_prior names another Organisation's id, and
  // skipped_self_paying names the parent's own billing arrangement (own_subscription or
  // family_shared). Neither is the school's fact to read, and stripping the field would
  // gut the row. The labels stay because 0133's backfill already put historical rows of
  // both on this surface.
  "organisation.sponsorship_displaced_prior": "Took over another Organisation's sponsorship",
  "organisation.sponsorship_skipped_self_paying": "Left a self-paying member's streaming alone",

  // A21. Audience 'organisation' since it was written, but never labelled.
  "organisation.streaming_superseded_by_photographer":
    "Released a streaming seat a Photographer seat covers",

  // THE TWO THAT REACHED LIVE SCHOOLS AS RAW IDENTIFIERS (2026-08-19). Three rows across
  // Greenfield Preparatory and myClick Organisation, none on the test Organisation, which
  // is why no test run had ever put one in front of a reader. Both got onto this surface
  // the same way the five above did -- 0133 §3c promoted them -- and both were missed
  // because a code's WRITER can be gone while its rows stay: audit_log is append-only and
  // retained indefinitely, so retirement removes the writer and never the row.
  //
  // That is the failure this map cannot be trusted to catch by inspection, so it no longer
  // is. tests/console/audit-action-labels.test.mjs reads the call sites and fails on an
  // unlabelled reachable code; the retired pair below are named in its retired set, which
  // is the part no source enumeration can find on its own.
  //
  // create_organisation_invitation minted an unaddressed cohort join link -- a role and a
  // number of uses, no addressee -- and A22 retired it on 2026-08-13. "Join link" is what
  // the console called the thing while it existed.
  "organisation.invitation_created": "Created a join link",
  // 0119's backfill loop, releasing the second paid seat where one account held two of the
  // same product. It runs once per database and can never run again, and its row is on this
  // surface for good.
  "organisation.seat_released_duplicate": "Released a duplicate seat",

  // THE POC DEADLINE (0137). _sweep_organisation_billing_deadlines writes this one with an
  // explicit p_audience => 'organisation' -- the school's own free period ending is, as the
  // seam's comment puts it, the largest commercial event that has ever happened to its
  // Organisation, so it is deliberately a row the school can read.
  //
  // It arrived unlabelled because the writer and the labeller were built on sibling
  // branches off the same baseline: the sweep landed on one, this map and the test that
  // enumerates it landed on the other, and neither branch was red on its own. The
  // enumeration test caught it on the first run where both were present, which is the
  // whole reason that test derives its set from the SQL rather than from a hand-kept list.
  //
  // Its companion code, organisation.billing_start_held, is deliberately absent: that call
  // names p_audience => 'operator', because a Seat-Admin cannot fix a bounced billing
  // address from the console. It is the operator's queue, not the school's news.
  "organisation.billing_started": "Free period ended, billing started",
};

export function auditActionLabel(action) {
  if (action === null || action === undefined || action === "") return "No action recorded";
  return AUDIT_ACTION_LABELS[action] ?? String(action);
}

// A66 — WHAT AN AUDIT ROW SAYS WHERE A PERSON'S ADDRESS WOULD GO, AND IT IS NEVER A UUID.
//
// list_organisation_audit_rows resolves the actor and the subject to the address this
// Organisation has on record, and hands back a CLOSED vocabulary for the three answers
// that are not an address. This is the rendering of that vocabulary, and it is the exact
// counterpart of CONTACT_STATUS_NOTES on the Members table.
//
// THE THREE NON-ADDRESS ANSWERS ARE THREE SENTENCES, NOT ONE (founder decision,
// 2026-08-19). "Closed their account" is something the person DID, and a school is
// entitled to know it happened -- close_account destroys the address deliberately
// (ADR-0057), so the absence has a cause and the cause is the answer. "No longer on
// record" is the opposite: a question we cannot answer, because the membership row is
// gone (ADR-0059) and nobody captured an address at the time. Collapsing them would tell
// an administrator their records had been lost when in fact somebody had simply left.
//
// AN UNRECOGNISED STATUS RENDERS VERBATIM, on the same rule contactNote follows:
// something added server-side should look odd on screen, not invisible.
const AUDIT_ADDRESS_NOTES = {
  account_closed: "someone who has since closed their account",
  none_recorded: "a member with no address on record",
  no_longer_on_record: "a member no longer on record",
};

// THE ONE PLACE AN AUDIT ROW NAMES A PERSON. Address first; otherwise the sentence for
// whichever unavailable state the server reported.
//
// A NULL STATUS MEANS THERE IS NOBODY HERE, not that we failed to resolve one -- most
// actions name no subject at all (an invite batch, a Flow top-up, a seat order). The
// caller decides what to do with that; this returns null rather than inventing a phrase
// for an absent person.
export function auditPersonLabel(address, status) {
  if (address) return address;
  if (!status) return null;
  return AUDIT_ADDRESS_NOTES[status] ?? status;
}

// The Who cell. "You" still wins, exactly as it does on the Members table -- an admin
// reading their own actions should see themselves, not their address.
//
// A NULL ACTOR IS AN OPERATOR ACTION, NOT A MISSING ONE. The operator-only functions are
// granted to nobody and run with the service role, which has no auth.uid(), so the helper
// stamps a null actor (see credit_organisation_flow_pack's header). "Unknown" is what
// this console has always said for those and is deliberately unchanged here: what that
// cell ought to say for a myClick operator is an open question, and answering it by
// accident inside a change about addresses would be the wrong way to settle it.
export function auditActorLabel(row, viewerAccountId) {
  if (!row.actor_id) return "Unknown";
  if (viewerAccountId && row.actor_id === viewerAccountId) return "You";
  return auditPersonLabel(row.actor_address, row.actor_address_status) ?? "Unknown";
}

// The Detail cell.
//
// THE TWO KEYS THAT NAME A PERSON ARE LIFTED OUT AND RENDERED AS ONE RESOLVED LINE.
// `account_id` is a raw uuid -- the thing this change exists to stop printing -- and
// `subject_address` is the copy remove_organisation_member captured at write time, which
// the server has already folded into subject_address for us. Printing either alongside
// the resolved line would show the same person twice, once unreadably.
//
// EVERYTHING ELSE IS PRINTED AS IT WAS. The remaining keys are quantities, products,
// dates and ids of things rather than people, and a read that decided which of them an
// administrator may see would be an audit log editing itself.
const AUDIT_DETAIL_PERSON_KEYS = new Set(["account_id", "subject_address"]);

export function renderAuditDetail(detail, subject) {
  const parts = [];
  if (subject) parts.push(`member: ${subject}`);
  if (detail && typeof detail === "object") {
    for (const [key, value] of Object.entries(detail)) {
      if (AUDIT_DETAIL_PERSON_KEYS.has(key)) continue;
      if (value === null || value === undefined || value === "") continue;
      parts.push(`${key}: ${value}`);
    }
  }
  return parts.join("; ");
}

// A66 — memberRows IS GONE FROM THIS SIGNATURE AND THAT IS THE POINT. The Who cell used
// to be resolved by joining the audit row to whatever the Members read happened to be
// holding, which made this room depend on a different room's read having succeeded and
// made an old row change its mind whenever the roster changed. The server resolves both
// people now, in the same round trip that fetches the rows.
export function renderAuditRows(rows, viewerAccountId) {
  return (rows ?? [])
    .map((row) => {
      const when = escapeHtml(String(row.created_at ?? "").replace("T", " ").slice(0, 19));
      const who = escapeHtml(auditActorLabel(row, viewerAccountId));
      const what = escapeHtml(auditActionLabel(row.action));
      const subject = auditPersonLabel(row.subject_address, row.subject_address_status);
      const detail = escapeHtml(renderAuditDetail(row.detail, subject));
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
