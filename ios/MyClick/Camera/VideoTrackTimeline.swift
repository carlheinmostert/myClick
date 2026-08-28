import CoreGraphics
import Foundation
import RecognitionKit

/// One keep-or-obscure verdict for a person-track across a clip (PROTOCOL §8.15).
/// A track is kept clear ONLY when confidently recognised; anything short of that is obscured.
/// Since the 2026-08-12 amendment the verdict decides WHO a track is, not which frames render clear —
/// clearance is per-observation (see `VideoTrack.shouldObscure`).
enum VideoTrackVerdict: String, Codable, Equatable, Sendable {
    case keep
    case obscure
}

/// One detection of a track in a single frame — the compact Pass-1 observation (no pixels).
/// The sealed record is APPEND-ONLY TRUTH (A88): `finalize` no longer rewrites any observation, so
/// `similarity` is always the score Pass 1 actually computed on that frame and `associationAmbiguous`
/// is always the flag association actually raised. The A87 corroboration floor reads `corroboration`
/// at render time (falling back to `similarity` on a legacy record); a rewritten record would defeat
/// it, which is why the rewrite had to go.
struct VideoTrackObservation: Codable, Equatable, Sendable {
    let frameIndex: Int
    let rect: CGRect
    let isMatch: Bool
    /// The matcher's REPORTED similarity, sealed verbatim. For a match this is the winner's qualifying
    /// score; for a NON-match it is the roster-wide bar-ignoring best — telemetry, and deliberately NOT
    /// what the corroboration floor reads on a new seal: it mixes in occluded/corrected cosines (whose
    /// stranger ceilings sit above the floor) and every roster person (a max that grows with roster
    /// size). See `corroboration`.
    let similarity: Double
    let personID: UUID?
    let personName: String?
    /// True when Pass-1 association could not be sure which track this detection continued (crossing /
    /// near-tie IoU). Those frames render obscured whatever the track's verdict says. Before A88 a kept
    /// track's ambiguous observations were rewritten to matches at `finalize`; they are now sealed as
    /// recorded, so the flag survives into the timeline and keeps its frame covered.
    let associationAmbiguous: Bool
    /// A87 — THE CORROBORATION SCORE (PROTOCOL §8.15 rule 1): this observation's best cosine among the
    /// BARE-channel captures of the person the TRACK was promoted to — person-scoped and channel-scoped,
    /// the only score the floor's bench calibration (the bare-channel stranger ceiling) actually bounds.
    /// Written exactly once, at seal time, on promoted tracks (`VideoTrackAnalyser.finalize` — a separate
    /// evidence field, not a rewrite; rule 3). `-1` = evidence was supplied but the promoted person has
    /// no bare capture (fail-closed sub-floor). `nil` = no per-person evidence exists: obscure-track
    /// observations (nothing to corroborate), and every observation of a timeline sealed before this
    /// field existed — on those the floor falls back to `similarity`, the legacy channel whose
    /// contamination is a stated residual (see `VideoTrack.shouldObscure`). OPTIONAL so legacy sidecars
    /// decode cleanly, same pattern as `VideoTrack.editorialReveal`.
    var corroboration: Double? = nil
    /// G10 — SEALED at analysis time when this observation's detected box was narrower than the
    /// identification floor (`Matcher.identificationFloorPx`), so Pass 1 never scored it: no embed, no
    /// match, no bare-channel evidence. `true` is written only when the engine flagged the frame; `nil`
    /// covers both "at/above the floor" and "sealed before the floor existed" — read sites ask only
    /// `== true`, so a legacy record renders exactly as before. SEALED, NEVER RE-DERIVED (ruling R6): a
    /// later recalibration of the floor must not re-describe an old render, so render time reads this
    /// flag and never the live dial. OPTIONAL so legacy sidecars decode cleanly — the `corroboration`
    /// pattern above.
    var belowSizeFloor: Bool? = nil
}

