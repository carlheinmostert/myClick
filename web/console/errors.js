// Postgres error -> console copy.
//
// THE RPC MESSAGES ARE SHOWN VERBATIM, deliberately. They were written for a
// person to read ("refusing to remove the last active admin", "invite or
// reinstate them first"), and the only values they interpolate are ids the
// administrator already holds -- an organisation id they are an admin of, an
// account id already on their own screen, a licence id from their own seat list.
// Paraphrasing them would put a second, drifting copy of every server rule in the
// browser. So the default here is to pass the message through and add a title
// that says which act failed.
//
// TWO MESSAGES ARE THE EXCEPTION, and they are the reason this module exists.
//
//   assign_licence: caller does not own licence <id>
//   revoke_licence: caller does not own licence <id>
//
// Both are gated on is_licence_owner, which answers FALSE FOR A ROW THAT NO
// LONGER EXISTS -- there is nothing to own. So the message an administrator
// actually hits when a seat was deleted underneath them is a permission refusal,
// which reads as "you are not allowed" when the truth is "it is gone". Every
// write in this console re-reads afterwards, including on the failure path, so
// the console knows whether the row it acted on survived. When it did not, that
// is what it says.
//
// SINCE THE MEMBERS TABLE REPLACED THE SEATS TABLE, THIS BRANCH IS ARMED AND NO
// LONGER FIRED, and that is deliberate rather than an oversight. The console no
// longer names a licence to any write: it names a PERSON and a PRODUCT, and
// set_organisation_member_licence resolves the seat server-side. So no caller
// supplies rowStillPresent, it is always undefined, and the rewrite is
// unreachable. It stays because the two RPCs above still exist and are still
// callable, and because when the member is the thing that vanished the server
// raises a legible sentence of its own -- which is a better answer than a
// client-side rewrite, not a worse one. The === false guard below is what keeps
// "we could not check" from collapsing into "it is gone".
//
// Failures are NOT red anywhere in this console -- red and green are reserved for
// delete and verified elsewhere in the product -- so nothing here carries a
// colour. These are words.

// Postgres serialisation failure. The write did not land, and the correct
// response is to try it again; the raw message ("could not serialize access due
// to concurrent update") is machine prose, not human prose, and is the one place
// passing the message through would be worse than replacing it.
export const SERIALISATION_FAILURE = "40001";

// insufficient_privilege. Every admin-gated function raises with this code, so it
// is NOT on its own a signal that something exotic happened -- "account X is not
// an active member" carries it too. It is carried through so a caller that wants
// to distinguish "your rights changed" from "that was refused" has the means.
export const INSUFFICIENT_PRIVILEGE = "42501";

// The two ownership refusals above, matched on the shape they actually take.
const OWNERSHIP_REFUSAL = /\bcaller does not own licence\b/i;

