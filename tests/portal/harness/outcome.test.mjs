// The run verdict, tested where CI can actually reach it.
//
// This file runs under `npm run test:smoke` (node --test ./harness/*.test.mjs), which is
// the ONE portal step GitHub Actions runs unconditionally. The live cases do not run in
// CI -- the three PORTAL_* secrets are absent, so run.mjs exits before runLive and the
// case files are never even imported -- which is exactly why the skip verdict lives in
// harness/outcome.mjs rather than inside run.mjs.
//
// Local: node --test tests/portal/harness/outcome.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";

import {
  CASE_STATUSES,
  EXIT_FAIL,
  EXIT_PASS,
  EXIT_SKIPPED,
  skipMarkerIn,
  summariseRun,
} from "./outcome.mjs";

const pass = (name) => ({ name, status: "pass", ms: 10 });
const skip = (name, msg) => ({ name, status: "skip", ms: 10, msg });
const fail = (name, msg) => ({ name, status: "fail", ms: 10, msg });

test("the three exit codes are distinct, and a clean run is 0", () => {
  assert.equal(new Set([EXIT_PASS, EXIT_FAIL, EXIT_SKIPPED]).size, 3);
  const verdict = summariseRun([pass("a"), pass("b"), pass("c")]);
  assert.equal(verdict.exitCode, EXIT_PASS);
  assert.deepEqual(
    [verdict.passed, verdict.skipped, verdict.failed],
    [3, 0, 0],
  );
});

// THE DEFECT, LOCKED DOWN. This is the assertion the old runner could not have passed:
// it recorded a skip as `ok: true` and exited 0, so these two runs were byte-identical
// to anything reading the exit code, and near-identical in the log.
test("A RUN WITH A SKIP IS NOT THE SAME RUN AS ONE WHERE IT PASSED", () => {
  const allPassed = summariseRun([pass("signin-overview"), pass("licence-allocate-return")]);
  const oneSkipped = summariseRun([
    pass("signin-overview"),
    skip("licence-allocate-return", "SKIP_NO_SEATS - no spare seat of either product"),
  ]);

  assert.notEqual(
    oneSkipped.exitCode,
    allPassed.exitCode,
    "a skipped run exits the same code as a clean pass",
  );
  assert.notDeepEqual(
    oneSkipped.lines,
    allPassed.lines,
    "a skipped run prints the same summary as a clean pass",
  );
  assert.equal(oneSkipped.exitCode, EXIT_SKIPPED);
  assert.equal(oneSkipped.passed, 1);
  assert.equal(oneSkipped.skipped, 1);
});

test("a skip is NOT counted or exited as a failure", () => {
  const verdict = summariseRun([pass("a"), skip("b", "SKIP_HELD_ELSEWHERE - seat held by Greenfield")]);
  assert.equal(verdict.failed, 0, "a skip was counted as a failure");
  assert.notEqual(verdict.exitCode, EXIT_FAIL, "a skip exited as a failure");
});

test("the summary always states the tally, and names every skipped case and its reason", () => {
  const verdict = summariseRun([
    pass("signin-overview"),
    skip("invite-mint-revoke", "SKIP_NO_SEATS - mint seats via sync_organisation_subscription"),
    skip("licence-allocate-return", "SKIP_HELD_ELSEWHERE - held in Greenfield Preparatory"),
  ]);
  const text = verdict.lines.join("\n");

  assert.match(text, /1 passed, 2 skipped, 0 failed \(of 3 live cases\)/);
  assert.match(text, /NOT A CLEAN PASS/);
  assert.match(text, /SKIPPED invite-mint-revoke: SKIP_NO_SEATS/);
  assert.match(text, /SKIPPED licence-allocate-return: SKIP_HELD_ELSEWHERE/);
  // The operator action survives into the summary, which is the whole reason a case
  // spells one out when it skips.
  assert.match(text, /sync_organisation_subscription/);
  assert.match(text, /Greenfield Preparatory/);
});

test("a clean pass says nothing about skips", () => {
  const text = summariseRun([pass("a")]).lines.join("\n");
  assert.doesNotMatch(text, /SKIPPED/);
  assert.doesNotMatch(text, /NOT A CLEAN PASS/);
  assert.match(text, /1 passed, 0 skipped, 0 failed \(of 1 live case\)/);
});

test("a failure outranks a skip", () => {
  const verdict = summariseRun([pass("a"), skip("b", "SKIP_NO_SEATS"), fail("c", "boom")]);
  assert.equal(verdict.exitCode, EXIT_FAIL);
  assert.equal(verdict.failed, 1);
  // The skip is still reported. A red run does not get to swallow the other news.
  assert.match(verdict.lines.join("\n"), /SKIPPED b/);
});

test("an empty run is not silently a pass-shaped nothing", () => {
  // No live case ran at all. Zero failures and zero skips, so the code is 0 -- but the
  // line says "0 passed" out loud rather than "0 case(s) finished", which was the old
  // wording and read like an accomplishment.
  const verdict = summariseRun([]);
  assert.equal(verdict.exitCode, EXIT_PASS);
  assert.match(verdict.lines.join("\n"), /0 passed, 0 skipped, 0 failed/);
});

test("an unknown status fails loud rather than defaulting to a pass", () => {
  assert.throws(
    () => summariseRun([{ name: "a", status: "ok" }]),
    /unknown status/,
  );
  assert.throws(() => summariseRun([{ name: "a" }]), /unknown status/);
  // The old shape specifically: `ok: true, skipped: true` and no status at all.
  assert.throws(() => summariseRun([{ name: "a", ok: true, skipped: true }]), /unknown status/);
  assert.throws(() => summariseRun("not an array"), /needs the results array/);
  assert.deepEqual([...CASE_STATUSES].sort(), ["fail", "pass", "skip"]);
});

test("skipMarkerIn finds any SKIP_ marker, and nothing else", () => {
  assert.equal(skipMarkerIn("case: SKIP_NO_SEATS - no spare seat"), "SKIP_NO_SEATS");
  assert.equal(skipMarkerIn("case: SKIP_HELD_ELSEWHERE - held by another org"), "SKIP_HELD_ELSEWHERE");
  // The next one, which needs no change here. This is the property that matters.
  assert.equal(skipMarkerIn("case: SKIP_SOMETHING_NEW - a future condition"), "SKIP_SOMETHING_NEW");
  assert.equal(skipMarkerIn("invited row status not \"Invited\"; got: Cancelled"), null);
  assert.equal(skipMarkerIn("locator.click: Timeout 20000ms exceeded"), null);
  // Lower case is not a marker: a real failure mentioning "skip_no_seats" in passing
  // must not be laundered into a skip.
  assert.equal(skipMarkerIn("the console said: skip_no_seats"), null);
  assert.equal(skipMarkerIn(null), null);
});