/// One person-track across the whole clip: observations + the final whole-clip verdict.
struct VideoTrack: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var observations: [VideoTrackObservation]
    /// Set when `verdict == .keep` — the roster person the track matched. Nil when obscured.
    var personID: UUID?
    var personName: String?
    var verdict: VideoTrackVerdict
    /// Show-anyway = A (#669): editorial whole-clip reveal for develop-to-Photos (stills parity). Clears
    /// the track in the re-render WITHOUT minting / asserting a roster identity. Stream publish re-obscures
    /// editorial reveals (Layer-2 consent hard). OPTIONAL (`nil` = false) so pre-#669 timelines decode cleanly.
    var editorialReveal: Bool? = nil

    /// Frame indices where this track was present.
    var frameIndices: Set<Int> { Set(observations.map(\.frameIndex)) }

    /// G10 — TRACK-LEVEL sub-floor, THE ONE DERIVATION for the whole-person question the face menus ask:
    /// true when NO observation of this track was at/above the identification floor — the person was never
    /// once close enough to score, so no surface may offer to identify them and the menu says why ("Too far
    /// away to recognise"). One scoreable observation anywhere in the span makes this false: such a track
    /// carries real evidence and its verdict speaks for it. Reads only the SEALED per-observation flags
    /// (ruling R6 — never the live dial), so a legacy timeline (all flags nil) reads false and words its
    /// menus exactly as before. Both `faces(onFrame:)` and `StripFaceMenuState.wholeTrackTarget` read THIS,
    /// so the poster entry and the no-poster mint cannot drift on it. (A track with zero observations reads
    /// vacuously true; the analyser cannot produce one — every construction site appends an observation
    /// immediately.)
    var belowSizeFloor: Bool { !observations.contains { $0.belowSizeFloor != true } }

    /// The verdict for a frame this track was OBSERVED on. Fail-closed rule (PROTOCOL §8.15, amended
    /// 2026-08-12): an obscure track blurs every frame; a keep track clears a frame ONLY when that frame's
    /// own observation earns it — not association-ambiguous, AND carrying its own evidence for the promoted
    /// person (`carriesOwnEvidence`, or riding a bounded bridge across a short dip — see `isBridged`).
    ///
    /// A87 — EVIDENCE-LOCAL CLEARANCE, AND WHY IT LIVES HERE AND NOT IN THE ANALYSER. A track can hold two
    /// people across an occlusion handoff (device-proven, clip 2a7c955e: one person's track went dark 39
    /// frames behind another, survived on the expiry hold, and re-acquired the OTHER person on the far
    /// side), so the whole-track keep verdict alone shipped ~272 frames of an unconsented face clear. The
    /// crossing-ambiguity rule cannot see this class — in an occlusion handoff one face simply disappears
    /// behind the other, so there is never a competing pair of detections to flag. The verdict continues to
    /// decide WHO the track is; each observation must now show its own evidence to render clear. Enforced
    /// in this verdict-APPLICATION layer at render time, not in the analysis pass, so every already-sealed
    /// timeline gets it on any re-render without re-analysis.
    ///
    /// EDITORIAL REVEAL BYPASSES THE FLOOR BY DESIGN. Show-anyway is the user's explicit whole-track call,
    /// asserts no identity (`applyingEditorialReveal` clears `personID`), and Stream publish re-obscures it
    /// regardless — so there is no identity claim for the floor to corroborate.
    ///
    /// KNOWN RESIDUALS — LEGACY RECORDS, TWO WAYS, BOTH BOUNDED BY THE LIGHT-TABLE DWELL. (1) REWRITTEN
    /// RECORDS: timelines sealed BEFORE A88 removed the backtrack rewrite may carry observations rewritten
    /// to `isMatch: true` with the track's best similarity; the floor reads falsified scores and cannot
    /// un-falsify them (the field clip that motivated this had no rewrites, atBest=1). (2) THE CONTAMINATED
    /// SCORE CHANNEL: timelines sealed before the `corroboration` field existed carry only the REPORTED
    /// similarity, which for a non-matching observation is the roster-wide bar-ignoring best — a stranger
    /// can sit above the floor on it via an occluded/corrected template (those bars are above the floor
    /// precisely because strangers false-accept against them) or via resemblance to ANY person of a large
    /// roster. On such records the floor falls back to that similarity and reads through the contamination;
    /// the embeddings are long zeroed, so per-person evidence cannot be reconstructed. Detecting either
    /// class of legacy record heuristically is a PROPOSAL, deliberately not implemented.
    ///
    /// NOT THE BLUR SEAM, AND DELIBERATELY SO (A67). `false` here means EITHER "observed and cleared" OR
    /// "this track has no observation on that frame", and those two are not the same fact — the second is
    /// the detector failing to decide, which must fail CLOSED. This method cannot express that difference
    /// because it has no box to hand back. `obscuringBox(onFrame:)` is the authority on what Pass 2 blurs;
    /// everything that renders pixels goes through it. This stays a per-observation predicate because that
    /// is all its callers (`faces(onFrame:)`, the poster's field rules) ever ask it about — they have
    /// already established there IS an observation before they call.
    /// `backfill` is REQUIRED, with no default, on purpose: the G12 continuity index is computed per
    /// TIMELINE (`VideoTrackTimeline.continuityBackfill()` — the rival barrier reads OTHER tracks' rects,
    /// which a lone track cannot see), and a defaulted "none" here would silently blur at a marker call
    /// site while the render clears, breaking the marker-follows-blur law. Every caller must therefore
    /// hold the timeline's index and thread it in — the compiler finds every call site.
    func shouldObscure(onFrame frameIndex: Int, backfill: ContinuityBackfill) -> Bool {
        guard let obs = observations.first(where: { $0.frameIndex == frameIndex }) else { return false }
        if editorialReveal == true { return obs.associationAmbiguous }
        // G12 — CONTINUITY-GATED BACKFILL, ahead of the sub-floor arm BY RULING (Carl, 2026-08-28): on a
        // promoted track, an observation inside a geometrically clean, anchored continuity segment renders
        // CLEAR even when it carries no per-frame evidence — including a sealed sub-floor frame, which is
        // the entire point: the identified person's far frames open up ("identified at frame 600" becomes
        // "clear from frame 26" on the device clip that motivated it, 5ca5d508). Only the editorial arm
        // stays ahead of it (a reveal asserts no identity, so there is nothing to backfill). The index is
        // computed only over kept, promoted, non-editorial tracks (gate 0) and never contains an ambiguous
        // observation, so the verdict-obscure and ambiguity arms below are unreachable for a backfilled
        // frame by construction, not by ordering luck. See `ContinuityBackfill` for the segment rules.
        if backfill.clears(track: id, frame: frameIndex) { return false }
        // G10 — THE IDENTIFICATION FLOOR, ahead of every evidence arm (rulings R2+R3): a frame Pass 1
        // refused to score carries no identity evidence at all, so no verdict, corroboration score, or
        // bridge may render it clear — a bridge carries a dip between two genuine sightings, and a
        // sub-floor frame is not a dip, it is a frame with no evidence by construction. Sub-floor frames
        // still cannot ANCHOR a backfill segment (`rendersClearOnOwnEvidence` refuses them); under G12
        // they can only be beneficiaries of anchors around them. Reads the SEALED per-observation flag,
        // never the live dial (ruling R6).
        if obs.belowSizeFloor == true { return true }
        if verdict == .obscure { return true }
        if obs.associationAmbiguous { return true }
        // A87 — the corroboration floor: a kept track's observation renders clear only on its own evidence.
        return !(carriesOwnEvidence(obs) || isBridged(obs))
    }

    /// Does this observation carry its OWN evidence to render clear on a kept track — evidence FOR THE
    /// PERSON THIS TRACK WAS PROMOTED TO (PROTOCOL §8.15 rule 1)? Exactly one of, in order:
    ///
    ///   1. IT IS ITSELF A QUALIFYING MATCH OF THE PROMOTED PERSON — a capture of that person cleared its
    ///      own class bar on this very frame. The strongest evidence there is; this arm is what keeps a
    ///      genuine sunglasses/corrected-tier match clear even though such a person may have no
    ///      bare-channel score to offer the floor. A match of a DIFFERENT roster person is deliberately
    ///      NOT evidence here — it contradicts the identity this track's verdict asserts.
    ///   2. ITS SEALED CORROBORATION SCORE MEETS THE FLOOR — the bare-channel cosine against the promoted
    ///      person (`VideoTrackObservation.corroboration`), against the bench-measured bare-channel
    ///      stranger ceiling (`Matcher.videoClearCorroborationFloor`, 0.32 from bench run #104 — see that
    ///      constant for the calibration discipline and for why no other channel may be read against it).
    ///      The crossing clip's handoff frames (boxes still overlapping, moderate scores, no match) are
    ///      exactly the frames this keeps clear at the boundary. A sealed `-1` (promoted person has no
    ///      bare capture) fails the floor, so such a person clears only through arm 1 — fail-closed.
    ///   3. LEGACY FALLBACK — a record sealed before the corroboration field existed (`nil`) is read by
    ///      its REPORTED similarity, the only score it carries. That channel is contaminated (roster-wide,
    ///      bar-ignoring); the residual is stated on `shouldObscure` and accepted as dwell-bounded, not
    ///      silently: re-deriving per-person evidence is impossible, the embeddings are zeroed.
    func carriesOwnEvidence(_ obs: VideoTrackObservation) -> Bool {
        if obs.isMatch, let matched = obs.personID, matched == personID { return true }
        if let corroboration = obs.corroboration {
            return corroboration >= Matcher.videoClearCorroborationFloor
        }
        return obs.similarity >= Matcher.videoClearCorroborationFloor
    }

    /// `carriesOwnEvidence` plus the ambiguity gate — the ONE predicate for "this observation renders
    /// clear standing alone", shared by the bridge's flanker test and the interior gap hold so the three
    /// sites cannot drift on what counts as evidence. The G10 sealed sub-floor flag joins the ambiguity
    /// gate here so this predicate cannot disagree with `shouldObscure`: a frame Pass 1 refused to score
    /// renders obscured, so it can neither flank a dip nor vouch for a gap beside it. (An analyser-sealed
    /// sub-floor observation also fails `carriesOwnEvidence` by construction — similarity 0, no
    /// corroboration — the flag makes the rule explicit rather than incidental.)
    /// `fileprivate` (was private) because `ContinuityBackfill.compute` — same file — reads it as the G12
    /// ANCHOR predicate: an anchor is exactly an observation that renders clear standing alone, so the
    /// backfill's anchors, the bridge's flankers, and the gap hold's neighbours are all the ONE predicate
    /// and cannot drift. A bridged or backfilled observation renders clear but fails this, so it can never
    /// anchor — clearance flows FROM evidence, never from other flowed clearance.
    fileprivate func rendersClearOnOwnEvidence(_ obs: VideoTrackObservation) -> Bool {
        !obs.associationAmbiguous && obs.belowSizeFloor != true && carriesOwnEvidence(obs)
    }

    /// G12 — is `obs` an observation the backfill index CLEARS that would otherwise have no clearance of
    /// its own: non-ambiguous, evidence-less, and inside a cleared segment? The ONE definition of "a
    /// backfilled observation" — `clearanceStats` counts it, the identity-progression report prints it,
    /// and the dev similarity chip swaps its noise cosine for `bf` off it — so the three cannot disagree
    /// about which frames the mechanism carried. (An anchor sits in the cleared set too, but clears on its
    /// own evidence and is deliberately NOT a beneficiary.)
    func isBackfillBeneficiary(_ obs: VideoTrackObservation, backfill: ContinuityBackfill) -> Bool {
        !obs.associationAmbiguous && !carriesOwnEvidence(obs)
            && backfill.clears(track: id, frame: obs.frameIndex)
    }

    /// A87 — THE FAIL-CLOSED BRIDGE: an observation with no evidence of its own stays clear only when two
    /// observations that render clear on their OWN evidence (`rendersClearOnOwnEvidence`) sit close around
    /// it — at most `maxHeldMisses` (2) frames of uncorroborated daylight between the two flankers, the
    /// same bound the render timeline uses to coast a box past its last sighting.
    ///
    /// WHY FLANKERS MUST BE GENUINE. A bridged observation renders clear but is NOT itself evidence, so it
    /// can never flank another dip — otherwise alternating evidence-less patterns would chain bridges into
    /// a corridor and the floor would be self-defeating. The bound is on the daylight BETWEEN the flankers,
    /// not per side: a 1–2 frame dip (a blink, a motion-blurred head turn) rides through; a 3-frame dip
    /// blurs whole, including its middle frame, because no pair of genuine sightings sits close enough
    /// around any of its frames.
    private func isBridged(_ obs: VideoTrackObservation) -> Bool {
        guard let left = observations.last(where: {
            $0.frameIndex < obs.frameIndex && rendersClearOnOwnEvidence($0)
        }), let right = observations.first(where: {
            $0.frameIndex > obs.frameIndex && rendersClearOnOwnEvidence($0)
        }) else { return false }
        return right.frameIndex - left.frameIndex - 1 <= Self.maxHeldMisses
    }

    /// How many un-observed frames this track's last known box is held across AFTER its last sighting (A67).
    ///
    /// The same flicker tolerance `FaceStabilizer.maxMisses` uses on the live preview, and the same value
    /// (2), arrived at independently for the same reason: a one- or two-frame detector drop is the common
    /// failure, and at 30 fps two frames is ~67 ms, over which a face does not travel far enough to leave
    /// its own box. The stabiliser itself is NOT reused — that file is live-preview-only and stateful; the
    /// render lane needs a pure function of a sealed timeline. Only the idea is shared.
    ///
    /// IT NOW GOVERNS THE TRAILING EDGE ONLY, and that is deliberate. A gap INSIDE a track's span is held
    /// however long it is (see `obscuringBox`); this bounds only the frames past the last sighting, where
    /// there is no evidence the person is still in shot at all. Leaving it at 2 there is what keeps the
    /// fail-closed synthetic whole-frame track — one observation, no span — from covering the whole picture
    /// for a second and a half over a single detector hiccup, and what keeps the trailing edge exactly as it
    /// has always behaved.
    ///
    /// THE SAME 2 ALSO BOUNDS THE A87 BRIDGE (see `isBridged`): at most this many frames of uncorroborated
    /// daylight between two genuine sightings can ride through clear. One tolerance for "how far the
    /// pipeline may coast on a recent sighting", used in both directions, so the two cannot drift apart.
    static let maxHeldMisses = 2

    /// The box this track contributes to the obscure set on `frameIndex`, or nil when it contributes none.
    /// THE ONE AUTHORITY ON WHAT GETS BLURRED — both `blurBoxes` overloads are defined in terms of it, so
    /// the render movie and the Live Photo poster can never disagree about which boxes exist.
    ///
    /// A67 — FAIL-CLOSED ON A MISSED FRAME. On a frame this track WAS observed on, the verdict decides, as
    /// before. On a frame it was NOT, the pipeline did not decide anything: the detector simply did not
    /// find this face this time. That used to yield no box and therefore no blur, so a frame the detector
    /// missed shipped the face in the clear — the exact inversion of "if it cannot decide, it obscures".
    ///
    /// TWO KINDS OF MISSED FRAME, AND THEY ARE NOT THE SAME FACT.
    ///
    ///   * INSIDE THE SPAN — a frame with observations both before AND after it. The person is demonstrably
    ///     in shot: the detector found them earlier and finds them again later, so the only thing that
    ///     happened here is that it lost them for a moment. The box is held for the WHOLE gap, however long,
    ///     which is what PROTOCOL §8.15 asks for — "stays obscured for the entire span it is present".
    ///     Carl's own footage had a 19-frame gap against a bound of 2, so about a fifth of a clip shipped a
    ///     person the system HAD found, in the clear.
    ///   * PAST THE LAST SIGHTING — nothing says they are still there. Bounded at `maxHeldMisses`, unchanged.
    ///
    /// "HOWEVER LONG" IS BOUNDED BY THE ANALYSER, NOT BY THIS FUNCTION, and the two only work together.
    /// `VideoTrackAnalyser.trackExpiryFrames` closes a track the detector has not seen for a while, so a
    /// person seen at frame 0 and again at frame 900 is no longer ONE track with an 899-frame hole — it is
    /// two tracks, and neither has an interior gap longer than the horizon. Without the expiry this hold
    /// would blur a stale box across those 899 frames.
    ///
    /// STRICTLY MORE OBSCURED, NEVER LESS. Holds only ever ADD a box where there was none: an observed
    /// frame takes the `shouldObscure` path, the A67 hold covers an obscure track's gaps, and the A87 hold
    /// covers a KEPT track's uncorroborated gaps — a gap between two corroborated sightings of a recognised
    /// person stays clear, and an editorial reveal never holds. No face that ships clear under the floor is
    /// newly covered by a hold, and no face that was covered is newly shown. A hold does not resize,
    /// reshape or grow the box — the held rect is the previous rect verbatim.
    /// `backfill` is REQUIRED with no default for the same reason as `shouldObscure`'s — the two sites
    /// move together, or a marker would blur where the render clears.
    func obscuringBox(onFrame frameIndex: Int, backfill: ContinuityBackfill) -> CGRect? {
        if let obs = observations.first(where: { $0.frameIndex == frameIndex }) {
            return shouldObscure(onFrame: frameIndex, backfill: backfill) ? obs.rect : nil
        }
        // A87 — AN UNCORROBORATED INTERIOR GAP ON A KEPT TRACK HOLDS OBSCURED. The A67 hold below covers
        // obscure tracks; this extends the same interior hold to the stretches of a kept track whose
        // clearance the floor has withdrawn. A gap frame is the detector deciding nothing, so it can only
        // be cleared by its neighbours: it stays clear ONLY when the nearest observation on each side
        // renders clear STANDING — on its own evidence, or (G12) cleared by the backfill index, so a gap
        // inside a backfilled segment does not flicker blur between two frames the segment ships clear.
        // A gap with even one held side holds the previous box obscured, and a gap is NEVER bridged
        // clear: a bridged neighbour renders clear but is neither evidence nor a segment's clearance, so
        // it cannot vouch for a frame that has none of its own. The recognised-person blink (a gap
        // between two corroborated sightings) renders exactly as before: clear, no box.
        if verdict == .keep, editorialReveal != true {
            guard let held = observations.last(where: { $0.frameIndex < frameIndex }),
                  let next = observations.first(where: { $0.frameIndex > frameIndex })
            else { return nil }   // outside the span: no evidence anyone is there, unchanged for keep tracks
            // The SAME predicates the floor, the bridge's flankers, and the backfill clear use — one
            // definition of evidence, one definition of a segment's clearance (G12: both sites together).
            func standsClear(_ obs: VideoTrackObservation) -> Bool {
                rendersClearOnOwnEvidence(obs) || backfill.clears(track: id, frame: obs.frameIndex)
            }
            return standsClear(held) && standsClear(next) ? nil : held.rect
        }
        // No observation on this frame. The A67 hold below is for a track that is obscured for the whole
        // clip — a keep track's gaps are handled above, where the neighbours' own evidence decides.
        guard verdict == .obscure, editorialReveal != true else { return nil }
        // `last(where:)` searches from the end, so the usual case (a gap right after the track's most
        // recent observation) resolves immediately. Observations are appended in ascending frame order by
        // `VideoTrackAnalyser`, and every transform applied to them since is order-preserving.
        guard let held = observations.last(where: { $0.frameIndex < frameIndex }) else { return nil }
        // INSIDE THE SPAN — observations both sides, so the person was there and the detector blinked.
        // `observations.last` is the highest frame index for the same ascending-order reason.
        if let lastSeen = observations.last?.frameIndex, frameIndex < lastSeen { return held.rect }
        // PAST THE LAST SIGHTING — the trailing bound, exactly as before.
        return frameIndex - held.frameIndex <= Self.maxHeldMisses ? held.rect : nil
    }
}