// THE THIRD EXCEPTION: THE SECOND-SEAT REFUSAL (docs/data-model.md section 7.8).
//
// Nobody may be assigned two paid seats of the same product, from any combination of
// Organisations. Three console-reachable RPCs enforce it and all raise the same
// sentence in the same shape:
//
//   assign_licence:                        account <uuid> already holds a <product> licence
//   sponsor_stream_seat:                   account <uuid> already holds a streaming licence
//   set_organisation_invitation_licence:   the person at that address already holds a <product> licence
//
// A21 ADDS A FOURTH SHAPE for the cross-product block (photographer includes
// streaming): "already holds sending and receiving rights". Same rewrite duty —
// never name the other Organisation — with copy that names the inclusion rather
// than a second streaming seat.
//
// IT IS REWRITTEN, WHICH THE REST OF THIS FILE DELIBERATELY DOES NOT DO, for a
// reason that is specific to this refusal and does not generalise. The server holds
// a deliberate line here, and assign_licence states it in its own words: the message
// says the person already holds that licence and STOPS THERE. It never names the
// other Organisation. So the sentence it can write is necessarily incomplete, and an
// administrator reading it has no way to tell whose the blocking seat is, nor what
// to do next. Two of the three also interpolate a raw account id where the console
// is holding the person's address on screen.
//
// WHAT THAT LINE IS, STATED ACCURATELY, because an earlier draft of this comment
// claimed more privacy than the code delivers. The refusal DISCLOSES THAT A SEAT
// EXISTS -- it has to, or the admin is left with an unexplained failure -- and
// WITHHOLDS WHOSE IT IS. When the blocking seat belongs to another school, saying
// "they already hold a photographer seat" has already told this admin that the
// person is affiliated somewhere else. Withholding the identity is the promise;
// withholding the existence is not, and the copy must not say otherwise.
//
// The console can close both gaps WITHOUT disclosing anything the server withheld:
// it substitutes a label it already has for an id it already has, and it says out
// loud that the other seat's origin is not being disclosed, rather than leaving a
// silence an administrator will fill by assuming it is theirs.
//
// WHAT IT MUST NOT SAY, and this is the line: not "take the other seat back first",
// because if the seat belongs to another Organisation this administrator cannot
// reach it and the instruction would be an impossible one.
//
// AND IT MUST NOT TELL THE PERSON TO DO IT EITHER. An earlier version ended "that
// other one has to be released first - ask them", which was the same impossible
// instruction pointed at somebody else whenever the blocking seat is an
// Organisation's. An Organisation seat has owner_id NULL, so
// its assignee owns nothing; there is no leave_organisation function; and every
// seat-change route is gated. Three writers clear assignee_id -- revoke_licence
// (is_licence_owner), remove_organisation_member and withdraw_stream_sponsorship
// (is_organisation_admin of the seat's own Organisation) -- and transfer_licence
// re-points it away (is_licence_owner). set_organisation_member_licence delegates to
// those rather than adding a fourth. So the set of people who can free a seat is
// exactly is_licence_owner: the owning account, or an active admin of the owning
// Organisation. That is what the sentence now says, and it addresses an instruction
// to nobody.
//
// IT ALSO MUST NOT HELP THEM WORK OUT WHERE THE SEAT IS. A first draft of this
// sentence ended "if it is one of this Organisation's seats it is showing in their
// row's licence column; if that column says None, the seat is somebody else's to
// release." That was wrong twice over. It is FALSE whenever the column shows the
// other product -- an admin moving somebody from streaming to photographer sees
// "Streaming" there, which is neither of the two cases the sentence enumerates. And
// it is a DISCLOSURE: an admin told "it would be on this page if it were ours"
// converts "a seat exists" into "a seat exists somewhere else", which is strictly
// more than the server gave them.
//
// ON THE MEMBERS PATH the blocking seat is never one this Organisation assigned to
// this person: set_organisation_member_licence loops this Organisation's seats for
// this account first and returns early when it finds the wanted product, so the
// refusal can only come from a seat it cannot see.
//
// ON THE INVITATION PATH IT CAN BE THIS ORGANISATION'S OWN, and an earlier version
// of this comment asserted the opposite. set_organisation_invitation_licence's guard
// matches on assignee_id, kind and product with NO organisation filter, so it
// matches this Organisation's own seats too. The reachable sequence, run end to end
// against a live database: an addressed invitation is written; the person joins by a
// cohort link instead, so they are an active member with that invitation still live
// (which is exactly the pair strandedInvitationNote exists to explain); the admin
// gives that member a photographer seat from this Organisation; the admin then sets
// the invitation's licence to Photographer and is refused -- by a seat one row up
// that they could release in one click. The generic sentence does not carry an
// inference rule for that case because it does not need to: that pair has its own
// surface, and this sentence has to be true of every case at once.
//
// "NOBODY CAN HOLD TWO OF THE SAME KIND AT ONCE, WHOEVER IS PAYING FOR THEM" is
// worded that way on purpose. The rule constrains PAID licences only: free_personal,
// which every account is minted at signup, is carved out, so a flat "nobody can hold
// two" would be a wider claim than the index enforces. The paying clause is also
// what explains, without naming anybody, why a seat this Organisation cannot see is
// standing in the way.
const SECOND_SEAT_REFUSAL = /\balready holds an? (\w+) licence\b/i;

