// Write orchestration: confirm, call, re-read.
//
// This lives outside main.js so the POLICY is testable under Node -- which write
// stops for a confirmation, what the confirmation says, which regions are re-read
// afterwards, and what an administrator is told when one fails. Only the wiring
// that shows a dialog and repaints the page needs a browser; none of the
// decisions below do.
//
// THREE RULES HOLD FOR EVERY ACTION HERE.
//
// 1. ALWAYS RE-READ. There is no optimistic patching anywhere in this console. No
//    read is expensive enough to justify it, most writes return void so there is
//    nothing to patch FROM, and a page that paints what it hoped happened is
//    exactly how an administrator ends up acting on a seat that moved. The re-read
//    fires on the FAILURE path too: a refused write still means the screen is
//    stale.
//
// 2. THE HEADER IS ALWAYS RE-READ. list_my_organisations carries the member,
//    seat and assigned-seat counts, so any write that moves one of those moves
//    the header too.
//
// 3. A CONFIRMED WRITE MUST NOT REACH THE DATABASE UNTIL IT IS CONFIRMED. The
//    confirm is awaited before the RPC, never alongside it.

import { describeFailure } from "./errors.js";

export const REGION = {
  HEADER: "header",
  DASHBOARD: "dashboard",
  MEMBERS: "members",
  AUDIT: "audit",
};

// What a cancelled confirmation returns. Distinct from a failure, because
// nothing went wrong and the screen must say nothing.
const CANCELLED = { ok: false, cancelled: true };

// SPLITTING A PASTED ADDRESS LIST.
//
// This drops EMPTY segments and nothing else. It does not lower-case, it does not
// remove duplicates, and it does not check whether an address looks like one --
// all three are the server's job, and doing any of them here would break the
// promise the panel makes.
//
//   * Deduplicating here would mean the second copy of an address never reaches
//     invite_organisation_members_by_email, so it could never come back as
//     `duplicate_in_request` -- the administrator would see one line where they
//     pasted two, which is a silently dropped address.
//   * Rejecting a malformed address here would lose `not_an_address` the same way.
//   * Lower-casing here would make the echoed address differ from what was typed
//     for no gain: the server normalises before every comparison anyway.
//
// IT SPLITS ON SEMICOLONS, COMMAS, TABS AND NEWLINES. Founder decision, 2026-08-09:
// "A mail client's To: field and a spreadsheet row must both work."
//
// All four are what a real paste actually contains. A mail client hands you
// semicolons or commas depending on which one; a spreadsheet column pastes as
// newlines and a spreadsheet ROW pastes as tabs. Treating any of them as part of an
// address turns a run of good addresses into ONE bad one: the server's shape check is
// `^[^[:space:]@]+@[^[:space:]@]+$`, so "a@x.test,b@x.test" has two @ and comes back
// as a single `not_an_address` row covering both, and a tab-joined run fails the same
// way -- the client's .trim() only strips OUTER whitespace, so an internal tab
// survives to the server. Both are exactly the silently-merged address the panel
// exists to prevent.
//
// AN EXPLICIT CHARACTER CLASS, NEVER \s. This is the one detail that matters here.
// `[;,\s]+` also splits on a SPACE, which breaks "also bad@" into "also" and "bad@"
// and turns one honest `not_an_address` row into two -- silently multiplying an
// address, which is the same promise broken from the other end. Verified both ways:
// the explicit class keeps the malformed-address test intact, `\s` fails it.
//
// WHAT WIDENING ON COMMAS ACTUALLY COSTS, stated honestly because the obvious
// justification is wrong. The server's rule rejects whitespace inside an address but
// it ACCEPTS commas, so this is not a change that "cannot break a valid one": a
// quoted local part like "a,b"@x.test is admitted by the server today and is now
// split in two. It is done on RFC-frequency grounds instead -- a quoted local part
// containing a comma is vanishingly rare and has never appeared in a school roster,
// while comma-separated pastes are the common case this panel is for -- and not on
// the false claim that nothing valid can be affected.
export function parseAddressList(raw) {
  return String(raw ?? "")
    .split(/[;,\t\n\r]+/)
    .map((part) => part.trim())
    .filter((part) => part.length > 0);
}

