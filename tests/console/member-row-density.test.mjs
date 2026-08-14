// A32 — ONE ROW OF TEXT PER LICENCE.
//
// The governing objective of this change, and the thing every other decision in it
// was judged against: every row the same height, that height one line, and no
// sideways scrollbar under the table.
//
// It was not one line. A member's row carried up to four notes under the address; an
// invitation's carried a <code class="joinlink"> holding the whole invite URL with
// display: block and word-break: break-all, which wrapped to four or six monospace
// lines on its own; a photographer's Licence column carried two sentences under the
// bar and a held invitation carried a third. Eleven people produced a page nobody
// could scan.
//
// So this file guards the SHAPE rather than the copy: nothing a row renders may
// force a second line, every row reserves the same strip whether or not it has a
// Flow bar, and the widths the arithmetic depends on are pinned in the stylesheet
// where a later change has to walk past them.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { renderMemberRows, memberFaults, memberNotes } from "../../web/console/views.js";
import {
  MEMBER,
  PHOTOGRAPHER,
  INVITATION,
  HELD_INVITATION,
  CANCELLED_INVITATION,
  DASH,
} from "./fixtures.mjs";

const css = readFileSync(
  fileURLToPath(new URL("../../web/console/console.css", import.meta.url)),
  "utf8",
);

// The worst realistic table this console can be asked to draw: somebody with no
// device, somebody holding a hidden second seat, a photographer in overflow, an
// invitation holding a seat, a dead invitation, and the stranded pair.
const STRANDED_MEMBER = {
  ...MEMBER,
  account_id: "acc-joined",
  address: "marketing.department@greenfieldpreparatory.co.za",
};
const STRANDED_INVITATION = {
  ...INVITATION,
  invitation_id: "inv-stranded",
  address: "marketing.department@greenfieldpreparatory.co.za",
  licence_product: "photographer",
};
const HARD_ROWS = [
  MEMBER,
  { ...MEMBER, account_id: "acc-nodevice", has_identity_key: false },
  { ...PHOTOGRAPHER, extra_licence_count: 2, flow_consumed_gb: 250, flow_pack_drawn_gb: 50 },
  { ...MEMBER, account_id: "acc-blank", address: null, address_status: "none_recorded" },
  INVITATION,
  HELD_INVITATION,
  CANCELLED_INVITATION,
  STRANDED_MEMBER,
  STRANDED_INVITATION,
];

// A row as a reader sees it: hint bodies removed, because a popover is not a line of
// the table. What is left is what occupies space in the row.
function visible(html) {
  return html.replace(/<span class="tip-body"[\s\S]*?<\/span><\/span>/g, "");
}

function rows(html) {
  return [...html.matchAll(/<tr>([\s\S]*?)<\/tr>/g)].map((m) => m[1]);
}

function cells(row) {
  return [...row.matchAll(/<td[^>]*>([\s\S]*?)<\/td>/g)].map((m) => m[1]);
}

test("NOTHING A ROW RENDERS CAN FORCE A SECOND LINE", () => {
  // Each of these is a shape that took a row to two lines or more, and each of them
  // shipped: .sub was the note stack under the address, .joinlink was the invite URL,
  // and a <br> or a <p> would be the next way in.
  const html = visible(renderMemberRows(HARD_ROWS, "acc-joined", { canAdmin: true, dash: DASH }));
  for (const shape of [/<br\b/i, /<p\b/i, /class="sub"/, /joinlink/, /<code\b/i]) {
    assert.ok(!shape.test(html), `a row renders ${shape}, which puts it on a second line`);
  }
});

test("the Member cell is the address and NOTHING else", () => {
  // Every sub-line it used to carry is in the Comment column or the Status hint now.
  // An address is never shortened: there are no display names in this console, so
  // "marketing.departmen..." collides with "marketing.director...".
  const html = renderMemberRows([STRANDED_MEMBER], null, { canAdmin: true, dash: DASH });
  const [member] = cells(rows(html)[0]);
  assert.equal(member, "marketing.department@greenfieldpreparatory.co.za");
});

