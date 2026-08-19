// EVERY ACTION A SCHOOL CAN SEE IN ITS OWN AUDIT LOG ROOM READS AS WORDS.
//
// auditActionLabel falls through to the raw action string for anything AUDIT_ACTION_LABELS
// does not know. That fall-through is deliberate and stays -- an unlabelled code printed
// verbatim is a visible defect, where a blank cell or a "(unknown)" placeholder would be an
// invisible one. But it means an unlabelled reachable code shows a Seat-Admin
// "organisation.seat_released_duplicate" on their own page, and that is the room failing at
// the one thing it does.
//
// Two such codes shipped: organisation.invitation_created and
// organisation.seat_released_duplicate, three rows across two live Organisations, none of
// them on the test Organisation -- which is why nobody had seen it. Adding the two strings
// fixes those three rows and nothing else. THIS FILE is the fix: it derives the reachable
// set from the SQL that writes it, so the next writer arrives labelled or arrives red.
//
// ---------------------------------------------------------------------------
// HOW A CODE REACHES A SCHOOL, WITHOUT A DATABASE TO ASK
// ---------------------------------------------------------------------------
// list_organisation_audit_log returns exactly `organisation_id = p_organisation_id and
// audience = 'organisation'`. So "reachable" means "a row that lands at audience
// 'organisation'", and there are two ways a row gets there. Both are readable in the SQL:
//
//   THE FORWARD RULE -- the call names `p_audience => 'organisation'`. _audit_append RAISES
//   for a call that names an Organisation without an audience, so this is the ONLY way a
//   write made today lands on the surface. Nothing is implicit and nothing is guessed.
//
//   THE HISTORY RULE -- the call takes the audience by derivation (no p_audience) with
//   `p_target_kind => 'organisation'` and no Click. Those rows landed 'operator' when they
//   were written, and migration 0133 §3c PROMOTED every one that already existed to
//   audience 'organisation' -- the pre-A24 history a school could never reach before. Three
//   of the codes on the live surface got there this way, including seat_released_duplicate,
//   whose only writer is a one-shot backfill loop inside migration 0119.
//
// The history rule over-includes slightly: 0133 has run, so a NEW derived-audience row
// written tomorrow lands 'operator' and stays there. Over-inclusion is the right side to
// err on. A label for a code that turns out unreachable costs one string nobody reads; a
// missing label costs a school reading an identifier off its own audit page.
//
// supabase/tests/*.sql is deliberately not scanned. Those are pgTAP fixtures that write
// inside a rolled-back transaction; 'organisation.test' is not an act anybody performed.
//
// ---------------------------------------------------------------------------
// WHAT THIS CANNOT SEE, AND WHY THE RETIRED SET IS TYPED OUT
// ---------------------------------------------------------------------------
// A writer that is DELETED from the tree takes its action string with it, while its rows
// stay on the surface forever -- audit_log is append-only and retained indefinitely. Source
// enumeration is blind to those by construction, so they are named below with the
// retirement that removed them. The set is small, it is checked in the same direction as
// the labels it protects, and the reverse assertion at the bottom keeps it honest: a label
// may exist only for a code this file can still find, or for a code listed here.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

import { AUDIT_ACTION_LABELS, auditActionLabel } from "../../web/console/views.js";

const REPO = fileURLToPath(new URL("../../", import.meta.url));

// The two directories that hold every _audit_append call site. supabase/schema/functions is
// the canonical home of every function body (ADR-0050); supabase/migrations holds the
// one-shot backfill loops that also write audit rows -- 0119's duplicate-seat release is
// the live example, and skipping migrations would have missed exactly the code that
// prompted this file.
const SQL_DIRS = ["supabase/schema/functions", "supabase/migrations"];

// _audit_append's own file defines the function rather than calling it.
const NOT_A_CALL_SITE = new Set(["_audit_append.sql"]);

// Positional parameter order of public._audit_append, so a call that mixes bare arguments
// with `p_x => y` arguments is read the way Postgres reads it.
const PARAM_ORDER = [
  "p_click_id",
  "p_action",
  "p_target_kind",
  "p_target_id",
  "p_detail",
  "p_audience",
  "p_organisation_id",
  "p_invoice_number",
];

// A code whose WRITER IS GONE from the tree, whose rows are not. Each entry names the
// retirement, because "why is there a label for something nothing writes?" is a question a
// future reader will ask and deserves an answer in the place they ask it.
const RETIRED_ORGANISATION_ACTIONS = new Map([
  [
    "organisation.invitation_created",
    "create_organisation_invitation, retired by A22 (2026-08-13) when unaddressed cohort " +
      "join links went away. Its rows predate the retirement and 0133 §3c promoted them.",
  ],
  [
    "organisation.member_reinstated",
    "reinstate_organisation_member, retired by A29. An act nobody can perform any more is " +
      "not an act that never happened.",
  ],
]);

// ---------------------------------------------------------------------------
// A SMALL SQL READER. Enough to find the calls and read their literal arguments, and
// deliberately not more -- it must never quietly mis-read a call and report a clean set.
// ---------------------------------------------------------------------------

