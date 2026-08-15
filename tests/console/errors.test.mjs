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
      "assign_licence failed: assign_licence: account 7f2 is not an active member of organisation 3ab; invite them first",
      INSUFFICIENT_PRIVILEGE,
    ),
    action: "assign that seat",
  });
  // A29 dropped "or reinstate them" from the server sentence, because there is no
  // reinstatement any more. This file passes the server's words through verbatim, so
  // the fixture tracks the server rather than paraphrasing it.
  assert.match(copy.body, /invite them first/);
  assert.ok(!/reinstat/i.test(copy.body));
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

// ---------------------------------------------------------------------------
// THE SECOND-SEAT REFUSAL (docs/data-model.md section 7.8).
//
// Nobody may be assigned two paid seats of the same product, from any combination of
// Organisations. The three messages below are LITERAL: each was captured off a live
// database by provoking the refusal through the RPC the console actually calls, so
// these tests are matched against what the server raises rather than against a
// transcription of a format string.
//
// Two of the three interpolate a raw account id. None of the three names the other
// Organisation, and the console must not either -- an Organisation learns commercial
// facts about its OWN relationship only (ADR-0055 section 2.1).
// ---------------------------------------------------------------------------

// Captured 2026-08-12 from set_organisation_member_licence and
// set_organisation_invitation_licence, second seat attempted from a SECOND
// Organisation while the first still held the seat.
const ASSIGN_REFUSAL =
  "set_organisation_member_licence failed: assign_licence: account " +
  "2c52dc83-2297-47e2-97e5-018580480213 already holds a photographer licence, so a " +
  "second one cannot be assigned";
const SPONSOR_REFUSAL =
  "set_organisation_member_licence failed: sponsor_stream_seat: account " +
  "2c52dc83-2297-47e2-97e5-018580480213 already holds a streaming licence, so a " +
  "second one cannot be assigned";
const RESERVE_REFUSAL =
  "set_organisation_invitation_licence failed: set_organisation_invitation_licence: " +
  "the person at that address already holds a photographer licence, so a second seat " +
  "cannot be held for them";
const A21_STREAMING_REFUSAL =
  "set_organisation_member_licence failed: sponsor_stream_seat: account " +
  "2c52dc83-2297-47e2-97e5-018580480213 already holds sending and receiving rights, so a " +
  "streaming seat cannot be assigned";

test("A21 refusal says they already hold sending and receiving rights, by name", () => {
  const copy = describeFailure({
    error: err(A21_STREAMING_REFUSAL, INSUFFICIENT_PRIVILEGE),
    action: "change that licence",
    subjectLabel: "parent@greenfield.test",
  });
  assert.match(copy.body, /parent@greenfield\.test already holds sending and receiving rights/);
  assert.match(copy.body, /photographer seat includes streaming/i);
  assert.match(copy.body, /not naming where those rights come from/i);
  assert.ok(!/organisation/i.test(copy.body), "A21 refusal named an Organisation");
});

test("the second-seat refusal says the PERSON already holds that licence, by name", () => {
  const copy = describeFailure({
    error: err(ASSIGN_REFUSAL, INSUFFICIENT_PRIVILEGE),
    action: "change that licence",
    subjectLabel: "parent@greenfield.test",
  });
  assert.match(copy.title, /We could not change that licence\./);
  assert.match(copy.body, /parent@greenfield\.test already holds a photographer seat/);
  assert.match(copy.body, /nobody can hold two of the same kind at once/);
});

test("the rule is stated as a PAID one, because free_personal is carved out of it", () => {
  // Every account is minted a free_personal photographer licence at signup, and the
  // invariant deliberately does not touch it. A flat "nobody can hold two" would be
  // a wider claim than the index enforces, so the sentence carries the paying
  // clause -- which is also what explains why a seat this Organisation cannot see is
  // in the way.
  const copy = describeFailure({
    error: err(ASSIGN_REFUSAL, INSUFFICIENT_PRIVILEGE),
    action: "change that licence",
    subjectLabel: "parent@greenfield.test",
  });
  assert.match(copy.body, /whoever is paying for them/);
});

test("it NEVER names another Organisation, and says out loud that it is not naming one", () => {
  // The silence is the point, but an unexplained silence is what makes an
  // administrator assume the blocking seat is their own and go hunting for it.
  const copy = describeFailure({
    error: err(ASSIGN_REFUSAL, INSUFFICIENT_PRIVILEGE),
    action: "change that licence",
    subjectLabel: "parent@greenfield.test",
  });
  // It says it is not naming the source. It does NOT claim the system never
  // discloses another affiliation -- the refusal has just disclosed that a seat
  // exists, and a sentence claiming a wider privacy posture than the code delivers
  // is the thing this branch keeps shipping.
  assert.match(copy.body, /We are not naming where the other one comes from/);
  assert.ok(
    !/only ever sees its own relationship|never their other affiliations/i.test(copy.body),
    "the copy claims a privacy posture the refusal itself does not keep",
  );
  for (const name of ["Alderley", "Bellevue", "Greenfield Preparatory"]) {
    assert.ok(!copy.body.includes(name), `the copy named an Organisation: ${name}`);
  }
});

