// A CANCELLED CONFIRMATION MUST NOT ERASE A FAILURE THAT IS STILL TRUE.
//
// runAction clears the notice slot BEFORE dispatch -- correctly, because clearing it
// afterwards wiped the fresh read-failure a write's own re-read had just written.
// But dispatch is where the confirm dialog runs, and a refusal returns before any RPC
// is issued and before any region is re-read. So the slot was cleared, nothing
// replaced it, and the screen was left with a failure erased and no explanation.
//
// Reachable in one sitting via runLicenceChange: a still-true write failure is
// erased by somebody pressing a licence option and escaping the confirmation, if the
// standing notice is not restored. That is the shape this file pins.
//
// THIS FILE DRIVES THE REAL main.js. The page stub's <dialog> now closes with
// page.confirmAnswer -- "" is Escape, which confirmWrite reads as a refusal -- which
// is the capability that was missing when this defect shipped: no boot test could
// reach a refused confirmation at all.

import { test } from "node:test";
import assert from "node:assert/strict";
import { makePage, makeClient, bootMain, flush, OK, BOOM } from "./page-stub.mjs";
import { MEMBER, HELD_INVITATION, INVITATION, DASH } from "./fixtures.mjs";

const ORG = {
  organisation_id: "org-1",
  name: "Greenfield Preparatory",
  role: "admin",
  state: "active",
  member_count: 12,
  seat_count: 48,
  assigned_seat_count: 15,
  held_seat_count: 0,
};

// Every RPC the page issues, in order, so a test can assert that a refusal reached
// the server with NOTHING -- the confirmation's whole job.
const issued = [];
const args = [];
let roleFails = true;

const client = makeClient({
  session: { user: { id: "acc-me", email: "admin@greenfield.test" } },
  rpc: (name, rpcArgs) => {
    issued.push(name);
    args.push({ name, rpcArgs });
    switch (name) {
      case "list_my_organisations":
        return OK([ORG]);
      case "get_organisation_dashboard":
        return OK([DASH]);
      // An active member, somebody INVITED who already has a photographer seat held
      // for them, and somebody invited who holds nothing. The third row is what lets
      // the cancel dialog be tested on BOTH of its data-driven branches: a sentence
      // read off the row is only proved to be read off the row if two rows on the
      // same screen produce two different sentences.
      case "list_organisation_member_rows":
        return OK([MEMBER, HELD_INVITATION, INVITATION]);
      // The read that fails all the way through this file. Its notice is the one a
      // cancelled confirmation must not erase.
      case "list_organisation_audit_log":
        return BOOM("Failed to fetch");
      case "set_organisation_role":
        return roleFails ? BOOM("permission denied for function") : OK(null);
      case "set_organisation_member_licence":
      case "set_organisation_invitation_licence":
        return OK(null);
      default:
        return BOOM(`unstubbed rpc ${name}`);
    }
  },
});

const page = makePage({ client });

// A control as the DELEGATED handlers see it: main.js reads
// event.target.closest(<selector>) and acts on what comes back.
//
// TWO THINGS HERE ARE LOAD-BEARING, AND THE FIRST ONE ALREADY BIT.
//
// 1. closest() MATCHES ON THE ACT, NOT ON THE WHOLE SELECTOR STRING. An earlier
//    version of this fake compared the selector for exact equality with
//    'select[data-act="licence"]' -- the column was a menu then. The moment main.js
//    widened that selector to admit the invited row's control, closest() started
//    returning null, runLicenceChange
//    stopped being called at all -- and the tests below went on PASSING, because a
//    handler that never runs also never erases a notice. A fake that silently stops
//    driving the code is worse than no test.
//
// 2. SO THE FAKE RECORDS BEING TOUCHED. Both handlers disable their control on the
//    way in and re-enable it in a finally, so a control whose `disabled` was never
//    written is proof the handler never ran. Every test below asserts that, which is
//    what turns a silent no-op into a loud failure.
function trackDisabled(node) {
  let value = false;
  node.writes = 0;
  Object.defineProperty(node, "disabled", {
    get: () => value,
    set: (next) => {
      value = next;
      node.writes += 1;
    },
  });
  return node;
}

