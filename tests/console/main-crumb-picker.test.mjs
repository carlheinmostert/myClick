// WHERE THE RUNG GOES (A65), driven against the real main.js.
//
// crumb-rung.test.mjs proves the crumb renders the rung. That is not the same claim
// as "pressing it gets you out": the crumb sits OUTSIDE #admin-region and cannot ride
// that region's click dispatcher, so it has a listener of its own, and a rung that
// renders into a listener nobody widened is a link that does nothing.
//
// THE ORGANISATION HERE IS THE ONLY ONE THE VIEWER IS IN, deliberately. That is the
// case the picker was previously never shown for -- afterSignIn skips it on the way
// in when there is exactly one -- so it is the case where "the rung leads to the
// picker" is most likely to have been left as a route that quietly bounces the reader
// straight back into the Organisation they were trying to leave. It is also the only
// case this stub can drive into #screen-org at all, since it holds ids rather than an
// element tree and cannot click a picker row it has not been handed.
//
// main.js can be imported once per process, so a differently routed page is its own
// file. That is the stated rule in page-stub.mjs.

import { test } from "node:test";
import assert from "node:assert/strict";
import { makePage, makeClient, bootMain, flush, OK, BOOM } from "./page-stub.mjs";
import { MEMBER, DASH } from "./fixtures.mjs";

const ORG = {
  organisation_id: "org-1",
  name: "Greenfield Preparatory",
  role: "admin",
  state: "active",
  member_count: 12,
  seat_count: 48,
};

const issued = [];
const client = makeClient({
  session: { user: { id: "acc-me", email: "admin@greenfield.test" } },
  rpc: (name) => {
    issued.push(name);
    switch (name) {
      case "list_my_organisations":
        return OK([ORG]);
      case "get_organisation_dashboard":
        return OK([DASH]);
      case "list_organisation_member_rows":
        return OK([MEMBER]);
      case "list_organisation_audit_log":
        return OK([]);
      case "get_organisation_billing":
      case "list_organisation_seat_orders":
      case "list_organisation_flow_topups":
      case "quote_organisation_seat_order":
        return OK(null);
      default:
        return BOOM(`unstubbed rpc ${name}`);
    }
  },
});

const page = makePage({ client });

// A crumb rung as the delegated handler sees it: the stub has no element tree, so the
// control is the shape closest() is asked for and what it hands back.
function rung(act) {
  const node = { dataset: { act } };
  node.closest = (selector) => (selector.includes("button[data-act]") ? node : null);
  return node;
}

// A room card in #admin-region, which is how the rooms are actually opened.
function roomCard(room) {
  const node = { dataset: { act: "open-room", room } };
  node.closest = (selector) => (selector.includes("button[data-act]") ? node : null);
  return node;
}

// The picker's rows. paintPicker binds a listener per row by querying #orglist, which
// the stub cannot do for itself, so the list answers with these. Overriding it here
// rather than in the stub keeps the stub honest about holding ids and not a tree.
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

test("one Organisation still opens straight into it, with no picker on the way in", async () => {
  await bootMain(page);
  assert.equal(page.get("screen-org").hidden, false);
  assert.equal(page.get("screen-picker").hidden, true, "a list of one was put in front of them");
  assert.equal(page.get("org-name").textContent, "Greenfield Preparatory");
});

test("THE RUNG IS ON THE OVERVIEW AND ON EVERY ROOM", async () => {
  // The overview first: it is the screen a plain member and an admin both land on,
  // and the one the old crumb rendered as a bare name with nothing to press.
  assert.match(page.get("org-crumb").innerHTML, /data-act="back-picker"/, "overview");

  for (const room of ["licenses", "members", "audit"]) {
    await page.fire("admin-region", "click", { target: roomCard(room) });
    await flush();
    assert.match(
      page.get("org-crumb").innerHTML,
      /data-act="back-picker">Your Organisations</,
      `${room} has no way back to the list of Organisations`,
    );
  }
});

test("PRESSING THE RUNG GOES TO THE PICKER, and the picker lists the one Organisation", async () => {
  // Pressed from a room rather than from the overview: leaving from three levels in
  // is the strand this change exists to remove.
  const before = issued.length;
  await page.fire("org-crumb", "click", { target: rung("back-picker") });
  await flush();

  assert.equal(page.get("screen-picker").hidden, false, "the rung did not go anywhere");
  assert.equal(page.get("screen-org").hidden, true, "the Organisation is still on screen");
  assert.match(
    page.get("orglist").innerHTML,
    /Greenfield Preparatory/,
    "the picker painted, but not the Organisation they are in",
  );
  assert.match(page.get("orglist").innerHTML, /data-organisation-id="org-1"/);

  // LOCAL, AND NO RPC. The rung paints from the list afterSignIn already read. A read
  // on the press would hang a failure mode on the one control whose job is to get
  // somebody unstuck -- and hang it worst on the reader whose Organisation's reads
  // are the ones already failing.
  assert.deepEqual(issued.slice(before), [], "the rung reached the server");
});

test("the picker still works with one Organisation -- its row goes back in", async () => {
  // "Shows a list of one" is only half the claim. The row has to be live, or the rung
  // swaps being stranded inside an Organisation for being stranded outside every one.
  const row = painted.at(-1);
  assert.ok(row, "paintPicker bound no row listeners at all");
  assert.equal(row.handlers.length, 1);

  await row.handlers[0]();
  await flush();

  assert.equal(page.get("screen-org").hidden, false, "the picker's row did not open anything");
  assert.equal(page.get("org-name").textContent, "Greenfield Preparatory");
  // And it comes back on the OVERVIEW, not into whatever room they left from.
  assert.match(page.get("org-crumb").innerHTML, /<span class="here">Greenfield Preparatory<\/span>/);
});

test("the overview rung still works, and is not the same rung", async () => {
  await page.fire("admin-region", "click", { target: roomCard("members") });
  await flush();
  assert.match(page.get("org-crumb").innerHTML, /data-act="back-overview"/);

  await page.fire("org-crumb", "click", { target: rung("back-overview") });
  await flush();
  assert.equal(page.get("screen-org").hidden, false, "back-overview left the Organisation");
  assert.equal(page.get("screen-picker").hidden, true, "back-overview went to the picker");
  assert.match(page.get("org-crumb").innerHTML, /<span class="here">Greenfield Preparatory<\/span>/);
});

test("a press on the crumb that is not a rung does nothing at all", async () => {
  const elsewhere = { dataset: {}, closest: () => null };
  const before = issued.length;
  await page.fire("org-crumb", "click", { target: elsewhere });
  await flush();
  assert.equal(page.get("screen-org").hidden, false);
  assert.deepEqual(issued.slice(before), []);
});