// Poll invitation email_state until every id is 'sent', any is 'failed', or the
// budget runs out. Mint already kicked the drain; this is how the console refuses
// to paint success when mail never left.
export async function waitForInvitationEmailsSent(
  api,
  { organisationId, invitationIds, attempts = 8, delayMs = 750, sleep = (ms) => new Promise((r) => setTimeout(r, ms)) },
) {
  const ids = (invitationIds ?? []).filter(Boolean);
  if (ids.length === 0) return { ok: true, states: [] };

  let states = [];
  for (let i = 0; i < attempts; i += 1) {
    states = await api.getOrganisationInvitationEmailStates({
      organisationId,
      invitationIds: ids,
    });
    const byId = new Map((states ?? []).map((row) => [row.invitation_id, row.email_state]));
    const unresolved = ids.filter((id) => {
      const state = byId.get(id);
      return state !== "sent" && state !== "failed";
    });
    const failed = ids.filter((id) => byId.get(id) === "failed");
    if (failed.length > 0) {
      return { ok: false, reason: "failed", states, failedIds: failed };
    }
    if (unresolved.length === 0) {
      return { ok: true, states };
    }
    if (i + 1 < attempts) await sleep(delayMs);
  }
  return { ok: false, reason: "pending", states };
}

function emailNotSentFailure(reason) {
  if (reason === "failed") {
    return {
      title: "The invitation email could not be sent",
      body: "The Members row is there, but the email did not leave. Use Re-send invite on that row, or check the address.",
    };
  }
  return {
    title: "The invitation email has not left yet",
    body: "The Members row is there, but we could not confirm the email left. Use Re-send invite on that row — do not invite the same address again.",
  };
}

