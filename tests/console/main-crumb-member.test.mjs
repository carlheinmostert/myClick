// THE READER WHO WAS STRANDED HARDEST (A65): a plain member.
//
// An admin at least had three rooms and a crumb that linked between them. A member is
// told in copy that there is nothing here for them to manage, and that screen is
// EVERYTHING they get -- header, crumb, one notice, and #admin-region hidden. Before
// the rung there was no control on it of any kind. Somebody in two Organisations who
// opened the wrong one had to sign out and back in to reach the other.
//
// So the rung being unconditional is not a tidiness argument, and this is the file
// that says why: it lives OUTSIDE #admin-region precisely so that it survives the
// region being hidden, and a later "only paint the crumb for admins" would take the
// only control this reader has.
//
// Its own file because main.js can be imported once per process and the surface is
// decided from what list_my_organisations returns at boot.

import { test } from "node:test";
import assert from "node:assert/strict";
import { makePage, makeClient, bootMain, flush, OK, BOOM } from "./page-stub.mjs";

const ORG = {
  organisation_id: "org-1",
  name: "Greenfield Preparatory",
  role: "member",
  state: "active",
  member_count: 12,
  seat_count: 48,
};

const issued = [];
const client = makeClient({
  session: { user: { id: "acc-parent", email: "parent@greenfield.test" } },
  rpc: (name) => {
    issued.push(name);
    if (name === "list_my_organisations") return OK([ORG]);
    // A member's reads all return empty at the DATABASE, so main.js does not issue
    // them at all for this surface. Anything reaching here is a route change.
    return BOOM(`a plain member's page issued ${name}`);
  },
});

const page = makePage({ client });

const painted = [];
page.get("orglist").querySelectorAll = (selector) => {
  if (!selector.includes("data-organisation-id")) return [];
  const row = {
    dataset: { organisationId: ORG.organisation_id },
    handlers: [],
    addEventListener(type, fn) {
      if (type === "click") this.handlers.push(fn);
    },
  };
  painted.push(row);
  return [row];
};

function rung(act) {
  const node = { dataset: { act } };
  node.closest = (selector) => (selector.includes("button[data-act]") ? node : null);
  return node;
}

test("the member lands on a screen with the admin region hidden", async () => {
  await bootMain(page);
  assert.equal(page.get("screen-org").hidden, false);
  assert.equal(page.get("admin-region").hidden, true, "a member was shown the admin region");
  assert.match(page.get("org-state").innerHTML, /nothing here for you to manage/);
});

test("AND THE WAY OUT IS STILL THERE, because the crumb is not part of that region", async () => {
  assert.match(
    page.get("org-crumb").innerHTML,
    /data-act="back-picker">Your Organisations</,
    "the reader with no rooms at all was left with no control on the page",
  );
});

test("pressing it reaches the picker without waking any admin read", async () => {
  const before = issued.length;
  await page.fire("org-crumb", "click", { target: rung("back-picker") });
  await flush();

  assert.equal(page.get("screen-picker").hidden, false);
  assert.equal(page.get("screen-org").hidden, true);
  assert.match(page.get("orglist").innerHTML, /Greenfield Preparatory/);
  // The stub raises on every RPC but the one, so this would already have thrown --
  // it is asserted anyway, because "issued nothing" is the claim, not "did not throw".
  assert.deepEqual(issued.slice(before), []);
});

test("the picker's row puts the member back on their own surface, not an admin one", async () => {
  const row = painted.at(-1);
  await row.handlers[0]();
  await flush();

  assert.equal(page.get("screen-org").hidden, false);
  assert.equal(page.get("admin-region").hidden, true, "going back in promoted a member");
  assert.match(page.get("org-state").innerHTML, /nothing here for you to manage/);
  assert.match(page.get("org-crumb").innerHTML, /data-act="back-picker"/);
});
