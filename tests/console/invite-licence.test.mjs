// A28 — THE INVITATION CARRIES THE LICENCE IT PROMISES.
//
// The defect, in one line: invite_organisation_members_by_email took no product, so
// the console minted the invitation and the server queued the email BEFORE anything
// could reserve a seat. The seat control was reachable only from the Members row
// afterwards, so every invitation email was licence-less by construction and its copy
// hedged about it.
//
// What this file guards is the browser's half of the fix, and it is three separate
// promises that are easy to break independently:
//
//   1. THE PICKER SENDS A PRODUCT. A call that drops it silently goes back to minting
//      licence-less invitations, with nothing on screen looking different.
//   2. THE SHORTFALL IS VISIBLE. Forty invited and twelve emailed is a correct
//      outcome and a terrible surprise, so it has to be said before the press and
//      counted after it.
//   3. A ROW NOBODY WAS EMAILED ABOUT LOOKS DIFFERENT FROM A ROW WITH NO LICENCE.
//      Both render licence_product = null. Only member_status separates them, and
//      every control on the row reads it.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

import { makeActions } from "../../web/console/actions.js";
import {
  inviteLicenceHint,
  inviteLicenceOptions,
  isAwaitingSeatStatus,
  isLiveInvitationStatus,
  licenceControl,
  licenceWords,
  memberStatusLabel,
  outcomeLabel,
  renderInviteOutcomes,
  renderMemberRows,
} from "../../web/console/views.js";
import {
  AWAITING_SEAT_INVITATION,
  AWAITING_STREAMING_INVITATION,
  CANCELLED_INVITATION,
  DASH,
  HELD_INVITATION,
  INVITATION,
} from "./fixtures.mjs";

const INDEX_HTML = readFileSync(
  fileURLToPath(new URL("../../web/console/index.html", import.meta.url)),
  "utf8",
);

// ---------------------------------------------------------------------------
// 1. THE MODAL
// ---------------------------------------------------------------------------

test("the invite modal offers Streaming and Photographer, and NEVER None", () => {
  // Founder decision, 2026-08-14: inviting somebody with no licence is meaningless,
  // so None is not on this control. The Members table's control still has it -- that
  // is a different control, on somebody already invited, and it did not change.
  const dialog = /<dialog id="invite-dialog"[\s\S]*?<\/dialog>/.exec(INDEX_HTML);
  assert.ok(dialog, "the invite dialog has been renamed, so this guard measures nothing");
  const select = /<select id="invite-licence">([\s\S]*?)<\/select>/.exec(dialog[0]);
  assert.ok(select, "the invite modal has no licence picker at all");

  const values = [...select[1].matchAll(/value="([^"]*)"/g)].map((m) => m[1]);
  assert.deepEqual(values, ["streaming", "photographer"]);
  assert.doesNotMatch(select[1], /None/);
  assert.doesNotMatch(select[1], /value=""/);
});

test("the picker's options carry the spare count, and never fake one", () => {
  const html = inviteLicenceOptions(DASH, "photographer");
  // DASH: 8 photographer owned, 3 assigned, 0 held -> 5 spare; 40/12/0 -> 28.
  assert.match(html, /<option value="photographer" selected>Photographer - 5 spare<\/option>/);
  assert.match(html, /<option value="streaming">Streaming - 28 spare<\/option>/);

  // A failed dashboard read is "we do not know", not "zero spare", and this console
  // never renders the second as the first.
  const unknown = inviteLicenceOptions(null, "streaming");
  assert.match(unknown, /<option value="streaming" selected>Streaming<\/option>/);
  assert.doesNotMatch(unknown, /spare/);
});

