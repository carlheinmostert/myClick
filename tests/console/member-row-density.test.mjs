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
import { renderMemberRows, memberFaults, memberNotes, flowFault } from "../../web/console/views.js";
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

// The stylesheet with its prose taken out. Several of these comments quote the rules
// they replaced, so a check for the ABSENCE of a rule has to read the rules.
const rules = css.replace(/\/\*[\s\S]*?\*\//g, "");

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
  // THERE IS NO BREAKPOINT, AND ONE HERE COSTS 48px OF TABLE AND A SCROLLBAR. A
  // `@media (min-width: 1200px) { max-width: min(1280px, 100% - 48px) }` shipped in
  // an earlier draft of this change, to keep a bezel margin on a 1280 laptop. It
  // made the content box viewport-48 below the breakpoint and viewport-96 above it:
  // measured, 1151px at a 1199 viewport with the table quiet, 1104px at 1200 with
  // 26px behind a sideways scrollbar. Widening the window by ONE PIXEL introduced
  // the scroll this whole file exists to prevent, and the step is the whole margin
  // wherever the breakpoint is put. The bezel margin at 1280 is the 24px of padding
  // and nothing else, which is what leaves the Status column room for a fault word.
  //
  // Read off the RULES rather than the file: the comment above that rule quotes the
  // media query it replaced, and a check against the raw text would be tripped by
  // the sentence explaining why the thing is gone.
  assert.ok(
    !/@media \(min-width: 1200px\)/.test(rules),
    "the breakpoint is back, and with it the 1200-1225 band that scrolls sideways",
  );
  assert.match(css, /#screen-signin, #screen-join, #screen-picker \{ max-width: 620px/,
    "the three read-only screens must stay exactly as they were");
  assert.match(css, /td\.email, td\.you, td\.id \{ white-space: nowrap; \}/);
  assert.match(css, /td\.status \{ white-space: nowrap; \}/);
  assert.match(css, /td\.comment \{ white-space: nowrap; \}/);
  assert.match(css, /td\.comment \.line \{[\s\S]*?max-width: 200px;[\s\S]*?text-overflow: ellipsis;[\s\S]*?white-space: nowrap;/);
  assert.match(css, /td\.role-cell \{ white-space: nowrap; \}/, "Seat Admin is free to wrap again");
  assert.match(css, /\.flowstrip \{[\s\S]*?height: 14px;/, "the Flow strip is no longer a fixed height");
  // A35 TOOK THE CONTROL FROM 110px TO 72px. A45 PUT IT BACK, AND THE GOVERNOR MOVED.
  //
  // A35's measurement, kept because the arithmetic below is still read against it:
  // in Chromium at a 1280 viewport, the same twelve-row worst case on both branches in
  // one run, the control went 110px -> 72px (two 34px boxes and a 4px gap, where there
  // had been three boxes and two gaps), the Licence column went 147.63px -> 145.03px,
  // and the table's max-content width went 1210.02px -> 1207.13px inside the same
  // 1232px region. Neither branch scrolled sideways.
  //
  // A45 GAVE THE LADDER'S FLOOR A BUTTON AND WALKED THOSE THREE NUMBERS BACK EXACTLY.
  // Re-measured the same way, staging against this branch in one run at 1280: the
  // licence group 72.00 -> 110.00px, the Licence column 145.03 -> 147.63px, the table's
  // max-content 1207.12 -> 1210.01px, unique row heights [75] on both, and no scrollbar
  // on either -- #members-region reports clientWidth 1232 == scrollWidth 1232 before
  // and after. NO CSS CHANGED to do it: the group is emergent from
  // `.licence { display: inline-flex; gap: 4px }` and `.licence button { width: 34px }`,
  // and there is no 72px pin anywhere in the stylesheet to update.
  //
  // AND THIS IS WHERE WHAT SETS THE COLUMN'S WIDTH CHANGES HANDS, which is a real
  // change in the arithmetic and not a rounding. Under A35 the control was NOT the
  // governor -- the Flow strip was, which is why dropping a whole button bought 38px of
  // slack INSIDE the column and only 2.89px of table. Measured at 1280 on both
  // branches: a photographer row's Flow strip contributes 130.11px either way (it is
  // measured at width:max-content, because the strip STRETCHES to its cell and its
  // laid-out width is not its contribution), while the control's line -- the group plus
  // the hint mark beside it -- went 95.00px -> 133.00px. 133 > 130.11, so the CONTROL is
  // now the widest thing in the cell and it is the control that decides this column. A
  // later change that widens the Flow strip no longer costs the table until it passes
  // the group; a fourth rung would cost the table immediately.
  //
  // The 30px height is what keeps .lic-cell at 48 (30 for the control, 4, then 14 for
  // the Flow strip), and that is what keeps every row exactly 75px tall -- measured,
  // twelve rows, one unique height, on both branches.
  //
  // A40 SWAPPED THE PHOTOGRAPHER MARK AND MOVED NONE OF THESE NUMBERS, which is worth
  // recording because the new mark is PORTRAIT -- a 22x38 iris going into a 34x30
  // landscape box, where the static camera it replaced was a square 18x18. It is drawn
  // at the rain's own height, so both marks are 12.69 x 22 and the taller one still
  // clears the 30px box by 8. Re-measured in Chromium at 1280 on the same nine hard
  // rows, against the pre-A40 branch in the same run: control 34x30 unchanged, group
  // 72px unchanged, Licence column 158.34px unchanged, table max-content 1105.66px
  // unchanged, row heights [75] unchanged, no mark overflowing its button, no sideways
  // scroll. The only measurement that moved is the set of glyph boxes, from
  // ["12.69x22", "18x18"] to ["12.69x22"] -- the pair is now one size.
  assert.match(css, /\.licence button \{[\s\S]*?width: 34px; height: 30px;/);
  assert.match(css, /\.licence \{ display: inline-flex; gap: 4px; \}/);
  assert.match(css, /\.lic-cell \{[\s\S]*?height: 48px;/);
});

test("A46: THE LICENCE CELL IS THREE CONTROLS WIDE ON EVERY ROW THAT GETS ONE", () => {
  // A35 took the None button out and this case pinned the two that were left, because
  // the slack it bought was the width budget's only slack. A45 spent that slack back on
  // a member's row: the ladder's floor is a button now, and there are three.
  //
  // A46 SPENDS IT ON THE INVITATION ROW TOO, AND THE COUNT IS NOW UNIFORM. A45 split it
  // by row kind on the grounds that "this person is a member and funds themselves" is a
  // claim about somebody who has ARRIVED -- an objection to the WORDING, which should
  // not have decided which rows get the rung. The invitation has the rung with its own
  // words ("No seat held"), so every row that carries a control carries three.
  //
  // A FOURTH RUNG IS WHAT THIS CASE NOW EXISTS TO CATCH. Measured at 1280, the group
  // is 110px and the Licence column is 147.63px, which is what it was before A35 and
  // fits with no sideways scroll. The control is the widest thing in the cell again,
  // so the next button added here comes straight off the table.
  const html = renderMemberRows(HARD_ROWS, null, { canAdmin: true, dash: DASH });
  const licenceCells = rows(html)
    .map((row) => cells(row)[3])
    .filter((cell) => cell.includes("class=\"licence\""));
  // Eight of the nine hard rows: everything but the cancelled invitation, which is
  // the word None and no control at all.
  assert.equal(licenceCells.length, 8, "the fixture stopped covering the rows that get a control");
  // Five members and three live invitations, told apart by the write each is wired to
  // rather than by position -- the fixture's order is not a contract.
  const memberCells = licenceCells.filter((cell) => cell.includes(`data-act="licence"`));
  const invitationCells = licenceCells.filter((cell) =>
    cell.includes(`data-act="invitation-licence"`),
  );
  assert.equal(memberCells.length + invitationCells.length, 8, "a cell is wired to neither write");
  assert.equal(invitationCells.length, 3);
  for (const [index, cell] of memberCells.entries()) {
    assert.equal(
      (cell.match(/data-product="/g) ?? []).length,
      3,
      `member licence cell ${index} does not carry exactly three rungs`,
    );
  }
  for (const [index, cell] of invitationCells.entries()) {
    assert.equal(
      (cell.match(/data-product="/g) ?? []).length,
      3,
      `invitation licence cell ${index} does not carry exactly three rungs`,
    );
    assert.ok(
      cell.includes(`data-product="own"`),
      `invitation licence cell ${index} lost the floor A46 gave it`,
    );
  }
  // And it is the same rung in the same place on both kinds -- the floor is drawn
  // first, so a ladder read left to right means the same thing on every row. The
  // widths above only hold because the cell is ONE shape, not two.
  for (const cell of licenceCells) {
    assert.match(cell, /<span class="licence"[^>]*>\s*<button[^>]*data-product="own"/);
  }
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
  // THE THREE FLOW FAULTS. This change moved the Flow sentences out of a visible
  // cell and into the licence hint, and stopped there -- so a photographer who
  // cannot publish at all rendered "Active" with nothing else on the row saying
  // otherwise. The bar carries no state class, so paused and ok draw identically at
  // 6px, and the only other notice is the org-level count in the Licenses room,
  // which names no person and which an administrator standing in the Members room
  // never sees. Exactly the argument that put "seats unknown" in Status.
  {
    what: "a photographer whose grace window has run out and who cannot publish",
    rows: [{ ...PHOTOGRAPHER, flow_state: "paused", flow_consumed_gb: 250 }],
    at: 0,
    status: "Active - paused",
    why: /Publishing is paused for them/,
  },
  {
    what: "a photographer over their allowance, with a date publishing stops",
    rows: [
      {
        ...PHOTOGRAPHER,
        flow_state: "grace",
        flow_consumed_gb: 250,
        flow_grace_expires_at: "2026-08-20T00:00:00Z",
      },
    ],
    at: 0,
    status: "Active - over Flow",
    why: /Publishing pauses for them on 2026-08-20/,
  },
  {
    what: "a photographer row whose Flow state the server did not give us",
    rows: [{ ...PHOTOGRAPHER, flow_state: null }],
    at: 0,
    status: "Active - Flow unknown",
    why: /No Flow state recorded/,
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
  // And a busy photographer is not a broken one. warning and critical are somebody
  // using what they were given, with a bar and a figure saying exactly where they
  // stand; a word on every busy photographer's row would be the same nothing.
  for (const state of ["ok", "warning", "critical"]) {
    assert.equal(flowFault({ ...PHOTOGRAPHER, flow_state: state }), null, state);
  }
  // A member with no photographer seat has all six Flow columns null. There is no
  // Flow position to report and a word about one would be an invention.
  assert.equal(flowFault(MEMBER), null);
  assert.equal(flowFault({ ...MEMBER, flow_state: "paused" }), null);
});

test("the FIRST row's hint opens downwards, or nothing on that row is readable", () => {
  // #members-region carries overflow-x: auto, and per CSS an auto on one axis forces
  // the other to auto too -- so the region clips vertically as well, and .tip-body
  // opens upwards into a header's worth of room. Measured on the shipped page: a
  // 58px popover on the first row with 23px cut off, losing its whole first line,
  // while the inline copy beside it is ellipsis-clipped by design. On that one row
  // the text was unreachable in BOTH places.
  assert.match(
    css,
    /#members-region tbody tr:first-child \.tip-body,\s*\n\s*#audit-region tbody tr:first-child \.tip-body \{\s*\n\s*bottom: auto; top: calc\(100% \+ 8px\);/,
  );
  // And the Change column, which sits against the region's right edge, anchors to
  // its mark rather than centring past it. The copy-invite hint holds the invitation
  // URL -- the out-of-band recovery path, not a box worth losing characters off.
  assert.match(css, /td\.actions \.tip-body \{ left: auto; right: 0; transform: none; \}/);
});

test("a plain member's table is the same table, with no control and no wiring on it", () => {
  const html = renderMemberRows(HARD_ROWS, null, { canAdmin: false, dash: DASH });
  assert.ok(!html.includes("data-act="));
  assert.ok(!html.includes("<input"));
  assert.ok(html.includes("parent@greenfield.test"));
});