/// G12 — CONTINUITY-GATED BACKFILL (Carl-approved, 2026-08-28). On a PROMOTED track, clearance flows from
/// the frames that carry evidence (ANCHORS) to the evidence-less observations around them wherever the
/// track is geometrically clean; blur holds around risk. This is what turns "identified at frame 600" into
/// "clear from frame 26" on the device clip that motivated it (5ca5d508: one continuous 661-observation
/// track, 96% of it blurred by the per-frame corroboration floor alone).
///
/// RENDER-TIME, PER-TIMELINE PRECOMPUTED INDEX — NOT SEALED AT FINALIZE, deliberately. Every input is
/// already sealed (all tracks' rects, ambiguity flags, corroboration), and the A89 epoch/reconcile
/// machinery re-develops already-developed clips only for RENDER-time rule changes — sealing this at
/// finalize would make the rule invisible to every existing clip, including 5ca5d508 itself. The index is
/// computed once per timeline (`VideoTrackTimeline.continuityBackfill()`, memoised) and threaded into
/// `VideoTrack.shouldObscure` / `obscuringBox` as a REQUIRED parameter.
///
/// THE PREDICATE. Gate 0, per track: `verdict == .keep && personID != nil && editorialReveal != true`.
/// Unpromoted tracks and editorial reveals get NOTHING from backfill — the walker's junk scraps must
/// enable nothing. A qualifying track's observations are cut into continuity SEGMENTS at BARRIERS
/// (ambiguity / jump / gap / rival — see `barrier(between:and:...)`); within a segment holding at least
/// `minAnchors` anchors (`VideoTrack.rendersClearOnOwnEvidence` — the single shared evidence predicate,
/// which already refuses sealed sub-floor observations per G10, so they can never anchor, and refuses
/// bridged clearance, which is not evidence), every non-ambiguous observation is cleared, capped at
/// `edgeRunCapFrames` past the segment's first and last anchor. The ambiguous observation itself belongs
/// to no segment and always blurs, unchanged.
struct ContinuityBackfill: Equatable, Sendable {

    // MARK: - The six dials (all six are VideoVerdictRuleEpoch inputs — render-time dials)

    /// J — the JUMP barrier: a barrier falls between consecutive observations whose centre-to-centre move
    /// exceeds this many face-widths, on EXACTLY the arithmetic of
    /// `VideoIdentityProgressionReport.maxCentroidJump` (`centroidJumpFaceWidths` below is the one shared
    /// implementation, so the diag and the rule cannot disagree). Measured bracket: a face at 30 fps moves
    /// a small fraction of its own width per step; the report's "probably two people" reading line sits at
    /// 1.5. 0.75 is half that — continuity demands more than mere same-track membership.
    static let maxJumpFaceWidths: Double = 0.75