test("NEITHER option is ever disabled, because a shortfall is a legitimate press", () => {
  // This is the deliberate opposite of the Members table's control, where a product
  // with no spare seat IS greyed out. There, the press would be refused. Here it
  // mints everybody and holds the ones it cannot seat, which is the whole shortfall
  // path the founder asked for -- greying the option out would remove it.
  const empty = {
    ...DASH,
    photographer_seats_owned: 3,
    photographer_seats_assigned: 3,
    streaming_seats_owned: 0,
    streaming_seats_assigned: 0,
  };
  const html = inviteLicenceOptions(empty, "photographer");
  assert.doesNotMatch(html, /disabled/);
  assert.match(html, /Photographer - 0 spare/);
});

test("the hint warns about the shortfall BEFORE the press, not after it", () => {
  const five = inviteLicenceHint(DASH, "photographer");
  assert.match(five, /5 photographer seats are spare/);
  assert.match(five, /still invited/);
  assert.match(five, /wait, unsent/);

  const none = inviteLicenceHint(
    { ...DASH, photographer_seats_owned: 3, photographer_seats_assigned: 3 },
    "photographer",
  );
  assert.match(none, /No photographer seats are spare/);
  assert.match(none, /never email a licence nobody is holding/);

  const unknown = inviteLicenceHint(null, "streaming");
  assert.match(unknown, /could not read your seat totals/);
  assert.doesNotMatch(unknown, /\d+ streaming seats are spare/);
});

test("one spare seat is described in the singular", () => {
  const one = inviteLicenceHint({ ...DASH, photographer_seats_assigned: 7 }, "photographer");
  assert.match(one, /1 photographer seat is spare/);
});

// ---------------------------------------------------------------------------
// 2. THE PRESS
// ---------------------------------------------------------------------------

function harness({ outcomes = [], states = null } = {}) {
  const calls = [];
  const api = {
    inviteOrganisationMembersByEmail: async (args) => {
      calls.push({ name: "invite", args });
      return outcomes;
    },
    getOrganisationInvitationEmailStates: async (args) => {
      calls.push({ name: "poll", args });
      return (
        states ??
        (args.invitationIds ?? []).map((invitation_id) => ({ invitation_id, email_state: "sent" }))
      );
    },
  };
  return {
    calls,
    actions: makeActions({
      api,
      confirm: async () => true,
      reload: async () => ({}),
      sleep: async () => {},
      emailWait: { attempts: 2, delayMs: 0 },
    }),
  };
}

test("the press carries the product through to the RPC", () => {
  // The one assertion that stands between this console and the defect A28 fixed. A
  // call that loses `product` mints licence-less invitations and looks identical on
  // screen.
  const { actions, calls } = harness({
    outcomes: [{ address: "a@x.test", outcome: "invited", invitation_id: "inv-1", detail: "" }],
  });
  return actions
    .createInvitations({
      organisationId: "org-1",
      addresses: ["a@x.test"],
      product: "photographer",
      expiry: "2026-08-23T00:00:00.000Z",
    })
    .then(() => {
      assert.equal(calls[0].args.product, "photographer");
      assert.equal(calls[0].args.role, "member");
    });
});

test("the email poll waits only on the invitations that were actually queued", async () => {
  // A held row's email_state is 'awaiting_seat' and will never reach 'sent' or
  // 'failed'. Polling it would burn the whole budget and then report "the invitation
  // email has not left yet" about a batch that behaved exactly as designed.
  const { actions, calls } = harness({
    outcomes: [
      { address: "a@x.test", outcome: "invited", invitation_id: "inv-sent", detail: "" },
      {
        address: "b@x.test",
        outcome: "invited_awaiting_seat",
        invitation_id: "inv-waiting",
        detail: "no spare photographer seat",
      },
    ],
  });
  const result = await actions.createInvitations({
    organisationId: "org-1",
    addresses: ["a@x.test", "b@x.test"],
    product: "photographer",
    expiry: "2026-08-23T00:00:00.000Z",
  });
  assert.equal(result.ok, true);
  const polls = calls.filter((c) => c.name === "poll");
  assert.equal(polls.length, 1);
  assert.deepEqual(polls[0].args.invitationIds, ["inv-sent"]);
});