test("the raw account id does not survive into the copy", () => {
  // Two of the three refusals interpolate one. The console is holding the person's
  // address on the same row, so showing a uuid instead is a worse answer, and the
  // rewrite exists partly to stop it.
  for (const message of [ASSIGN_REFUSAL, SPONSOR_REFUSAL]) {
    const copy = describeFailure({
      error: err(message, INSUFFICIENT_PRIVILEGE),
      action: "change that licence",
      subjectLabel: "parent@greenfield.test",
    });
    assert.ok(
      !/2c52dc83-2297-47e2-97e5-018580480213/.test(copy.body),
      "the raw account id leaked into the copy",
    );
    assert.ok(!/assign_licence|sponsor_stream_seat/.test(copy.body), "the RPC name leaked");
  }
});

test("the product is read from the message, so a streaming refusal does not say photographer", () => {
  const copy = describeFailure({
    error: err(SPONSOR_REFUSAL, INSUFFICIENT_PRIVILEGE),
    action: "change that licence",
    subjectLabel: "parent@greenfield.test",
  });
  assert.match(copy.body, /already holds a streaming seat/);
  assert.ok(!/photographer/.test(copy.body), "it named the wrong product");
});

test("the INVITED row's refusal gets the same treatment, named for the invitee", () => {
  const copy = describeFailure({
    error: err(RESERVE_REFUSAL, INSUFFICIENT_PRIVILEGE),
    action: "change the seat held for them",
    subjectLabel: "newteacher@greenfield.test",
  });
  assert.match(copy.title, /We could not change the seat held for them\./);
  assert.match(copy.body, /newteacher@greenfield\.test already holds a photographer seat/);
  assert.ok(
    !/the person at that address/.test(copy.body),
    "the server's placeholder phrase survived where the console has a real address",
  );
});

test("with NO label the sentence still explains itself, rather than going blank", () => {
  // A missing label must never turn into a missing explanation. The fallback is
  // "This person" and not "They" so the verb agrees: the first draft of this line
  // read "They already holds a photographer seat".
  const copy = describeFailure({
    error: err(ASSIGN_REFUSAL, INSUFFICIENT_PRIVILEGE),
    action: "change that licence",
  });
  assert.match(copy.body, /^This person already holds a photographer seat/);
  assert.match(copy.body, /We are not naming where the other one comes from/);
});

test("it instructs nobody, because it cannot know who is able to act", () => {
  // The tempting next sentence is "take the other seat back first". If the blocking
  // seat belongs to another Organisation this administrator cannot touch it, so that
  // would be an impossible instruction. "ask them" is the SAME impossible
  // instruction pointed at the assignee, who owns nothing: an Organisation seat has
  // owner_id NULL, there is no leave_organisation function, and every route that
  // clears assignee_id is gated on is_licence_owner or on being an admin of the
  // seat's own Organisation. So the sentence describes the set of people who CAN
  // release it and tells none of them to do anything.
  const copy = describeFailure({
    error: err(ASSIGN_REFUSAL, INSUFFICIENT_PRIVILEGE),
    action: "change that licence",
    subjectLabel: "parent@greenfield.test",
  });
  assert.ok(!/take (the|that) other seat back/i.test(copy.body));
  assert.ok(!/ask them/i.test(copy.body), "it tells the assignee to do something they cannot do");
  assert.match(
    copy.body,
    /Only that seat's owner can release it - the account whose own subscription it came from, or an admin of the Organisation that issued it/,
  );
});

test("it does NOT hand the admin a rule for working out WHERE the other seat is", () => {
  // A first draft ended "if it is one of this Organisation's seats it is showing in
  // their row's licence column; if that column says None, the seat is somebody
  // else's to release." Wrong twice: FALSE when the column shows the other product
  // (streaming -> photographer sees "Streaming", neither enumerated case), and a
  // DISCLOSURE -- an admin handed that rule converts "a seat exists" into "a seat
  // exists somewhere else", which is more than the server gave them. Note the rule
  // would ALSO be wrong in the other direction: on the invitation path the blocking
  // seat can be this Organisation's own (set_organisation_invitation_licence's guard
  // carries no organisation filter), so no inference rule of this shape holds.
  const copy = describeFailure({
    error: err(ASSIGN_REFUSAL, INSUFFICIENT_PRIVILEGE),
    action: "change that licence",
    subjectLabel: "parent@greenfield.test",
  });
  assert.ok(
    !/licence column/i.test(copy.body),
    "the copy tells the admin how to deduce where the other seat is",
  );
  assert.ok(!/somebody else's/i.test(copy.body), "the copy places the seat outside this Organisation");
  assert.ok(!/another Organisation/i.test(copy.body));
});

test("an UNRELATED refusal is still passed through verbatim -- the rewrite is narrow", () => {
  // The default in this file is to show the server's own words. A regex that caught
  // more than the second-seat sentence would silently start paraphrasing rules it
  // has never read.
  const copy = describeFailure({
    error: err(
      "invite_organisation_members_by_email failed: that account already holds an ACTIVE membership here",
    ),
    action: "create those invitations",
  });
  assert.match(copy.body, /already holds an ACTIVE membership here/);
  assert.ok(!/two seats of the same kind/.test(copy.body), "the rewrite fired on the wrong message");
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