// Proof the delegated handler actually reached this control and ran to completion:
// disabled true on the way in, false in the finally.
function assertDriven(node, what) {
  assert.ok(
    node.writes >= 2,
    `${what}: the handler never ran (disabled written ${node.writes} times) -- this ` +
      "test is passing for the wrong reason",
  );
  assert.equal(node.disabled, false, `${what}: the control was left disabled`);
}

function licenceOption(accountId, value) {
  const control = trackDisabled({
    dataset: { act: "licence", account: accountId },
    value,
  });
  control.closest = (selector) =>
    selector.includes(`data-act="${control.dataset.act}"`) ? control : null;
  return control;
}

// The invited row's control. Same delegated handler, different act, and it names an
// INVITATION rather than an account.
function invitationOption(invitationId, value) {
  const control = trackDisabled({
    dataset: { act: "invitation-licence", invitation: invitationId },
    value,
  });
  control.closest = (selector) =>
    selector.includes(`data-act="${control.dataset.act}"`) ? control : null;
  return control;
}

function actionButton(act, dataset = {}) {
  const button = trackDisabled({ dataset: { act, ...dataset } });
  button.closest = (selector) => (selector.includes("button[data-act]") ? button : null);
  return button;
}

test("the page boots into the admin overview", async () => {
  await bootMain(page);
  assert.match(page.get("overview-region").innerHTML, /Licenses/);
  assert.match(page.get("overview-region").innerHTML, /Members/);
  assert.match(page.get("overview-region").innerHTML, /Audit log/);
});

// ---------------------------------------------------------------------------
// runLicenceChange -- the licence panel half
// ---------------------------------------------------------------------------

test("a failed role change lands its failure in the members notice", async () => {
  page.confirmAnswer = "confirm";
  const button = actionButton("role", { account: "acc-1", role: "admin" });
  await page.fire("admin-region", "click", { target: button });
  await flush();

  assertDriven(button, "the role button");
  assert.match(
    page.get("members-notice").innerHTML,
    /could not change that role/i,
    "the premise of the next test is missing",
  );
});

test("ESCAPING A LICENCE CONFIRMATION LEAVES THE ROLE FAILURE ON SCREEN", async () => {
  // Taking a seat back is a reduction, so it stops for a confirmation. Refusing it
  // writes nothing and re-reads nothing, so the role failure above is still true.
  page.confirmAnswer = "";
  const before = issued.length;
  const control = licenceOption("acc-1", "");
  await page.fire("admin-region", "change", { target: control });
  await flush();

  assertDriven(control, "the licence panel");
  assert.deepEqual(issued.slice(before), [], "a refused confirmation still reached the server");
  assert.match(
    page.get("members-notice").innerHTML,
    /could not change that role/i,
    "opening a licence menu and changing your mind erased a still-true write failure",
  );
  // The menu is repainted from what we hold, so the screen and the database agree.
  assert.match(page.get("member-rows").innerHTML, /parent@greenfield\.test/);
});

test("a licence change that is CONFIRMED clears the stale failure, because the re-read succeeded", async () => {
  // The other side of the same coin: a decided write must not leave a message about
  // an earlier, unrelated failure standing.
  page.confirmAnswer = "confirm";
  const control = licenceOption("acc-1", "");
  await page.fire("admin-region", "change", { target: control });
  await flush();

  assertDriven(control, "the licence panel");
  assert.equal(
    page.get("members-notice").innerHTML,
    "",
    "a successful licence change still shows an older write's failure",
  );
});

// ---------------------------------------------------------------------------
// THE INVITED ROW'S CONTROL, END TO END THROUGH THE REAL main.js
// ---------------------------------------------------------------------------

test("the invited row renders its control, held seat and all", async () => {
  // Proof the row the tests below act on is actually on screen, rather than a shape
  // only these fakes believe in.
  const rows = page.get("member-rows").innerHTML;
  assert.match(rows, /newteacher@greenfield\.test/);
  assert.match(rows, /data-act="invitation-licence" data-invitation="inv-held"/);
  assert.match(rows, /Photographer seat held for them/);
});

