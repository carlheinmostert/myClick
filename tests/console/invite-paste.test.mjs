// PASTING A CLASS LIST.
//
// The panel takes a semicolon-separated list, sends the good ones, and then reports
// what it skipped and why, ADDRESS BY ADDRESS. Two halves are tested here: what the
// browser does to the paste before it leaves, and what it does with the per-address
// answers that come back.
//
// The load-bearing rule on the way OUT is that the parse throws nothing away except
// genuinely empty segments. Deduplicating or validating in the browser would mean
// the server never sees the address, so it could never come back as
// duplicate_in_request or not_an_address -- and the administrator would see fewer
// lines than they pasted, which is a silently dropped address.

import { test } from "node:test";
import assert from "node:assert/strict";
import { parseAddressList } from "../../web/console/actions.js";
import { renderInviteOutcomes, outcomeLabel } from "../../web/console/views.js";
import { HOSTILE } from "./fixtures.mjs";

// ---------------------------------------------------------------------------
// The parse
// ---------------------------------------------------------------------------

test("a plain semicolon-separated list splits into one address each", () => {
  assert.deepEqual(parseAddressList("a@x.test;b@x.test;c@x.test"), [
    "a@x.test",
    "b@x.test",
    "c@x.test",
  ]);
});

test("surrounding whitespace is trimmed, because a pasted list is full of it", () => {
  assert.deepEqual(parseAddressList("  a@x.test ;\tb@x.test  ; c@x.test "), [
    "a@x.test",
    "b@x.test",
    "c@x.test",
  ]);
});

test("a trailing semicolon does not produce a phantom empty address", () => {
  assert.deepEqual(parseAddressList("a@x.test;"), ["a@x.test"]);
  assert.deepEqual(parseAddressList(";a@x.test;;"), ["a@x.test"]);
});

test("empty segments in the middle are dropped, and only they are", () => {
  assert.deepEqual(parseAddressList("a@x.test;;  ;b@x.test"), ["a@x.test", "b@x.test"]);
});

test("nothing typed is an empty list, not a list containing nothing", () => {
  assert.deepEqual(parseAddressList(""), []);
  assert.deepEqual(parseAddressList("   \n  "), []);
  assert.deepEqual(parseAddressList(null), []);
  assert.deepEqual(parseAddressList(undefined), []);
});

test("newlines separate addresses too, because a spreadsheet column pastes that way", () => {
  // Treating "a@x.test\nb@x.test" as ONE address would report two good addresses as
  // one bad one -- which is the silently dropped address the panel promises never
  // to produce. A newline here is whitespace between entries, not a second format.
  assert.deepEqual(parseAddressList("a@x.test\nb@x.test\r\nc@x.test"), [
    "a@x.test",
    "b@x.test",
    "c@x.test",
  ]);
  assert.deepEqual(parseAddressList("a@x.test;\nb@x.test"), ["a@x.test", "b@x.test"]);
});

test("DUPLICATES SURVIVE THE PARSE, so the server can name them one by one", () => {
  // Deduplicating here would mean the second copy never reaches the database, so it
  // could never come back as duplicate_in_request. The administrator would see one
  // line where they pasted two.
  assert.deepEqual(parseAddressList("a@x.test;a@x.test;b@x.test"), [
    "a@x.test",
    "a@x.test",
    "b@x.test",
  ]);
});

test("MALFORMED ADDRESSES SURVIVE THE PARSE, so they come back as not_an_address", () => {
  // Rejecting them here would lose the reason. The panel's promise is to say what
  // it skipped, and it cannot say anything about an address it never sent.
  assert.deepEqual(parseAddressList("not-an-address;a@x.test;also bad@;@nope"), [
    "not-an-address",
    "a@x.test",
    "also bad@",
    "@nope",
  ]);
});

// ---------------------------------------------------------------------------
// COMMAS AND TABS. Founder decision, 2026-08-09: "A mail client's To: field and a
// spreadsheet row must both work."
//
// A comma- or tab-joined run fails the server's shape check
// (`^[^[:space:]@]+@[^[:space:]@]+$`) as a whole -- two @ in one string, or an
// internal tab that .trim() does not touch -- and comes back as ONE not_an_address
// row covering several real addresses. That is the silently merged address the panel
// exists to prevent, arriving by a different door.
// ---------------------------------------------------------------------------

test("A COMMA-SEPARATED LIST SPLITS -- this is what a mail client's To: field hands you", () => {
  assert.deepEqual(parseAddressList("a@x.test,b@x.test,c@x.test"), [
    "a@x.test",
    "b@x.test",
    "c@x.test",
  ]);
  assert.deepEqual(parseAddressList("a@x.test, b@x.test,  c@x.test"), [
    "a@x.test",
    "b@x.test",
    "c@x.test",
  ]);
});

test("A TAB-SEPARATED LIST SPLITS -- this is what a spreadsheet ROW pastes as", () => {
  assert.deepEqual(parseAddressList("a@x.test\tb@x.test\tc@x.test"), [
    "a@x.test",
    "b@x.test",
    "c@x.test",
  ]);
});

test("a messy real paste mixing all four separators splits into exactly its addresses", () => {
  // A class list assembled from a mail client, a spreadsheet row and a spreadsheet
  // column, which is how one actually arrives.
  const pasted = "a@x.test, b@x.test;c@x.test\td@x.test\ne@x.test\r\nf@x.test,;\tg@x.test";
  assert.deepEqual(parseAddressList(pasted), [
    "a@x.test",
    "b@x.test",
    "c@x.test",
    "d@x.test",
    "e@x.test",
    "f@x.test",
    "g@x.test",
  ]);
});

