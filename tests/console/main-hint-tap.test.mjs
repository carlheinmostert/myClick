// THE HINT ANSWERS TO TAP, AND THE COPY BUTTON COPIES.
//
// Two behaviours this change introduced that live entirely in main.js, so neither
// can be proved by rendering a string.
//
// THE HINT. Every sentence the Members table used to print under an address now
// lives in a small round mark. The stylesheet opens it on hover -- and hover does
// not exist on a phone, so a hint that answered only to hover would put every
// explanation on this table out of reach of half the people reading it. main.js
// toggles aria-expanded, and the stylesheet opens on either.
//
// THE COPY BUTTON. The invite URL used to be a block of selectable text on the row.
// It is the out-of-band recovery path when a mail does not arrive, so a copy that
// silently fails is worse than no button at all: the failure has to put the URL
// somewhere it can still be read.
//
// This file drives the REAL main.js against the page stub. The stub has no element
// tree, so the controls are the shapes the delegated handler actually reads:
// event.target, and what closest() hands back.

import { test } from "node:test";
import assert from "node:assert/strict";
import { makePage, makeClient, bootMain, flush, OK } from "./page-stub.mjs";
import { MEMBER, INVITATION, DASH } from "./fixtures.mjs";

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
        return OK([MEMBER, INVITATION]);
      default:
        return OK(null);
    }
  },
});

const page = makePage({ client });

// Every mark on the painted page. main.js shuts them by querying the region, which
// the stub cannot do for itself -- it holds ids, not an element tree -- so the marks
// register here and the region answers with them. That is exactly what a browser
// would hand back, and without it this file would prove the toggle and nothing about
// closing the one that is open.
const marks = [];

// A hint mark as the delegated handler sees it. It carries data-tip and NOT
// data-act, which is the property that keeps it away from runAction -- see below.
function hintMark() {
  const attrs = { "aria-expanded": "false" };
  const node = {
    dataset: { tip: "" },
    getAttribute: (name) => attrs[name] ?? null,
    setAttribute: (name, value) => {
      attrs[name] = String(value);
    },
  };
  node.closest = (selector) => (selector.includes("button[data-tip]") ? node : null);
  marks.push(node);
  return node;
}

test("the page boots into the admin overview", async () => {
  await bootMain(page);
  assert.match(page.get("overview-region").innerHTML, /Members/);
  page.get("admin-region").querySelectorAll = (selector) =>
    selector.includes("data-tip") ? marks : [];
});

test("A TAP OPENS THE HINT, and a second tap shuts it again", async () => {
  const mark = hintMark();
  await page.fire("admin-region", "click", { target: mark });
  assert.equal(mark.getAttribute("aria-expanded"), "true", "a tap did not open the hint");

  await page.fire("admin-region", "click", { target: mark });
  assert.equal(mark.getAttribute("aria-expanded"), "false", "a second tap did not shut it");
});

test("pressing anything else in the region shuts an open hint", async () => {
  const mark = hintMark();
  await page.fire("admin-region", "click", { target: mark });
  assert.equal(mark.getAttribute("aria-expanded"), "true");

  // A press with no hint under it. There is no document-level listener, deliberately:
  // one open popover is not worth a handler that fires on every click on the page.
  const elsewhere = { dataset: {}, closest: () => null };
  await page.fire("admin-region", "click", { target: elsewhere });
  assert.equal(mark.getAttribute("aria-expanded"), "false");
});

test("READING AN EXPLANATION NEVER ERASES A WRITE FAILURE", async () => {
  // This is why a hint mark carries data-tip rather than data-act. runAction clears
  // the notice slot on the way in -- so a hint that reached it would wipe a still-true
  // failure the moment somebody read the sentence explaining the row it is about.
  page.get("members-notice").innerHTML = "<div>a write failed</div>";
  const before = issued.length;
  await page.fire("admin-region", "click", { target: hintMark() });
  await flush();
  assert.equal(page.get("members-notice").innerHTML, "<div>a write failed</div>");
  assert.deepEqual(issued.slice(before), [], "reading a hint reached the server");
});

// ---------------------------------------------------------------------------
// The copy button
// ---------------------------------------------------------------------------

const LINK = "https://myclick.camera/org-invite?invite=inv-1";

// The button, its hint line, and a place to put whatever was copied.
function copyButton() {
  const line = { textContent: "Copy the invitation link" };
  const node = {
    dataset: { act: "copy-invite", invitation: "inv-1", link: LINK },
    parentElement: { querySelector: (selector) => (selector === ".tip-line" ? line : null) },
  };
  node.closest = (selector) => (selector.includes("button[data-act]") ? node : null);
  return { node, line };
}

// navigator is a getter on globalThis in Node, so it is defined over rather than
// assigned to.
function withNavigator(value) {
  Object.defineProperty(globalThis, "navigator", { value, configurable: true, writable: true });
}

test("PRESSING COPY WRITES THE LINK TO THE CLIPBOARD, and says so on the button", async () => {
  const written = [];
  withNavigator({ clipboard: { writeText: async (text) => written.push(text) } });
  const restores = [];
  const realTimeout = globalThis.setTimeout;
  globalThis.setTimeout = (fn) => {
    restores.push(fn);
    return 0;
  };
  try {
    const { node, line } = copyButton();
    const before = issued.length;
    await page.fire("admin-region", "click", { target: node });
    await flush();

    assert.deepEqual(written, [LINK]);
    assert.equal(line.textContent, "Link copied");
    // It touches no database, so it must not go through runAction -- which disables
    // the control while it awaits an RPC that would never be issued.
    assert.deepEqual(issued.slice(before), [], "copying a link reached the server");

    // And it says so only for a moment.
    assert.equal(restores.length, 1);
    restores[0]();
    assert.equal(line.textContent, "Copy the invitation link");
  } finally {
    globalThis.setTimeout = realTimeout;
  }
});

test("A COPY THAT CANNOT HAPPEN FAILS LOUD, AND HANDS BACK THE LINK ITSELF", async () => {
  // The link is what an administrator falls back to when the email does not arrive.
  // A button that silently does nothing takes the recovery path away without saying
  // it has, so the failure puts the URL somewhere it can still be read and selected.
  withNavigator({});
  const { node } = copyButton();
  await page.fire("admin-region", "click", { target: node });
  await flush();

  const notice = page.get("members-notice").innerHTML;
  assert.match(notice, /could not copy that link/i);
  assert.ok(notice.includes(LINK), "the failure did not hand back the link");
});
