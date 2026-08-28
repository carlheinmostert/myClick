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
    ///   * `VideoTrack.maxHeldMisses` — how many uncorroborated frames the fail-closed bridge spans.
    ///
    /// `VideoTrackAnalyser.minPromotionMatches` is DELIBERATELY ABSENT even though it is unmistakably a verdict
    /// rule. It decides who a track IS, and that decision is sealed into the timeline at Pass 1. (Since G11
    /// that decision is person-scoped — a keep needs `minPromotionMatches` qualifying matches of ONE person,
    /// the unique argmax, with ties promoting nobody — still decided at Pass 1, so still not an epoch input.)
    /// Replaying a
    /// sealed timeline cannot revisit it, so folding it in here would mint a new epoch on a change no re-render
    /// can act on — spending four minutes a clip to produce byte-identical pixels, on every clip, and teaching
    /// everyone that the reconciler cries wolf. A change to the promotion floor needs a fresh Pass 1, which is
    /// a different and much more expensive thing than this; if that is ever wanted it should arrive as its own
    /// item with its own cost stated, not smuggled in through a digest.
    ///
    /// `Matcher.identificationFloorPx` is ABSENT for exactly the same reason as `minPromotionMatches`. The
    /// identification floor is an ANALYSIS-time dial for video: Pass 1 refuses to score a sub-floor face and
    /// SEALS the refusal per observation (`VideoTrackObservation.belowSizeFloor`, ruling R6 — sealed, never
    /// re-derived), and render time reads only that sealed flag, never the dial. Replaying a sealed timeline
    /// cannot revisit which faces were scored, so folding the floor in here would mint a new epoch on a change
    /// no re-render can act on. A recalibrated floor reaches old clips only through a fresh Pass 1 — its own
    /// item, its own cost.
    ///
    /// THE SIX G12 BACKFILL DIALS ARE PRESENT, and their inclusion deliberately INVERTS the spirit of the
    /// G11 pin above — for these constants only. The continuity backfill is a RENDER-time rule: the index
    /// is computed from the sealed timeline at verdict-application time (`ContinuityBackfill`, consumed by
    /// `VideoTrack.shouldObscure` / `obscuringBox`), so a re-render of an already-sealed timeline DOES
    /// apply a changed dial — which is exactly what makes every already-developed clip, including 5ca5d508
    /// (the clip that motivated G12), re-develop under the rule via the A89 reconcile. The line stays
    /// where it always was: analysis dials out, render dials in; the reconcile tests pin both directions.
    static let inputs: [String] = [
        "corroborationFloor=\(Matcher.videoClearCorroborationFloor)",
        "maxHeldMisses=\(VideoTrack.maxHeldMisses)",
        "backfillMaxJumpFaceWidths=\(ContinuityBackfill.maxJumpFaceWidths)",
        "backfillMaxGapFrames=\(ContinuityBackfill.maxGapFrames)",
        "backfillRivalRadiusWidths=\(ContinuityBackfill.rivalRadiusWidths)",
        "backfillRivalWindowFrames=\(ContinuityBackfill.rivalWindowFrames)",
        // The >=2-observations rival rule is a render dial like the six headline constants — a changed
        // value changes which rivals can barrier a segment, so it must move the epoch with the rest.
        "backfillRivalMinObservations=\(ContinuityBackfill.rivalMinObservations)",
        "backfillEdgeRunCapFrames=\(ContinuityBackfill.edgeRunCapFrames)",
        "backfillMinAnchors=\(ContinuityBackfill.minAnchors)",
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