// Blank out `--` line comments, leaving quoted strings intact and the byte count unchanged
// so line numbers in a failure message stay true. A commented-out call is not a call, and a
// header paragraph naming an action string is not a writer.
function blankComments(sql) {
  let out = "";
  let i = 0;
  while (i < sql.length) {
    if (sql[i] === "'") {
      const end = endOfLiteral(sql, i);
      out += sql.slice(i, end);
      i = end;
      continue;
    }
    if (sql[i] === "-" && sql[i + 1] === "-") {
      let j = i;
      while (j < sql.length && sql[j] !== "\n") j += 1;
      out += " ".repeat(j - i);
      i = j;
      continue;
    }
    out += sql[i];
    i += 1;
  }
  return out;
}

// Index one past the closing quote of the single-quoted literal starting at `start`.
// '' inside a literal is an escaped quote, not the end of it.
function endOfLiteral(sql, start) {
  let i = start + 1;
  while (i < sql.length) {
    if (sql[i] === "'" && sql[i + 1] === "'") {
      i += 2;
      continue;
    }
    if (sql[i] === "'") return i + 1;
    i += 1;
  }
  return sql.length;
}

// Index of the ')' closing the '(' at `open`, skipping nested parens and literals.
function endOfCall(sql, open) {
  let depth = 0;
  let i = open;
  while (i < sql.length) {
    if (sql[i] === "'") {
      i = endOfLiteral(sql, i);
      continue;
    }
    if (sql[i] === "(") depth += 1;
    else if (sql[i] === ")") {
      depth -= 1;
      if (depth === 0) return i;
    }
    i += 1;
  }
  return -1;
}

function splitTopLevelCommas(inner) {
  const args = [];
  let depth = 0;
  let start = 0;
  let i = 0;
  while (i < inner.length) {
    if (inner[i] === "'") {
      i = endOfLiteral(inner, i);
      continue;
    }
    if (inner[i] === "(") depth += 1;
    else if (inner[i] === ")") depth -= 1;
    else if (inner[i] === "," && depth === 0) {
      args.push(inner.slice(start, i).trim());
      start = i + 1;
    }
    i += 1;
  }
  args.push(inner.slice(start).trim());
  return args.filter((a) => a.length > 0);
}

// The text of a single-quoted literal, or null for anything else (a variable, an
// expression, a concatenation). null is a refusal to guess, not an absence -- the callers
// below turn it into a failure rather than skipping the call.
function literal(arg) {
  if (arg === undefined) return undefined;
  const m = arg.match(/^'((?:[^']|'')*)'(?:::[A-Za-z_.]+)?$/);
  return m ? m[1].replace(/''/g, "'") : null;
}

