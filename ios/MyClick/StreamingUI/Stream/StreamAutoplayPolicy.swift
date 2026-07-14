import Foundation
import CoreGraphics

// MARK: - StreamAutoplayPolicy — the rolling 2-slot grid-autoplay selection + eviction rule (pure)
//
// The Stream grid AUTOPLAYS its motion media (Live Photos + videos) muted, looping, IN PLACE — but each play is
// an E2EE decrypt + a decode stream, so an unbounded number of them is a decoder / battery / thermal bonfire.
// Carl's exact decision: at most TWO media cells ever play at once — the TWO MOST-VISIBLE. The other media
// cells stay static but still respond to a tap (tap plays THAT one in place). When the user taps a THIRD
// (a non-playing) cell, one of the two currently-playing pauses — the LEAST-VISIBLE of the two — so the count
// is never above two. Anything scrolled off-screen pauses.
//
// This is the single home for that decision — the SAME house pattern as `StreamBucketPosition` /
// `StreamGroupSpotlight` / `FocusBrowse`: pure value logic, no view, no player, no store, no clock, no
// protocol/EXIF seam, generic over the id type so it is unit-tested with plain `Int` / `UUID` ids and can
// never drift from the controller that drives the real `AVPlayer`s.
//
// THE HARD CAP IS THE DEVICE PROTECTION. `maxConcurrent` is what bounds the concurrent-decoder ceiling: the
// controller only ever attaches this many players, so the live decode count can never exceed it regardless of
// how many media cells are on screen. Fail-closed lives at the CALL SITE (the controller shows the static
// thumbnail when a slot can't get a decoded stream); this type only decides WHICH ids should hold the slots.
enum StreamAutoplayPolicy {

    /// The maximum number of media cells that may autoplay/loop at once (Carl's exact decision). The cap that
    /// protects the device's concurrent-decoder ceiling — never raise this without a device thermal retest.
    static let maxConcurrent = 2

    // MARK: A candidate

    /// One on-screen media-eligible cell, with its visibility score. `visibility` is the fraction of the cell
    /// on screen (0…1, higher = more visible); the controller measures it from the laid-out cell frame ∩ the
    /// viewport. Only media (Live / video) cells are candidates — a still photo is never passed in.
    struct Candidate<ID: Hashable>: Equatable {
        let id: ID
        let visibility: CGFloat
        init(id: ID, visibility: CGFloat) {
            self.id = id
            self.visibility = visibility
        }
    }

    // MARK: The transition (who starts, who pauses, the resolved set)

    /// The outcome of a resolve: the full set that SHOULD be playing (always ≤ `maxConcurrent`), plus the
    /// deltas the controller acts on — `start` (attach a player) and `pause` (tear a player down). Deltas are
    /// derived, but returning them keeps the controller trivial and the eviction unit-testable end to end.
    struct Transition<ID: Hashable>: Equatable {
        /// The ids that should be playing after this resolve — the authoritative slot assignment.
        let play: Set<ID>
        /// `play` minus the previously-playing set — newly starting (the controller attaches a player).
        let start: Set<ID>
        /// The previously-playing set minus `play` — newly pausing (the controller tears its player down).
        let pause: Set<ID>
    }

    // MARK: The pure decision

    /// Resolve which media cells should be playing.
    ///
    /// - Parameters:
    ///   - candidates: every ON-SCREEN media cell with its visibility (feed order preferred, used as the stable
    ///     tie-break so equal-visibility cells resolve deterministically). An off-screen cell is simply ABSENT,
    ///     which is how "pause anything scrolled off-screen" falls out — it can never be selected.
    ///   - currentlyPlaying: the ids playing right now, so the resolve PREFERS to retain them (a tap evicts the
    ///     least-visible current player, and an off-screen current player drops out because it isn't a candidate).
    ///   - forced: a cell the user just TAPPED to play in place. It MUST end up playing; to stay within the cap
    ///     the least-visible OTHER current player is evicted. `nil` for a plain autoplay refresh. A `forced` id
    ///     that isn't on screen is ignored (you can't play a cell you can't see) — fail-closed.
    /// - Returns: the set that should be playing, always `≤ maxConcurrent`, with `forced` ∈ result when it is a
    ///   valid on-screen candidate.
    static func resolve<ID: Hashable>(candidates: [Candidate<ID>],
                                      currentlyPlaying: Set<ID> = [],
                                      forced: ID? = nil) -> Set<ID> {
        guard maxConcurrent > 0, !candidates.isEmpty else { return [] }

        // Most-visible first; ties keep the caller's (feed) order via the enumerated offset — a fully
        // deterministic ranking so the same inputs always resolve to the same slots (no flip-flop on a redraw).
        let ranked = candidates.enumerated()
            .sorted { a, b in
                if a.element.visibility != b.element.visibility { return a.element.visibility > b.element.visibility }
                return a.offset < b.offset
            }
            .map(\.element.id)

        // FORCED (a tap): the tapped cell is pinned. Keep it plus the most-visible OTHER CURRENT players to
        // fill the remaining slots — which evicts the LEAST-visible current player when the cap is already full.
        if let forced, candidates.contains(where: { $0.id == forced }) {
            var result: Set<ID> = [forced]
            // Retain current players by visibility (most-visible first) into the remaining slots.
            let retainable = ranked.filter { $0 != forced && currentlyPlaying.contains($0) }
            for id in retainable.prefix(max(0, maxConcurrent - 1)) { result.insert(id) }
            // If a tap left a slot idle (fewer current players than the cap), fill it with the most-visible
            // remaining cell so the autoplay invariant "the cap's worth of most-visible cells play" holds.
            if result.count < maxConcurrent {
                for id in ranked where !result.contains(id) {
                    result.insert(id)
                    if result.count == maxConcurrent { break }
                }
            }
            return result
        }

        // AUTOPLAY refresh: simply the `maxConcurrent` most-visible cells.
        return Set(ranked.prefix(maxConcurrent))
    }

    /// Resolve + diff against the current set in one call — the shape the controller consumes.
    static func transition<ID: Hashable>(candidates: [Candidate<ID>],
                                         currentlyPlaying: Set<ID> = [],
                                         forced: ID? = nil) -> Transition<ID> {
        let play = resolve(candidates: candidates, currentlyPlaying: currentlyPlaying, forced: forced)
        return Transition(play: play,
                          start: play.subtracting(currentlyPlaying),
                          pause: currentlyPlaying.subtracting(play))
    }
}
