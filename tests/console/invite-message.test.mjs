// A30 — THE ADMINISTRATOR'S OWN MESSAGE, FROM THE BOX TO THE RPC.
//
// The message is the one thing on this modal that a person WRITES rather than picks,
// and it ends up in a stranger's inbox under our DKIM signature. So the browser's half
// is worth proving end to end rather than in pieces: what is typed into the textarea is
// what reaches invite_organisation_members_by_email, unedited, with nothing about it
// invented or dropped along the way.
//
// ITS OWN FILE BECAUSE IT BOOTS main.js, which can only be imported once per process.
// That boot is the point: the three pure-function halves (the textarea exists, the
// counter counts, the action forwards a message) can each be green while the wire
// between them is cut, and a console that silently drops the message would look
// identical on screen to one that sent it.
//
// WHAT IS DELIBERATELY NOT TESTED HERE IS THE URL REFUSAL. It is the SERVER'S, on
// purpose -- this text leaves our own sending domain, and a rule enforced in a browser
// is not a rule. The refusal is exercised in
// supabase/tests/0130_invitation_message_and_address_sweep.test.sql; what this file
// guards is that the console shows it rather than swallowing it.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

import { makePage, makeClient, bootMain, flush, OK, BOOM } from "./page-stub.mjs";
import { inviteMessageCount, INVITE_MESSAGE_LIMIT } from "../../web/console/views.js";
import { MEMBER, DASH } from "./fixtures.mjs";

const INDEX_HTML = readFileSync(
  fileURLToPath(new URL("../../web/console/index.html", import.meta.url)),
  "utf8",
);

const ORG = {
  organisation_id: "org-1",
  name: "Greenfield Preparatory",
  role: "admin",
  state: "active",
  member_count: 12,
  seat_count: 48,
};

// ---------------------------------------------------------------------------
// 1. THE BOX ITSELF
// ---------------------------------------------------------------------------

test("the invite modal carries a message box, capped in the markup as well as the server", () => {
  const dialog = /<dialog id="invite-dialog"[\s\S]*?<\/dialog>/.exec(INDEX_HTML);
  assert.ok(dialog, "the invite dialog has been renamed, so this guard measures nothing");

  const textarea = /<textarea id="invite-message"[^>]*>/.exec(dialog[0]);
  assert.ok(textarea, "the invite modal has no message box");
  // maxlength is the courtesy that stops the typing. It is NOT the enforcement --
  // 0130's CHECK is -- but a limit a person discovers by being refused after writing
  // four hundred characters is a limit nobody forgives.
  assert.match(textarea[0], new RegExp(`maxlength="${INVITE_MESSAGE_LIMIT}"`));

  // ONE BOX FOR THE WHOLE PASTE, like the licence picker above it. A box per address
  // turns a pasted class list back into a form to fill in.
  assert.equal((dialog[0].match(/<textarea/g) ?? []).length, 2, "addresses + message, no more");

  // The hint has to say the link rule BEFORE somebody writes a link, because the
  // refusal costs them the whole batch.
  assert.match(dialog[0], /cannot contain a web address/i);
});

// ---------------------------------------------------------------------------
// 2. THE COUNTER
// ---------------------------------------------------------------------------

test("an empty box explains the limit rather than counting zero at somebody", () => {
  for (const empty of ["", "   ", "\n\n", null, undefined]) {
    assert.match(inviteMessageCount(empty), /Optional/, `${JSON.stringify(empty)} was counted`);
    assert.match(inviteMessageCount(empty), /500 characters/);
    assert.match(inviteMessageCount(empty), /no web addresses/);
  }
});

test("the counter counts what will be STORED, not what is in the box", () => {
  // The server trims before it stores, so trailing whitespace is not spent characters.
  // A counter that disagreed with the thing counting it would be worse than none.
  assert.equal(inviteMessageCount("abc"), "3 of 500 characters.");
  assert.equal(inviteMessageCount("   abc \n "), "3 of 500 characters.");
});

test("the phrasing turns over at the end, where the question changes", () => {
  // Counting up is the right reading almost all the time. It is only in the last
  // stretch that "can I finish this sentence" is what somebody is asking.
  assert.equal(inviteMessageCount("x".repeat(449)), "449 of 500 characters.");
  assert.equal(inviteMessageCount("x".repeat(450)), "50 characters left.");
  assert.equal(inviteMessageCount("x".repeat(499)), "1 character left.");
  assert.equal(inviteMessageCount("x".repeat(500)), "No characters left.");
  // maxlength makes this unreachable through the keyboard; it is here because
  // "-3 characters left." is what the arithmetic gives if nobody says otherwise.
  assert.equal(inviteMessageCount("x".repeat(503)), "No characters left.");
});

