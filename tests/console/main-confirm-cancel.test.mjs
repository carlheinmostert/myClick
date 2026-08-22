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
import { MEMBER, PHOTOGRAPHER, HELD_INVITATION, INVITATION, DASH } from "./fixtures.mjs";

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
      // An active member holding nothing, an active member holding a PHOTOGRAPHER seat,
      // somebody INVITED who already has a photographer seat held for them, and somebody
      // invited who holds nothing. The two invitation rows are what let the cancel dialog
      // be tested on BOTH of its data-driven branches: a sentence read off the row is
      // only proved to be read off the row if two rows on the same screen produce two
      // different sentences.
      //
      // A40 ADDED THE PHOTOGRAPHER. main.js now decides what a press asks for from the
      // row's own `licence_product`, so a test about pressing a held seat needs a row
      // that actually holds one -- there is no flag to assert it with any more.
      case "list_organisation_member_rows":
        return OK([MEMBER, PHOTOGRAPHER, HELD_INVITATION, INVITATION]);
      // The read that fails all the way through this file. Its notice is the one a
      // cancelled confirmation must not erase.
      case "list_organisation_audit_rows":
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

// A35: A PRESS IS ONE `click` AND THAT IS THE WHOLE OF IT. The pair this used to fire
// -- a click carrying `detail: 1` to arm, then the `change` a radio's activation
// behaviour produced, which is where the write was issued -- is gone with the radios.
// A toggle button fires click on a real press and on Enter/Space while focused, fires
// no change at all, and has no roving focus for an arrow key to move.
//
// `isTrusted` is what separates a person from a script now, and it has to be: a
// keyboard activation of a button carries detail 0 exactly as a scripted
// dispatchEvent does, so the click count cannot tell them apart. It is true here
// because these presses stand for a person.
async function press(control) {
  await page.fire("admin-region", "click", { target: control, isTrusted: true });
}

// A toggle as the delegated handler sees it: main.js reads
// event.target.closest("button[data-licence]") and acts on what comes back.
//
// A40 -- THE FAKE NO LONGER CARRIES A `held` FLAG, AND LOSING IT IS THE CHANGE.
//
// It used to stub `getAttribute("aria-pressed")`, because main.js read that attribute
// to decide whether a press released the seat or took it. Under the ladder aria-pressed
// no longer identifies what a row HOLDS -- Streaming is lit beneath a held Photographer
// as a display derivation -- so main.js reads `licence_product` off the row it painted,
// and a fake still answering aria-pressed would be stubbing a question nobody asks.
//
// SO THE ROW IS THE FIXTURE NOW, NOT AN ARGUMENT. Which seat a press acts on is decided
// by what `list_organisation_member_rows` returned for that id, which is why the stub
// above serves a real photographer row. A test that wants a different holding has to
// name a different row rather than assert one into existence beside the table -- which
// is strictly stronger: the old fake could claim a holding the painted table contradicted
// and nothing would have noticed.
function toggleNode({ act, key, product }, accountId) {
  const control = trackDisabled({
    dataset: { act, [key]: accountId, licence: `licence-${accountId}`, product },
  });
  // MATCHES ON data-licence, NOT ON THE ACT. A blocked pair carries no act at all and
  // a barred one is refused before the act is looked at, so the one selector main.js
  // uses is the one this fake has to answer to. The earlier version of this fake
  // matched on the act string and silently stopped driving the code the moment that
  // selector widened -- see the note above trackDisabled.
  control.closest = (selector) => (selector.includes("data-licence") ? control : null);
  return control;
}

const licenceOption = (accountId, product) =>
  toggleNode({ act: "licence", key: "account", product }, accountId);

// The invited row's control. Same delegated handler, different act, and it names an
// INVITATION rather than an account.
const invitationOption = (invitationId, product) =>
  toggleNode({ act: "invitation-licence", key: "invitation", product }, invitationId);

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
  // Giving a photographer seat stops for a confirmation. Refusing it writes nothing
  // and re-reads nothing, so the role failure above is still true.
  page.confirmAnswer = "";
  const before = issued.length;
  const control = licenceOption("acc-1", "photographer");
  await press(control);
  await flush();

  assertDriven(control, "the licence toggle");
  assert.deepEqual(issued.slice(before), [], "a refused confirmation still reached the server");
  assert.match(
    page.get("members-notice").innerHTML,
    /could not change that role/i,
    "pressing a licence toggle and changing your mind erased a still-true write failure",
  );
  // The table is repainted from what we hold, so the screen and the database agree.
  assert.match(page.get("member-rows").innerHTML, /parent@greenfield\.test/);
});