// makeActions({ api, confirm, reload, sleep, emailWait })
//
//   confirm({ title, body, confirmLabel }) -> Promise<boolean>
//   reload(regions)                        -> Promise<{ dashboard?, rows?, invitations?, organisations? }>
//   sleep / emailWait                      -> optional; tests inject a zero-delay poll
//
// reload RETURNS the fresh data as well as painting it, because a caller may need
// to ask what the world looks like after a write that failed.
export function makeActions({ api, confirm, reload, sleep, emailWait } = {}) {
  const waitOpts = {
    attempts: 8,
    delayMs: 750,
    sleep: sleep ?? ((ms) => new Promise((r) => setTimeout(r, ms))),
    ...(emailWait ?? {}),
  };
  // Re-read, and never let a failing re-read swallow the reason we are here. On
  // the failure path the original error is what the administrator needs; a
  // second failure on top of it must not replace it.
  async function refresh(regions) {
    try {
      return await reload(regions);
    } catch {
      return null;
    }
  }

  // THE STALE-ROW REWRITE IS ARMED AND NO LONGER FIRED, deliberately.
  //
  // errors.js rewrites "caller does not own licence <id>" into "that seat no longer
  // exists", but only when the caller supplied a row id AND the re-read came back
  // without it. No action in this file supplies one any more: the console does not
  // name a licence, it names a PERSON and a PRODUCT, and
  // set_organisation_member_licence resolves the seat server-side and raises a
  // legible sentence of its own when the member has gone. That sentence is a better
  // answer than a client-side rewrite, so the rewrite stays armed rather than
  // deleted -- and undefined must never collapse into "it is gone".
  function rowStillPresent(fresh, licenceId) {
    if (!licenceId) return undefined;
    if (!fresh || !Array.isArray(fresh.rows)) return undefined;
    return fresh.rows.some((r) => r.licence_id === licenceId);
  }

  async function perform({ confirmWith, call, regions, action, licenceId, subjectLabel }) {
    if (confirmWith) {
      const agreed = await confirm(confirmWith);
      if (!agreed) return CANCELLED;
    }

    let value;
    try {
      value = await call();
    } catch (error) {
      const fresh = await refresh(regions);
      return {
        ok: false,
        fresh,
        failure: describeFailure({
          error,
          action,
          rowStillPresent: rowStillPresent(fresh, licenceId),
          subjectLabel,
        }),
      };
    }

    const fresh = await refresh(regions);
    return { ok: true, value, fresh };
  }

  return {
    // ---- The licence column ----------------------------------------------

    // ADDING a licence takes nothing away from anybody, so it fires straight away.
    // REMOVING one, or moving a photographer down to streaming, ends something the
    // person currently has -- and in the streaming case ends what it was funding
    // for them -- so those stop and say what goes.
    //
    // The gate is written as "not adding" rather than "is None" so a product added
    // server-side that turns out to be a reduction gets the careful path by default
    // rather than the quiet one.
    //
    // BOTH SENTENCES BELOW WERE CORRECTED ON 2026-08-12, and both were the same class
    // of error this console keeps finding in itself: a confident sentence about money
    // whose premise the row cannot guarantee.
    //
    //   1. "Take the seat back" said the seat "returns to the Organisation for
    //      somebody else" and stopped there. Under the seat rule (ADR-0055 section
    //      2.3) a photographer licence funds 200 GB per calendar month IN TOTAL, so a
    //      seat that has already funded this person comes back SPENT: whoever gets it
    //      next is metered against nothing until the month turns. That is the founder-
    //      decided cost -- "two photographers publishing in one month cost two seats"
    //      -- and this dialog is the surface where an administrator decides to pay it.
    //      _take_spare_seat now hands out an unspent seat in preference, so a school
    //      with a spare one is unaffected; a school without one needs to be told.
    //
    //   2. The streaming sentence asserted "the 200 GB this month has already recorded
    //      for them" without a condition. _flow_debit is the only inserter of
    //      flow_usage_period, so somebody who has published NOTHING this month has no
    //      row and no recorded allowance -- moving them to streaming takes an
    //      allowance that was never granted, and this Organisation is charged nothing
    //      further. The rest of that sentence is right and is subtle enough to keep
    //      saying: the meter ticks on DELIVERY, not on publish, so a month that has
    //      recorded an allowance goes on drawing this Organisation's pack until it
    //      ends.
    async setMemberLicence({ organisationId, accountId, memberLabel, from, to }) {
      const losesSomething = to === null || (from === "photographer" && to === "streaming");
      // A21: assigning Photographer drops any Organisation streaming seat immediately
      // (photographer includes streaming). Apple / personal streaming is untouched —
      // tell them they may cancel that themselves, and WARN about family members on
      // that Apple bill (Organisation licence does not cover those people).
      const gainingPhotographer = to === "photographer" && from !== "photographer";
      const appleStreamingNote =
        " If they also pay Apple for streaming themselves, they may cancel that Apple subscription in their own Apple account settings — this console cannot cancel it for them. WARN them first: if family members are on that same Apple bill, they should NOT cancel it. This Organisation licence covers them alone, not those family members.";
      const orgStreamingDropNote =
        from === "streaming"
          ? " Their Organisation streaming seat is released straight away, because a photographer seat already includes streaming."
          : " Any Organisation streaming seat they still hold (here or elsewhere) is released straight away, because a photographer seat already includes streaming.";
      return perform({
        confirmWith: losesSomething
          ? {
              title:
                to === null
                  ? `Take ${memberLabel}'s seat back?`
                  : `Move ${memberLabel} down to a streaming seat?`,
              body:
                to === null
                  ? `They lose the seat this Organisation was giving them, and the seat returns to the Organisation for somebody else. If that seat has already funded 200 GB for them this month it returns spent, so whoever gets it next is metered against nothing until the month turns. If it was funding their streaming, that ends unless they pay for themselves or are still inside their signup trial, and they are emailed when their access actually changes. It is forward-only: anything they have already received stays with them.`
                  : // A40 -- THIS DIALOG NOW STANDS BEHIND THE PHOTOGRAPHER TOGGLE
                    // GOING OFF, and the first sentence is what that press costs.
                    //
                    // A45 RE-POINTED THE WAY OUT. It used to send an administrator to
                    // Streaming, which does release outright and was the only free
                    // press on the row when this was written. A member's row now has a
                    // floor button under Streaming that both releases AND says what it
                    // means -- "Their own" -- so that is the one to name.
                    //
                    // A46 GAVE THE INVITATION DIALOG BELOW THE SAME TREATMENT, which
                    // this note used to say was impossible: that row has a floor now,
                    // named "No seat held". Both dialogs name a real button; neither
                    // names the other's.
                    //
                    // Turning Photographer off does not hand a seat back. It leaves
                    // them holding a REAL streaming licence, taken out of the streaming
                    // seats this Organisation pays for -- one photographer seat
                    // returned, one streaming seat spent, R49 a month that was not
                    // being spent a moment ago. The screen shows this as a mark going
                    // dark, which is the least expensive-looking thing a press can
                    // look like, so the money is said in words before it is spent.
                    "They keep a streaming seat, and that seat is taken from this Organisation's streaming seats and billed like any other - turning Photographer off moves them down a step, it does not hand the seat back. To take a seat back altogether, press Their own instead. They stop being able to publish under this Organisation and can only receive. Any 200 GB this month has already recorded for them is not taken back, so deliveries that run past it still draw this Organisation's pack until the month ends; from next month the 200 GB goes with the seat. Anything they have already published stays where it is.",
              confirmLabel: to === null ? "Take the seat back" : "Move them to streaming",
            }
          : gainingPhotographer
            ? {
                title: `Give ${memberLabel} a photographer seat?`,
                body:
                  `They will be able to publish under this Organisation, and receiving is included — a photographer seat covers streaming too.${orgStreamingDropNote}${appleStreamingNote}`,
                confirmLabel: "Give them photographer",
              }
            : null,
        call: () => api.setOrganisationMemberLicence(organisationId, accountId, to),
        regions: [REGION.MEMBERS, REGION.DASHBOARD, REGION.HEADER],
        action: "change that licence",
        // For the second-seat refusal (data-model.md section 7.8). assign_licence and
        // sponsor_stream_seat both raise naming the ACCOUNT ID; this is the name the
        // administrator is already reading in the same row.
        subjectLabel: memberLabel,
      });
    },

    // THE SAME CONTROL ON A ROW FOR SOMEBODY WHO HAS NOT ARRIVED.
    //
    // A REDUCTION STILL STOPS, for the members control's reason: releasing a held
    // seat when nothing is spare cannot be undone by pressing again, because a
    // colleague can take it in between. But the SENTENCE is different, and it has to
    // be -- every reassurance the member version gives would be false here. Nothing
    // is taken away from the invitee, because a reservation lights no entitlement
    // and confers no Flow bundle until it binds at redemption; and nobody is emailed,
    // because they have not arrived and there is no email rail regardless.
    //
    // Writing the member copy on this path would be the exact failure this console
    // keeps finding in itself: a sentence promising something the server does not do.
    async setInvitationLicence({ organisationId, invitationId, inviteeLabel, from, to }) {
      const losesSomething = to === null || (from === "photographer" && to === "streaming");
      return perform({
        confirmWith: losesSomething
          ? {
              title:
                to === null
                  ? `Give back the seat held for ${inviteeLabel}?`
                  : `Hold a streaming seat for ${inviteeLabel} instead?`,
              body:
                to === null
                  ? `Nothing is taken away from them - they have not arrived, so the seat has switched nothing on for them and they have not been told about it. It returns to the Organisation for somebody else, and if it is handed out before they join they will arrive with no seat. You can hold another one for them while one is spare.`
                  : // A40, and the same money as the member dialog one row-kind over: a
                    // step down is not a hand-back. The photographer seat goes back and
                    // a STREAMING seat is reserved in its place, out of this
                    // Organisation's streaming pool and billed from now.
                    //
                    // A46 -- IT NAMES THE FLOOR NOW, AND THAT IS THE POINT OF THE
                    // ITEM. A45 sent this sentence to Streaming because the row had
                    // no floor button: "they fund themselves" is a claim about
                    // somebody who has ARRIVED, so the rung was withheld from
                    // invitations. The state was identical either way -- no licence
                    // held -- and the objection was to the WORDING, so A46 gave the
                    // rung its own words instead of withholding the rung. The button
                    // is there, it is called "No seat held", and it says what the
                    // press does. Streaming still releases outright and always did;
                    // it just never said so, which is why an administrator reading
                    // this sentence had to be told rather than shown.
                    "The photographer seat returns to the Organisation and a streaming seat is held for them instead, taken from this Organisation's streaming seats and billed like any other - this moves them down a step rather than giving the seat back. To hold nothing for them, press No seat held instead. When they arrive they will be able to receive photos but not publish them, and they will not get their own 200 GB of Flow. Nothing changes for them today - a held seat switches nothing on until they arrive.",
              confirmLabel: to === null ? "Give the seat back" : "Hold a streaming seat",
            }
          : null,
        call: () => api.setOrganisationInvitationLicence(organisationId, invitationId, to),
        // The DASHBOARD is re-read for the same reason the members control re-reads
        // it: a reservation moves the held count, and the held count is what every
        // other seat control on the screen decides availability from.
        regions: [REGION.MEMBERS, REGION.DASHBOARD, REGION.HEADER],
        action: "change the seat held for them",
        // set_organisation_invitation_licence's own second-seat refusal says "the
        // person at that address", which is already human -- but the rewrite gives
        // the same explanation of WHY the other seat is not named, and the invitee's
        // address reads better than the phrase.
        subjectLabel: inviteeLabel,
      });
    },

    // ---- Addressed invitations -------------------------------------------

    // NO CONFIRMATION. An administrator who has pasted a list of addresses and
    // pressed the button has already decided. A20 queues the invitation email on
    // each minted row and kicks the Resend drain; the console then polls
    // email_state and refuses to claim success if mail never left.
    //
    // The outcome array is handed back from the write's OWN return value, the same
    // way the minted token is: it is the one thing on this screen a failed re-read
    // would lose for good, and it carries the link for every address that was
    // actually invited.
    // A25: role is always member. The invite modal has no join-as picker.
    //
    // A28: it DOES carry a licence, and the seat is reserved by the same transaction
    // that mints the row -- so by the time this resolves, either a seat is held and
    // the email is queued, or no seat was found and the email is deliberately not.
    // There is nothing to wait for in between and nothing here retries.
    //
    // A30: it carries a MESSAGE too, one for the whole paste. A message with a web
    // address in it is refused by the server for the WHOLE call -- nothing is minted and
    // nothing is emailed -- which arrives here as an ordinary failure and is shown
    // verbatim in the modal. That is correct rather than harsh: a batch minted with the
    // link quietly stripped out would be a batch nobody asked for.
    async createInvitations({ organisationId, addresses, product, expiry, message }) {
      const result = await perform({
        call: () =>
          api.inviteOrganisationMembersByEmail({
            organisationId,
            addresses,
            role: "member",
            expiry,
            product,
            message,
          }),
        regions: [REGION.MEMBERS, REGION.DASHBOARD, REGION.HEADER],
        action: "create those invitations",
      });
      if (!result.ok) return result;

      const outcomes = result.value ?? [];
      // ONLY THE ROWS WHOSE EMAIL WAS ACTUALLY QUEUED. An invited_awaiting_seat row is
      // minted and held UNSENT on purpose, so its email_state is 'awaiting_seat' and
      // will never reach 'sent' or 'failed' -- waiting on it would spend the whole
      // poll budget and then report "the invitation email has not left yet" about a
      // batch that behaved exactly as designed. The modal already says which addresses
      // are waiting and why.
      const invitedIds = outcomes
        .filter((row) => row?.outcome === "invited" && row.invitation_id)
        .map((row) => row.invitation_id);
      if (invitedIds.length === 0) {
        return { ...result, outcomes };
      }

      const email = await waitForInvitationEmailsSent(api, {
        organisationId,
        invitationIds: invitedIds,
        ...waitOpts,
      });
      if (!email.ok) {
        await refresh([REGION.MEMBERS, REGION.DASHBOARD, REGION.HEADER]);
        return {
          ok: false,
          outcomes,
          failure: emailNotSentFailure(email.reason),
        };
      }
      return { ...result, outcomes };
    },

    // Re-send the same invitation email on a live awaiting row. Never mints again.
    async resendInvitation({ organisationId, invitationId, addressLabel }) {
      const result = await perform({
        call: () =>
          api.resendOrganisationInvitationEmail({
            organisationId,
            invitationId,
          }),
        regions: [REGION.MEMBERS],
        action: `re-send the invitation to ${addressLabel}`,
        subjectLabel: addressLabel,
      });
      if (!result.ok) return result;

      const email = await waitForInvitationEmailsSent(api, {
        organisationId,
        invitationIds: [invitationId],
        ...waitOpts,
      });
      if (!email.ok) {
        await refresh([REGION.MEMBERS]);
        return {
          ok: false,
          failure: emailNotSentFailure(email.reason),
        };
      }
      return result;
    },

    // ALWAYS STOPS. The person may already be holding the emailed link -- we cannot
    // unsend it -- and cancelling turns a live invitation into a dead one with no
    // warning to them.
    //
    // IT NAMES THE SEAT, on removeMember's grounds: an administrator pressing this is
    // moving a seat and must be told so before they press, not after. Cancelling
    // takes the invitation out of _organisation_invitation_is_live, which drops it
    // from the dashboard's `held` CTE and returns the seat to the pool in the same
    // transaction -- so this press has exactly the property that made the removal
    // dialog name its count.
    //
    // WHAT IT MUST NOT SAY is that anything is switched off for the invitee. A
    // reservation lights no entitlement and confers no Flow bundle until it binds at
    // redemption, so "they lose" copy would be false here in the same way it is false
    // on setInvitationLicence. The register to match is that dialog's, not
    // removeMember's.
    async cancelInvitation({ invitationToken, addressLabel, heldProduct }) {
      return perform({
        confirmWith: {
          title: `Cancel the invitation to ${addressLabel}?`,
          body: `${heldSeatSentence(heldProduct)} Their link stops working immediately. The email already went, so nothing tells them it is dead - if they try it they will be refused. You can invite the same address again afterwards.`,
          confirmLabel: "Cancel the invitation",
        },
        call: () => api.revokeOrganisationInvitation(invitationToken),
        // The DASHBOARD is re-read for the same reason setInvitationLicence re-reads
        // it, and for the same reason removeMember does: cancelling moves the HELD
        // count. _organisation_invitation_is_live goes false, so the dashboard's
        // `held` CTE drops this invitation and the seat is spare again in the same
        // transaction. Leaving it out left the card above the table still saying a
        // seat was held for somebody whose row had just disappeared, and every seat
        // control on the screen -- availability, the stepper floor, the down-stepper
        // -- decides from that figure.
        regions: [REGION.MEMBERS, REGION.DASHBOARD, REGION.HEADER],
        action: "cancel that invitation",
      });
    },

    // ---- Seat change requests --------------------------------------------

    // THE ORDER. It provisions and it invoices afterwards, so the sentence it stops
    // on is the opposite of the one requestSeatChange stops on, and every word of it
    // has to be true before this can ship.
    //
    // IT ALWAYS STOPS, and it names the gross. A person deciding whether to place an
    // order is deciding whether to spend the VAT-inclusive figure -- that is what the
    // school's finance office pays -- so that is the number in the dialog. The net and
    // the tax are on the page immediately above, for the reader who needs to split
    // them.
    //
    // THE MONEY IN THE DIALOG IS THE SERVER'S QUOTE, PASSED THROUGH. Nothing here
    // formats a figure it worked out: the caller hands in the same quote row the
    // pending line was rendered from, so the sentence somebody agrees to and the
    // sentence they were reading are the same arithmetic.
    //
    // AND IT SAYS THE SEATS GO LIVE AT ONCE, which is the fact an administrator needs
    // in order to go and assign them. The invoice is a separate, later, slower thing
    // and the dialog says so plainly, because that is what stops somebody waiting for
    // a payment step that is not coming.
    async placeSeatOrder({
      organisationId,
      organisationName,
      targets,
      owned,
      quotedTotal,
      quotedOnce,
      note,
    }) {
      const seats = `${targets.photographer} photographer seats and ${targets.streaming} streaming seats`;
      const pack = targets.topupGb > 0 ? `, plus ${targets.topupGb} GB of Flow` : "";
      const once = quotedOnce ? ` The Flow comes to ${quotedOnce}, once.` : "";
      return perform({
        confirmWith: {
          title: `Place this order for ${organisationName}?`,
          body: `${organisationName} will hold ${seats}${pack}. That is ${quotedTotal} a month including VAT, from today.${once} The seats go live at once — you can assign them as soon as this closes. We invoice afterwards, payable in 30 days.`,
          confirmLabel: "Place the order",
        },
        call: () =>
          api.placeOrganisationSeatOrder({
            organisationId,
            photographerSeats: targets.photographer,
            streamingSeats: targets.streaming,
            // THE CONCURRENCY GUARD, CARRIED FROM THE PAINTED PAGE. These are what
            // the screen was showing when the administrator decided, not a fresh
            // read: a fresh read here would defeat the whole guard by agreeing with
            // itself. The server refuses if the inventory moved in between.
            expectedPhotographerSeatsOwned: owned.photographer,
            expectedStreamingSeatsOwned: owned.streaming,
            packTopupGb: targets.topupGb,
            note: note ?? null,
          }),
        regions: [REGION.DASHBOARD, REGION.HEADER],
        action: "place that order",
      });
    },

    // KEPT AND NO LONGER REACHED BY ANY CONTROL. Nothing on the console records a new
    // request; see the note at the top of web/console/api.js.
    async requestSeatChange({ organisationId, organisationName, targets, note }) {
      return perform({
        confirmWith: {
          title: `Send this request for ${organisationName}?`,
          body: `Nothing is charged and nothing is bought. There is no payment rail for an Organisation yet, so this records what you are asking for - ${targets.photographer} photographer seats, ${targets.streaming} streaming seats${targets.topupGb > 0 ? `, and ${targets.topupGb} GB added to the prepaid pack` : ""} - and we come back to you. Your seats do not change today.`,
          confirmLabel: "Send the request",
        },
        call: () =>
          api.requestOrganisationSeatChange({
            organisationId,
            photographerSeats: targets.photographer,
            streamingSeats: targets.streaming,
            packTopupGb: targets.topupGb,
            note: note ?? null,
          }),
        regions: [REGION.DASHBOARD, REGION.HEADER],
        action: "send that request",
      });
    },

    // No confirmation: withdrawing something nobody has acted on takes nothing
    // away, and it can be asked for again in one press.
    async withdrawSeatChangeRequest({ requestId }) {
      return perform({
        call: () => api.withdrawOrganisationSeatChangeRequest(requestId),
        regions: [REGION.DASHBOARD, REGION.HEADER],
        action: "withdraw that request",
      });
    },

    // ---- Members ---------------------------------------------------------

    // A DELETE, and it cascades. The seat count is named because an administrator
    // removing one person can be lapsing several parents without being told.
    //
    // THE COPY SAYS WHAT THE RECORD DOES, because A29 changed it. This used to
    // promise "only a reinstatement by an admin brings them back", which was true of
    // a soft flag and is false now: the row is deleted, there is no Reinstate
    // control, and re-inviting them is the whole of the way back.
    //
    // AND IT NO LONGER SAYS THE ADDRESS "GOES", BECAUSE IT DOES NOT. A41 (2026-08-15)
    // merged organisation_audit_log into public.audit_log, so the copy of the address
    // that remove_organisation_member writes onto its audit row now sits in the retained
    // log. It always sat in an audit log — nothing has ever deleted an audit row in this
    // schema — but while there were two tables the sentence was at least arguable. It is
    // not any more, and ADR-0057 §8 is explicit that this console "must never promise that
    // anything is forgotten everywhere", so the dialog names the one place it is kept and
    // why. Retention there is indefinite until A42 lands a period; the copy will need one
    // more pass when it does, and saying "for now" is what keeps that honest rather than
    // implying the arrangement is settled.
    //
    // IT ALSO SAYS WHAT THE INVITATION CANCELLATION CANNOT COVER. Removal cancels
    // live invitations addressed to the address on record, which is what stops a
    // departed member walking back in on a link they already hold. It cannot do that
    // for somebody whose address we never recorded, and the dialog says so rather
    // than implying the guarantee is total. addressOnRecord is false ONLY when the
    // row positively says there is none; a row we could not read leaves it undefined
    // and the sentence is left off, because a reassurance reached by guessing is the
    // failure this console keeps refusing.
    async removeMember({
      organisationId,
      organisationName,
      accountId,
      memberLabel,
      seatsHeld,
      addressOnRecord,
    }) {
      const gap =
        addressOnRecord === false
          ? " We hold no address for them, so we cannot find and cancel an invitation they may still be holding."
          : "";
      return perform({
        confirmWith: {
          title: `Remove ${memberLabel} from ${organisationName}?`,
          body: `${seatSentence(seatsHeld)} Their record here is deleted, not archived: what they held, when they joined and the address we had for them all go from your Members table. The audit log keeps this removal, and it names them by the address you had on record, so the entry still says who it was about — we keep that for now, and we never use it to contact anybody. Any live invitation to that address is cancelled too, so they cannot let themselves back in.${gap} Bringing them back means inviting them again, like anybody else. Any streaming access those seats were funding ends unless the person pays for themselves, and everybody affected is emailed.`,
          confirmLabel: "Remove them",
        },
        call: () => api.removeOrganisationMember(organisationId, accountId),
        regions: [REGION.MEMBERS, REGION.DASHBOARD, REGION.HEADER],
        action: "remove that person",
      });
    },

    // Both directions stop. Granting hands over full control including the power
    // to remove the person granting it; withdrawing it is the act somebody
    // performs by accident on themselves.
    async setRole({ organisationId, organisationName, accountId, memberLabel, role }) {
      const promoting = role === "admin";
      return perform({
        confirmWith: promoting
          ? {
              title: `Make ${memberLabel} an admin?`,
              body: `An admin has full control of ${organisationName}. They can hand out and take back seats, ask us to change what the Organisation owns, invite people, remove people -- including you -- and make further admins. There is no lesser admin role.`,
              confirmLabel: "Make them an admin",
            }
          : {
              title: `Take admin away from ${memberLabel}?`,
              body: `They stay in ${organisationName} and keep any seat they hold, but lose every governance right: no invitations, no licence changes, no requests, no Members screen.`,
              confirmLabel: "Make them a member",
            },
        call: () => api.setOrganisationRole(organisationId, accountId, role),
        regions: [REGION.MEMBERS, REGION.HEADER],
        action: "change that role",
      });
    },

    // ---- Joining ---------------------------------------------------------

    // The only write a non-admin issues. No confirmation: somebody who has typed
    // a code into a box has already decided. Re-reads the Organisation list,
    // because that list is the whole point of having joined.
    async joinWithCode({ invitationToken }) {
      const result = await perform({
        call: () => api.acceptOrganisationInvitation(invitationToken),
        regions: [REGION.HEADER],
        action: "use that code",
      });
      return result.ok ? { ...result, organisationId: result.value } : result;
    },
  };
}