    /// G — the GAP barrier: a barrier falls between consecutive observations with more than this many
    /// unobserved frames between them. Measured bracket: the real single-person interior gap on Carl's own
    /// footage is 19 frames; the device-proven swap occlusion (clip 2a7c955e) went dark 39 frames — 20
    /// sits between them, and well under `VideoTrackAnalyser.trackExpiryFrames` (45), so a swap-length
    /// occlusion that survives on the expiry hold still cannot carry clearance across.
    static let maxGapFrames: Int = 20

    /// X — the RIVAL radius, in THIS track's face-widths: a barrier falls between consecutive observations
    /// when, anywhere in the surrounding window, another track with at least `rivalMinObservations`
    /// observations has a rect centre within this many subject-widths of this track's centre. Probe-verified
    /// bracket (5ca5d508): Lauren's closest pass to Carl is 1.51w for 23 frames — 1.25 clears it with
    /// margin — while the true swap-capture radius is ~1.08w. Computed from the SEALED rects: the ambiguity
    /// flag alone provably cannot see occlusion handoffs (the A87 header on `shouldObscure` and
    /// `VideoAssociationProbe`'s contested-detections doc both say so — one face simply disappears behind
    /// the other, so association never sees a competing pair).
    static let rivalRadiusWidths: Double = 1.25

    /// W — the RIVAL window, frames each side of the pair a rival is searched in.
    static let rivalWindowFrames: Int = 15

    /// A rival must carry at least this many observations. Probe-verified: the walker's single-observation
    /// scraps sit as close as 0.55w to Carl's track; a one-frame detection cannot be a person who could
    /// absorb a track, so it must not barrier one.
    static let rivalMinObservations: Int = 2

    /// E — the EDGE-RUN CAP: past a segment's FIRST and LAST anchor, backfill extends at most this many
    /// frames (inclusive). Probe-verified bracket: Carl's pre-anchor head run on 5ca5d508 is ~0–1
    /// observations; the historical defect clip 2a7c955e's post-anchor tail is 221 frames — 60 separates
    /// them decisively, independently of the gap barrier (the two guards are pinned independently in
    /// `VideoClearCorroborationFloorTests`).
    static let edgeRunCapFrames: Int = 60

    /// A — a segment backfills only when it holds at least this many ANCHORS.
    static let minAnchors: Int = 2

    // MARK: - The index

    /// trackID -> the frame indices of that track's observations inside cleared segments (anchors
    /// included — they clear on their own evidence anyway; `VideoTrack.isBackfillBeneficiary` is the
    /// "would otherwise have blurred" reading).
    var clearedFrames: [UUID: Set<Int>] = [:]
    /// Continuity segments per qualifying track (0 entries for tracks gate 0 excludes) — the report's
    /// per-track `segs=` column reads this.
    var segmentsByTrack: [UUID: Int] = [:]
    /// Segments below `minAnchors` — nothing in them backfills.
    var anchorlessSegments = 0
    /// Per-barrier hold counts: why blur held. `ambiguityHolds` counts ambiguous observations on
    /// qualifying tracks (each cuts the run and always blurs); the three barrier counters count
    /// consecutive-pair cuts, attributed to the FIRST rule that fired in the documented order
    /// (jump, gap, rival — cheap and geometric before expensive); `edgeCapHeldObservations` counts
    /// observations inside a qualifying segment the edge cap refused.
    var ambiguityHolds = 0
    var jumpBarriers = 0
    var gapBarriers = 0
    var rivalBarriers = 0
    var edgeCapHeldObservations = 0

    /// Total segments across qualifying tracks.
    var segments: Int { segmentsByTrack.values.reduce(0, +) }

    /// Does the index clear this track's observation on this frame?
    func clears(track: UUID, frame: Int) -> Bool {
        clearedFrames[track]?.contains(frame) ?? false
    }

    // MARK: - The shared jump arithmetic

    /// The centre-to-centre move between two observations in FACE WIDTHS — the raw centre distance over
    /// the mean of the two boxes' widths. THE ONE IMPLEMENTATION, shared by the G12 jump barrier and
    /// `VideoIdentityProgressionReport.maxCentroidJump` (the report delegates here — dependency pointing
    /// from the dev reader to the core, never the reverse), so the diag's `maxJump` and the rule that cuts
    /// segments cannot disagree about how a jump is measured. Nil when the mean width is zero (a
    /// degenerate box, which the analyser cannot produce): "not measurable", not "did not move".
    static func centroidJumpFaceWidths(_ a: VideoTrackObservation,
                                       _ b: VideoTrackObservation) -> Double? {
        let meanWidth = (Double(a.rect.width) + Double(b.rect.width)) / 2
        guard meanWidth > 0 else { return nil }
        let dx = Double(b.rect.midX) - Double(a.rect.midX)
        let dy = Double(b.rect.midY) - Double(a.rect.midY)
        return (dx * dx + dy * dy).squareRoot() / meanWidth
    }

    // MARK: - Computation

    private enum BarrierKind { case jump, gap, rival }

    /// Build the index for one sealed timeline. Pure; called through the memo below.
    static func compute(for timeline: VideoTrackTimeline) -> ContinuityBackfill {
        var index = ContinuityBackfill()
        // RIVAL CANDIDATES: frame -> rect for EVERY track with >= rivalMinObservations observations,
        // whatever its verdict — an obscured stranger is exactly the person who could absorb a track.
        var rivalRects: [UUID: [Int: CGRect]] = [:]
        for track in timeline.tracks where track.observations.count >= Self.rivalMinObservations {
            var map: [Int: CGRect] = [:]
            for obs in track.observations { map[obs.frameIndex] = obs.rect }
            rivalRects[track.id] = map
        }

        for track in timeline.tracks {
            // GATE 0 — only a promoted, non-editorial keep track receives anything. The walker's junk
            // scraps (unpromoted), and every editorial reveal (asserts no identity), enable nothing.
            guard track.verdict == .keep, track.personID != nil, track.editorialReveal != true
            else { continue }

            var ownRects: [Int: CGRect] = [:]
            for obs in track.observations { ownRects[obs.frameIndex] = obs.rect }

            var segment: [VideoTrackObservation] = []
            var segmentCount = 0
            func closeSegment() {
                defer { segment = [] }
                guard !segment.isEmpty else { return }
                segmentCount += 1
                let anchorFrames = segment.filter { track.rendersClearOnOwnEvidence($0) }
                    .map(\.frameIndex)
                guard anchorFrames.count >= Self.minAnchors,
                      let firstAnchor = anchorFrames.min(),
                      let lastAnchor = anchorFrames.max() else {
                    index.anchorlessSegments += 1
                    return
                }
                var cleared = index.clearedFrames[track.id, default: []]
                for obs in segment {
                    if obs.frameIndex >= firstAnchor - Self.edgeRunCapFrames,
                       obs.frameIndex <= lastAnchor + Self.edgeRunCapFrames {
                        cleared.insert(obs.frameIndex)
                    } else {
                        index.edgeCapHeldObservations += 1
                    }
                }
                index.clearedFrames[track.id] = cleared
            }

            for obs in track.observations {
                if obs.associationAmbiguous {
                    // The ambiguity barrier: the ambiguous observation belongs to no segment and always
                    // blurs, unchanged — it cuts the run on both sides.
                    index.ambiguityHolds += 1
                    closeSegment()
                    continue
                }
                if let previous = segment.last,
                   let kind = barrier(between: previous, and: obs, track: track,
                                      ownRects: ownRects, rivals: rivalRects) {
                    switch kind {
                    case .jump: index.jumpBarriers += 1
                    case .gap: index.gapBarriers += 1
                    case .rival: index.rivalBarriers += 1
                    }
                    closeSegment()
                }
                segment.append(obs)
            }
            closeSegment()
            index.segmentsByTrack[track.id] = segmentCount
        }
        return index
    }

    /// The barrier between consecutive observations `a`,`b` of a qualifying track, or nil when the pair is
    /// continuous. Evaluated cheap-first (jump, gap) so the rival scan runs only over pairs whose window
    /// is already bounded by the gap rule (`b - a - 1 <= maxGapFrames` whenever rival is consulted).
    /// An unmeasurable jump (degenerate zero-width box) is a barrier — fail closed on geometry that
    /// cannot vouch for continuity.
    private static func barrier(between a: VideoTrackObservation, and b: VideoTrackObservation,
                                track: VideoTrack, ownRects: [Int: CGRect],
                                rivals: [UUID: [Int: CGRect]]) -> BarrierKind? {
        guard let jump = centroidJumpFaceWidths(a, b) else { return .jump }
        if jump > Self.maxJumpFaceWidths { return .jump }
        if b.frameIndex - a.frameIndex - 1 > Self.maxGapFrames { return .gap }
        if rivalApproaches(track: track, between: a, and: b, ownRects: ownRects, rivals: rivals) {
            return .rival
        }
        return nil
    }

