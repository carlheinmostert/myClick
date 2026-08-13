// THE OTHER HALF OF THE INVITATION ROUTE: they can leave without using it.
//
// Its own file because main.js can only be imported once per process, and the route
// under test is decided at import time from the query string.

import { test } from "node:test";
import assert from "node:assert/strict";
import { makePage, makeClient, bootMain, flush, OK, BOOM } from "./page-stub.mjs";
import { MEMBER, DASH } from "./fixtures.mjs";

const INVITE = "33333333-3333-3333-3333-333333333333";

const ORG = {
  organisation_id: "org-1",
  name: "Greenfield Preparatory",
  role: "admin",
  state: "active",
  member_count: 12,
  seat_count: 48,
};

const client = makeClient({
  session: { user: { id: "acc-me", email: "admin@greenfield.test" } },
  rpc: (name) => {
    switch (name) {
      case "list_my_organisations":
        return OK([ORG]);
      case "get_organisation_dashboard":
        return OK([DASH]);
      case "list_organisation_member_rows":
        return OK([MEMBER]);
      case "list_organisation_invitations":
        return OK([]);
      default:
        return BOOM(`unstubbed rpc ${name}`);
    }
  },
});

const page = makePage({
  client,
  search: `?invite=${INVITE}`,
  href: `https://myclick.camera/console?invite=${INVITE}`,
});

test("declining the invitation puts them back into the Organisation they already had", async () => {
  await bootMain(page);
  assert.equal(page.get("screen-join").hidden, false, "the redemption screen was never shown");

  await page.fire("join-back", "click");
  await flush();

  assert.equal(page.get("screen-org").hidden, false, "the way back did not go anywhere");
  assert.equal(page.get("screen-join").hidden, true, "they are still on the redemption screen");
  assert.equal(page.get("org-name").textContent, "Greenfield Preparatory");
  // Nothing was redeemed: the invitation is still live for them to use later.
  assert.ok(!client.calls.includes("accept_organisation_invitation"));
  assert.deepEqual(page.historyCalls, ["/console"], "the invitation stayed in the address bar");
});