test("every row is six cells, and every admin row reserves the same Flow strip", () => {
  // The strip is what makes the heights equal: a photographer's row has a bar in it
  // and a parent's row has an empty one, and both are 14px, so a table of eleven
  // people is eleven identical heights rather than two.
  const html = renderMemberRows(HARD_ROWS, null, { canAdmin: true, dash: DASH });
  const all = rows(html);
  assert.equal(all.length, HARD_ROWS.length);
  for (const [index, row] of all.entries()) {
    assert.equal(cells(row).length, 6, `row ${index} is not six cells`);
    assert.equal(
      (row.match(/<span class="flowstrip">/g) ?? []).length,
      1,
      `row ${index} does not reserve exactly one Flow strip`,
    );
  }
  // And only the rows that have a Flow position draw anything inside it.
  assert.equal((html.match(/<div class="flowbar">/g) ?? []).length, 1);
});

test("the Comment column shows ONE clipped line and keeps the rest in the hint", () => {
  const html = renderMemberRows([STRANDED_INVITATION, STRANDED_MEMBER], null, {
    canAdmin: true,
    dash: DASH,
  });
  const comment = cells(rows(html)[0])[2];
  assert.equal((comment.match(/<span class="line">/g) ?? []).length, 1);
  // Two notes were created on this row; both are in the hint, in creation order.
  const notes = memberNotes(STRANDED_INVITATION, [STRANDED_INVITATION, STRANDED_MEMBER], null);
  assert.equal(notes.length, 2);
  assert.match(notes[0], /^Invited 2026-08-09/);
  assert.match(notes[1], /already a member here/);
  assert.equal((comment.match(/<span class="tip-line">/g) ?? []).length, 2);
});

// A FOUNDER ANSWER, AND THE REASON THE FAULT RULE EXISTS: notes appear in ORDER OF
// CREATION, not sorted by severity. So a fault will not reliably be the note the
// Comment column has room to show -- which is exactly why a fault also gets a word in
// Status, and why the Comment column can never be where one is announced.
test("notes are in the order they were created, never re-sorted by severity", () => {
  const row = { ...MEMBER, has_identity_key: false, extra_licence_count: 2 };
  assert.deepEqual(memberNotes(row, [row], null), [
    "Recorded from the account 2026-08-08",
    "No device yet - nothing will reach them.",
    "Holds 2 more seats in this Organisation; the one shown is the first.",
  ]);
});