    /// The RIVAL test for one pair: on any frame in `[a.frame - W, b.frame + W]`, does another track with
    /// at least `rivalMinObservations` observations put a rect centre within `rivalRadiusWidths` of THIS
    /// track's centre, normalised by THIS track's box width? This track's reference rect on a frame it was
    /// not observed on is the nearer of `a`/`b` by frame distance — the pair being tested is exactly the
    /// stretch with no observation of its own. A zero-width reference is a rival — fail closed.
    private static func rivalApproaches(track: VideoTrack,
                                        between a: VideoTrackObservation,
                                        and b: VideoTrackObservation,
                                        ownRects: [Int: CGRect],
                                        rivals: [UUID: [Int: CGRect]]) -> Bool {
        let lo = a.frameIndex - Self.rivalWindowFrames
        let hi = b.frameIndex + Self.rivalWindowFrames
        guard lo <= hi else { return false }
        for (rivalID, rectsByFrame) in rivals where rivalID != track.id {
            for frame in lo...hi {
                guard let rival = rectsByFrame[frame] else { continue }
                let reference = ownRects[frame]
                    ?? ((frame - a.frameIndex) <= (b.frameIndex - frame) ? a.rect : b.rect)
                let width = Double(reference.width)
                guard width > 0 else { return true }
                let dx = Double(rival.midX) - Double(reference.midX)
                let dy = Double(rival.midY) - Double(reference.midY)
                if (dx * dx + dy * dy).squareRoot() / width <= Self.rivalRadiusWidths { return true }
            }
        }
        return false
    }

    // MARK: - The per-timeline memo

    /// Compute-once-per-timeline, as the design requires, without changing `VideoTrackTimeline`'s value
    /// semantics: a small equality-keyed MRU memo. Pass 2 asks `blurBoxes` once per FRAME and the marker
    /// surfaces once per playback tick, so recomputing the index per call would put an O(observations)
    /// segmentation (plus the rival scan) on a per-frame path; the memo makes every call after the first
    /// an O(observations) equality check. A handful of entries because the render worker and the Light
    /// Table legitimately interleave different timelines. Thread-safe (render queue + main actor both
    /// read); a racing double-compute of the same value is possible and harmless — `compute` is pure.
    private static let memo = Memo()

    static func index(for timeline: VideoTrackTimeline) -> ContinuityBackfill {
        memo.index(for: timeline)
    }

    private final class Memo: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(timeline: VideoTrackTimeline, index: ContinuityBackfill)] = []
        private static let capacity = 4

        func index(for timeline: VideoTrackTimeline) -> ContinuityBackfill {
            lock.lock()
            if let hit = entries.firstIndex(where: { $0.timeline == timeline }) {
                let entry = entries.remove(at: hit)
                entries.insert(entry, at: 0)
                lock.unlock()
                return entry.index
            }
            lock.unlock()
            let computed = ContinuityBackfill.compute(for: timeline)
            lock.lock()
            entries.insert((timeline, computed), at: 0)
            if entries.count > Self.capacity { entries.removeLast() }
            lock.unlock()
            return computed
        }
    }
}

/// The compact Pass-1 decision map persisted with the video pocket item so loupe corrections (#669 family)
/// and the attention badge (#668) can target whole tracks. OPTIONAL on `PocketRecord` — legacy / still
/// sidecars decode with nil. Privacy-inert review metadata inside the already-encrypted sidecar: opaque
/// person ids + geometry, no embeddings, no cleartext pixels.
struct VideoTrackTimeline: Codable, Equatable, Sendable {
    var tracks: [VideoTrack]
    /// Roster-version stamp the render was computed against (PROTOCOL §8.16). Optional until the
    /// develop-time re-check lands; nil means "no stamp — always eligible for re-render".
    var rosterVersionStamp: String? = nil

    /// A39 PART B — THE SEALED MOVIE TRUTH: how many frames Pass 1 actually decoded, and the measured frame
    /// rate (that count over the source VIDEO track's duration — actual, not nominal). The decoded count IS
    /// the render movie's frame count: Pass 2 appends exactly one output frame per Pass-1 frame, carrying the
    /// source PTS, so Pass-1 indices are 1:1 with the movie `nearestFrameIndex` maps playback time on. Sealed
    /// once by `VideoRenderWorker` when Pass 1 runs; a `timelineOverride` re-render carries whatever the
    /// timeline already holds, so a legacy clip stays legacy and maps by the measured movie truth instead.
    ///
    /// OPTIONAL-WITH-DEFAULT, NON-NEGOTIABLY. `VideoTrackTimeline` is PERSISTED inside the pocket sidecar and
    /// `PocketJournal`'s decode is FAIL-LOUD (`journalCorrupt`, no silent skip) — a required field here would
    /// hard-fail every clip sealed before the field existed. Same idiom as `rosterVersionStamp` and
    /// `VideoTrack.editorialReveal`; nil means "sealed before the movie truth existed".
    var sealedFrameCount: Int? = nil
    var sealedFrameRate: Double? = nil

    /// The movie truth a clip's time -> frame mapping runs against when the timeline itself carries none
    /// (A39): the render movie's VIDEO-track duration and total frame count, measured by the surface actually
    /// playing it (`EmbeddedRenderMovieController.movieTiming`). The video TRACK's duration, never the
    /// asset's — Pass 2 flushes the whole audio tail after the last video frame, so on a mic-on clip the
    /// asset commonly outlives the video and a mapping keyed off the asset undershoots every index. The frame
    /// count is an estimate (nominal fps x video duration); a timeline with sealed truth ignores it entirely.
    struct MovieTiming: Equatable, Sendable {
        var videoDurationSeconds: Double
        var frameCount: Int

        init(videoDurationSeconds: Double, frameCount: Int) {
            self.videoDurationSeconds = videoDurationSeconds
            self.frameCount = frameCount
        }

        /// The measured movie truth off a loaded video track, or nil when either quantity is unusable —
        /// a degenerate or still-loading track must fall to the documented proportional estimate, never
        /// divide by a placeholder. Nominal fps is what `AVAssetTrack` offers cheaply; the sealed truth on
        /// new clips is what makes the estimate's residual acceptable on old ones.
        init?(videoTrackDurationSeconds: Double, nominalFrameRate: Float) {
            guard videoTrackDurationSeconds.isFinite, videoTrackDurationSeconds > 0,
                  nominalFrameRate.isFinite, nominalFrameRate > 0 else { return nil }
            let frames = Int((videoTrackDurationSeconds * Double(nominalFrameRate)).rounded())
            guard frames > 0 else { return nil }
            self.init(videoDurationSeconds: videoTrackDurationSeconds, frameCount: frames)
        }
    }

    /// Boxes to blur on a given frame, derived from the per-track verdicts under per-observation clearance
    /// (PROTOCOL §8.15 as amended — see `VideoTrack.shouldObscure`), in the movie's NATIVE (undisplayed)
    /// pixel space — the raw `naturalSize` frame, before `preferredTransform`.
    ///
    /// FOR PASS 2 ONLY. Pass 2 obscures the frames exactly as the decoder hands them over — native, unrotated —
    /// and hands the rotation to the writer (`writerInput.transform`), so native boxes on native frames is the
    /// correct pairing there and must stay. Anything obscuring an ALREADY-UPRIGHT image (the Live Photo poster)
    /// needs `blurBoxes(onFrame:nativeSize:transform:)` instead — passing these boxes to a rotated image is a
    /// 90-degree mismatch on every portrait clip.
    /// Includes boxes HELD across a frame the detector missed (A67) — see `VideoTrack.obscuringBox`.
    func blurBoxes(onFrame frameIndex: Int) -> [CGRect] {
        let backfill = continuityBackfill()
        return tracks.compactMap { $0.obscuringBox(onFrame: frameIndex, backfill: backfill) }
    }

    /// G12 — the continuity-backfill index for THIS timeline (memoised; see `ContinuityBackfill`). Every
    /// timeline-level reader below computes it here and threads it into `VideoTrack.shouldObscure` /
    /// `obscuringBox`, whose `backfill` parameter is required; an external caller holding a bare
    /// `VideoTrack` gets the index from the timeline the track came from.
    func continuityBackfill() -> ContinuityBackfill {
        ContinuityBackfill.index(for: self)
    }

    /// Highest Pass-1 frame index across all tracks (nil when the timeline has no observations).
    var maxFrameIndex: Int? {
        tracks.flatMap(\.observations).map(\.frameIndex).max()
    }

