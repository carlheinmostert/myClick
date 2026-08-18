// What a portal-e2e run AMOUNTS TO: the tally, the words, and the exit code.
//
// WHY THIS IS A SEPARATE MODULE AND NOT SIX LINES AT THE BOTTOM OF run.mjs.
//
// run.mjs cannot be tested. It imports playwright-core, launches Chromium and needs
// three staging secrets, and CI has none of them -- run.mjs exits before runLive, and
// the smoke step runs `node --test ./harness/*.test.mjs`, which never imports run.mjs at
// all. So a case file is not merely unrun in CI: it is never loaded. Anything whose
// correctness lives inside run.mjs is therefore unverifiable by construction, which is
// how the defect below survived.
//
// Everything here is pure: results in, tally and words and exit code out. No IO, no
// clock, no network. harness/outcome.test.mjs exercises it under plain `node --test`,
// which the smoke step DOES run on every pull request.
//
// THE DEFECT THIS REPLACES. run.mjs caught a thrown SKIP_ marker and recorded it as
// `{ ok: true, skipped: true }`. `ok: true` is the same field a pass sets, the runner
// exited 0, and the closing line counted cases rather than outcomes -- so a licence case
// that never ran reported the whole run green, and no reader of the exit code or the last
// line could tell it apart from one that ran and passed. That is a silent fallback inside
// the test harness, which is the one place the project's no-silent-fallbacks rule matters
// most: a harness that lies about a skip removes the signal everything else depends on.
//
// WHAT A SKIP IS AND IS NOT. A case skips on a shared-staging condition it cannot fix and
// must not paper over -- no spare seats, a seat held in another Organisation. Those are
// real, they are the operator's to clear, and they are NOT defects in the console. So a
// skip must not be a failure. But it must also never be invisible, and never be a pass.
// Hence three outcomes and three exit codes rather than two of each.

/** Every live case ran and passed. */
export const EXIT_PASS = 0;
/** At least one live case failed. */
export const EXIT_FAIL = 1;
/** Nothing failed, but at least one live case never ran. Not a pass, not a failure. */
export const EXIT_SKIPPED = 2;

export const CASE_STATUSES = Object.freeze(["pass", "skip", "fail"]);

/**
 * results: [{ name, status: "pass" | "skip" | "fail", ms, msg? }]
 * -> { passed, skipped, failed, exitCode, lines }
 *
 * `lines` is the summary the runner MUST print. It always carries the tally, and when
 * anything skipped it carries the block naming each skipped case and what an operator
 * has to do. It is returned rather than printed so a test can read the words.
 */
export function summariseRun(results) {
  if (!Array.isArray(results)) {
    throw new Error("portal-e2e: summariseRun needs the results array");
  }

  const counts = { pass: 0, skip: 0, fail: 0 };
  for (const result of results) {
    // FAIL LOUD ON AN UNKNOWN STATUS rather than defaulting it. Defaulting is what
    // `ok: true` did: a value nobody chose, read as a pass. A status this function does
    // not recognise is a bug in the caller and it stops the run.
    if (!CASE_STATUSES.includes(result?.status)) {
      throw new Error(
        `portal-e2e: case ${result?.name ?? "(unnamed)"} reported an unknown status ` +
          `${JSON.stringify(result?.status)}; expected one of ${CASE_STATUSES.join(", ")}`,
      );
    }
    counts[result.status] += 1;
  }

  const total = results.length;
  const lines = [
    `portal-e2e: ${counts.pass} passed, ${counts.skip} skipped, ${counts.fail} failed ` +
      `(of ${total} live case${total === 1 ? "" : "s"})`,
  ];

  if (counts.skip > 0) {
    // The sentence a reader of a green-looking log needs in front of them, in the words
    // that stop them concluding the suite covered what it says it covers.
    lines.push(
      `portal-e2e: THIS RUN IS NOT A CLEAN PASS - ${counts.skip} live case${
        counts.skip === 1 ? "" : "s"
      } never ran:`,
    );
    for (const result of results) {
      if (result.status !== "skip") continue;
      lines.push(`portal-e2e:   SKIPPED ${result.name}: ${result.msg ?? "(no reason recorded)"}`);
    }
    lines.push(
      `portal-e2e: exit ${EXIT_SKIPPED} means "nothing failed, but the cases above did ` +
        `not run". Clear the staging condition each one names, then re-run for a ${EXIT_PASS}.`,
    );
  }

  // Order matters: a failure outranks a skip, because a run with both is a red run and
  // the skips are the lesser news.
  let exitCode = EXIT_PASS;
  if (counts.fail > 0) exitCode = EXIT_FAIL;
  else if (counts.skip > 0) exitCode = EXIT_SKIPPED;

  return {
    passed: counts.pass,
    skipped: counts.skip,
    failed: counts.fail,
    exitCode,
    lines,
  };
}

/**
 * -> the SKIP_ marker in a thrown message, or null.
 *
 * ANY SKIP_ marker, not one hard-coded name: a case skips on a condition it cannot fix,
 * and each such condition is a different sentence with the same standing. Matching one
 * name meant the second such condition read as a failure of the console. Two exist today,
 * SKIP_NO_SEATS and SKIP_HELD_ELSEWHERE, and the next one needs no change here.
 *
 * It is pulled out of run.mjs for the same reason as the rest of this file: the regex is
 * the thing that decides whether a red is reported as a skip, and it could not be tested
 * where it was.
 */
export function skipMarkerIn(message) {
  return String(message ?? "").match(/\bSKIP_[A-Z_]+\b/)?.[0] ?? null;
}
