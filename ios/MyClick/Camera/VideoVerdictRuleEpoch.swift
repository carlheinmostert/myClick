// MyClick/Camera/VideoVerdictRuleEpoch.swift
//
// A89 — WHICH VERDICT RULE A RENDER'S PIXELS WERE MADE UNDER, as a value that cannot be forgotten.
//
// The defect this exists for, proven on device: the A87 corroboration floor shipped, and every clip already
// developed on the Light Table went on showing pixels decided by the rule that preceded it. Carl's crossing
// clip did not re-encode. Nothing in the app noticed the rule had moved, because nothing recorded which rule
// any render was made under.
//
// THE EPOCH IS DERIVED, NEVER TYPED. Carl's call, 2026-08-14, choosing this over a hand-maintained constant:
// a constant somebody must remember to bump is a silent fallback wearing a comment. Tighten the floor, forget
// the bump, and the reconciler re-develops nothing while every stale clip keeps its old pixels and no error is
// raised anywhere — it looks exactly like working software. Deriving the epoch from the dials themselves means
// changing a dial IS bumping the epoch; there is no second step to forget.

import CryptoKit
import Foundation
import RecognitionKit

/// The identity of the verdict rule that a video RE-RENDER would apply today.
enum VideoVerdictRuleEpoch {

    /// ONLY THE RENDER-TIME DIALS ARE IN HERE, AND THE OMISSION IS THE LOAD-BEARING PART.
    ///
    /// A re-development does not re-analyse. It replays the SEALED Pass-1 timeline through the render
    /// (`timelineOverride`), so the only rules it can apply differently are the ones consumed at render time —
    /// `VideoTrack.shouldObscure` and the bridge it leans on. Those read exactly two numbers:
    ///
    ///   * `Matcher.videoClearCorroborationFloor` — the bare-channel bar an observation's own evidence must
    ///     clear to render clear.
    ///   * `VideoTrack.maxHeldMisses` — TWO JOBS, and naming only the first is what made a real defect look
    ///     safe. (1) THE A87 BRIDGE: how many frames of uncorroborated daylight between two genuine sightings
    ///     ride through clear (`isBridged`). (2) THE A67 TRAILING EDGE ON AN OBSCURE TRACK: `obscuringBox`'s
    ///     last line, `frameIndex - held.frameIndex <= Self.maxHeldMisses`, reached only under
    ///     `verdict == .obscure`, holding a stranger's last known box past their last sighting. Both are
    ///     render-time, so the epoch correctly moves when this number moves — see `VideoTrack.maxHeldMisses`
    ///     for the full statement of the two jobs.
    ///
    ///     THE CONSEQUENCE, STATED HERE BECAUSE THE EPOCH ALONE DOES NOT DELIVER IT: the reconciler's SELECTOR
    ///     — `VideoTrackTimeline.clearanceStats` — sees only job (1). It walks kept, non-editorial tracks and
    ///     observed frames, never an obscure track and never a gap frame. So a change that moves ONLY the
    ///     trailing edge mints a new epoch, the reconciler examines every clip, `clearanceStats` reports zero
    ///     and zero, and every one of them is re-stamped current while its stranger boxes still end under the
    ///     old bound. The epoch notices; the selector does not.
    ///
    /// `VideoTrackAnalyser.minPromotionMatches` is DELIBERATELY ABSENT even though it is unmistakably a verdict
    /// rule. It decides who a track IS, and that decision is sealed into the timeline at Pass 1. Replaying a
    /// sealed timeline cannot revisit it, so folding it in here would mint a new epoch on a change no re-render
    /// can act on — spending four minutes a clip to produce byte-identical pixels, on every clip, and teaching
    /// everyone that the reconciler cries wolf. A change to the promotion floor needs a fresh Pass 1, which is
    /// a different and much more expensive thing than this; if that is ever wanted it should arrive as its own
    /// item with its own cost stated, not smuggled in through a digest.
    static let inputs: [String] = [
        "corroborationFloor=\(Matcher.videoClearCorroborationFloor)",
        "maxHeldMisses=\(VideoTrack.maxHeldMisses)",
    ]

    /// The current epoch: a stable 16-hex-character digest of `inputs`.
    ///
    /// SHA-256, NOT `Hasher`. Swift's standard hashing is seeded per process, so `hashValue` gives a different
    /// number every launch — an epoch built on it would mismatch every stored stamp on every cold start and
    /// re-develop the entire Light Table, forever, at four minutes a clip. That failure would have looked like
    /// a performance bug rather than a wrong hash, which is exactly why it is worth naming here.
    ///
    /// A DIGEST RATHER THAN AN INTEGER COUNTER because it needs no custodian: two builds agree iff their dials
    /// agree, with nothing to increment and nothing to reconcile across branches. It is stored and compared as
    /// text so a record can be read and understood on sight.
    static var current: String { digest(of: inputs) }

    /// Exposed for the test that pins the derivation: a changed dial must produce a changed epoch.
    static func digest(of inputs: [String]) -> String {
        // JOINED ON A SEPARATOR THAT CANNOT OCCUR IN A COMPONENT, so no two different input lists can render to
        // the same string. The components are `name=value` pairs of numbers; a newline appears in neither.
        let canonical = inputs.joined(separator: "\n")
        let hash = SHA256.hash(data: Data(canonical.utf8))
        return hash.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