    /// How often the detector dropped a track it was mid-way through following — the size of the A67
    /// fail-open, measured rather than assumed — and (A82) how badly the tracker splits ONE person into
    /// several tracks. Diagnostic only: nothing renders off any of these numbers.
    struct MissedFrameStats: Equatable, Sendable {
        /// Tracks in the timeline.
        var trackCount = 0
        /// Frames Pass 1 saw (`maxFrameIndex + 1`).
        var frameCount = 0
        /// (track, frame) pairs strictly INSIDE a track's span with no observation — i.e. the track was
        /// seen before AND after, so the person was demonstrably there and the detector missed them. The
        /// honest measure of the defect: every one of these shipped a face in the clear.
        var missedTrackFrames = 0
        /// Longest single run of consecutive interior misses on any one track.
        ///
        /// EVERY INTERIOR RUN IS NOW FULLY COVERED, so this no longer says "how much is left" — it says how
        /// hard the detector had to be carried. It is also CAPPED by `VideoTrackAnalyser.trackExpiryFrames`
        /// by construction: a longer gap is no longer one track. Read `expiredTrackCount` on the analyser
        /// when the question is whether that horizon is biting.
        var longestGap = 0
        /// (track, frame) pairs the A67 hold puts a box on — the blast radius of the fix. Larger than
        /// `missedTrackFrames` by the frames held just past a track's last observation.
        var heldTrackFrames = 0

        // --- A82: FRAGMENTATION ---
        //
        // A DIFFERENT DEFECT FROM EVERYTHING ABOVE, AND THE NUMBERS ABOVE ARE BLIND TO IT. PROTOCOL §8.15
        // gives ONE keep-or-obscure verdict per TRACK and applies it to every frame that track appears in. A
        // person the tracker splits into fragments therefore collects INDEPENDENT verdicts, and can be blurred
        // in one fragment and clear in the next with nothing flagging it. `missedTrackFrames` and `longestGap`
        // cannot see that at all: they measure holes INSIDE one track's span, and fragmentation is precisely
        // the case where the track ENDED instead of gapping. On the worst-fragmenting clip in the five-clip
        // device baseline — one person walking toward the camera, cut into six tracks, five handoffs, every
        // successor starting the very next frame — both of those read ZERO.
        //
        // TWO SORTED LISTS RATHER THAN A HANDFUL OF COUNTERS. Every headline number below is a computed
        // property over these two, so a counter cannot drift away from the distribution it summarises, and a
        // caller holding several clips' stats can POOL them by concatenating the lists and re-running the same
        // computed properties (`VideoSweepCadenceReport`'s totals row) instead of re-deriving any arithmetic.
        // The lists are NOT what gets printed on a diag line — the fixed buckets are. See `observationBuckets`.

        /// Observations per track, ASCENDING. One entry per track that has at least one observation.
        ///
        /// A track with NO observations contributes nothing here and nothing to `handoffGaps` — it has no span
        /// to place — so this can be shorter than `trackCount`. `VideoTrackAnalyser` cannot produce such a
        /// track (every construction site appends an observation immediately) and the A67 frame walk already
        /// skips it; this only says what happens if one ever appears.
        var observationCounts: [Int] = []

        /// One entry per HANDOFF, ASCENDING: the frames between a track ending and its successor beginning.
        ///
        /// A track's SUCCESSOR is the track in the SAME timeline whose first frame is the smallest value
        /// strictly greater than this track's last frame. The gap is `successor.first - track.last - 1`, so
        /// ZERO means the successor began the very frame after this track ended — the signature of one person
        /// cut in two. A track with no later-starting track has no successor and contributes no entry.
        ///
        /// PURELY TEMPORAL, AND DELIBERATELY SO. It does NOT check that the two boxes are anywhere near each
        /// other. This meter exists to compare a tracker BEFORE and AFTER a rewrite; coupling it to the
        /// geometry that rewrite is about to change is the one way to destroy the comparability it is for.
        ///
        /// OVERLAPS FOLLOW THE SAME RULE. A track that starts and ends INSIDE another track's span still hands
        /// off to the next track that starts after IT ends, and one track can be the successor of several
        /// predecessors. Nothing is double-counted: exactly one entry per track that has any later-starting
        /// track, however the spans overlap.
        var handoffGaps: [Int] = []

        /// Tracks the detector reported exactly ONCE — the headline fragmentation number. This IS bucket 1 of
        /// `observationBuckets`: one fact, counted in one place, so the headline and the histogram cannot
        /// disagree and nothing has to print it twice.
        var singleObservationTracks: Int { observationCounts.filter { $0 == 1 }.count }
        var tracksWith2to5Observations: Int { observationCounts.filter { (2...5).contains($0) }.count }
        var tracksWith6to30Observations: Int { observationCounts.filter { (6...30).contains($0) }.count }
        var tracksWith31PlusObservations: Int { observationCounts.filter { $0 >= 31 }.count }

        /// The observations-per-track histogram in printing order: `obs1`, `obs2to5`, `obs6to30`, `obs31plus`.
        ///
        /// FIXED BUCKETS, not percentiles and not the per-track list. The one reader that matters is
        /// `videorender-diag.txt`, whose entire purpose is that two device runs diff field-by-field, and a line
        /// whose field COUNT varies between runs cannot be diffed at all. Always four entries, so an all-zero
        /// histogram still prints every bucket. Same shape and same reasoning as
        /// `VideoSweepCadenceReplay.widthHistogram`.
        var observationBuckets: [Int] {
            [singleObservationTracks, tracksWith2to5Observations,
             tracksWith6to30Observations, tracksWith31PlusObservations]
        }

        /// Human-readable bucket labels, in the same order as `observationBuckets`.
        static let observationBucketLabels = ["obs1", "obs2to5", "obs6to30", "obs31plus"]

        /// Tracks that are followed by a later-starting track. Read against `trackCount`: on an unfragmented
        /// clip one person is one track and there is nothing to hand off to.
        var handoffCount: Int { handoffGaps.count }

        /// Handoffs whose successor began the VERY NEXT frame. The number that says "this is one person cut
        /// up", rather than two people passing through shot minutes apart.
        var zeroGapHandoffs: Int { handoffGaps.filter { $0 == 0 }.count }

        /// Median handoff gap, or NIL when there were no handoffs at all.
        ///
        /// Nil rather than zero, and that distinction is the whole point of this instrument. A clip that never
        /// fragments and a clip that fragments constantly with perfectly adjacent handoffs would BOTH report a
        /// zero median; if the tracker rewrite works, every clip lands in the first case, and a meter that
        /// cannot tell the two apart would report success and failure identically.
        var medianHandoffGap: Double? { Self.median(sorted: handoffGaps) }

        /// Median observations per track, or nil when no track has an observation.
        var medianObservations: Double? { Self.median(sorted: observationCounts) }

        /// Median of an ALREADY-SORTED array: the middle value, or the mean of the two middles for an even
        /// count (so a genuine `.5` survives instead of being rounded into a whole track that never existed).
        /// Nil for empty — an absent distribution and a distribution of zeroes are not the same fact.
        ///
        /// Deliberately NOT `VideoSweepCadenceReplay.median(sorted:)`, which is the same arithmetic over
        /// `[Double]`: that type is a dev-tool reader OF this one, and a core model type reaching into it
        /// would invert the dependency. Any caller that needs to pool several clips uses THIS one.
        static func median(sorted values: [Int]) -> Double? {
            guard !values.isEmpty else { return nil }
            let mid = values.count / 2
            return values.count.isMultiple(of: 2)
                ? Double(values[mid - 1] + values[mid]) / 2
                : Double(values[mid])
        }
    }

