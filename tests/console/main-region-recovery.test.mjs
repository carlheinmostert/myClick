// ONE FAILED READ MUST NOT POISON EVERY READ AFTER IT.
//
// The shipped failure path wrote its notice with
//   el("members-region").innerHTML = renderNotice(...)
// and #member-rows -- the tbody every later read paints into -- lives INSIDE
// #members-region. So a single transient read failure detached the tbody, and every
// subsequent read, INCLUDING A SUCCESSFUL ONE, threw on the wreckage, landed in the
// same catch, and told the administrator "We could not read the members of this
// Organisation" with a raw JavaScript error as the reason. Only a page reload
// cleared it.
//
// This drives the real main.js against a page stub that models containment, so the
// detachment is reproduced rather than described.

import { test } from "node:test";
import assert from "node:assert/strict";
import { makePage, makeClient, bootMain, flush, OK, BOOM, parseContainment, INDEX_HTML } from "./page-stub.mjs";
import { MEMBER, DASH } from "./fixtures.mjs";

const ORG = {
  organisation_id: "org-1",
  name: "Greenfield Preparatory",
  role: "admin",
  state: "active",
  member_count: 12,
  seat_count: 48,
};

// FLIPPED BY THE TESTS BELOW. The first members read fails; after that they succeed.
let membersFail = true;
const membersReads = [];
// The join-links region carries the identical nesting and had the identical bug.
let linksFail = false;
const linkReads = [];

const client = makeClient({
  session: { user: { id: "acc-me", email: "admin@greenfield.test" } },
  rpc: (name) => {
    switch (name) {
      case "list_my_organisations":
        return OK([ORG]);
      case "get_organisation_dashboard":
        return OK([DASH]);
      case "list_organisation_member_rows":
        membersReads.push(membersFail ? "fail" : "ok");
        return membersFail ? BOOM("Failed to fetch") : OK([MEMBER]);
      case "list_organisation_invitations":
        linkReads.push(linksFail ? "fail" : "ok");
        return linksFail
          ? BOOM("Failed to fetch")
          : OK([
              {
                invitation_id: "11111111-1111-1111-1111-111111111111",
                offered_role: "member",
                expiry: "2099-01-01T00:00:00Z",
                max_uses: 1,
                used_count: 0,
                revoked_at: null,
              },
            ]);
      case "create_organisation_invitation":
        return OK("11111111-1111-1111-1111-111111111111");
      case "invite_organisation_members_by_email":
        return OK([{ address: "new@greenfield.test", outcome: "invited", invitation_id: "inv-9", detail: null }]);
      default:
        return BOOM(`unstubbed rpc ${name}`);
    }
  },
});

const page = makePage({ client });

// THE STUB'S OWN PREMISE, CHECKED FIRST. If the containment parse stopped seeing
// the nesting, every assertion below would pass for the wrong reason -- a flat map
// of ids cannot reproduce this defect at all.
test("the stub models the nesting this defect lives in, read off the shipped page", () => {
  const contains = parseContainment(INDEX_HTML);
  assert.ok(contains.get("members-region")?.has("member-rows"), "#member-rows is not seen inside #members-region");
  assert.ok(
    contains.get("invitations-region")?.has("invitation-rows"),
    "#invitation-rows is not seen inside #invitations-region",
  );
  // The sibling notices are OUTSIDE the regions, which is what makes them a safe
  // place to write a failure into.
  assert.ok(!contains.get("members-region")?.has("members-notice"));
  assert.ok(!contains.get("invitations-region")?.has("invitations-notice"));
  assert.ok(contains.get("screen-org")?.has("org-state"));
});

test("the first read fails: the notice is shown and the table is emptied, not destroyed", async () => {
  await bootMain(page);
  assert.deepEqual(membersReads, ["fail"], "the members read did not happen exactly once");

  assert.match(
    page.get("members-notice").innerHTML,
    /We could not read the members of this Organisation/,
    "the failure was not reported where the administrator reads failures",
  );
  assert.notEqual(page.get("member-rows"), null, "the failure path destroyed the tbody it needs");
  assert.equal(page.get("member-rows").innerHTML, "", "a failed read left stale rows on screen");
  assert.equal(
    page.get("members-region").innerHTML,
    "",
    "the failure path wrote over the container the tbody lives in",
  );
});

test("the next read SUCCEEDS and the table comes back, with the notice cleared", async () => {
  membersFail = false;
  page.get("invite-addresses").value = "new@greenfield.test";
  await page.fire("invite-button", "click");
  await flush();

  assert.deepEqual(membersReads, ["fail", "ok"], "the second read did not reach the server");
  assert.match(
    page.get("member-rows").innerHTML,
    /parent@greenfield\.test/,
    "a successful read did not repaint the table",
  );
  assert.equal(page.get("members-notice").innerHTML, "", "a successful read still shows a failure notice");
});

test("and it keeps working -- the failure is not merely deferred by one read", async () => {
  page.get("invite-addresses").value = "another@greenfield.test";
  await page.fire("invite-button", "click");
  await flush();

  assert.deepEqual(membersReads, ["fail", "ok", "ok"]);
  assert.match(page.get("member-rows").innerHTML, /parent@greenfield\.test/);
  assert.equal(page.get("members-notice").innerHTML, "");
});

// ---------------------------------------------------------------------------
// THE SAME BUG, THE SAME SHAPE, IN THE JOIN-LINKS REGION.
// ---------------------------------------------------------------------------

// maxUses 1 so the mint fires without a confirmation: a reusable link is a bearer
// credential and stops for one, which would need a real <dialog>.
async function mintOnce() {
  page.get("mint-uses").value = "1";
  page.get("mint-expiry").value = "7";
  page.get("mint-role").value = "member";
  await page.fire("mint-button", "click");
  await flush();
}

test("a failed join-links read leaves the tbody, and the next read brings the table back", async () => {
  linksFail = true;
  await mintOnce();
  // The apostrophe arrives escaped, because renderNotice escapes its own copy.
  assert.match(
    page.get("invitations-notice").innerHTML,
    /We could not read this Organisation&#39;s join links/,
  );
  assert.notEqual(page.get("invitation-rows"), null, "the failure path destroyed the tbody it needs");
  assert.equal(page.get("invitations-region").innerHTML, "", "the failure path overwrote the container");

  linksFail = false;
  await mintOnce();
  assert.match(page.get("invitation-rows").innerHTML, /11111111-1111-1111-1111-111111111111/);
  assert.equal(page.get("invitations-notice").innerHTML, "");
});
