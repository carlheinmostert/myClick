import Foundation

// MARK: - LensPlatePresentation — what the CENTRED plate is actually showing while a destination lens is chosen
//
// A71(a). The recipient-preview plate has one job: show you what the people in a Click will get, before you
// send it. When `DestinationRender.resolve` fails, the plate has no such render — and it used to fall straight
// back to `frame.displayRender`, YOUR copy, in which a sharing-off subject is still perfectly clear.
//
// Nothing publishes on that path (the seal path resolves independently and throws), so no clear pixel ever
// left the phone. The defect is narrower and, on this surface, worse than a leak would be elsewhere: the ONE
// view whose entire purpose is to answer "what do they see?" answered with your own copy and said nothing
// about it. The engine did fire a 2.4s caption at the moment of failure — but only once, and only for the
// selection still presented, so re-selecting the same failed destination (a known-failed cache hit) showed
// your copy in silence, indefinitely.
//
// This is the plate's presentation state as a pure function, so the honest case is testable without SwiftUI
// and the view cannot quietly regrow the fallback.
enum LensPlatePresentation: Equatable {

    /// No destination lens is chosen (or it is the My Photos identity lens, whose outgoing copy IS your copy).
    /// The plate draws `frame.displayRender` and correctly says nothing — nobody asked it a question.
    case yourCopy

    /// The destination's outgoing render is on screen. This is the only state in which the plate is answering
    /// "what do they get?" truthfully.
    case lens

    /// A lens IS chosen and its render could not be built. Your copy is what the plate has to draw, so the
    /// plate must SAY that — it is not the recipient's copy and must never be read as one.
    case unavailable

    /// The sentence the `unavailable` state puts on the plate. Two clauses on purpose: the failure, then the
    /// correction of what the pixels underneath actually are.
    static let unavailableMessage = "Couldn't build this preview. You're seeing your copy, not what they'd get."

    /// - Parameters:
    ///   - lensSelected: a real destination lens is chosen (not "As Taken", not the My Photos identity lens).
    ///   - hasLensImage: the engine holds a completed render for EXACTLY the current key.
    ///   - hasFailed: the engine has recorded a resolve failure for exactly the current key.
    ///
    /// An in-flight render (selected, no image, not failed) resolves to `yourCopy`: the view's own flicker
    /// threshold decides when that becomes the pending veil, and a cache-warm resolve must not flash anything.
    static func resolve(lensSelected: Bool, hasLensImage: Bool, hasFailed: Bool) -> LensPlatePresentation {
        guard lensSelected else { return .yourCopy }
        if hasLensImage { return .lens }
        if hasFailed { return .unavailable }
        return .yourCopy
    }
}