// A21 — photographer includes streaming. Matched before the same-product pattern
// so "already holds sending and receiving rights" is not misread as a product name.
const SENDING_RECEIVING_REFUSAL = /\balready holds sending and receiving rights\b/i;

const STALE_ROW = {
  title: "That seat no longer exists.",
  body: "The list has been refreshed, so what you are looking at now is what the Organisation holds. Nothing was changed.",
};

const CONCURRENT = {
  body: "Another change landed at the same moment, so nothing was written. The list has been refreshed. Try again.",
};

// The second-seat sentence. subjectLabel is the person as the console already names
// them everywhere else -- their address, or "you", or an account id when there is
// nothing better. It is never required: with no label the sentence says "This
// person", which is duller but true, and a missing label must never turn into a
// missing explanation. "This person" rather than "They" so the verb agrees either
// way -- "They already holds" was the first draft of this line.
function secondSeatBody({ product, subjectLabel }) {
  const who = subjectLabel || "This person";
  return (
    `${who} already holds a ${product} seat, and nobody can hold two of the same kind at once, ` +
    "whoever is paying for them. We are not naming where the other one comes from. Only that " +
    "seat's owner can release it - the account whose own subscription it came from, or an admin " +
    "of the Organisation that issued it."
  );
}

// A21 — add-on-top refusal only (e.g. sponsor_stream_seat / invitation hold while
// a photographer seat is still held). The Members picker Photographer → Streaming
// path is a replace and never surfaces this sentence. Do not name the other
// Organisation. Do not invent an Apple cancellation path.
function sendingReceivingBody({ subjectLabel }) {
  const who = subjectLabel || "This person";
  return (
    `${who} already holds sending and receiving rights, so a streaming seat would add nothing. ` +
    "A photographer seat includes streaming. We are not naming where those rights come from."
  );
}

// action is a short human phrase naming the act, e.g. "assign that seat". It
// becomes the title, so every failure says which thing failed rather than leaving
// an administrator to guess from a bare database sentence.
//
// subjectLabel is the person the write was about, when the caller has one. It is
// used only by the second-seat rewrite, and only to replace an id with the name the
// same administrator is already reading two columns to the left.
export function describeFailure({ error, action, rowStillPresent, subjectLabel }) {
  const message = error?.message ?? "";
  const code = error?.code ?? null;

  // The stale-row rewrite. Both conditions are required: the message must be the
  // ownership refusal, and the fresh re-read must have come back WITHOUT the row.
  // rowStillPresent is undefined wherever the caller has no row to check (the
  // people and invitation writes), and undefined must not be read as absent --
  // hence the explicit === false.
  if (OWNERSHIP_REFUSAL.test(message) && rowStillPresent === false) {
    return { title: STALE_ROW.title, body: STALE_ROW.body, retry: false };
  }

  // A21 cross-product refusal, then the same-product second-seat refusal.
  // Both are insufficient_privilege; matched before serialisation only for
  // readability.
  if (SENDING_RECEIVING_REFUSAL.test(message)) {
    return {
      title: `We could not ${action}.`,
      body: sendingReceivingBody({ subjectLabel }),
      retry: false,
    };
  }

  const secondSeat = SECOND_SEAT_REFUSAL.exec(message);
  if (secondSeat) {
    return {
      title: `We could not ${action}.`,
      body: secondSeatBody({ product: secondSeat[1].toLowerCase(), subjectLabel }),
      retry: false,
    };
  }

  if (code === SERIALISATION_FAILURE) {
    return { title: `We could not ${action}.`, body: CONCURRENT.body, retry: true };
  }

  // Everything else: the server's own words, which are written to be read.
  return {
    title: `We could not ${action}.`,
    body: message || "The database refused the change and said nothing about why.",
    retry: false,
  };
}
