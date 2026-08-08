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
//    read is expensive enough to justify it, every write except the invitation
//    mint returns void so there is nothing to patch FROM, and a page that paints
//    what it hoped happened is exactly how an administrator ends up acting on a
//    seat that moved. The re-read fires on the FAILURE path too: a refused write
//    still means the screen is stale, and on the seat writes the fresh read is
//    what tells us whether the row is gone or the refusal was real.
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
  SEATS: "seats",
  PEOPLE: "people",
  INVITATIONS: "invitations",
};

// What a cancelled confirmation returns. Distinct from a failure, because
// nothing went wrong and the screen must say nothing.
const CANCELLED = { ok: false, cancelled: true };

// makeActions({ api, confirm, reload })
//
//   confirm({ title, body, confirmLabel }) -> Promise<boolean>
//   reload(regions)                        -> Promise<{ seats?, members?, invitations?, organisations? }>
//
// reload RETURNS the fresh data rather than only repainting, because the
// stale-seat detection in errors.js needs to ask whether the row survived.
export function makeActions({ api, confirm, reload }) {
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

  // undefined means "no row to check", which is NOT the same as absent and must
  // never be rewritten as "that seat no longer exists".
  function seatStillPresent(fresh, licenceId) {
    if (!licenceId) return undefined;
    if (!fresh || !Array.isArray(fresh.seats)) return undefined;
    return fresh.seats.some((s) => s.licence_id === licenceId);
  }

  async function perform({ confirmWith, call, regions, action, licenceId }) {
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
          rowStillPresent: seatStillPresent(fresh, licenceId),
        }),
      };
    }

    const fresh = await refresh(regions);
    return { ok: true, value, fresh };
  }

  return {
    // ---- Invitations -----------------------------------------------------

    // A single-use invitation fires without a confirmation: it admits one person
    // once and dies. A REUSABLE one does not -- it is a durable bearer
    // credential, and the difference is worth a sentence before it exists rather
    // than after it has been forwarded.
    async mintInvitation({ organisationId, organisationName, role, expiry, maxUses }) {
      const reusable = maxUses === null || maxUses === undefined;
      const result = await perform({
        confirmWith: reusable
          ? {
              title: "Mint a link that anyone can use?",
              body: `A reusable link is a bearer credential. Anybody who holds it can join ${organisationName} as ${roleWord(role)} until it expires or you revoke it -- it names no invitee and it does not stop working after the first person uses it. Send it only to the group it is meant for, and revoke it when that group is in.`,
              confirmLabel: "Mint the link",
            }
          : null,
        call: () =>
          api.createOrganisationInvitation({ organisationId, role, expiry, maxUses }),
        regions: [REGION.INVITATIONS, REGION.HEADER],
        action: "mint that invitation",
      });
      // The token is shown from the write's own return value as well as from the
      // re-read, because it is the one thing on this screen an administrator
      // cannot get back by refreshing if the list read happens to fail.
      return result.ok ? { ...result, token: result.value } : result;
    },

    async revokeInvitation({ invitationToken }) {
      return perform({
        call: () => api.revokeOrganisationInvitation(invitationToken),
        regions: [REGION.INVITATIONS, REGION.HEADER],
        action: "revoke that invitation",
      });
    },

    // ---- Seats -----------------------------------------------------------

    // Assigning a SPARE seat is a plain act and fires straight away. Assigning
    // over a seat somebody already holds is the one real last-writer-wins hazard
    // in the whole console: the function does not refuse it, does not warn, and
    // silently re-points the seat. So that path -- and only that path -- stops
    // and names the current holder.
    async assignSeat({ licenceId, seatLabel, assigneeAccountId, assigneeLabel, currentHolderLabel }) {
      return perform({
        confirmWith: currentHolderLabel
          ? {
              title: "Take this seat off its current holder?",
              body: `${seatLabel} is held by ${currentHolderLabel}. Assigning it to ${assigneeLabel} takes it away from them immediately -- the database does not refuse this and does not ask twice, the last change simply wins.`,
              confirmLabel: "Move the seat",
            }
          : null,
        call: () => api.assignLicence(licenceId, assigneeAccountId),
        regions: [REGION.SEATS, REGION.HEADER],
        action: "assign that seat",
        licenceId,
      });
    },

    // Taking back a PHOTOGRAPHER seat costs the holder the right to photograph
    // under the Organisation and nothing else, so it fires without a stop. Any
    // other product -- streaming today, whatever is added later -- can be funding
    // somebody's entitlement, so it stops. The gate is written as "not
    // photographer" rather than "is streaming" so a product added server-side
    // gets the careful path by default rather than the quiet one.
    async revokeSeat({ licenceId, seatLabel, product, holderLabel }) {
      const quiet = product === "photographer";
      return perform({
        confirmWith: quiet
          ? null
          : {
              title: "Take this seat back?",
              body: `${seatLabel} is held by ${holderLabel}. Freeing it ends the streaming access it funds unless that person pays for themselves or is still inside their signup trial, and they are emailed when their access actually changes. It is forward-only: anything they have already received stays with them.`,
              confirmLabel: "Take the seat back",
            },
        call: () => api.revokeLicence(licenceId),
        regions: [REGION.SEATS, REGION.HEADER],
        action: "take that seat back",
        licenceId,
      });
    },

    // Spends the Organisation's money and writes an entitlement onto somebody
    // else's account. Both halves of that deserve a sentence.
    async sponsorSeat({ licenceId, seatLabel, accountId, assigneeLabel, organisationName }) {
      return perform({
        confirmWith: {
          title: "Sponsor streaming for this person?",
          body: `${seatLabel} is billed to ${organisationName}, and confirming writes streaming access onto ${assigneeLabel}'s own account -- they can receive photos from the moment you press this. Ending it later is a separate act and it emails them.`,
          confirmLabel: "Sponsor the seat",
        },
        call: () => api.sponsorStreamSeat(licenceId, accountId),
        regions: [REGION.SEATS, REGION.HEADER],
        action: "sponsor that seat",
        licenceId,
      });
    },

    async withdrawSponsorship({ licenceId, seatLabel, holderLabel }) {
      return perform({
        confirmWith: {
          title: "Withdraw this sponsorship?",
          body: `${seatLabel} is freed and ${holderLabel} drops back to whatever they had before you sponsored them -- for somebody who does not pay for themselves and whose signup trial has run out, that is no streaming at all. If their trial is still running, they keep receiving until it ends. They are emailed when their access actually changes. It is forward-only: anything they have already received stays with them.`,
          confirmLabel: "Withdraw the sponsorship",
        },
        call: () => api.withdrawStreamSponsorship(licenceId),
        regions: [REGION.SEATS, REGION.HEADER],
        action: "withdraw that sponsorship",
        licenceId,
      });
    },

    // ---- People ----------------------------------------------------------

    // Terminal, and it cascades. The seat count is named because an administrator
    // removing one person can be lapsing several parents without being told.
    async removeMember({ organisationId, organisationName, accountId, memberLabel, seatsHeld }) {
      return perform({
        confirmWith: {
          title: `Remove ${memberLabel} from ${organisationName}?`,
          body: `${seatSentence(seatsHeld)} Removal is final: they cannot rejoin on any invitation, however fresh, and only a reinstatement by an admin brings them back. Any streaming access those seats were funding ends unless the person pays for themselves, and everybody affected is emailed.`,
          confirmLabel: "Remove them",
        },
        call: () => api.removeOrganisationMember(organisationId, accountId),
        regions: [REGION.PEOPLE, REGION.SEATS, REGION.HEADER],
        action: "remove that person",
      });
    },

    // Reinstatement is narrower than it sounds, and saying so here is cheaper
    // than an administrator discovering it from an empty seat list.
    async reinstateMember({ organisationId, accountId, memberLabel }) {
      return perform({
        confirmWith: {
          title: `Reinstate ${memberLabel}?`,
          body: "They come back as a member, not an admin, whatever they were before. They do NOT get their seats back -- removal returned those to the Organisation and this does not hand them out again. Assign seats afterwards if they need them.",
          confirmLabel: "Reinstate them",
        },
        call: () => api.reinstateOrganisationMember(organisationId, accountId),
        regions: [REGION.PEOPLE, REGION.HEADER],
        action: "reinstate that person",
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
              body: `An admin has full control of ${organisationName}. They can hand out and take back seats, spend the Organisation's money on sponsorships, invite people, remove people -- including you -- and make further admins. There is no lesser admin role.`,
              confirmLabel: "Make them an admin",
            }
          : {
              title: `Take admin away from ${memberLabel}?`,
              body: `They stay in ${organisationName} and keep any seats they hold, but lose every governance right: no invitations, no seat changes, no sponsorships, no People screen.`,
              confirmLabel: "Make them a member",
            },
        call: () => api.setOrganisationRole(organisationId, accountId, role),
        regions: [REGION.PEOPLE, REGION.HEADER],
        action: "change that role",
      });
    },

    // ---- Your own address ------------------------------------------------

    // Both are the member acting on their own row, so the confirmation says what
    // changes for THEM rather than what an admin is doing to somebody else. Forget
    // is reversible -- by them and only by them -- and the copy says so, because a
    // promise of an undo that does not exist is the worst thing this screen could
    // do.
    async myAddress({ forget, organisationId, organisationName, repaintPeople }) {
      return perform({
        confirmWith: forget
          ? {
              title: `Ask ${organisationName} to forget your email address?`,
              body: "They will see an account number instead of your address, and they will not be able to record it again. You can undo this yourself from this page at any time.",
              confirmLabel: "Forget it",
            }
          : {
              title: `Let ${organisationName} see your email address?`,
              body: "They will see the address on your myClick account instead of an account number. Nobody outside this Organisation sees it.",
              confirmLabel: "Let them see it",
            },
        call: () =>
          forget ? api.forgetMyEmail(organisationId) : api.recordMyEmail(organisationId),
        // A plain member's People read returns empty and the reload would set
        // current.members to null, which two other call sites read as "unknown, not
        // none". So only an admin repaints it.
        regions: repaintPeople ? [REGION.PEOPLE] : [],
        action: forget ? "forget your address" : "share your address",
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

function roleWord(role) {
  return role === "admin" ? "a Seat Admin" : "a Member";
}

// A count we do not have must never be reported as zero. "They hold no seats" is
// the most reassuring sentence on this dialog and it would be a lie if the seat
// read had failed, so an unknown count says so.
function seatSentence(seatsHeld) {
  if (seatsHeld === null || seatsHeld === undefined) {
    return "We could not read the seat list, so we cannot tell you how many seats they hold - but every one of them returns to the Organisation.";
  }
  const n = Number(seatsHeld) || 0;
  if (n === 0) return "They hold no seats, so none return to the Organisation.";
  if (n === 1) return "The 1 seat they hold returns to the Organisation.";
  return `The ${n} seats they hold return to the Organisation.`;
}