test("a licence change that is CONFIRMED clears the stale failure, because the re-read succeeded", async () => {
  // The other side of the same coin: a decided write must not leave a message about
  // an earlier, unrelated failure standing.
  page.confirmAnswer = "confirm";
  const control = licenceOption("acc-1", "photographer");
  await press(control);
  await flush();

  assertDriven(control, "the licence toggle");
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
  // And the seat it holds is the PRESSED toggle, which is the whole of how this row
  // says what it has now that there is no None to be unpressed.
  assert.match(
    rows,
    /data-product="photographer"[^>]*data-invitation="inv-held"[^>]*aria-pressed="true"/,
  );
});

test("HOLDING A DIFFERENT SEAT REACHES THE SERVER AS AN INVITATION WRITE", async () => {
  // photographer -> streaming is a reduction, so it stops; confirming it must send
  // set_organisation_invitation_licence naming the INVITATION, not the account write.
  //
  // A40 MOVED WHICH BUTTON PERFORMS IT. The step down is now the PHOTOGRAPHER toggle
  // going off -- inv-held holds photographer, so pressing its own mark drops one rung
  // to streaming. Pressing Streaming on this row now means something else entirely,
  // which the next test pins.
  page.confirmAnswer = "confirm";
  const control = invitationOption("inv-held", "photographer");
  const before = args.length;
  await press(control);
  await flush();

  assertDriven(control, "the invited row's toggle");
  const write = args.slice(before).find((c) => c.name.startsWith("set_organisation"));
  assert.equal(write?.name, "set_organisation_invitation_licence");
  assert.deepEqual(write.rpcArgs, {
    p_organisation_id: "org-1",
    p_invitation_id: "inv-held",
    p_product: "streaming",
  });
});

test("AND PRESSING STREAMING ON THAT ROW GIVES THE SEAT BACK ALTOGETHER", async () => {
  // The other half of the inversion, on the invited row. Streaming is lit here because
  // photographer includes it, so pressing it darkens both marks and holds nothing --
  // it does NOT step down to a streaming reservation.
  page.confirmAnswer = "confirm";
  const control = invitationOption("inv-held", "streaming");
  const before = args.length;
  await press(control);
  await flush();

  assertDriven(control, "the invited row's toggle");
  const write = args.slice(before).find((c) => c.name.startsWith("set_organisation"));
  assert.equal(write?.name, "set_organisation_invitation_licence");
  assert.equal(write.rpcArgs.p_product, null, "pressing the lit Streaming held a seat instead");
});