test("a batch where NOTHING could be seated never polls at all and never reports failure", async () => {
  const { actions, calls } = harness({
    outcomes: [
      {
        address: "a@x.test",
        outcome: "invited_awaiting_seat",
        invitation_id: "inv-1",
        detail: "no spare photographer seat",
      },
    ],
  });
  const result = await actions.createInvitations({
    organisationId: "org-1",
    addresses: ["a@x.test"],
    product: "photographer",
    expiry: "2026-08-23T00:00:00.000Z",
  });
  assert.equal(result.ok, true, "a full shortfall is not a failed invite");
  assert.equal(calls.filter((c) => c.name === "poll").length, 0);
  assert.equal(result.outcomes.length, 1);
});

// ---------------------------------------------------------------------------
// 3. WHAT THE ADMINISTRATOR IS TOLD AFTERWARDS
// ---------------------------------------------------------------------------

test("the outcome strip counts invited, waiting and skipped SEPARATELY", () => {
  const html = renderInviteOutcomes([
    { address: "a@x.test", outcome: "invited", invitation_id: "inv-1", detail: "" },
    { address: "b@x.test", outcome: "invited_awaiting_seat", invitation_id: "inv-2", detail: "" },
    { address: "c@x.test", outcome: "invited_awaiting_seat", invitation_id: "inv-3", detail: "" },
    { address: "not-an-address", outcome: "not_an_address", invitation_id: null, detail: "" },
  ]);
  // Folding the waiting ones into "invited" would tell an administrator four people
  // were invited on a day when two of them have heard nothing; folding them into
  // "skipped" would deny that their invitation exists at all.
  assert.match(html, /1 invited, 2 minted but not emailed yet - no seat, 1 skipped\./);
});

test("a clean batch still reads as the one short sentence it always did", () => {
  const html = renderInviteOutcomes([
    { address: "a@x.test", outcome: "invited", invitation_id: "inv-1", detail: "" },
    { address: "b@x.test", outcome: "invited", invitation_id: "inv-2", detail: "" },
  ]);
  assert.match(html, /<strong>2 invited\.<\/strong>/);
});

test("the waiting outcome has its own word and the server's own reason beside it", () => {
  assert.equal(outcomeLabel("invited_awaiting_seat"), "Invited, waiting for a seat");
  const html = renderInviteOutcomes([
    {
      address: "b@x.test",
      outcome: "invited_awaiting_seat",
      invitation_id: "inv-2",
      detail: "Invitation created, but nothing has been emailed: this Organisation has no spare photographer seat right now.",
    },
  ]);
  assert.match(html, /Invited, waiting for a seat/);
  assert.match(html, /nothing has been emailed/);
});

// ---------------------------------------------------------------------------
// 4. THE MEMBERS ROW
// ---------------------------------------------------------------------------

test("the three awaiting standings render as words, never as a raw server token", () => {
  assert.equal(
    memberStatusLabel(AWAITING_SEAT_INVITATION),
    "Waiting for a photographer seat",
  );
  assert.equal(
    memberStatusLabel(AWAITING_STREAMING_INVITATION),
    "Waiting for a streaming seat",
  );
  assert.equal(
    memberStatusLabel({ ...AWAITING_SEAT_INVITATION, member_status: "awaiting_seat" }),
    "Waiting for a seat",
  );
});