    /// Walk the sealed timeline and count missed frames (A67) and track fragmentation (A82).
    /// O(tracks x frames) with set lookups, plus O(tracks^2) for the handoffs.
    func missedFrameStats() -> MissedFrameStats {
        guard let maxFrame = maxFrameIndex else { return MissedFrameStats() }
        var stats = MissedFrameStats(trackCount: tracks.count, frameCount: maxFrame + 1)
        // A82 — each track's (first, last) frame, collected in the pass this function ALREADY makes over
        // `tracks`, so the fragmentation numbers cost one tuple per track and no second traversal.
        var spans: [(first: Int, last: Int)] = []
        for track in tracks {
            let seen = track.frameIndices
            guard let firstSeen = seen.min(), let lastSeen = seen.max() else { continue }
            spans.append((first: firstSeen, last: lastSeen))
            // OBSERVATIONS, not distinct frames. `seen` is a Set and would collapse a repeat; the question
            // A82 asks is how many times the detector actually reported this track, which is what makes
            // "one-observation track" mean what it says.
            stats.observationCounts.append(track.observations.count)
            let holds = track.verdict == .obscure && track.editorialReveal != true
            var lastObserved: Int?
            var run = 0
            for frame in 0...maxFrame {
                if seen.contains(frame) {
                    lastObserved = frame
                    run = 0
                    continue
                }
                if frame > firstSeen, frame < lastSeen {
                    stats.missedTrackFrames += 1
                    run += 1
                    stats.longestGap = max(stats.longestGap, run)
                } else {
                    run = 0
                }
                // MIRRORS the A67 arm of `VideoTrack.obscuringBox` (obscure tracks), and is spelled out
                // rather than delegated to it so this stays O(1) per frame — `obscuringBox` scans a track's
                // observations, and calling it here would turn an O(tracks x frames) diagnostic into
                // O(tracks x frames x observations). Interior: held for the whole gap. Past the last
                // sighting: the trailing bound. The A87 hold on a KEPT track's uncorroborated gaps is
                // deliberately NOT counted here — `heldTrackFrames` is the A67 meter and adding a second
                // mechanism's boxes to it would destroy its before/after comparability; the A87 numbers
                // live in `clearanceStats()`.
                if holds, let last = lastObserved,
                   frame < lastSeen || frame - last <= VideoTrack.maxHeldMisses {
                    stats.heldTrackFrames += 1
                }
            }
        }
        // A82 — HANDOFFS. For each track, the smallest first-frame in the timeline strictly greater than that
        // track's last frame; the gap is the frames between the two. Verdict-independent by construction — it
        // reads spans only — which is what keeps the meter still while A70 changes what gets recognised.
        //
        // `first(where:)` over the SORTED first-frames is O(tracks) per track and so O(tracks^2) overall.
        // That is nothing beside the O(tracks x frames) walk above at any track count a clip produces (the
        // device baseline's worst clip is 8 tracks over 409 frames), and it keeps the rule readable as the
        // one sentence it is.
        let firstFrames = spans.map(\.first).sorted()
        for span in spans {
            guard let successorFirst = firstFrames.first(where: { $0 > span.last }) else { continue }
            stats.handoffGaps.append(successorFirst - span.last - 1)
        }
        stats.observationCounts.sort()
        stats.handoffGaps.sort()
        return stats
    }

    /// A87 + G12 — HOW HARD THE CORROBORATION FLOOR IS BITING ON THIS TIMELINE, and what the continuity
    /// backfill carried. Diagnostic only: nothing renders off these numbers, and every observation count
    /// is derived by asking `shouldObscure` / `isBackfillBeneficiary` themselves, so the counts and the
    /// render cannot disagree about which observations went which way.
    ///
    /// THE INVARIANT (pinned in tests): `floorDemotedObservations + bridgeHeldObservations +
    /// backfilledObservations` equals the evidence-less, non-ambiguous observations on kept,
    /// non-editorial tracks — each such observation is counted in exactly one bucket, backfill first
    /// (a backfilled observation MUST NOT count as bridged: it would report a 2-frame bridge mechanism
    /// as carrying hundreds of frames, and leave the A89 reconcile selector working by accident).
    struct ClearanceStats: Equatable, Sendable {
        /// Observations on kept, non-editorial tracks that render OBSCURED purely because they carry no
        /// evidence of their own (`VideoTrack.carriesOwnEvidence`), no bridge spans them, and no
        /// continuity segment clears them — the frames A87 takes back from the whole-track verdict.
        /// Ambiguous observations are not counted: they were obscured before the floor existed.
        var floorDemotedObservations = 0
        /// Evidence-less observations on kept, non-editorial tracks the fail-closed bridge held CLEAR —
        /// the 1–2 frame dips absorbed OUTSIDE any cleared segment. Read against
        /// `floorDemotedObservations`: demotions high with this at zero says the floor is withdrawing
        /// whole stretches, not absorbing blinks.
        var bridgeHeldObservations = 0
        /// G12 — evidence-less observations the continuity backfill cleared
        /// (`VideoTrack.isBackfillBeneficiary`). The A89 reconcile selector reads this EXPLICITLY.
        var backfilledObservations = 0
        /// G12 — continuity segments cut across qualifying tracks, and how many held fewer than
        /// `ContinuityBackfill.minAnchors` anchors (nothing in those backfills).
        var segments = 0
        var anchorlessSegments = 0
        /// G12 — the per-barrier hold counts, copied from the index (see the fields on
        /// `ContinuityBackfill` for exactly what each one counts).
        var ambiguityHolds = 0
        var jumpBarriers = 0
        var gapBarriers = 0
        var rivalBarriers = 0
        var edgeCapHeldObservations = 0
    }

    /// Walk the sealed timeline and count what the A87 floor and the G12 backfill decided
    /// (see `ClearanceStats`).
    func clearanceStats() -> ClearanceStats {
        let backfill = continuityBackfill()
        var stats = ClearanceStats()
        stats.segments = backfill.segments
        stats.anchorlessSegments = backfill.anchorlessSegments
        stats.ambiguityHolds = backfill.ambiguityHolds
        stats.jumpBarriers = backfill.jumpBarriers
        stats.gapBarriers = backfill.gapBarriers
        stats.rivalBarriers = backfill.rivalBarriers
        stats.edgeCapHeldObservations = backfill.edgeCapHeldObservations
        for track in tracks where track.verdict == .keep && track.editorialReveal != true {
            for obs in track.observations
            where !obs.associationAmbiguous && !track.carriesOwnEvidence(obs) {
                if track.isBackfillBeneficiary(obs, backfill: backfill) {
                    stats.backfilledObservations += 1
                } else if track.shouldObscure(onFrame: obs.frameIndex, backfill: backfill) {
                    stats.floorDemotedObservations += 1
                } else {
                    stats.bridgeHeldObservations += 1
                }
            }
        }
        return stats
    }

    /// Map a playback time on the render movie to the Pass-1 frame index ON SCREEN at that time — THE ONE
    /// time -> frame law, consumed by both marker surfaces (the strip's `StripTrackMarkers.faces` and the
    /// loupe's `displayFaces`). Uses decode-order indices (same as Pass 1/2). Empty timelines return nil.
    ///
    /// THREE ARMS, MOST TRUTHFUL FIRST (A39). The old form treated `maxFrameIndex + 1` as the movie's frame
    /// count — but that is the last OBSERVED frame, not the movie's last frame, so any clip whose faces
    /// vanish before the end (the normal case) compressed the timebase: marker data for time t came from
    /// movie time t*F/N, a lag that grows linearly through the clip and resets at loop start (device: F=305
    /// observed of ~385 movie frames put the markers ~2.1 s behind by clip end).
    ///
    ///   1. THE SEALED TRUTH — `sealedFrameRate` / `sealedFrameCount`, written by Pass 1 (new clips).
    ///      `floor(t * fps)` is the frame the movie is displaying at t; exact up to the accepted VFR
    ///      residual, and independent of whatever the caller measured.
    ///   2. THE MEASURED TRUTH — the caller's `MovieTiming`, read off the playing asset's VIDEO track
    ///      (legacy clips, no reseal). Same arithmetic, estimated count.
    ///   3. THE PROPORTIONAL FALLBACK — the old form, kept ONLY for a legacy timeline whose surface has no
    ///      measured truth to offer (the async-load window; a test exercising the timeline alone). It is
    ///      the documented compression above, bounded by that window.
    ///
    /// An index past the last observation is RETURNED, not clamped to it: `faces(onFrame:)` reads the
    /// obscuring law there — a held marker within the trailing bound, empty past it (A93 replaced the old
    /// vanish-not-freeze marker law with "a marker draws wherever the blur does"). The truth arms clamp to the MOVIE's
    /// last frame instead, so an audio-tail playhead (time past the video's end — Pass 2 flushes the whole
    /// audio tail) holds the LAST video frame's markers over the last video frame's frozen picture rather
    /// than stepping on without it. A non-finite or negative time reads as frame 0 (a loop restart wraps
    /// to 0 exactly).
    func nearestFrameIndex(timeSeconds: Double, durationSeconds: Double,
                           movie: MovieTiming?) -> Int? {
        guard let maxFrame = maxFrameIndex else { return nil }
        guard timeSeconds.isFinite else { return 0 }
        let t = max(timeSeconds, 0)
        if let fps = sealedFrameRate, let count = sealedFrameCount,
           fps.isFinite, fps > 0, count > 0 {
            return Int(min((t * fps).rounded(.down), Double(count - 1)))
        }
        if let movie, movie.frameCount > 0,
           movie.videoDurationSeconds.isFinite, movie.videoDurationSeconds > 0 {
            let fps = Double(movie.frameCount) / movie.videoDurationSeconds
            return Int(min((t * fps).rounded(.down), Double(movie.frameCount - 1)))
        }
        guard durationSeconds > 0, durationSeconds.isFinite else { return 0 }
        let fraction = min(t / durationSeconds, 1)
        let raw = Int((fraction * Double(maxFrame + 1)).rounded(.down))
        return min(max(raw, 0), maxFrame)
    }

