// AN INVITATION LINK MUST NOT DEAD-END IN SILENCE.
//
// The redemption box was shown only to somebody who belongs to NO Organisation.
// But membership is keyed (organisation, account) and accept_organisation_invitation
// gates only on the membership of the Organisation being joined -- so a person
// already in one can be invited to a second, and the server permits it. That person
// opened https://myclick.camera/console?invite=<id>, was routed straight into the
// Organisation they were already in, and NOTHING anywhere on the page mentioned the
// invitation. The code was written into an input on a screen that was never shown.
//
// This file drives the real main.js for that exact person: signed in, already in one
// Organisation, arriving on an invitation link.

import { test } from "node:test";
import assert from "node:assert/strict";
import { makePage, makeClient, bootMain, flush, OK, BOOM } from "./page-stub.mjs";
import { MEMBER, DASH } from "./fixtures.mjs";

const INVITE = "22222222-2222-2222-2222-222222222222";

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
  rpc: (name, args) => {
    switch (name) {
      case "list_my_organisations":
        return OK([ORG]);
      case "get_organisation_dashboard":
        return OK([DASH]);
      case "list_organisation_member_rows":
        return OK([MEMBER]);
      case "list_organisation_audit_rows":
        return OK([]);
      case "accept_organisation_invitation":
        accepted.push(args.p_invitation_token);
        return OK("org-2");
      default:
        return BOOM(`unstubbed rpc ${name}`);
    }
  },
});

const accepted = [];

const page = makePage({
  client,
  search: `?invite=${INVITE}`,
  href: `https://myclick.camera/console?invite=${INVITE}`,
});

test("somebody ALREADY in an Organisation is shown the invitation, not routed past it", async () => {
  await bootMain(page);

  assert.equal(page.get("screen-join").hidden, false, "the redemption screen was never shown");
  assert.equal(page.get("screen-org").hidden, true, "they were routed into their existing Organisation");
  assert.equal(page.get("join-code").value, INVITE, "the code from the link is not in the box");
});

test("the heading does not tell them they are in no Organisation, because they are", async () => {
  assert.equal(
    page.get("join-title").textContent,
    "You have been invited to another Organisation",
  );
});

test("they are given a way out that does not need the invitation", async () => {
  // Without it, an invitation they do not want -- or one the server refuses -- leaves
  // them stranded on a screen with no route back to what they already have.
  assert.equal(page.get("join-back").hidden, false, "no way back was offered");
  assert.ok(
    (page.get("join-back").listeners.get("click") ?? []).length > 0,
    "the way back is a control that does nothing",
  );
  // A65: it is a breadcrumb rung now, the same one the console carries, so the nav
  // that frames it has to be shown with it. Showing the rung alone would be a rung
  // with no crumb around it; showing the nav alone leaves a bare "/" under the
  // heading. They are set from one value in main.js and are checked as one here.
  assert.equal(page.get("join-crumb").hidden, false, "the rung was shown without its crumb");
});

test("and the code actually redeems from here", async () => {
  await page.fire("join-form", "submit", { preventDefault: () => {} });
  await flush();

  assert.deepEqual(accepted, [INVITE], "the invitation was not sent to the server");
  assert.equal(page.get("screen-org").hidden, false, "redeeming did not take them anywhere");
  assert.equal(page.get("screen-join").hidden, true);
  // The spent code comes out of the address bar, or a refresh lands back on the
  // redemption screen for an invitation that has already been used.
  assert.deepEqual(page.historyCalls, ["/console"]);
});