test("HOLDING A DIFFERENT SEAT REACHES THE SERVER AS AN INVITATION WRITE", async () => {
  // photographer -> streaming is a reduction, so it stops; confirming it must send
  // set_organisation_invitation_licence naming the INVITATION, not the account write.
  page.confirmAnswer = "confirm";
  const control = invitationOption("inv-held", "streaming");
  const before = args.length;
  await page.fire("admin-region", "change", { target: control });
  await flush();

  assertDriven(control, "the invited row's panel");
  const write = args.slice(before).find((c) => c.name.startsWith("set_organisation"));
  assert.equal(write?.name, "set_organisation_invitation_licence");
  assert.deepEqual(write.rpcArgs, {
    p_organisation_id: "org-1",
    p_invitation_id: "inv-held",
    p_product: "streaming",
  });
});

test("and refusing that confirmation sends nothing at all", async () => {
  page.confirmAnswer = "";
  const control = invitationOption("inv-held", "");
  const before = issued.length;
  await page.fire("admin-region", "change", { target: control });
  await flush();

  assertDriven(control, "the invited row's panel");
  assert.deepEqual(issued.slice(before), [], "a refused reservation still reached the server");
});

// ---------------------------------------------------------------------------
// THE CANCEL DIALOG'S SEAT SENTENCE, THROUGH THE REAL main.js.
//
// actions.test.mjs proves the sentence for a given heldProduct. It cannot prove the
// WIRING, and the wiring is the half that was missing: main.js has to find the row in
// what it painted and carry its licence_product across. If it passed nothing, every
// dialog would fall to the "we could not read their row" branch and actions.test.mjs
// would stay green -- so this drives the real dispatch against the real fixture and
// reads the dialog the browser would have shown.
//
// Escape rather than confirm: the confirmation is rendered before the write is
// issued, so refusing it isolates the copy from revoke_organisation_invitation, which
// these fakes do not stub.
// ---------------------------------------------------------------------------

test("CANCELLING THE HELD ROW NAMES ITS PHOTOGRAPHER SEAT, taken from the row itself", async () => {
  page.confirmAnswer = "";
  const button = actionButton("cancel-invitation", { token: "inv-held" });
  const before = issued.length;
  await page.fire("admin-region", "click", { target: button });
  await flush();

  assertDriven(button, "the cancel button");
  assert.deepEqual(issued.slice(before), [], "a refused cancellation still reached the server");

  const dialog = page.get("confirm-dialog").innerHTML;
  assert.match(dialog, /Cancel the invitation to newteacher@greenfield\.test\?/);
  assert.match(
    dialog,
    /photographer seat being held for them returns to the Organisation/,
    "the dialog did not name the seat the row says is held -- main.js is not carrying " +
      "licence_product across",
  );
  assert.ok(
    !/could not read their row/.test(dialog),
    "main.js passed no held product at all, so the dialog fell to the unknown branch",
  );
});

test("cancelling a row that holds NO seat says so, rather than naming one", async () => {
  // INVITATION (inv-1) is on screen too and holds nothing. Same press, other branch:
  // this is what proves the sentence is read off the row and not hard-coded.
  page.confirmAnswer = "";
  const button = actionButton("cancel-invitation", { token: "inv-1" });
  await page.fire("admin-region", "click", { target: button });
  await flush();

  assertDriven(button, "the cancel button");
  const dialog = page.get("confirm-dialog").innerHTML;
  assert.match(dialog, /Cancel the invitation to newparent@greenfield\.test\?/);
  assert.match(dialog, /No seat is being held for them, so none returns/);
});

test("cancelling a token that is NOT on screen admits it does not know", async () => {
  // The undefined branch, reached the way it is actually reached: a token whose row
  // is not in what the console painted. It must not claim no seat is held.
  page.confirmAnswer = "";
  const button = actionButton("cancel-invitation", { token: "inv-not-painted" });
  await page.fire("admin-region", "click", { target: button });
  await flush();

  assertDriven(button, "the cancel button");
  const dialog = page.get("confirm-dialog").innerHTML;
  assert.match(dialog, /could not read their row/);
  assert.ok(!/No seat is being held/.test(dialog), "an unknown seat was reported as no seat");
});
