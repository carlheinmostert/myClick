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
        /// is non-nil whenever the user should be told why recognition is degraded.
        case proceed(roster: [EnrolledPerson], banner: String?)
        /// Refuse the import with a plain reason (A). No work is done.
        case blocked(reason: String)
    }

    static func decide(_ snapshot: BackendRosterProvider.RosterSnapshot) -> Decision {
        switch snapshot.outcome {
        case .ready:
            return .proceed(roster: snapshot.roster, banner: nil)
        case .emptyRoster:
            return .proceed(roster: [], banner: "No one is opted in to the Click that applies here yet — everyone will be obscured.")
        case .decryptFailed, .premisesUnavailable:
            return .proceed(roster: [], banner: "Recognition data couldn't be loaded — everyone will be obscured. Try again when you're back online and on the premises.")
        case .outOfPremises:
            return .blocked(reason: "You can process these photos on the premises of the Click they belong to.")
        case .noCaptureClick:
            return .blocked(reason: "You don't have a Click you can capture under, so there's nothing to recognise against.")
        case .signedOut:
            return .blocked(reason: "Sign in to process photos.")
        }
    }
}