function auditAppendCalls() {
  const calls = [];
  for (const dir of SQL_DIRS) {
    for (const file of readdirSync(join(REPO, dir)).sort()) {
      if (!file.endsWith(".sql") || NOT_A_CALL_SITE.has(file)) continue;
      const raw = readFileSync(join(REPO, dir, file), "utf8");
      const sql = blankComments(raw);
      const call = /perform\s+public\._audit_append\s*\(/g;
      let m;
      while ((m = call.exec(sql)) !== null) {
        const open = m.index + m[0].length - 1;
        const close = endOfCall(sql, open);
        assert.notEqual(close, -1, `unbalanced _audit_append( in ${dir}/${file}`);
        const args = {};
        let positional = 0;
        for (const arg of splitTopLevelCommas(sql.slice(open + 1, close))) {
          const named = arg.match(/^(p_[a-z_]+)\s*=>\s*([\s\S]*)$/);
          if (named) args[named[1]] = named[2].trim();
          else {
            args[PARAM_ORDER[positional]] = arg;
            positional += 1;
          }
        }
        calls.push({
          where: `${dir}/${file}:${sql.slice(0, m.index).split("\n").length}`,
          args,
        });
      }
    }
  }
  return calls;
}

// The forward rule and the history rule, in the order the header states them.
function reachesTheOrganisationRoom(args) {
  if (literal(args.p_audience) === "organisation") return true;
  return args.p_audience === undefined && literal(args.p_target_kind) === "organisation";
}

const CALLS = auditAppendCalls();
const ORGANISATION_CALLS = CALLS.filter((c) => reachesTheOrganisationRoom(c.args));

// ---------------------------------------------------------------------------
// THE READER MUST BE WORKING BEFORE ITS SILENCE MEANS ANYTHING
// ---------------------------------------------------------------------------

test("the SQL reader actually found the audit writers", () => {
  // A parser that matches nothing enumerates nothing and passes everything. These floors
  // are the difference between "no unlabelled code" and "no code". They sit well under
  // today's counts -- 48 calls, 29 of them Organisation-reachable, carrying 25 distinct
  // action codes -- so ordinary work does not trip them; a rename that breaks the match
  // drops them to zero and this fails first, before the silence can be read as a pass.
  //
  // The counts moved from 41/27/23 when the POC-deadline sweep and the invitation
  // delivery writers landed beside this file. The FLOORS deliberately did not move with
  // them: a floor that is re-tightened to whatever today happens to be would fail on the
  // next ordinary addition, which is how a sanity check turns into a chore and then into
  // a skip.
  assert.ok(
    CALLS.length >= 30,
    `only ${CALLS.length} _audit_append calls found across ${SQL_DIRS.join(" and ")} -- ` +
      "the reader has stopped matching the call shape, so every assertion below is vacuous",
  );
  assert.ok(
    ORGANISATION_CALLS.length >= 18,
    `only ${ORGANISATION_CALLS.length} of ${CALLS.length} audit writes reach the ` +
      "Organisation audit room -- expected at least 18, so either the audience argument " +
      "has been renamed or the reader has stopped reading it",
  );
});

test("every action string this file reads is a literal it can vouch for", () => {
  // A call built from a variable or a concatenation cannot be checked against the label map
  // at all, and the honest response is to fail rather than to quietly enumerate the rest.
  // If one ever lands, decide what the code can be and either write it out at the call site
  // or name it in the label map by hand -- do not soften this into a skip.
  const unreadable = ORGANISATION_CALLS.filter((c) => typeof literal(c.args.p_action) !== "string");
  assert.deepEqual(
    unreadable.map((c) => `${c.where} -> ${c.args.p_action}`),
    [],
    "an Organisation-audience audit write names an action this file cannot read as a " +
      "literal string, so it cannot be checked for a label",
  );
});

// ---------------------------------------------------------------------------
// THE ASSERTION THIS FILE EXISTS FOR
// ---------------------------------------------------------------------------

test("every action code a school can reach has a label, not a raw identifier", () => {
  const missing = [];
  for (const call of ORGANISATION_CALLS) {
    const action = literal(call.args.p_action);
    if (AUDIT_ACTION_LABELS[action] === undefined) missing.push(`${action}  (${call.where})`);
  }
  for (const [action, retirement] of RETIRED_ORGANISATION_ACTIONS) {
    if (AUDIT_ACTION_LABELS[action] === undefined) missing.push(`${action}  (${retirement})`);
  }
  assert.deepEqual(
    [...new Set(missing)].sort(),
    [],
    "these action codes land in an Organisation's own audit log room with no label, so a " +
      "Seat-Admin reads the bare identifier off their own page. Add each one to " +
      "AUDIT_ACTION_LABELS in web/console/views.js, in plain English and past tense, the " +
      'way "Removed a member" and "Released a held seat" are written',
  );
});

test("a labelled code is one a writer can still produce, or one named as retired", () => {
  // The other direction, and the reason the retired set is typed out rather than inferred.
  // Delete a writer and its label becomes unexplained; this makes the deletion say so.
  const reachable = new Set(ORGANISATION_CALLS.map((c) => literal(c.args.p_action)));
  const unexplained = Object.keys(AUDIT_ACTION_LABELS).filter(
    (action) => !reachable.has(action) && !RETIRED_ORGANISATION_ACTIONS.has(action),
  );
  assert.deepEqual(
    unexplained.sort(),
    [],
    "these labels name no writer this file can find. If the writer was retired, add the " +
      "code to RETIRED_ORGANISATION_ACTIONS with the retirement that removed it and KEEP " +
      "the label -- historic rows still carry the code. If the code never existed, remove " +
      "the label",
  );
});

test("nothing sits in the retired set that a writer still produces", () => {
  const reachable = new Set(ORGANISATION_CALLS.map((c) => literal(c.args.p_action)));
  const stillLive = [...RETIRED_ORGANISATION_ACTIONS.keys()].filter((a) => reachable.has(a));
  assert.deepEqual(
    stillLive,
    [],
    "these codes are listed as retired but a live writer still produces them -- remove " +
      "them from RETIRED_ORGANISATION_ACTIONS so the source enumeration covers them",
  );
});

// ---------------------------------------------------------------------------
// THE TWO CODES THAT SHIPPED UNLABELLED, PINNED
// ---------------------------------------------------------------------------

test("the two codes that reached live Organisations unlabelled read as sentences", () => {
  // Three rows across Greenfield Preparatory and myClick Organisation on 2026-08-19, none
  // on the test Organisation. The enumeration above is what stops the next one; these two
  // are pinned because a label the enumeration merely requires to EXIST could still be
  // reintroduced as the identifier itself.
  assert.equal(auditActionLabel("organisation.invitation_created"), "Created a join link");
  assert.equal(auditActionLabel("organisation.seat_released_duplicate"), "Released a duplicate seat");
});

test("an unlabelled code still prints itself, because a blank cell would hide it", () => {
  // The fall-through is the design and it stays. A code nobody has labelled yet should be
  // ugly on screen -- that is how this defect was found at all.
  assert.equal(auditActionLabel("organisation.not_a_real_action"), "organisation.not_a_real_action");
});