// WHAT CANCELLING AN INVITATION DOES TO THE SEAT HELD FOR IT.
//
// Same discipline as seatSentence directly below, and for the same reason: the
// reassuring branch must never be reached by guessing. undefined means the row could
// not be read at all -- main.js passes it when the invitation is not in the members
// list it just painted -- and that is NOT "no seat is held", so it says what it does
// not know. null is a row that was read and holds nothing.
//
// The verb is deliberately "returns to the Organisation" and never "they lose": a
// held seat has switched nothing on for the invitee, so there is nothing of theirs
// to end. The Cancel button only renders on a LIVE invitation, and liveness is the
// SET isLiveInvitationStatus knows -- since A28 that is awaiting_email_verification
// plus the three awaiting-a-seat words, not one word.
//
// That widening does not reach this function's reassuring branch, and the reason is
// worth writing down. An awaiting-a-seat row is BY DEFINITION one whose seat could
// not be reserved, so its licence_product is null and the server's `held` CTE has
// nothing to populate -- it lands on the null branch above, which says no seat is
// being held, which is exactly true. So on every press that can actually reach here
// with a product, that product is the seat really out of the pool.
function heldSeatSentence(heldProduct) {
  if (heldProduct === undefined) {
    return "We could not read their row, so we cannot tell you whether a seat is being held for them - if one is, it returns to the Organisation.";
  }
  if (heldProduct === null) return "No seat is being held for them, so none returns to the Organisation.";
  if (heldProduct === "photographer") {
    return "The photographer seat being held for them returns to the Organisation.";
  }
  if (heldProduct === "streaming") {
    return "The streaming seat being held for them returns to the Organisation.";
  }
  // A product added server-side that this build has never heard of. Naming it is
  // better than swallowing it, and better than claiming it is nothing.
  return `The ${heldProduct} seat being held for them returns to the Organisation.`;
}

// A count we do not have must never be reported as zero. "They hold no seats" is
// the most reassuring sentence on this dialog and it would be a lie if the members
// read had failed, so an unknown count says so.
function seatSentence(seatsHeld) {
  if (seatsHeld === null || seatsHeld === undefined) {
    return "We could not read the members list, so we cannot tell you how many seats they hold - but every one of them returns to the Organisation.";
  }
  const n = Number(seatsHeld) || 0;
  if (n === 0) return "They hold no seats, so none return to the Organisation.";
  if (n === 1) return "The 1 seat they hold returns to the Organisation.";
  return `The ${n} seats they hold return to the Organisation.`;
}