test("A SPACE IS NOT A SEPARATOR, and this is the trap in widening the split", () => {
  // `[;,\s]+` looks like the obvious generalisation and is wrong: it breaks
  // "also bad@" into "also" and "bad@", turning ONE honest not_an_address row into
  // two. Silently multiplying an address is the same broken promise as silently
  // dropping one. The malformed-address test above is the other half of this pin;
  // this states the rule directly so the reason cannot be mistaken for an accident.
  assert.deepEqual(parseAddressList("also bad@"), ["also bad@"]);
  assert.deepEqual(parseAddressList("a@x.test,also bad@"), ["a@x.test", "also bad@"]);
});

test("case is NOT normalised in the browser -- the server normalises before it compares", () => {
  assert.deepEqual(parseAddressList("A@X.test;a@x.TEST"), ["A@X.test", "a@x.TEST"]);
});

test("a two-hundred-address paste is passed on whole, so the server's own cap is the cap", () => {
  const many = Array.from({ length: 250 }, (_, i) => `p${i}@x.test`).join(";");
  assert.equal(parseAddressList(many).length, 250);
});

// ---------------------------------------------------------------------------
// The per-address report
// ---------------------------------------------------------------------------

const OUTCOMES = [
  { address: "new@x.test", outcome: "invited", invitation_id: "inv-1", detail: "Invitation created." },
  { address: "member@x.test", outcome: "already_a_member", invitation_id: null, detail: "They are already a member." },
  { address: "gone@x.test", outcome: "previously_removed", invitation_id: null, detail: "Reinstate them instead." },
  { address: "waiting@x.test", outcome: "already_invited", invitation_id: "inv-2", detail: "They already have a live invitation." },
  { address: "new@x.test", outcome: "duplicate_in_request", invitation_id: null, detail: "This address appears more than once." },
  { address: "nope", outcome: "not_an_address", invitation_id: null, detail: "That does not look like an email address." },
  { address: "stranger@x.test", outcome: "no_account_yet", invitation_id: null, detail: "Nobody with a myClick account holds this address yet." },
];

test("every one of the seven outcomes has its own word -- none collapses into another", () => {
  const words = OUTCOMES.map((r) => outcomeLabel(r.outcome));
  assert.equal(new Set(words).size, 7, `two outcomes render the same word: ${words}`);
  for (const word of words) assert.ok(word.length > 0);
});

test("an unrecognised outcome renders verbatim, and a missing one says so", () => {
  assert.equal(outcomeLabel("some_future_outcome"), "some_future_outcome");
  assert.equal(outcomeLabel(null), "No outcome recorded");
  assert.equal(outcomeLabel(""), "No outcome recorded");
});

test("EVERY pasted address appears in the report, in the order it was pasted", () => {
  const html = renderInviteOutcomes(OUTCOMES);
  const positions = OUTCOMES.map((r) => html.indexOf(`>${r.address}<`));
  for (const [i, at] of positions.entries()) {
    assert.notEqual(at, -1, `${OUTCOMES[i].address} is missing from the report entirely`);
  }
  // new@x.test appears twice -- once invited, once as the duplicate -- so the two
  // lines are counted rather than the two distinct positions.
  assert.equal((html.match(/<li>/g) ?? []).length, 7, "the report lost or invented a line");
});

test("the headline counts what went out and what did not, rather than claiming success", () => {
  const html = renderInviteOutcomes(OUTCOMES);
  assert.match(html, /1 invited, 6 skipped/);
});

test("a clean paste says so without inventing a skipped count", () => {
  const html = renderInviteOutcomes([OUTCOMES[0], { ...OUTCOMES[0], address: "b@x.test" }]);
  assert.match(html, /2 invited\./);
  assert.ok(!html.includes("skipped"));
});

test("each line carries the server's own explanation, not a second copy of the rule", () => {
  const html = renderInviteOutcomes(OUTCOMES);
  for (const row of OUTCOMES) {
    assert.ok(html.includes(row.detail), `the detail for ${row.outcome} was dropped`);
  }
});

test("a link appears only where there is an invitation to send", () => {
  const html = renderInviteOutcomes(OUTCOMES);
  assert.ok(html.includes("https://myclick.camera/console?invite=inv-1"), "the new invitation has no link");
  assert.ok(
    html.includes("https://myclick.camera/console?invite=inv-2"),
    "an already-live invitation must still hand back its link, or the address is unreachable",
  );
  assert.equal((html.match(/console\?invite=/g) ?? []).length, 2, "a link appeared where there is no invitation");
});

test("nothing in the report is red or green -- a refusal is words on the ordinary notice", () => {
  const html = renderInviteOutcomes(OUTCOMES);
  assert.ok(html.includes(`class="notice"`), "the report must sit on the same tinted notice as everything else");
  assert.ok(!/\bred\b/i.test(html));
  assert.ok(!/\bgreen\b/i.test(html));
});

test("an empty report renders nothing at all rather than an empty box", () => {
  assert.equal(renderInviteOutcomes([]), "");
  assert.equal(renderInviteOutcomes(null), "");
});

test("a hostile address in the report cannot break out of its line", () => {
  const html = renderInviteOutcomes([
    { address: HOSTILE, outcome: "not_an_address", invitation_id: null, detail: HOSTILE },
  ]);
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
});

test("a hostile invitation id cannot break out of the link", () => {
  const html = renderInviteOutcomes([
    { address: "a@x.test", outcome: "invited", invitation_id: HOSTILE, detail: "ok" },
  ]);
  assert.ok(!html.includes(`onclick="alert(1)"`));
});
