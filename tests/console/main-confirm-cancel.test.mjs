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

// A34: A POINTER PRESS ARMS THE COMMIT AND THE `change` AFTER IT PERFORMS ONE, so a
// press below is fired as the PAIR the browser actually produces -- a click carrying
// `detail: 1`, then the change. detail is the click COUNT: 1 on a real press, and 0
// both on the click a radio synthesises from an arrow key and on any click a script
// dispatches. Measured in Chromium on the shipped markup: ArrowRight fires keydown,
// then a PointerEvent click with detail 0 and pointerType "", then change -- in that
// order, which is why the click can arm what the change then spends.
//
// THE WRITE IS STILL ISSUED FROM THE CHANGE, and the A34 block at the end of this
// file says why that matters. See also the portal case, which is where moving it
// showed up.
//
// defaultChecked is the `checked` ATTRIBUTE the renderer emitted, which stays the
// row's real product however far the dot has been moved. false on every fake here:
// each of these presses is a DIFFERENT option from the one the row holds, which is
// the only kind that writes.
async function press(control) {
  await page.fire("admin-region", "click", { target: control, detail: 1 });
  await page.fire("admin-region", "change", { target: control });
}

function licenceOption(accountId, value) {
  const control = trackDisabled({
    dataset: { act: "licence", account: accountId },
    name: `licence-${accountId}`,
    defaultChecked: false,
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
    name: `licence-${invitationId}`,
    defaultChecked: false,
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
  await press(control);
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
  await press(control);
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
  await press(control);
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
  await press(control);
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

// ---------------------------------------------------------------------------
// A34 - THE PANEL COMMITS ON A PRESS, AND AN ARROW KEY IS NOT ONE.
//
// The licence column used to be a <select>, which fires `change` on COMMIT: the
// popup opens on ArrowDown, the arrows move inside it, and one event ends the whole
// traversal. It became a radio group, and a radio group fires `change` on EVERY
// ARROW KEY -- but the handler was left on `change` under the written claim that it
// "fires exactly where the <select> fired it".
//
// So one ArrowRight on an admin's panel sent None -> Streaming. setMemberLicence
// classes that as neither a reduction nor a photographer grant, so confirmWith is
// null and perform() goes straight to the RPC: a billed streaming seat out of the
// Organisation pool, unconfirmed, from one keystroke. And there was no way back --
// the write repaints the tbody, focus goes to <body>, and the second arrow press
// that would have reached Photographer goes nowhere.
//
// These cases pin the trigger. They are the half no string-rendering test can reach.
// ---------------------------------------------------------------------------

test("AN ARROW KEY MOVES THE DOT AND WRITES NOTHING", async () => {
  // The exact keystroke that allocated a seat, as Chromium actually produces it on
  // the shipped markup: keydown, then a PointerEvent click with detail 0 (the radio
  // synthesises one from the arrow), then change. The dot lands on Streaming, which
  // is the transition that took no confirmation.
  page.confirmAnswer = "confirm";
  const before = issued.length;
  const control = licenceOption("acc-1", "streaming");
  await page.fire("admin-region", "click", { target: control, detail: 0 });
  await page.fire("admin-region", "change", { target: control });
  await flush();

  assert.deepEqual(
    issued.slice(before),
    [],
    "an arrow key reached the server -- one keystroke allocated a billed seat",
  );
  assert.equal(
    control.writes,
    0,
    "runLicenceChange ran on an arrow key (it disables the control on the way in)",
  );
});

test("and a `change` NOBODY PRESSED writes nothing either", async () => {
  // The flag is armed by a press and spent by the change that press produced, so a
  // change with no click in front of it -- a script setting `checked`, an extension,
  // a stray dispatchEvent -- cannot reach the write. Nothing but a person may
  // allocate a billed seat.
  page.confirmAnswer = "confirm";
  const before = issued.length;
  const control = licenceOption("acc-1", "streaming");
  await page.fire("admin-region", "change", { target: control });
  await flush();

  assert.deepEqual(issued.slice(before), [], "an unpressed change reached the server");
  assert.equal(control.writes, 0);
});

test("and the arming does not carry over to the NEXT change", async () => {
  // A press whose change never arrives -- the option pressed was already checked --
  // must not leave the flag standing for whatever changes next. Otherwise one press
  // on a settled option would arm an arrow key on the row below it.
  page.confirmAnswer = "confirm";
  const settled = licenceOption("acc-1", "");
  settled.defaultChecked = true;
  await page.fire("admin-region", "click", { target: settled, detail: 1 });

  const before = issued.length;
  const other = licenceOption("acc-1", "photographer");
  await page.fire("admin-region", "change", { target: other });
  await flush();

  assert.deepEqual(issued.slice(before), [], "a stale arming let an arrow key write");
  assert.equal(other.writes, 0);
});

test("ENTER commits what the arrow keys moved to", async () => {
  // Enter does nothing at all to a radio outside a <form>, and Space's activation
  // goes through the same keyboard-synthesised click refused above -- so the
  // keyboard's commit is main.js's to provide, or a keyboard user can move the dot
  // and never choose anything at all.
  page.confirmAnswer = "confirm";
  const control = invitationOption("inv-held", "streaming");
  const before = args.length;
  await page.fire("admin-region", "keydown", { key: "Enter", target: control });
  await flush();

  assertDriven(control, "the invited row's panel");
  const write = args.slice(before).find((c) => c.name.startsWith("set_organisation"));
  assert.equal(write?.name, "set_organisation_invitation_licence");
});

test("SPACE commits too, and stops the page scrolling under the table", async () => {
  page.confirmAnswer = "confirm";
  const control = licenceOption("acc-1", "photographer");
  const before = args.length;
  let prevented = 0;
  await page.fire("admin-region", "keydown", {
    key: " ",
    target: control,
    preventDefault: () => {
      prevented += 1;
    },
  });
  await flush();

  assertDriven(control, "the licence panel");
  assert.equal(prevented, 1, "Space was left to scroll the page");
  const write = args.slice(before).find((c) => c.name.startsWith("set_organisation"));
  assert.equal(write?.name, "set_organisation_member_licence");
});

test("any other key is left to the platform", async () => {
  const before = issued.length;
  const control = licenceOption("acc-1", "photographer");
  await page.fire("admin-region", "keydown", { key: "ArrowRight", target: control });
  await flush();

  assert.deepEqual(issued.slice(before), []);
  assert.equal(control.writes, 0);
});

test("THE PRESS ARMS AND THE CHANGE WRITES, IN THAT ORDER", async () => {
  // The write stays where it was always issued from. Opening the confirmation's
  // modal <dialog> from the click instead put it in front of the rest of the press
  // -- a radio's activation behaviour, which is what fires `change`, still had to
  // run -- and tests/portal caught it against a real browser: the confirmation
  // rendered its sentences and was then not open, and the write behind it was
  // refused by the server. So the click only decides WHETHER the change may write.
  page.confirmAnswer = "confirm";
  const before = issued.length;
  const control = licenceOption("acc-1", "streaming");

  await page.fire("admin-region", "click", { target: control, detail: 1 });
  assert.equal(control.writes, 0, "the press itself ran the write path");
  assert.deepEqual(issued.slice(before), [], "the press itself reached the server");

  await page.fire("admin-region", "change", { target: control });
  await flush();
  assertDriven(control, "the licence panel");
  assert.ok(issued.slice(before).length > 0, "the armed change never wrote at all");
});

test("PRESSING THE OPTION THIS ROW ALREADY HOLDS WRITES NOTHING", async () => {
  // A radio fires `click` when it is pressed whether or not it was already checked,
  // so without this a tap on the settled state issues an RPC that changes nothing --
  // and, for None on a photographer, stops to ask a frightening question about a seat
  // nobody was taking away. defaultChecked is the renderer's own `checked` attribute,
  // so it is the row's truth however far the dot has been arrowed.
  page.confirmAnswer = "confirm";
  const before = issued.length;
  const control = licenceOption("acc-1", "");
  control.defaultChecked = true;
  await press(control);
  await flush();

  assert.deepEqual(issued.slice(before), []);
  assert.equal(control.writes, 0, "the already-held option still ran the write path");
});

// ---------------------------------------------------------------------------
// THE BLOCKED PANEL SAYS WHY WITHOUT REPAINTING THE TABLE.
//
// It used to call paintMembers() and then write the sentence into the aria-live
// region that very repaint had just minted -- a live region populated in the same
// task as its insertion is not reliably announced, and the repaint had already thrown
// the keyboard user's focus to <body>. It now restores the panel from the inputs' own
// `checked` attributes, which is the same truth with none of that.
// ---------------------------------------------------------------------------

test("a blocked press restores the panel in place and says why", async () => {
  const slot = { textContent: "", classes: [] };
  slot.classList = {
    add: (c) => slot.classes.push(c),
    remove: (c) => {
      slot.classes = slot.classes.filter((x) => x !== c);
    },
  };
  const cell = { querySelector: (s) => (s === ".transient" ? slot : null) };
  // Three radios in one group, the middle one holding the row's real product.
  const group = "licence-acc-blocked";
  const painted = ["", "streaming", "photographer"].map((value) => ({
    name: group,
    value,
    checked: value === "streaming",
    defaultChecked: value === "streaming",
    closest: (s) => (s === ".lic-cell" ? cell : null),
  }));
  const rowsNode = page.get("member-rows");
  rowsNode.querySelectorAll = () => painted;

  // The browser has already moved the dot onto Photographer, which is what makes the
  // restore observable.
  const before = issued.length;
  painted[1].checked = false;
  painted[2].checked = true;
  const target = {
    name: group,
    value: "photographer",
    defaultChecked: false,
    dataset: { blocked: "We could not read your seat totals" },
  };
  target.closest = (s) => (s.includes("data-blocked") ? target : null);
  await page.fire("admin-region", "click", { target, detail: 1 });
  await page.fire("admin-region", "change", { target });
  await flush();

  assert.deepEqual(issued.slice(before), [], "a blocked press reached the server");
  assert.deepEqual(
    painted.map((i) => i.checked),
    [false, true, false],
    "the panel was left showing a seat nobody was given",
  );
  assert.equal(slot.textContent, "We could not read your seat totals");
  assert.deepEqual(slot.classes, ["show"]);
  rowsNode.querySelectorAll = () => [];
});