// ---------------------------------------------------------------------------
// 3. THE WIRE
// ---------------------------------------------------------------------------

const MESSAGE = "Sports day photos are up.\nAccept by Friday and they come through.";

const calls = [];
const client = makeClient({
  session: { user: { id: "acc-me", email: "admin@greenfield.test" } },
  rpc: (name, args) => {
    calls.push({ name, args });
    switch (name) {
      case "list_my_organisations":
        return OK([ORG]);
      case "get_organisation_dashboard":
        return OK([DASH]);
      case "list_organisation_member_rows":
        return OK([MEMBER]);
      case "list_organisation_audit_rows":
        return OK([]);
      case "invite_organisation_members_by_email":
        return OK([
          { address: "a@x.test", outcome: "invited", invitation_id: "inv-1", detail: "" },
        ]);
      case "get_organisation_invitation_email_states":
        return OK([{ invitation_id: "inv-1", email_state: "sent" }]);
      default:
        return BOOM(`unstubbed rpc ${name}`);
    }
  },
});

const page = makePage({ client });

test("what is typed in the box is what reaches the RPC, unedited", async () => {
  await bootMain(page);

  page.get("invite-addresses").value = "a@x.test";
  page.get("invite-message").value = MESSAGE;
  // The stub does not parse <option> markup back out of a select's innerHTML, so the
  // picker's default is set here rather than inherited from `selected` in the page.
  // It is asserted below only to prove the message did not displace it.
  page.get("invite-licence").value = "streaming";
  await page.fire("invite-button", "click");
  await flush();

  const invite = calls.find((c) => c.name === "invite_organisation_members_by_email");
  assert.ok(invite, "the invite never reached the server");
  // NOT trimmed, NOT normalised, NOT split. The server owns all of that, and a browser
  // that pre-edits the text is a second definition of what a message is.
  assert.equal(invite.args.p_message, MESSAGE);
  assert.equal(invite.args.p_product, "streaming");
  assert.deepEqual(invite.args.p_addresses, ["a@x.test"]);
});

test("the box is NOT cleared after a successful invite, and the addresses are", async () => {
  // Deliberately asymmetric, and the asymmetry is the useful part. The addresses have
  // been used up -- leaving them would invite a second press that re-invites everybody
  // and reports already_invited down the whole list. The MESSAGE has not: an
  // administrator sending three batches for one shoot should write the sentence once.
  assert.equal(page.get("invite-addresses").value, "");
  assert.equal(page.get("invite-message").value, MESSAGE);
});

test("the counter repaints when the modal is reopened over text that is already there", async () => {
  // The box keeps its contents between openings (see above), so a counter painted only
  // on `input` would read "Optional. Up to 500 characters" over sixty-five characters
  // of text.
  page.get("invite-message-count").textContent = "stale";
  await page.fire("open-invite-modal", "click");
  await flush();
  assert.equal(page.get("invite-message-count").textContent, inviteMessageCount(MESSAGE));
  assert.match(page.get("invite-message-count").textContent, /of 500 characters/);
});

test("typing repaints the count", async () => {
  page.get("invite-message").value = "Hi.";
  await page.fire("invite-message", "input");
  await flush();
  assert.equal(page.get("invite-message-count").textContent, "3 of 500 characters.");
});

test("a server refusal about the message is shown VERBATIM in the modal", async () => {
  // errors.js passes RPC messages through on purpose: they were written for a person
  // to read. The URL refusal in particular NAMES THE OFFENDING TEXT, which is the whole
  // reason that rule is a function and not a table CHECK -- paraphrasing it here would
  // throw away the one part an administrator can act on.
  const refusal =
    "invite_organisation_members_by_email: your message looks like it contains a web address (evil.example).";
  calls.length = 0;
  const failing = calls;
  client.rpc = async (name, args) => {
    failing.push({ name, args });
    if (name === "invite_organisation_members_by_email") {
      return { data: null, error: { message: refusal, code: null } };
    }
    if (name === "list_my_organisations") return OK([ORG]);
    if (name === "get_organisation_dashboard") return OK([DASH]);
    if (name === "list_organisation_member_rows") return OK([MEMBER]);
    if (name === "list_organisation_audit_rows") return OK([]);
    return BOOM(`unstubbed rpc ${name}`);
  };

  page.get("invite-addresses").value = "a@x.test";
  page.get("invite-message").value = "go to evil.example";
  await page.fire("invite-button", "click");
  await flush();

  const shown = page.get("invite-outcome").innerHTML;
  assert.match(shown, /evil\.example/, "the offending text was not shown to the administrator");
  assert.match(shown, /web address/);
});
