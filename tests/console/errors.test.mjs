import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import {
  describeFailure,
  SERIALISATION_FAILURE,
  INSUFFICIENT_PRIVILEGE,
} from "../../web/console/errors.js";

function err(message, code) {
  const e = new Error(message);
  if (code) e.code = code;
  return e;
}

// ---------------------------------------------------------------------------
// The stale-row rewrite. is_licence_owner answers FALSE for a row that no longer
// exists, so "caller does not own licence X" is what an administrator hits when
// the seat was deleted underneath them -- and telling them they lack permission
// for something that is simply gone sends them to support with the wrong story.
// ---------------------------------------------------------------------------

test("an ownership refusal on a seat missing from the fresh re-read is rewritten as 'no longer exists'", () => {
  const copy = describeFailure({
    error: err("assign_licence failed: assign_licence: caller does not own licence 9c1f"),
    action: "assign that seat",
    rowStillPresent: false,
  });
  assert.match(copy.title, /no longer exists/);
  assert.match(copy.body, /refreshed/);
  assert.ok(!/own licence/.test(copy.body), "the raw permission text leaked into the copy");
  assert.ok(!/own licence/.test(copy.title), "the raw permission text leaked into the title");
});

test("the same rewrite covers revoke_licence, which carries the identical message", () => {
  const copy = describeFailure({
    error: err("revoke_licence failed: revoke_licence: caller does not own licence 9c1f"),
    action: "take that seat back",
    rowStillPresent: false,
  });
  assert.match(copy.title, /no longer exists/);
});

test("an ownership refusal on a seat that IS still there keeps the server's own words", () => {
  // The row survived, so this is a real refusal and paraphrasing it would hide
  // the only description of what went wrong that anybody has.
  const copy = describeFailure({
    error: err("assign_licence failed: assign_licence: caller does not own licence 9c1f"),
    action: "assign that seat",
    rowStillPresent: true,
  });
  assert.ok(!/no longer exists/.test(copy.title));
  assert.match(copy.body, /caller does not own licence 9c1f/);
});

test("an UNKNOWN row presence is not a missing row -- a failed re-read must not become 'it is gone'", () => {
  // rowStillPresent is undefined when the re-read itself failed, or when the
  // write named no row at all. Reading that as absent would invent a fact.
  const copy = describeFailure({
    error: err("assign_licence failed: assign_licence: caller does not own licence 9c1f"),
    action: "assign that seat",
    rowStillPresent: undefined,
  });
  assert.ok(!/no longer exists/.test(copy.title));
  assert.match(copy.body, /caller does not own licence/);
});

test("a message that is not the ownership refusal is never rewritten, even with the row gone", () => {
  const copy = describeFailure({
    error: err("remove_organisation_member: refusing to remove the last active admin"),
    action: "remove that person",
    rowStillPresent: false,
  });
  assert.match(copy.body, /last active admin/);
  assert.ok(!/no longer exists/.test(copy.title));
});

// ---------------------------------------------------------------------------
// Codes
// ---------------------------------------------------------------------------

test("a serialisation failure says nothing was written and to try again", () => {
  const copy = describeFailure({
    error: err("assign_licence failed: could not serialize access due to concurrent update", SERIALISATION_FAILURE),
    action: "assign that seat",
  });
  assert.equal(copy.retry, true);
  assert.match(copy.body, /nothing was written/i);
  assert.ok(!/serialize/.test(copy.body), "raw Postgres prose reached the administrator");
});

test("the serialisation code is the string 40001, which is what Postgres actually sends", () => {
  assert.equal(SERIALISATION_FAILURE, "40001");
  assert.equal(INSUFFICIENT_PRIVILEGE, "42501");
});

test("insufficient_privilege keeps the server's own words, because they were written for a person", () => {
  // 42501 is raised by the ordinary "not an active member" refusal as well as by
  // a genuine loss of admin rights, so replacing the message would lose the only
  // thing that distinguishes them.
  const copy = describeFailure({
    error: err(
      "assign_licence failed: assign_licence: account 7f2 is not an active member of organisation 3ab; invite or reinstate them first",
      INSUFFICIENT_PRIVILEGE,
    ),
    action: "assign that seat",
  });
  assert.match(copy.body, /invite or reinstate them first/);
  assert.equal(copy.retry, false);
});

// ---------------------------------------------------------------------------
// Shape
// ---------------------------------------------------------------------------

test("the title always names the act that failed, so no message is orphaned", () => {
  const copy = describeFailure({
    error: err("boom"),
    action: "withdraw that sponsorship",
  });
  assert.equal(copy.title, "We could not withdraw that sponsorship.");
});

test("an error with no message at all still produces a body rather than an empty panel", () => {
  const copy = describeFailure({ error: err(""), action: "remove that person" });
  assert.ok(copy.body.length > 0);
});

test("a missing error object does not throw -- a failure path must not fail", () => {
  const copy = describeFailure({ error: undefined, action: "do that" });
  assert.equal(copy.title, "We could not do that.");
  assert.ok(copy.body.length > 0);
});

test("nothing this module produces mentions a colour or asks for red", () => {
  // Failures are not red anywhere in this console: red and green are reserved for
  // delete and verified elsewhere in the product.
  const copy = describeFailure({ error: err("x", SERIALISATION_FAILURE), action: "do that" });
  const text = `${copy.title} ${copy.body}`;
  assert.ok(!/\bred\b/i.test(text));
  assert.ok(!/class=/.test(text), "this module emits words, not markup");
});

// ---------------------------------------------------------------------------
// The stale-row rewrite is ARMED and NO LONGER FIRED
// ---------------------------------------------------------------------------

test("the rewrite still works, so the branch is armed rather than rotting", () => {
  const copy = describeFailure({
    error: err("assign_licence: caller does not own licence lic-9"),
    action: "change that licence",
    rowStillPresent: false,
  });
  assert.match(copy.title, /no longer exists/);
});

test("NO CALLER IN THE CONSOLE SUPPLIES rowStillPresent ANY MORE, and that is deliberate", () => {
  // The Members table replaced the seat table, so the console names a PERSON and a
  // PRODUCT rather than a licence, and set_organisation_member_licence resolves the
  // seat server-side. Nothing hands a licence id to a write, so the rewrite cannot
  // fire -- which is correct, because the server's own sentence about the member
  // having gone is a better answer than a client-side guess.
  //
  // It stays because the two RPCs it rewrites still exist and are still callable.
  // If a future action starts naming a licence again, this test is what says the
  // rewrite is back in play and must be re-read.
  const actionsSource = readFileSync(
    fileURLToPath(new URL("../../web/console/actions.js", import.meta.url)),
    "utf8",
  );
  const callers = [...actionsSource.matchAll(/^\s*licenceId,?\s*$/gm)];
  assert.equal(
    callers.length,
    0,
    "an action passed licenceId to perform() again -- re-read the stale-row branch in errors.js",
  );
});