test("the widths the budget depends on are pinned in the stylesheet", () => {
  // The arithmetic only balances because of these four. A later change that widens
  // one of them has to walk past this case to do it.
  assert.match(css, /\.wrap \{ max-width: 1280px;/, "the page is back at 1040");
  // The margin a 1280 laptop keeps is behind a breakpoint, because "100% - 48px" is
  // unconditional and would take 48px off a phone as well -- a narrower sign-in form
  // on one of the three screens this change is not allowed to touch.
  assert.match(
    css,
    /@media \(min-width: 1200px\) \{\s*\n\s*\.wrap \{ max-width: min\(1280px, 100% - 48px\); \}/,
  );
  assert.match(css, /#screen-signin, #screen-join, #screen-picker \{ max-width: 620px/,
    "the three read-only screens must stay exactly as they were");
  assert.match(css, /td\.email, td\.you, td\.id \{ white-space: nowrap; \}/);
  assert.match(css, /td\.status \{ white-space: nowrap; \}/);
  assert.match(css, /td\.comment \{ white-space: nowrap; \}/);
  assert.match(css, /td\.comment \.line \{[\s\S]*?max-width: 200px;[\s\S]*?text-overflow: ellipsis;[\s\S]*?white-space: nowrap;/);
  assert.match(css, /td\.role-cell \{ white-space: nowrap; \}/, "Seat Admin is free to wrap again");
  assert.match(css, /\.flowstrip \{[\s\S]*?height: 14px;/, "the Flow strip is no longer a fixed height");
});

test("A SHUT HINT IS OUT OF THE LAYOUT, or it puts a scrollbar under a table that fits", () => {
  // Measured in a browser at a 1280 viewport: every hint shut, the table 1184 wide
  // inside a 1184 region, and #members-region reporting 1280 of scroll width -- one
  // 260px popover per row hanging off the right-hand columns, hidden and still
  // counted. visibility:hidden leaves the box; display:none does not.
  assert.match(css, /\.tip-body \{\s*\n\s*display: none;/);
  assert.ok(
    !/\.tip-body \{[^}]*visibility: hidden/.test(css),
    "the hint is hidden in a way that still occupies the box the scrollbar is computed from",
  );
});

test("the sideways scroll under the table is still the last resort, not the design", () => {
  // #members-region keeps overflow-x, because a pathological address must scroll
  // rather than wrap. What changed is that realistic content no longer needs it.
  assert.match(css, /#members-region, #audit-region \{ overflow-x: auto; \}/);
});

// ---------------------------------------------------------------------------
// THE FAULT RULE (founder answer, 2026-08-14)
//
// A hint may hold an explanation. It may NEVER hold the only notice that something
// is wrong. There are four fault-shaped notes on this table, not one, and each of
// them gets a short word in Status with the explanation in the hint -- otherwise the
// broken row looks identical to a healthy one: one small mark among eleven, and an
// administrator scanning for a person never sees it.
// ---------------------------------------------------------------------------

const FAULTS = [
  {
    what: "the stranded invitation - a seat held against an invitation nobody can redeem",
    rows: [STRANDED_MEMBER, STRANDED_INVITATION],
    at: 1,
    status: "Invited - seat stuck",
    why: /already a member here/,
  },
  {
    what: "an active member with no device, who silently receives nothing",
    rows: [{ ...MEMBER, has_identity_key: false }],
    at: 0,
    status: "Active - no device",
    why: /No device yet - nothing will reach them/,
  },
  {
    what: "a billed seat nobody can find, on a one-seat-per-row table",
    rows: [{ ...MEMBER, extra_licence_count: 2 }],
    at: 0,
    status: "Active - extra seats",
    why: /Holds 2 more seats/,
  },
];

for (const fault of FAULTS) {
  test(`a fault word in Status: ${fault.what}`, () => {
    const html = renderMemberRows(fault.rows, null, { canAdmin: true, dash: DASH });
    const status = cells(rows(html)[fault.at])[1];
    assert.ok(
      status.startsWith(fault.status),
      `the Status cell reads "${status}" and should open "${fault.status}"`,
    );
    // The explanation is there too, and it is in the hint rather than in the word.
    assert.match(status, fault.why, "the fault word carries no explanation at all");
    assert.match(status, /<span class="tip-body"/);
  });
}

test("the fourth fault: a failed seat-totals read marks every row it disables", () => {
  // The sentence saying why the licence control cannot be used moved into a hint, and
  // the notice about the failed dashboard read is written into the Licenses room --
  // which an administrator standing in the Members room never sees. Without a word
  // here, a table whose licence column does nothing looks exactly like one that works.
  const html = renderMemberRows([MEMBER, INVITATION], null, { canAdmin: true, dash: null });
  for (const row of rows(html)) {
    assert.match(cells(row)[1], /- seats unknown/);
  }
});

test("a healthy row carries no fault word at all, so the marked rows stand out", () => {
  // A fault word on every row would be worth nothing.
  assert.deepEqual(memberFaults(MEMBER, [MEMBER], { dash: DASH, canAdmin: true }), []);
  const html = renderMemberRows([MEMBER], null, { canAdmin: true, dash: DASH });
  assert.equal(cells(rows(html)[0])[1], "Active");
});

test("a plain member's table is the same table, with no control and no wiring on it", () => {
  const html = renderMemberRows(HARD_ROWS, null, { canAdmin: false, dash: DASH });
  assert.ok(!html.includes("data-act="));
  assert.ok(!html.includes("<input"));
  assert.ok(html.includes("parent@greenfield.test"));
});