test("and refusing that confirmation sends nothing at all", async () => {
  page.confirmAnswer = "";
  // Stepping the held seat down: a reduction, so it stops to ask.
  const control = invitationOption("inv-held", "photographer");
  const before = issued.length;
  await press(control);
  await flush();

  assertDriven(control, "the invited row's toggle");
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
// A35 - THE TOGGLES COMMIT ON THE PRESS, AND THE ARROW-KEY HAZARD IS ABSENT.
//
// WHAT IT USED TO BE. The column was a three-state RADIO GROUP, and a radio group
// fires `change` on EVERY ARROW KEY -- not on a commit, the way the <select> before it
// did. One ArrowRight on an admin's panel sent None -> Streaming, which setMemberLicence
// classes as neither a reduction nor a photographer grant, so confirmWith was null and
// perform() went straight to the RPC: a billed streaming seat out of the Organisation
// pool, unconfirmed, from one keystroke. `click` was no escape either -- an arrow key
// synthesises one, detail 0, measured in Chromium. The fix was an arming dance: a
// pointer press armed the option node, the `change` behind it spent the arming, Enter
// and Space were taken on keydown because a radio produces no change for either, and a
// focusout put a half-arrowed panel back.
//
// WHY THE DANCE IS DELETED RATHER THAN PORTED. Two independent toggle buttons have no
// roving focus and fire no `change`. Tab moves between them, so no key moves a
// selection without activating it. There is no uncommitted state to restore, because
// aria-pressed is written by the renderer and by nothing else -- the screen cannot get
// ahead of the database in the first place.
//
// THESE CASES PIN THE ABSENCE, which is the only thing worth pinning once a hazard is
// structural: they prove there is no key handler to reach, that a script cannot write,
// and that the press itself does what it says. The half these cannot reach -- that
// Enter and Space on a real button produce a real click -- is the platform's own
// behaviour and was re-measured in Chromium against the real console. See main.js.
// ---------------------------------------------------------------------------

test("THERE IS NO KEY HANDLER LEFT FOR AN ARROW KEY TO REACH", async () => {
  // The strongest form of the old assertion. It used to be "an arrow key writes
  // nothing", which needed a guard inside a handler that ran on every keystroke over
  // the whole admin region. There is now no keydown listener on that region at all,
  // so the guard cannot rot: page.fire refuses, because there is nothing to fire at.
  assert.throws(
    () => page.fire("admin-region", "keydown", { key: "ArrowRight" }),
    /no keydown handler on admin-region/,
    "a key handler is back on the admin region -- the arrow-key hazard has somewhere to live again",
  );
});

test("A SCRIPTED CLICK WRITES NOTHING, so nothing but a person allocates a billed seat", async () => {
  // isTrusted is the only separator left: a keyboard activation of a button carries
  // detail 0 exactly as a scripted dispatchEvent does, so the click COUNT the old
  // guard used cannot tell them apart and must not be asked to.
  page.confirmAnswer = "confirm";
  const before = issued.length;
  const control = licenceOption("acc-1", "streaming");
  await page.fire("admin-region", "click", { target: control, isTrusted: false });
  await flush();

  assert.deepEqual(issued.slice(before), [], "a scripted click reached the server");
  assert.equal(control.writes, 0, "runLicenceChange ran on a click nobody performed");
});

test("PRESSING THE OTHER TOGGLE REPLACES THE SEAT, naming the product pressed", async () => {
  page.confirmAnswer = "confirm";
  const before = args.length;
  const control = licenceOption("acc-1", "photographer");
  await press(control);
  await flush();

  assertDriven(control, "the licence toggle");
  const write = args.slice(before).find((c) => c.name.startsWith("set_organisation"));
  assert.equal(write?.name, "set_organisation_member_licence");
  assert.deepEqual(write.rpcArgs, {
    p_organisation_id: "org-1",
    p_account_id: "acc-1",
    p_product: "photographer",
  });
});

// A40 -- THE INVERSION, THROUGH THE REAL main.js, ON A ROW THAT REALLY HOLDS A SEAT.
//
// This is the defect the ladder would have shipped if main.js had gone on reading
// aria-pressed: on a photographer row BOTH marks are lit, so an aria-pressed reading
// sends null for either of them -- and pressing Photographer, which the administrator
// means as "step them down to streaming", would silently hand the seat back to the pool
// instead. The two tests below are the two presses, and they must disagree.
test("PRESSING PHOTOGRAPHER ON A PHOTOGRAPHER ROW STEPS DOWN, it does not release", async () => {
  page.confirmAnswer = "confirm";
  const before = args.length;
  const control = licenceOption("acc-photo", "photographer");
  await press(control);
  await flush();

  assertDriven(control, "the licence toggle");
  const write = args.slice(before).find((c) => c.name.startsWith("set_organisation"));
  assert.equal(write?.name, "set_organisation_member_licence");
  assert.equal(
    write.rpcArgs.p_product,
    "streaming",
    "turning Photographer off handed the seat back instead of stepping down -- main.js " +
      "is deciding from aria-pressed rather than from the row's licence_product",
  );
});

test("AND PRESSING STREAMING ON THAT SAME ROW RELEASES, which is what None used to be", async () => {
  // The whole reason the radios had to go: a radio group cannot be un-chosen, and
  // handing a seat back is exactly that. Streaming is lit here by inclusion rather than
  // by holding, and pressing it still darkens both marks: no licence.
  page.confirmAnswer = "confirm";
  const before = args.length;
  const control = licenceOption("acc-photo", "streaming");
  await press(control);
  await flush();

  assertDriven(control, "the licence toggle");
  const write = args.slice(before).find((c) => c.name.startsWith("set_organisation"));
  assert.equal(write?.name, "set_organisation_member_licence");
  assert.equal(write.rpcArgs.p_product, null, "pressing the lit Streaming did not release");
});

test("AND THE RELEASE STOPS TO ASK, because a seat going back is a reduction", async () => {
  // Refusing it must reach the server with nothing. This is the confirmation the None
  // option used to raise, on the control that replaced it.
  page.confirmAnswer = "";
  const before = issued.length;
  const control = licenceOption("acc-photo", "streaming");
  await press(control);
  await flush();

  assertDriven(control, "the licence toggle");
  assert.deepEqual(issued.slice(before), [], "a refused release still reached the server");
});

// ---------------------------------------------------------------------------
// A CONTROL THAT CANNOT WRITE SAYS WHY, IN PLACE.
//
// Two of them: the pair whose seat totals could not be read (no wiring at all), and
// the one option with no spare seat behind it. Both say so into the cell's aria-live
// region rather than repainting the table -- a live region populated in the same task
// as its insertion is not reliably announced, and a repaint throws the keyboard user's
// focus to <body>.
//
// THE RESTORE THAT USED TO BE HERE IS GONE, and it had to be. A radio moved its dot
// before we were asked, so a blocked press had to put the panel back from the inputs'
// own `checked` attributes. A toggle's aria-pressed is only ever written by the
// renderer, so there is nothing to put back: the screen never showed the seat that was
// not given.
// ---------------------------------------------------------------------------

// A painted pair with its cell and its transient slot. `closest` answers BOTH of the
// two questions main.js asks of a licence toggle -- "are you one?" (the delegated
// click handler) and "which cell are you in?" (transientSlot, walking the painted
// buttons to find where to say something) -- because in the DOM one method answers
// both and a fake that split them would be modelling a browser that does not exist.
function paintedPair(group, { blocked, unavailable } = {}) {
  const slot = { textContent: "", classes: [] };
  slot.classList = {
    add: (c) => slot.classes.push(c),
    remove: (c) => {
      slot.classes = slot.classes.filter((x) => x !== c);
    },
  };
  const cell = { querySelector: (s) => (s === ".transient" ? slot : null) };
  const painted = ["streaming", "photographer"].map((product) => {
    const node = {
      dataset: {
        licence: group,
        product,
        ...(blocked ? { blocked } : {}),
        ...(unavailable && product === "photographer" ? { unavailable } : {}),
      },
      getAttribute: () => "false",
    };
    node.closest = (selector) => {
      if (selector.includes("data-licence")) return node;
      if (selector === ".lic-cell") return cell;
      return null;
    };
    return node;
  });
  return { painted, slot };
}

// The pressed one is always Photographer here: it is the one paintedPair marks
// unavailable, and the blocked case carries the wiring on both.
async function pressPainted(group, options) {
  const { painted, slot } = paintedPair(group, options);
  const rowsNode = page.get("member-rows");
  rowsNode.querySelectorAll = () => painted;
  const before = issued.length;
  await page.fire("admin-region", "click", { target: painted[1], isTrusted: true });
  await flush();
  const reached = issued.slice(before);
  rowsNode.querySelectorAll = () => [];
  return { slot, reached };
}

test("a blocked press says why, in place, and reaches the server with nothing", async () => {
  const { slot, reached } = await pressPainted("licence-acc-blocked", {
    blocked: "We could not read your seat totals",
  });
  assert.deepEqual(reached, [], "a blocked press reached the server");
  assert.equal(slot.textContent, "We could not read your seat totals");
  assert.deepEqual(slot.classes, ["show"]);
});

test("A BARRED OPTION EXPLAINS ITSELF ON PRESS, which is why it stays focusable", async () => {
  // aria-disabled rather than `disabled`: a disabled button is not focusable, so a
  // keyboard user would Tab straight past the one control on the row that has
  // something to tell them. It is reachable, it refuses, and it says why.
  const reason = "Photographer cannot be chosen: no seat of that kind is spare.";
  const { slot, reached } = await pressPainted("licence-acc-barred", { unavailable: reason });
  assert.deepEqual(reached, [], "a barred press reached the server");
  assert.equal(slot.textContent, reason);
  assert.deepEqual(slot.classes, ["show"]);
});

// ---------------------------------------------------------------------------
// A45 - THE LADDER'S FLOOR, THROUGH THE REAL main.js.
//
// The bottom rung is a button now, and it is the one rung whose press can be a no-op:
// a row already at rung 0 has nowhere below to go. What makes that dangerous is not
// the write -- set_organisation_member_licence(null) over a row holding null changes
// nothing and the server is safe -- it is the DIALOG in front of it. setMemberLicence
// classes `to === null` as losing something, so a wired press at rung 0 would ask
// "Take parent@greenfield.test's seat back?" about somebody who holds no seat, and
// confirming it would fire an RPC that does nothing. A false question is worse than a
// refusal, because the administrator answers it.
//
// So the renderer withholds the act on a lit floor and main.js returns on a toggle
// that carries none. These two cases are the two halves of that: the lit press must
// reach NOTHING AT ALL -- not the server, not the dialog, not even the handler's own
// disable -- and the dark press must be an ordinary release.
// ---------------------------------------------------------------------------

// The floor as the renderer actually paints it. LIT: no act, no account, no blocked
// sentence -- deliberately nothing for main.js to act on. DARK: the row's ordinary
// member wiring, because from a held rung this is a real release.
function floorToggle(accountId, { lit }) {
  const dataset = lit
    ? { licence: `licence-${accountId}`, product: "own" }
    : { act: "licence", account: accountId, licence: `licence-${accountId}`, product: "own" };
  const control = trackDisabled({ dataset });
  control.closest = (selector) => (selector.includes("data-licence") ? control : null);
  return control;
}

test("PRESSING A LIT FLOOR DOES NOTHING AT ALL - no write, and no dialog about a seat", async () => {
  // acc-1 is MEMBER, who holds nothing, so this row's floor is the lit one.
  page.confirmAnswer = "confirm";
  const control = floorToggle("acc-1", { lit: true });
  const before = issued.length;
  const dialogBefore = page.get("confirm-dialog").innerHTML;
  await press(control);
  await flush();

  assert.deepEqual(issued.slice(before), [], "a press at the bottom rung reached the server");
  assert.equal(
    page.get("confirm-dialog").innerHTML,
    dialogBefore,
    "the lit floor opened a confirmation - almost certainly \"Take their seat back?\" over " +
      "somebody who holds no seat",
  );
  // runLicenceChange disables its control on the way in and re-enables it in a
  // finally, so a control whose `disabled` was never written is proof the handler
  // returned before it ran at all.
  assert.equal(control.writes, 0, "runLicenceChange ran on a toggle wired to nothing");
});

test("AND PRESSING A DARK FLOOR IS THE RELEASE, from the rung above", async () => {
  // acc-photo holds a photographer seat, so its floor is dark and wired. The press
  // targets null -- licenceLadderTarget's `rung < 1` guard, reached because "own" is
  // not on the LADDER at all -- which is the release, and free.
  page.confirmAnswer = "confirm";
  const control = floorToggle("acc-photo", { lit: false });
  const before = args.length;
  await press(control);
  await flush();

  assertDriven(control, "the floor toggle");
  const write = args.slice(before).find((c) => c.name.startsWith("set_organisation"));
  assert.equal(write?.name, "set_organisation_member_licence");
  assert.deepEqual(write.rpcArgs, {
    p_organisation_id: "org-1",
    p_account_id: "acc-photo",
    p_product: null,
  });
});

test("the dark floor stops to ask first, because a release ends something they have", async () => {
  // Same gate every reduction goes through: refusing it must reach the server with
  // nothing. The floor is free of SEATS, not free of consequence.
  page.confirmAnswer = "";
  const control = floorToggle("acc-photo", { lit: false });
  const before = issued.length;
  await press(control);
  await flush();

  assertDriven(control, "the floor toggle");
  assert.deepEqual(issued.slice(before), [], "a refused release still reached the server");
  // The apostrophe is escaped by the time it reaches the dialog, exactly as it is in
  // the browser -- so the assertion reads what a person would see rendered.
  assert.match(
    page.get("confirm-dialog").innerHTML,
    /Take teacher@greenfield\.test&#39;s seat back\?/,
  );
});

// ---------------------------------------------------------------------------
// A46 - THE SAME FLOOR ON AN INVITATION ROW, THROUGH THE REAL main.js.
//
// The ternary in runLicenceChange reads data-act, and "not the invitation act" is the
// MEMBER act -- so a floor on an invitation row that carried the wrong wiring, or none
// where it needed some, would fall silently into set_organisation_member_licence with
// no account. That is a routing question no renderer test can answer, which is why
// these two cases drive the real dispatch.
//
// AND THE LIE THE LIT CASE PREVENTS IS ITS OWN. setInvitationLicence classes
// `to === null` as losing something, so a wired press at rung 0 would ask "Give back
// the seat held for newparent@greenfield.test?" over an invitation holding no seat.
// ---------------------------------------------------------------------------

// The invitation floor as the renderer paints it. LIT: nothing for main.js to act on.
// DARK: the row's ordinary INVITATION wiring, because from a held rung this is a real
// release and it has to reach the invitation write rather than the member one.
function invitationFloorToggle(invitationId, { lit }) {
  const dataset = lit
    ? { licence: `licence-${invitationId}`, product: "own" }
    : {
        act: "invitation-licence",
        invitation: invitationId,
        licence: `licence-${invitationId}`,
        product: "own",
      };
  const control = trackDisabled({ dataset });
  control.closest = (selector) => (selector.includes("data-licence") ? control : null);
  return control;
}

test("PRESSING A LIT INVITATION FLOOR REACHES THE SERVER WITH NOTHING", async () => {
  // inv-1 is INVITATION, which holds no seat, so this row's floor is the lit one.
  page.confirmAnswer = "confirm";
  const control = invitationFloorToggle("inv-1", { lit: true });
  const before = issued.length;
  const dialogBefore = page.get("confirm-dialog").innerHTML;
  await press(control);
  await flush();

  assert.deepEqual(issued.slice(before), [], "a press at the bottom rung reached the server");
  assert.equal(
    page.get("confirm-dialog").innerHTML,
    dialogBefore,
    "the lit invitation floor opened a confirmation - almost certainly \"Give back the " +
      "seat held for them?\" over an invitation holding no seat",
  );
  // The guard returns BEFORE runLicenceChange, which is what `writes === 0` proves:
  // that function disables its control on the way in and re-enables it in a finally.
  assert.equal(control.writes, 0, "runLicenceChange ran on a toggle wired to nothing");
});

test("AND A DARK ONE RELEASES THE HELD SEAT THROUGH THE INVITATION WRITE", async () => {
  // inv-held holds a photographer seat, so its floor is dark and wired. "own" is not on
  // the LADDER, so licenceLadderTarget's `rung < 1` guard answers null from either rung
  // above -- the release, free, and it must arrive at the INVITATION RPC.
  page.confirmAnswer = "confirm";
  const control = invitationFloorToggle("inv-held", { lit: false });
  const before = args.length;
  await press(control);
  await flush();

  assertDriven(control, "the invitation floor toggle");
  const write = args.slice(before).find((c) => c.name.startsWith("set_organisation"));
  assert.equal(write?.name, "set_organisation_invitation_licence");
  assert.deepEqual(write.rpcArgs, {
    p_organisation_id: "org-1",
    p_invitation_id: "inv-held",
    p_product: null,
  });
});

test("the dark invitation floor asks first, in the words that row needs", async () => {
  // A reduction stops, here as everywhere. The sentence is the invitation one -- nothing
  // is taken away from somebody who has not arrived -- rather than the member copy,
  // which would promise things this row cannot deliver.
  page.confirmAnswer = "";
  const control = invitationFloorToggle("inv-held", { lit: false });
  const before = issued.length;
  await press(control);
  await flush();

  assertDriven(control, "the invitation floor toggle");
  assert.deepEqual(issued.slice(before), [], "a refused release still reached the server");
  assert.match(
    page.get("confirm-dialog").innerHTML,
    /Give back the seat held for newteacher@greenfield\.test\?/,
  );
});
