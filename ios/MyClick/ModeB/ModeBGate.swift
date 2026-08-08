import Foundation
import RecognitionKit

/// The Mode B presence policy as a pure function (spec §4). Maps the existing
/// `BackendRosterProvider.RosterSnapshot` — the SAME context the camera resolves — onto a decision:
/// either proceed (recognise against `roster`, which may be empty = everyone obscured, the fail-closed
/// floor B) or block with a plain reason (A: we know exactly why nothing applies, so say so instead of
/// importing an all-blurred batch). No I/O — fully testable.
enum ModeBGate {
    enum Decision: Equatable {
        /// Import + recognise against `roster`. An EMPTY roster means everyone is obscured (B); `banner`
        /// is non-nil whenever the user should be told why recognition is degraded. `clickIDs` is the FULL
        /// set of contributing Click ids (opaque UUIDs, no names) for the provenance stamp — empty whenever
        /// nothing contributed (empty roster / a fault).
        case proceed(roster: [EnrolledPerson], banner: String?, clickIDs: [UUID])
        /// Refuse the import with a plain reason (A). No work is done.
        case blocked(reason: String)
    }

    static func decide(_ snapshot: BackendRosterProvider.RosterSnapshot) -> Decision {
        switch snapshot.outcome {
        case .ready(let contributing):
            return .proceed(roster: snapshot.roster, banner: nil, clickIDs: contributing.map(\.clickID))
        case .emptyRoster:
            return .proceed(roster: [], banner: "No one is opted in to the Click that applies here yet — everyone will be obscured.", clickIDs: [])
        case .decryptFailed, .premisesUnavailable:
            return .proceed(roster: [], banner: "Recognition data couldn't be loaded — everyone will be obscured. Try again when you're back online and on the premises.", clickIDs: [])
        case .outOfPremises:
            return .blocked(reason: "You can process these photos on the premises of the Click they belong to.")
        case .preciseLocationOff:
            return .blocked(reason: "Precise Location is off, so myClick can't tell which of your places you're on. Turn it on in Settings to process these photos here.")
        case .noCaptureClick:
            // A77 — the ROLE, in the product's word. `noCaptureClick` names the internal `can_capture`
            // predicate; the user copy for it is PHOTOGRAPHER, never capture/capturer.
            return .blocked(reason: "You're not a photographer in any Click, so there's nothing to recognise against.")
        case .signedOut:
            return .blocked(reason: "Sign in to process photos.")
        case .pending:
            // #F12 NEUTRAL pre-verdict: no roster fetch has produced a verdict yet. Mode B resolves a
            // fresh snapshot at import time, so this should not occur here — but rather than silently
            // proceeding on an unknown state (which could import an all-blurred batch), fail closed and
            // block with a plain reason. A real verdict lands on the next resolve.
            return .blocked(reason: "myClick is still getting ready — try again in a moment.")
        }
    }
}