    /// Track-backed `FaceRecord`s for a specific Pass-1 frame — the mid-clip scrub surface (#679).
    /// Same upright mapping as `posterFaces` (preferredTransform + origin normalize).
    ///
    /// A MARKER DRAWS WHEREVER THE BLUR DOES — A93/A94 family, device-diagnosed 2026-08-14. Markers used to
    /// draw on OBSERVED frames only ("vanish, not freeze"), while the render has held blur boxes across
    /// missed frames since A67. The asymmetry was recorded as an open question at the time
    /// (`VideoTrackTimelineHoldTests` said so in as many words), and the device answered it: real clips
    /// observe faces on well under half their frames (detection runs on a cadence, and tracks carry interior
    /// gaps to ~11 frames), so the marker BLINKED — invisible for most of the clip's timeline, and a tap
    /// aimed at a visible marker routinely landed on a gap frame and fell through to play/pause. Meanwhile
    /// every one of those gap frames HAD a blur on it with no marker describing it, which violates the
    /// marker's own stated contract ("the marker only describes the blur").
    ///
    /// So the held arm consults `VideoTrack.obscuringBox` — the SAME law the render blurs by, same interior
    /// holds, same trailing bound, same expiry — and emits a hidden marker wherever that law says a blur is
    /// on screen. What this deliberately does NOT change: a recognised person's clear blink (no blur there,
    /// so no marker — exactly as before), anything past a track's expiry, and the honest empty state before
    /// a person's first observation. A held marker carries its track id, so the strip and loupe menus act on
    /// it exactly as on an observed one.
    func faces(onFrame frameIndex: Int, nativeSize: CGSize, transform: CGAffineTransform) -> [FaceRecord] {
        let mapping = Self.displayMapping(nativeSize: nativeSize, transform: transform)
        let backfill = continuityBackfill()
        return tracks.compactMap { track -> FaceRecord? in
            guard let obs = track.observations.first(where: { $0.frameIndex == frameIndex }) else {
                // THE HELD ARM. `obscuringBox` returns a rect on exactly the un-observed frames the render
                // blurs (A67/A87 holds); a marker there is hidden by construction — the box exists because
                // something is being obscured — and carries no identity, score, or reveal state, because the
                // frame carries no observation to read them from.
                guard let held = track.obscuringBox(onFrame: frameIndex, backfill: backfill) else { return nil }
                return FaceRecord(
                    id: track.id,
                    rect: held.applying(mapping),
                    isMatch: false,
                    isHidden: true,
                    source: "detected",
                    shape: "rect",
                    // G10 — the TRACK-LEVEL flag (one answer per track, same as the observed arm below),
                    // so a menu opened over a held marker words the same whole-person refusal.
                    belowSizeFloor: track.belowSizeFloor ? true : nil)
            }
            let mapped = obs.rect.applying(mapping)
            let editorial = track.editorialReveal == true
            let kept = (track.verdict == .keep || editorial)
                && !track.shouldObscure(onFrame: frameIndex, backfill: backfill)
            let identified = kept && !editorial && track.verdict == .keep
            // G12 — a backfilled frame is cleared by its segment's anchors, not by its own score, so the
            // dev similarity chip must not print this frame's noise cosine next to a cleared face (the
            // exact `Carl (0.16)` reading that opened this investigation): the score is withheld and the
            // flag rides instead, which the caption composer renders as `bf` on the developer surface.
            let backfilled = identified && track.isBackfillBeneficiary(obs, backfill: backfill)
            return FaceRecord(
                id: track.id,
                rect: mapped,
                isMatch: identified,
                isHidden: !kept,
                source: "detected",
                shape: "rect",
                name: identified ? track.personName : nil,
                personID: identified ? track.personID : nil,
                editorialReveal: editorial ? true : nil,
                // AI4 dev diagnostic: the track observation's cosine on this frame, match-gated like the name,
                // so a video marker shows the score after the name in a developer build — withheld on a
                // backfilled frame (G12), whose own cosine describes nothing about why it is clear.
                similarity: identified && !backfilled ? obs.similarity : nil,
                // G10 — the TRACK-LEVEL sub-floor flag (see `VideoTrack.belowSizeFloor`), NOT this one
                // frame's: the menus worded from these records ask a whole-person question, and a person
                // who is scoreable anywhere in the clip must not read "too far away" on the one frame
                // they drifted back. true-or-nil, the same persistence idiom as `editorialReveal`.
                belowSizeFloor: track.belowSizeFloor ? true : nil,
                backfilled: backfilled ? true : nil)
        }
    }

    /// Boxes to blur on a given frame in the movie's UPRIGHT DISPLAY space — `nativeSize` put through
    /// `transform` and normalized back to a (0,0) origin, the same space `faces(onFrame:nativeSize:transform:)`
    /// and `displaySize(nativeSize:transform:)` speak.
    ///
    /// The overload the Live Photo poster needs. The poster is an already-rotated, already-upright image, so the
    /// native-space `blurBoxes(onFrame:)` above is 90 degrees wrong against it on any portrait clip. Callers
    /// still scale from this extent into their own image's pixels — display space is the movie's, not the
    /// poster's.
    ///
    /// TWO SHARED IMPLEMENTATIONS, WHICH IS THE POINT. The box SET comes from `VideoTrack.obscuringBox` and the
    /// native -> display mapping from `displayMapping`, both of which `faces(onFrame:)` and the native
    /// `blurBoxes` also go through, so no two callers can drift on either question. This used to be written as
    /// `faces(...).filter(\.isHidden)`, which shared the mapping but tied the box set to the MARKER surface;
    /// during the era when the render held boxes across missed frames (A67) and markers deliberately did not,
    /// that spelling would have quietly made the poster the one blur path still failing open. (A93 has since
    /// pointed the markers' held arm at `obscuringBox` too, so the two surfaces agree again — but this stays
    /// written against the blur law directly, so the agreement is by construction rather than by routing one
    /// surface through the other's record type.)
    ///
    /// In practice the hold cannot fire here today: the only caller asks for frame 0, and a hold looks strictly
    /// backwards, so there is never an earlier observation to hold from. This is written to agree with Pass 2
    /// anyway rather than to rely on that.
    func blurBoxes(onFrame frameIndex: Int, nativeSize: CGSize, transform: CGAffineTransform) -> [CGRect] {
        let mapping = Self.displayMapping(nativeSize: nativeSize, transform: transform)
        let backfill = continuityBackfill()
        return tracks.compactMap { $0.obscuringBox(onFrame: frameIndex, backfill: backfill)?.applying(mapping) }
    }

    /// The one native -> upright-display mapping this type speaks: `transform`, then the translation that puts
    /// the rotated extent back on a (0,0) origin. Everything that maps a native observation rect into display
    /// space goes through this, so `faces(onFrame:)`, `blurBoxes(onFrame:nativeSize:transform:)` and
    /// `displaySize(nativeSize:transform:)` cannot disagree about where a box lands.
    static func displayMapping(nativeSize: CGSize, transform: CGAffineTransform) -> CGAffineTransform {
        let displayRect = CGRect(origin: .zero, size: nativeSize).applying(transform)
        return transform.concatenating(
            CGAffineTransform(translationX: -displayRect.minX, y: -displayRect.minY))
    }

    /// Upright pixel extent matching `faces(onFrame:nativeSize:transform:)`. Marker
    /// projection must use this space, not a poster's arbitrary cached dimensions.
    static func displaySize(nativeSize: CGSize, transform: CGAffineTransform) -> CGSize {
        let rect = CGRect(origin: .zero, size: nativeSize).applying(transform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }

    /// Poster-facing `FaceRecord`s from the first frame that has any track observation (usually frame 0).
    func posterFaces(nativeSize: CGSize, transform: CGAffineTransform) -> [FaceRecord] {
        let firstFrame = tracks.flatMap(\.observations).map(\.frameIndex).min() ?? 0
        return faces(onFrame: firstFrame, nativeSize: nativeSize, transform: transform)
    }

    /// Apply Show-anyway = A on a whole track (#669): editorial reveal for develop-to-Photos without
    /// asserting roster identity. Returns a new timeline; caller re-renders from the sealed original.
    /// Unknown `trackID` leaves the timeline unchanged (idempotent).
    func applyingEditorialReveal(trackID: UUID) -> VideoTrackTimeline {
        var copy = self
        guard let i = copy.tracks.firstIndex(where: { $0.id == trackID }) else { return copy }
        copy.tracks[i].editorialReveal = true
        copy.tracks[i].verdict = .keep
        // Do not assert identity — Stream consent stays hard (no personID to clear distribute).
        copy.tracks[i].personID = nil
        copy.tracks[i].personName = nil
        return copy
    }

    /// Clear a Show-anyway editorial reveal (re-blur the whole track). Mirrors stills AH33: blurring drops
    /// identity + editorialReveal. Caller re-renders from the sealed original.
    func applyingEditorialObscure(trackID: UUID) -> VideoTrackTimeline {
        var copy = self
        guard let i = copy.tracks.firstIndex(where: { $0.id == trackID }) else { return copy }
        copy.tracks[i].editorialReveal = false
        copy.tracks[i].verdict = .obscure
        copy.tracks[i].personID = nil
        copy.tracks[i].personName = nil
        return copy
    }
}