test("an awaiting row is LIVE, so it keeps the licence control that is its only way out", () => {
  // Every one of these places used to ask `member_status !== 'awaiting_email_verification'`,
  // meaning "is this invitation live". Left as that inequality, a held row would have
  // lost the control on the one row whose entire problem is that it has no licence.
  assert.equal(isLiveInvitationStatus("awaiting_photographer_seat"), true);
  assert.equal(isLiveInvitationStatus("awaiting_streaming_seat"), true);
  assert.equal(isLiveInvitationStatus("awaiting_seat"), true);
  assert.equal(isLiveInvitationStatus("awaiting_email_verification"), true);
  assert.equal(isLiveInvitationStatus("invitation_cancelled"), false);
  assert.equal(isLiveInvitationStatus("invitation_expired"), false);

  const html = licenceControl(AWAITING_SEAT_INVITATION, DASH);
  assert.match(html, /data-act="invitation-licence"/);
  assert.match(html, /data-invitation="inv-waiting"/);
  assert.doesNotMatch(html, /no longer live/);
});

// WHERE THESE THREE NOW LOOK, AND WHY IT MOVED. A28 wrote them against
// licenceControl because that is where the cell's sentences were printed. A33 then
// replaced the select with two toggles and moved EVERY sentence this cell prints into
// licenceWords, which the row renders through tip(). The behaviour being asserted is
// unchanged -- these are the same words about the same states -- so the assertions are
// untouched and only the function they interrogate follows the copy.
const licenceHint = (row, dash) => licenceWords(row, dash).join(" ");

test("an awaiting row says NOTHING HAS BEEN EMAILED, not 'no seat held for them yet'", () => {
  // Both states render licence_product = null. One is an administrator who released
  // both toggles; the other is somebody who has not been told they were invited at all.
  const waiting = licenceHint(AWAITING_SEAT_INVITATION, DASH);
  assert.match(waiting, /Nothing has been emailed to them yet/);
  assert.match(waiting, /waiting for a photographer seat/);
  assert.doesNotMatch(waiting, /No seat held for them yet/);

  const chosenNone = licenceHint(INVITATION, DASH);
  assert.match(chosenNone, /No seat held for them yet/);
  assert.doesNotMatch(chosenNone, /Nothing has been emailed/);
});

test("the awaiting note survives a failed dashboard read", () => {
  // A failed read disables the control, and the row must still say why nobody was
  // emailed -- otherwise the one row that needs an explanation loses it precisely
  // when the screen is least trustworthy.
  const words = licenceHint(AWAITING_SEAT_INVITATION, null);
  assert.match(words, /Nothing has been emailed to them yet/);
  assert.match(words, /could not read your seat totals/);
});

test("a held seat still reads as held, so A28 did not disturb the 0117 row", () => {
  const words = licenceHint(HELD_INVITATION, DASH);
  assert.match(words, /Photographer seat held for them\. It is out of the pool already\./);
  assert.doesNotMatch(words, /Nothing has been emailed/);
});

test("Re-send is NOT offered on a row that was never sent, and Cancel still is", () => {
  const rows = renderMemberRows([AWAITING_SEAT_INVITATION], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.doesNotMatch(rows, /data-act="resend-invitation"/);
  assert.match(rows, /data-act="cancel-invitation"/);
  assert.match(rows, /Waiting for a photographer seat/);

  // The ordinary live invitation keeps both, unchanged.
  const normal = renderMemberRows([INVITATION], null, { canAdmin: true, dash: DASH });
  assert.match(normal, /data-act="resend-invitation"/);
  assert.match(normal, /data-act="cancel-invitation"/);

  // A dead one still has nothing to do to it.
  const dead = renderMemberRows([CANCELLED_INVITATION], null, { canAdmin: true, dash: DASH });
  assert.match(dead, /Nothing to do/);
});

test("isAwaitingSeatStatus separates 'never emailed' from merely 'live'", () => {
  assert.equal(isAwaitingSeatStatus("awaiting_photographer_seat"), true);
  assert.equal(isAwaitingSeatStatus("awaiting_streaming_seat"), true);
  assert.equal(isAwaitingSeatStatus("awaiting_seat"), true);
  // The one that IS live and HAS been emailed.
  assert.equal(isAwaitingSeatStatus("awaiting_email_verification"), false);
  assert.equal(isAwaitingSeatStatus("active"), false);
});
