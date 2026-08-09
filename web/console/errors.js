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

const STALE_ROW = {
  title: "That seat no longer exists.",
  body: "The list has been refreshed, so what you are looking at now is what the Organisation holds. Nothing was changed.",
};

const CONCURRENT = {
  body: "Another change landed at the same moment, so nothing was written. The list has been refreshed. Try again.",
};

// action is a short human phrase naming the act, e.g. "assign that seat". It
// becomes the title, so every failure says which thing failed rather than leaving
// an administrator to guess from a bare database sentence.
export function describeFailure({ error, action, rowStillPresent }) {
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
