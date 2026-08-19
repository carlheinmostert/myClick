// THE OTHER BRANCH OF THE REDEMPTION ROUTE: somebody in NO Organisation at all.
//
// main.js shows this screen to two different people, and the difference is the whole
// reason the heading and the way-back are written in JavaScript rather than fixed in
// the page:
//
//   * somebody in no Organisation      -> "You are not in an Organisation yet",
//                                         and NO way back, because there is nowhere
//                                         to go back TO
//   * somebody invited to a SECOND one -> "You have been invited to another
//                                         Organisation", and a way back to what they
//                                         already have
//
// main-invite-route.test.mjs covers the second person only, and asserts
// join-back.hidden === false. That leaves `el("join-back").hidden = rows.length === 0`
// half-measured: hard-coding it to `false` passed the entire suite. With that
// mutation, somebody in no Organisation is offered "Back to your Organisations" --
// a button whose only effect is to re-run the route that just put them here, looping
// them straight back to the join screen with no way out and no explanation.
//
// main.js can be imported once per process, so a differently routed page is its own
// file. That is the stated rule in page-stub.mjs, not a preference.

import { test } from "node:test";
import assert from "node:assert/strict";
import { makePage, makeClient, bootMain, OK, BOOM } from "./page-stub.mjs";

// The read succeeds and returns NOTHING. That is not a failure -- a person with an
// account and no membership is an ordinary state, and it is the state every invited
// person is in right up until they redeem.
const client = makeClient({
  session: { user: { id: "acc-new", email: "newstaff@greenfield.test" } },
  rpc: (name) => {
    switch (name) {
      case "list_my_organisations":
        return OK([]);
      default:
        return BOOM(`unstubbed rpc ${name}`);
    }
  },
});

const page = makePage({ client });

test("somebody in no Organisation lands on the redemption screen", async () => {
  await bootMain(page);
  assert.equal(page.get("screen-join").hidden, false);
  assert.equal(page.get("screen-org").hidden, true);
  assert.equal(page.get("screen-picker").hidden, true);
});

test("the heading is the one that is TRUE of them", async () => {
  // It is a claim about the reader. The other branch's heading would be false here.
  assert.equal(page.get("join-title").textContent, "You are not in an Organisation yet");
});

test("THEY ARE OFFERED NO WAY BACK, BECAUSE THERE IS NOWHERE TO GO BACK TO", async () => {
  // The control's handler calls afterSignIn again, which re-runs this same route and
  // returns them here. Offering it is offering a loop.
  assert.equal(
    page.get("join-back").hidden,
    true,
    "somebody in no Organisation was offered a rung to 'Your Organisations', which " +
      "only loops them back to this screen",
  );
  // A65: the rung sits in a breadcrumb nav now, and hiding only the rung leaves the
  // nav's separator sitting under the heading as a bare "/" leading nowhere. Both are
  // set from one value in main.js; this is what catches them coming apart.
  assert.equal(
    page.get("join-crumb").hidden,
    true,
    "the rung was hidden but the crumb around it was not, leaving a bare separator",
  );
});

test("the join box is still usable, because redeeming is the entire point of this screen", async () => {
  assert.notEqual(page.get("join-code"), null);
  assert.ok((page.get("join-form").listeners.get("submit") ?? []).length > 0);
});

test("nothing on the screen is reported as a failure, because nothing failed", async () => {
  // A person with no membership reading an empty list is the database working as
  // designed. An error notice here would blame them for it.
  assert.equal(page.get("join-error").innerHTML, "");
  assert.equal(page.get("signin-error").innerHTML, "");
});
