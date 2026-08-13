import Foundation

/// THE QUIET-GAP WIND-DOWN DECISION, as a pure function (A73).
///
/// A Live Activity tile winds down `quietGapSeconds` after the last poke. That used to be expressed as an
/// in-process `Task.sleep` and NOTHING ELSE, which made the whole rule unobservable except by holding a real
/// phone for fifteen minutes — and made it wrong in the one case that matters. This type is the rule itself,
/// separated from the timer that carries it out, so the rule is checkable in milliseconds and the timer has
/// no policy left inside it.
///
/// THE CASE THAT MATTERS. The app being gone is the NORMAL end of a poke, not an edge case: the phone buzzes,
/// the user looks at the Lock Screen, the phone goes back in the pocket, and iOS suspends and then terminates
/// the app. Every in-process timer dies there. Before A73 the tile therefore had nothing left alive to retire
/// it, and the adopt-on-launch path made that worse rather than better — it armed a FRESH full gap for a tile
/// it had just found, so relaunching the app EXTENDED a stale tile instead of clearing it. `.endNow` is the
/// answer that path could not previously produce.
///
/// WHAT THIS DELIBERATELY DOES NOT CLAIM. Reconciling on launch needs a launch. There is no ActivityKit call
/// that retires a running Activity at a chosen future moment with the app dead — `staleDate` moves an Activity
/// to `.stale`, which is a distinct `ActivityState` from `.ended` and `.dismissed`, and
/// `ActivityUIDismissalPolicy.after(_:)` is a parameter of `end(_:dismissalPolicy:)`, so it only applies once
/// something has already called `end`. Marking the tile stale (which the manager now does, from the same
/// deadline this type reasons about) is the only lever that needs no app; actually retiring it needs either
/// this reconcile or a server-sent end push.
enum StreamQuietEndDecision: Equatable {
    /// This tile has already outlived its quiet gap — retire it now, without waiting again.
    case endNow
    /// Wait this long, then retire it. Never negative.
    case wait(TimeInterval)
}

enum StreamQuietEndPlan {

    /// Decide what to do about a tile whose stored deadline is `deadline`.
    ///
    /// `deadline == nil` means nothing durable was ever recorded for this Click — a tile started by
    /// push-to-start before the app had ever run, or one whose entry was pruned. There is no evidence it has
    /// outlived anything, so it gets a full fresh gap. Ending a tile we know nothing about would retire live
    /// tiles on a fresh install, which is a worse failure than one extra gap.
    ///
    /// A deadline exactly AT `now` counts as expired. The gap has run; a boundary that rounded the other way
    /// would hand back `.wait(0)` and reach the same end through a pointless extra hop.
    static func decide(deadline: Date?, now: Date, gap: TimeInterval) -> StreamQuietEndDecision {
        guard let deadline else { return .wait(max(0, gap)) }
        let remaining = deadline.timeIntervalSince(now)
        guard remaining > 0 else { return .endNow }
        // A stored deadline further out than a whole gap cannot have come from this app — a clock moved
        // backwards under us, or the file was hand-edited. Clamp rather than trust it, or a tile could be
        // pinned to the Lock Screen for as long as the bogus stamp says.
        return .wait(min(remaining, max(0, gap)))
    }

    /// A73 (repair) — DECIDE ON THE LATEST EVIDENCE, NOT ON ONE SOURCE.
    ///
    /// There are two records of when a tile last heard from its Click, and they can disagree. The FILE is what
    /// the last process wrote down; `inProcessDeadline` is what THIS run has armed since — and this run may
    /// have armed it because a poke just landed, which is the strongest evidence there is that the tile is
    /// alive. Reading the file alone could therefore retire a tile that is receiving photos right now.
    ///
    /// THAT WAS REACHABLE ON THE ORDINARY PATH. `handleStreamPoke` adopted running tiles BEFORE pushing the gap
    /// out, so on the first poke of a process the adopt ran against the PREVIOUS run's deadline. A tile the app
    /// had not touched for longer than a gap — while the server kept feeding it by push, which needs no app at
    /// all — was retired by the very poke that was about to update it. The arm now happens first, and this rule
    /// is what makes that an invariant rather than a line order somebody could move back.
    ///
    /// LATER WINS, and it is the only defensible combination: a deadline is a statement that the tile was alive
    /// at least until then, so two statements of that shape combine by taking the further one.
    static func decide(storedDeadline: Date?, inProcessDeadline: Date?,
                       now: Date, gap: TimeInterval) -> StreamQuietEndDecision {
        let latest = [storedDeadline, inProcessDeadline].compactMap { $0 }.max()
        return decide(deadline: latest, now: now, gap: gap)
    }
}
