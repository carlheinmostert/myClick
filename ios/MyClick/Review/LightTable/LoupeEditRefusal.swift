import Foundation

// MARK: - LoupeEditRefusal — what the loupe says when an edit does not land (A71b)
//
// Two DIFFERENT failures used to share one response, and the response was `print`.
//
//  * `refreshDisplay` rebuilds the loupe's cached render from the original plus the current face set. When the
//    re-obscure returns nil it keeps the PREVIOUS render — safe against the original, which is never exposed,
//    but the blur the user just drew is not in the picture they are looking at. Silently.
//  * `persistIfChanged` runs on close, on page-away and on dismiss. When its final re-obscure or its write
//    fails, the edit is not merely undrawn — it is GONE.
//
// Both are load-bearing edits to a privacy control, and "no silent fallbacks" applies to a refusal the user
// can act on more than it applies anywhere else. The strings live here, apart from the view, for the same
// reason `MediaEditVerdict.refusalHint` does: so the wording is pinned by a test rather than by a code review
// of a SwiftUI method.
enum LoupeEditRefusal {

    /// The re-obscure failed while the loupe is open. States which picture is on screen, because "nothing
    /// happened" is exactly the wrong reading — the face set DID change, only the render did not.
    static let couldNotRedraw =
        "Couldn't redraw this photo with that change — you're still seeing the previous version."

    /// The final re-obscure, or the write behind it, failed on close / page / dismiss. The edit is not kept.
    /// Deliberately the blunter of the two: this one costs the user work.
    static let couldNotSave = "Couldn't save that edit — the photo is unchanged."
}
