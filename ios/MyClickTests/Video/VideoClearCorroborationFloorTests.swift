import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// A87 + A88 — evidence-local clearance (PROTOCOL §8.15, amended 2026-08-12).
///
/// THE DEFECT THIS CLOSES, device-proven on clip 2a7c955e (build 2405): a track can hold TWO people across
/// an occlusion handoff. One person's track went dark 39 frames behind another, survived on the tracker's
/// bounded hold, and re-acquired the OTHER person on the far side — so the whole-track keep verdict shipped
/// ~272 frames of an unconsented face clear. The IoU crossing-ambiguity rule cannot see this class: in an
/// occlusion handoff one face simply disappears behind the other, so there is never a competing pair of
/// detections to flag. The score record shows the swap as a cliff — matched runs at median 0.435 for frames
/// 0–83, then median 0.070 and zero matches for 84–304.
///
/// THE RULES UNDER TEST:
///   1. THE FLOOR — an observation on a kept track renders clear only on its own evidence FOR THE PERSON
///      THE TRACK WAS PROMOTED TO: a qualifying match of that person, or a sealed corroboration score
///      (its bare-channel cosine against that person) meeting `Matcher.videoClearCorroborationFloor`
///      (the bench #104 bare-channel stranger ceiling, 0.32). An occluded/corrected raw cosine or a
///      roster-wide maximum is never read against the floor — those channels sit above it for strangers.
///      A record sealed before the corroboration field existed falls back to its reported similarity;
///      that legacy channel is pinned below as a residual, out loud.
///   2. THE BRIDGE — an evidence-less dip of at most `VideoTrack.maxHeldMisses` (2) frames between two
///      genuine sightings rides through clear; anything longer blurs whole, and bridges cannot chain.
///   3. GAPS — an interior detector gap on a kept track is cleared only by corroborated neighbours, held
///      obscured otherwise, and NEVER bridged clear.
///   4. PROMOTION — a track needs `VideoTrackAnalyser.minPromotionMatches` (2) QUALIFYING matches of ONE
///      roster person to keep (person-scoped since G11): the identity is the unique per-person argmax,
///      matches of different people never add up, a match naming nobody counts for nobody, and an exact
///      tie at the top promotes nobody — fail closed.
///   5. APPEND-ONLY TRUTH (A88) — `finalize` seals observations exactly as recorded; the old backtrack
///      rewrite falsified the exact record the floor reads. The corroboration score is a SEPARATE evidence
///      field filled once at seal time (per-person evidence scoped to the promoted identity), not an edit.
///   6. EDITORIAL REVEAL bypasses the floor by design.
///   7. G12 — CONTINUITY-GATED BACKFILL sits ON TOP of all of the above: inside a clean continuity
///      segment holding two anchors, evidence-less observations render clear (`ContinuityBackfill`).
///      Fixtures that pin the FLOOR, the BRIDGE, or the GAP HOLD in isolation therefore stage their
///      evidence-less frames under a NON-QUALIFYING segment (a jump/gap barrier, or a single anchor) —
///      each such restatement says so at the fixture; the backfill mechanism itself is pinned in
///      `VideoContinuityBackfillTests` and in the crossing-clip pair below.
///
/// The crossing-clip fixture below was run against the pre-A87 rule and FAILED (every stranger-band frame
/// shipped clear), which pins the defect; it passes on the amended rule.
final class VideoClearCorroborationFloorTests: XCTestCase {

    private let personA = UUID()

    private func rect(_ i: Int = 0) -> CGRect { CGRect(x: 10 + i, y: 10, width: 20, height: 20) }

    /// A rect far enough from `rect(_:)`'s band that any consecutive pair spanning the two is a G12 JUMP
    /// barrier (~14 face-widths, against the 0.75 dial) — the standard way a fixture keeps a stretch out
    /// of any qualifying segment without touching its scores.
    private func farRect(_ i: Int = 0) -> CGRect { CGRect(x: 300 + i, y: 10, width: 20, height: 20) }

    /// G12 — the verdict-application entry points require the timeline's continuity index. These helpers
    /// stand a lone fixture track inside a single-track timeline and thread that timeline's own index
    /// through, so every pin in this file runs under the full current rule, backfill included.
    private func shouldObscure(_ track: VideoTrack, onFrame frame: Int) -> Bool {
        track.shouldObscure(onFrame: frame,
                            backfill: VideoTrackTimeline(tracks: [track]).continuityBackfill())
    }

    private func obscuringBox(_ track: VideoTrack, onFrame frame: Int) -> CGRect? {
        track.obscuringBox(onFrame: frame,
                           backfill: VideoTrackTimeline(tracks: [track]).continuityBackfill())
    }

    /// A hand-built observation. `corroboration` defaults to nil, which is the LEGACY record shape (sealed
    /// before the per-person channel existed) — the floor then falls back to `sim`. New-seal fixtures pass
    /// an explicit corroboration score; `matchOf` names the person a matched observation matched (defaults
    /// to the track's promoted person).
    private func obs(_ frame: Int, sim: Double, match: Bool = false, ambiguous: Bool = false,
                     rect: CGRect? = nil, corroboration: Double? = nil,
                     matchOf: UUID? = nil) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: rect ?? self.rect(frame), isMatch: match,
                              similarity: sim, personID: match ? (matchOf ?? personA) : nil,
                              personName: match ? "Carl" : nil, associationAmbiguous: ambiguous,
                              corroboration: corroboration)
    }

    /// A KEPT track sealed from explicit observations — the shape `finalize` produces for a promoted track
    /// now that the record is append-only.
    private func keptTrack(_ observations: [VideoTrackObservation]) -> VideoTrack {
        VideoTrack(id: UUID(), observations: observations,
                   personID: personA, personName: "Carl", verdict: .keep)
    }

    private func solid(_ w: Int = 64, _ h: Int = 64) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    /// `bareBests` nil = a pre-channel test double (Pass 1 then seals no corroboration score — the
    /// legacy-shaped record); a dictionary = the per-person bare-channel evidence production supplies.
    /// `of` names the person a match matched (defaults to `personA`), `name` their display name — the
    /// G11 person-scoped fixtures need matches of more than one person on one track.
    private func face(rect: CGRect, match: Bool, sim: Double,
                      bareBests: [UUID: Double]? = nil, of person: UUID? = nil,
                      name: String = "Carl") -> RecognizedFace {
        RecognizedFace(rect: rect, isMatch: match, personName: match ? name : nil,
                       similarity: sim, personID: match ? (person ?? personA) : nil, bareBests: bareBests)
    }

    // MARK: - The crossing clip, end to end

    /// **THE HANDOFF FIXTURE — the defect, reconstructed through the real Pass 1, at the REAL device
    /// geometry.** One geometric track (static box, IoU 1.0 frame to frame) carries genuine-band matches
    /// for frames 0–83, goes DARK for 39 frames, and carries stranger-band readings for 123–304 — the
    /// cliff AND the occlusion the device record shows (clip 2a7c955e, build 2405: one person's track went
    /// dark 39 frames behind another, survived on the tracker's expiry hold — the horizon is 45 — and
    /// re-acquired the OTHER person on the far side; `Matcher.videoClearCorroborationFloor`'s doc cites
    /// the same record). On the pre-A87 rule this test FAILS: the keep verdict cleared every frame,
    /// stranger band included. On the amended rule the verdict still names the track, frames 0–83 still
    /// ship clear, and every stranger-band frame blurs on its own missing evidence.
    ///
    /// **CORRECTED FOR G12 (Carl-authorized).** The fixture used to be CONTIGUOUS — it modelled the score
    /// cliff but not the 39-frame occlusion the real device record documents — and under continuity-gated
    /// backfill that simplification stopped being harmless: with no gap the whole track is ONE clean
    /// segment whose 84 anchors would backfill the head of the stranger band, which the real clip's
    /// geometry forbids. With the real shape, the dark gap exceeds `ContinuityBackfill.maxGapFrames` (20)
    /// and cuts the stranger band into its own ANCHORLESS segment: backfill gives it nothing, and the
    /// whole band blurs exactly as before. The contiguous simplification is kept as its own pin directly
    /// below, so the EDGE CAP is proven to hold the tail independently — two independent guards, both
    /// pinned.
    ///
    /// The fixture faces carry no per-person evidence (`bareBests` nil), so this also pins the LEGACY
    /// fallback end to end — the sealed similarity is all such a record has, and the field clip it
    /// reconstructs is exactly such a record. The corroboration-channel path has its own end-to-end test
    /// (`test_pass1_sealsPromotedPersonsBareChannel_andClearanceReadsIt`).
    func test_crossingClipShape_strangerBandBlurs_genuineBandStaysClear() {
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        let frames: [[RecognizedFace]?] =
            (0..<84).map { _ in [face(rect: box, match: true, sim: 0.435)] }
            + (84..<123).map { _ in [] }   // the 39-frame occlusion: the detector ran and found nobody
            + (123..<305).map { _ in [face(rect: box, match: false, sim: 0.07)] }
        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<305 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1,
                       "the 39-frame gap sits inside the expiry horizon (45), so the swap stays ONE track "
                       + "— that is the defect's shape")
        XCTAssertEqual(timeline.tracks[0].verdict, .keep, "the verdict still says WHO the track is")
        XCTAssertEqual(timeline.tracks[0].personID, personA)

        for frame in 0..<84 {
            XCTAssertTrue(timeline.blurBoxes(onFrame: frame).isEmpty,
                          "frame \(frame) is a genuine-band sighting and must stay clear")
        }
        for frame in 84..<123 {
            XCTAssertEqual(timeline.blurBoxes(onFrame: frame), [box],
                           "frame \(frame) is inside the dark occlusion — an interior gap beside an "
                           + "uncleared stranger band holds the last box obscured")
        }
        for frame in 123..<305 {
            XCTAssertEqual(timeline.blurBoxes(onFrame: frame), [box],
                           "frame \(frame) is in the stranger band — the GAP barrier (39 > 20) makes it "
                           + "an anchorless segment, so backfill gives it nothing and the swapped person "
                           + "must not ship clear on the track's whole-clip verdict")
        }

        // The sizing agrees with the render: all 182 stranger-band observations demoted, none bridged,
        // none backfilled; two segments, one anchorless, cut by exactly one gap barrier.
        let stats = timeline.clearanceStats()
        XCTAssertEqual(stats.floorDemotedObservations, 182)
        XCTAssertEqual(stats.bridgeHeldObservations, 0)
        XCTAssertEqual(stats.backfilledObservations, 0)
        XCTAssertEqual(stats.segments, 2)
        XCTAssertEqual(stats.anchorlessSegments, 1)
        XCTAssertEqual(stats.gapBarriers, 1)
    }

    /// **THE EDGE CAP IS THE SECOND, INDEPENDENT GUARD ON THE SAME DEFECT.** The contiguous simplification
    /// of the crossing clip — the pre-G12 fixture shape, no dark gap, so nothing for the gap barrier to
    /// cut — still cannot ship the 221-frame post-anchor stranger tail: past the last anchor (frame 83)
    /// backfill extends at most `ContinuityBackfill.edgeRunCapFrames` (60), so frames 144–304 stay
    /// blurred on the cap ALONE. The 60 frames inside the cap DO clear in this hypothetical geometry —
    /// the cap's bounded exposure, stated out loud rather than hidden: on the REAL clip the occlusion's
    /// gap barrier blocks even those (the test above), and E=60 exists to separate a genuine track's
    /// 0–1-observation edge runs (5ca5d508, probe-measured) from a 221-frame swapped tail, decisively and
    /// independently of the gap barrier.
    func test_crossingClipShape_contiguous_edgeCapAloneHoldsTheFarTail() {
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        let frames: [[RecognizedFace]?] =
            (0..<84).map { _ in [face(rect: box, match: true, sim: 0.435)] }
            + (84..<305).map { _ in [face(rect: box, match: false, sim: 0.07)] }
        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<305 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        XCTAssertEqual(timeline.tracks[0].verdict, .keep)
        for frame in 0..<84 { XCTAssertTrue(timeline.blurBoxes(onFrame: frame).isEmpty) }
        for frame in 84...143 {
            XCTAssertTrue(timeline.blurBoxes(onFrame: frame).isEmpty,
                          "frame \(frame) sits within edgeRunCapFrames of the last anchor — the cap's "
                          + "bounded exposure when no other barrier cuts the segment")
        }
        for frame in 144..<305 {
            XCTAssertEqual(timeline.blurBoxes(onFrame: frame), [box],
                           "frame \(frame) is past the edge cap — the far tail must stay covered on the "
                           + "cap ALONE, with no gap barrier to help")
        }

        let stats = timeline.clearanceStats()
        XCTAssertEqual(stats.backfilledObservations, 60)
        XCTAssertEqual(stats.floorDemotedObservations, 161)
        XCTAssertEqual(stats.edgeCapHeldObservations, 161)
        XCTAssertEqual(stats.segments, 1)
        XCTAssertEqual(stats.anchorlessSegments, 0)
    }

    /// A demoted frame's marker goes hidden and nameless — the identity is withheld with the clearance, and
    /// nothing orphans a personID/personName onto a frame the floor obscured. (G12 restatement: the demoted
    /// stretch sits behind a GAP barrier — more than `maxGapFrames` of daylight from the anchors — so it is
    /// its own anchorless segment and backfill cannot reach it; contiguous, the two anchors would now
    /// legitimately clear it.)
    func test_demotedFrame_markerIsHiddenAndNameless() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(1, sim: 0.5, match: true),
                               obs(30, sim: 0.07), obs(31, sim: 0.07), obs(32, sim: 0.07)])
        let timeline = VideoTrackTimeline(tracks: [track])
        let size = CGSize(width: 100, height: 100)

        let cleared = timeline.faces(onFrame: 0, nativeSize: size, transform: .identity)
        XCTAssertEqual(cleared.count, 1)
        XCTAssertFalse(cleared[0].isHidden)
        XCTAssertEqual(cleared[0].name, "Carl")

        let demoted = timeline.faces(onFrame: 31, nativeSize: size, transform: .identity)
        XCTAssertEqual(demoted.count, 1, "the marker still exists — hidden, not vanished")
        XCTAssertTrue(demoted[0].isHidden)
        XCTAssertFalse(demoted[0].isMatch)
        XCTAssertNil(demoted[0].name, "no name on a frame whose clearance the floor withdrew")
        XCTAssertNil(demoted[0].personID)
        XCTAssertNil(demoted[0].similarity)
    }

    /// **G12 — A BACKFILLED FRAME'S MARKER IS CLEAR, NAMED, AND SCORE-LESS.** The identified person's far
    /// frames open up, so the marker carries the identity; the frame's own noise cosine is withheld
    /// (`similarity` nil) and the `backfilled` flag rides instead, which the dev caption composer renders
    /// as `bf` — never `Carl (0.16)` beside a cleared face, the reading that opened this investigation.
    func test_backfilledFrame_markerIsClearNamed_andSwapsTheScoreForTheFlag() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(1, sim: 0.16),
                               obs(2, sim: 0.5, match: true)])
        let timeline = VideoTrackTimeline(tracks: [track])
        let size = CGSize(width: 100, height: 100)

        let backfilled = timeline.faces(onFrame: 1, nativeSize: size, transform: .identity)
        XCTAssertEqual(backfilled.count, 1)
        XCTAssertFalse(backfilled[0].isHidden, "the backfilled frame renders clear")
        XCTAssertTrue(backfilled[0].isMatch)
        XCTAssertEqual(backfilled[0].name, "Carl", "the identity is the segment's, and it shows")
        XCTAssertNil(backfilled[0].similarity,
                     "the frame's own 0.16 describes nothing about why it is clear — withheld")
        XCTAssertEqual(backfilled[0].backfilled, true, "the flag the dev chip renders as `bf`")

        let anchor = timeline.faces(onFrame: 0, nativeSize: size, transform: .identity)
        XCTAssertEqual(anchor[0].similarity, 0.5, "an anchor still shows its own genuine score")
        XCTAssertNil(anchor[0].backfilled, "an anchor clears on its own evidence — not flagged")

        #if MYCLICK_DEVELOPER
        XCTAssertEqual(RecognitionMarkerCaption.compose(name: "Carl", score: nil, backfilled: true),
                       "Carl (bf)", "the developer caption states WHY the face is clear")
        #else
        XCTAssertEqual(RecognitionMarkerCaption.compose(name: "Carl", score: nil, backfilled: true),
                       "Carl", "a release build draws the name alone — graceful absence")
        #endif
    }

    // MARK: - The floor itself

    /// The floor is the bench-measured stranger ceiling, and it sits BELOW the match threshold — it is a
    /// corroboration bar ("could this plausibly be the person?"), not a second match bar.
    func test_floor_isTheBenchStrangerCeiling_belowTheMatchThreshold() {
        XCTAssertEqual(Matcher.videoClearCorroborationFloor, 0.32,
                       "the bench #104 stranger ceiling — moves only with a new bench calibration")
        XCTAssertLessThan(Matcher.videoClearCorroborationFloor, Matcher.defaultThreshold)
    }

    /// AT the floor clears; UNDER it does not. A match is not REQUIRED — a non-matching observation with
    /// floor-clearing evidence (the crossing clip's boundary frames) still ships clear. These fixtures are
    /// LEGACY-shaped (no corroboration field), so the floor reads the sealed similarity — the fallback
    /// channel; the person-scoped corroboration channel has its own boundary test below. (G12 restatement:
    /// the observations are BARRIERED apart — 29 frames of daylight — so no segment holds two anchors,
    /// nothing backfills, and each observation stands or falls on its own evidence, which is the floor
    /// being pinned.)
    func test_floorBoundary_atFloorClears_underFloorBlurs_matchNotRequired() {
        let track = keptTrack([obs(0, sim: 0.32), obs(30, sim: 0.3199), obs(60, sim: 0.4)])
        XCTAssertFalse(shouldObscure(track, onFrame: 0), "exactly at the floor is corroborated")
        XCTAssertTrue(shouldObscure(track, onFrame: 30), "under the floor, outside any bridge, blurs")
        XCTAssertFalse(shouldObscure(track, onFrame: 60),
                       "a non-match above the floor clears — a legacy record's similarity is its only evidence")
    }

    // MARK: - The corroboration channel (new seals are person-scoped and bare-channel)

    /// **THE IMPOSTOR-BAND CHANNEL IS CLOSED ON A NEW SEAL.** A no-match observation's REPORTED similarity
    /// is the matcher's roster-wide bar-ignoring best — a stranger can carry 0.50 on it against an
    /// eyes-occluded (sunglasses) template, the repo's own bench fixture value, because the occluded bar
    /// (0.55) sits ABOVE this floor precisely to absorb that band. On a new seal the floor never reads that
    /// number: it reads the sealed bare-channel cosine against the promoted person, and the stranger blurs.
    /// (G12 restatement: the frame sits behind a barrier — 28 frames of daylight from the anchors — so no
    /// qualifying segment can carry it and the FLOOR is what decides.)
    func test_newSeal_tierContaminatedSimilarity_doesNotClear() {
        let track = keptTrack([obs(0, sim: 0.6, match: true, corroboration: 0.6),
                               obs(1, sim: 0.6, match: true, corroboration: 0.6),
                               obs(30, sim: 0.50, corroboration: 0.10)])
        XCTAssertTrue(shouldObscure(track, onFrame: 30),
                      "similarity 0.50 is the raw occluded-template band; bare-vs-promoted is 0.10 — "
                      + "the floor must read the corroboration score, not the contaminated similarity")
    }

    /// **THE ROSTER-SIZE CHANNEL IS CLOSED ON A NEW SEAL.** The same reported similarity is also a max over
    /// EVERY roster person; over an institutional roster a stranger resembles SOMEONE above 0.32 as a matter
    /// of order statistics. The sealed corroboration score is scoped to the one person the verdict asserts,
    /// so resemblance to anyone else clears nothing. (G12 restatement: barriered out of segment reach, as
    /// above — the FLOOR is what is pinned.)
    func test_newSeal_resemblanceToAnotherRosterPerson_doesNotClear() {
        let track = keptTrack([obs(0, sim: 0.6, match: true, corroboration: 0.6),
                               obs(1, sim: 0.6, match: true, corroboration: 0.6),
                               obs(30, sim: 0.36, corroboration: 0.08)])
        XCTAssertTrue(shouldObscure(track, onFrame: 30),
                      "0.36 against some OTHER roster person corroborates nothing about the person this "
                      + "track was promoted to")
    }

    /// The corroboration channel has the same boundary as the legacy one: AT the floor clears, under blurs.
    /// (Unchanged by G12: a single anchor cannot make a qualifying segment, so nothing backfills here.)
    func test_newSeal_corroborationBoundary() {
        let track = keptTrack([obs(0, sim: 0.1, corroboration: 0.32),
                               obs(10, sim: 0.5, corroboration: 0.3199)])
        XCTAssertFalse(shouldObscure(track, onFrame: 0),
                       "bare-vs-promoted exactly at the floor is corroborated, whatever the similarity says")
        XCTAssertTrue(shouldObscure(track, onFrame: 10),
                      "bare-vs-promoted under the floor blurs, whatever the similarity says")
    }

    /// **A QUALIFYING MATCH OF THE PROMOTED PERSON IS EVIDENCE BY ITSELF** — the arm that keeps a genuine
    /// sunglasses/corrected-tier match clear. Such a person may have NO bare capture at all, so their
    /// corroboration seals as -1; the match cleared its own stricter class bar, which is stronger evidence
    /// than the floor asks for.
    func test_newSeal_tierMatchOfThePromotedPerson_clearsDespiteNoBareChannel() {
        let track = keptTrack([obs(0, sim: 0.56, match: true, corroboration: -1),
                               obs(1, sim: 0.56, match: true, corroboration: -1)])
        XCTAssertFalse(shouldObscure(track, onFrame: 0),
                       "a qualifying occluded-tier match of the promoted person must not be taxed for "
                       + "lacking a bare capture")
        XCTAssertFalse(shouldObscure(track, onFrame: 1))
    }

    /// **A MATCH OF A DIFFERENT PERSON IS NOT EVIDENCE FOR THIS TRACK.** It contradicts the identity the
    /// verdict asserts; on a new seal the frame stands or falls on its bare cosine against the PROMOTED
    /// person, and blurs here — fail-closed. (G12 restatement: barriered out of segment reach — inside a
    /// clean qualifying segment the backfill MAY carry such a frame on the track's geometric continuity;
    /// what this pins is that the frame's own match of B is never EVIDENCE for A.)
    func test_newSeal_matchOfADifferentPerson_isNotEvidence() {
        let personB = UUID()
        let track = keptTrack([obs(0, sim: 0.6, match: true, corroboration: 0.6),
                               obs(1, sim: 0.6, match: true, corroboration: 0.6),
                               obs(30, sim: 0.6, match: true, corroboration: 0.1, matchOf: personB)])
        XCTAssertTrue(shouldObscure(track, onFrame: 30),
                      "a confident match of person B asserts B was here — it cannot clear a frame under "
                      + "person A's keep verdict")
    }

    /// **SEALED -1 MEANS "EVIDENCE EXISTED AND THE PROMOTED PERSON HAD NO BARE CAPTURE" — it does NOT fall
    /// back to the similarity.** The fallback is only for records with no corroboration field at all; a
    /// sentinel must fail the floor, or a bare-less roster person would reopen the contaminated channel.
    /// (G12 restatement: barriered out of segment reach, as above.)
    func test_newSeal_minusOneSentinel_failsClosed_neverFallsBackToSimilarity() {
        let track = keptTrack([obs(0, sim: 0.6, match: true, corroboration: -1),
                               obs(1, sim: 0.6, match: true, corroboration: -1),
                               obs(30, sim: 0.50, corroboration: -1)])
        XCTAssertTrue(shouldObscure(track, onFrame: 30),
                      "no bare capture to corroborate against and no qualifying match: the 0.50 similarity "
                      + "(the contaminated channel) must not be consulted")
    }

    /// **BRIDGE FLANKERS ARE HELD TO THE SAME EVIDENCE RULE.** On a new seal a flanker whose similarity is
    /// contaminated-high but whose corroboration is sub-floor is not a genuine sighting, so it cannot vouch
    /// for a dip beside it. (Unchanged by G12: one genuine anchor cannot make a qualifying segment, so
    /// nothing backfills here — the evidence rule is what decides.)
    func test_newSeal_contaminatedFlanker_doesNotBridge() {
        let track = keptTrack([obs(0, sim: 0.6, match: true, corroboration: 0.6),
                               obs(1, sim: 0.1, corroboration: 0.1),
                               obs(2, sim: 0.50, corroboration: 0.1)])
        XCTAssertTrue(shouldObscure(track, onFrame: 2), "the would-be flanker has no evidence of its own")
        XCTAssertTrue(shouldObscure(track, onFrame: 1),
                      "and the dip beside it stays covered — no bridge without two genuine flankers")
    }

    /// **THE LEGACY SCORE-CHANNEL RESIDUAL, PINNED HONESTLY** (the companion to the rewritten-record pin
    /// below). A timeline sealed before the corroboration field existed carries only the reported
    /// similarity — for a no-match observation the roster-wide bar-ignoring best, which a stranger can sit
    /// above via a tier template or a large roster. On such a record the floor falls back to that number
    /// and reads through the contamination; the embeddings are zeroed, so per-person evidence cannot be
    /// reconstructed. Bounded by the Light-Table dwell; detecting such records heuristically is a
    /// PROPOSAL, deliberately not implemented here.
    func test_legacyContaminatedChannel_residual_stillReadsClear() {
        let track = keptTrack([obs(0, sim: 0.6, match: true), obs(1, sim: 0.6, match: true),
                               obs(10, sim: 0.50)])   // corroboration nil: the legacy record shape
        XCTAssertFalse(shouldObscure(track, onFrame: 10),
                       "a legacy record's 0.50 clears the floor even though it may be a tier-template or "
                       + "roster-wide artefact — the residual this test says out loud")
    }

    // MARK: - The bridge
    //
    // G12 RESTATEMENT, FOR THE WHOLE SECTION. Two genuine flankers in one clean segment are two ANCHORS,
    // so the segment qualifies and BACKFILL now carries the dip — the bridge would never be reached. To
    // pin the BRIDGE itself, every fixture here puts a JUMP barrier between the dip and one flanker: the
    // dip's segment then holds one anchor (non-qualifying, nothing backfills), while `isBridged` — which
    // reads flankers across barriers, it knows nothing of segments — still sees both genuine sightings.
    // The bridge is exactly what still carries a short dip across a barrier; the corridor and 3-frame pins
    // hold under the same geometry.

    func test_bridge_aOneFrameDipStaysClear() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(1, sim: 0.1),
                               obs(2, sim: 0.5, match: true, rect: farRect(2))])
        XCTAssertFalse(shouldObscure(track, onFrame: 1),
                       "a one-frame dip between two genuine sightings rides the bridge — here across a "
                       + "jump barrier, where backfill cannot carry it")
        // And it is the BRIDGE that carried it, not the backfill — the accounting says which.
        let stats = VideoTrackTimeline(tracks: [track]).clearanceStats()
        XCTAssertEqual(stats.bridgeHeldObservations, 1)
        XCTAssertEqual(stats.backfilledObservations, 0)
    }

    func test_bridge_aTwoFrameDipStaysClear() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(1, sim: 0.1), obs(2, sim: 0.1),
                               obs(3, sim: 0.5, match: true, rect: farRect(3))])
        XCTAssertFalse(shouldObscure(track, onFrame: 1))
        XCTAssertFalse(shouldObscure(track, onFrame: 2),
                       "two frames of daylight is the bound — the same 2 as maxHeldMisses")
    }

    /// **THE 3-FRAME DIP BLURS WHOLE, MIDDLE INCLUDED.** The middle frame of a three-dip sits two frames
    /// from a genuine sighting on EACH side; a per-side distance rule would clear it and leave the dip
    /// blinking blur-clear-blur. The bound is on the daylight BETWEEN the flankers, so the whole run blurs.
    func test_bridge_aThreeFrameDipBlursWhole() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(1, sim: 0.1), obs(2, sim: 0.1),
                               obs(3, sim: 0.1), obs(4, sim: 0.5, match: true, rect: farRect(4))])
        XCTAssertTrue(shouldObscure(track, onFrame: 1))
        XCTAssertTrue(shouldObscure(track, onFrame: 2),
                      "the MIDDLE of a three-frame dip must blur — this is the mutation check on the bound")
        XCTAssertTrue(shouldObscure(track, onFrame: 3))
    }

    /// **BRIDGES CANNOT CHAIN.** A bridged observation renders clear but is NOT evidence, so it can never
    /// flank another dip — otherwise alternating sub-floor stretches would daisy-chain into a corridor and
    /// the floor would clear exactly the stretch it exists to blur.
    func test_bridge_cannotChainIntoACorridor() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(1, sim: 0.1), obs(2, sim: 0.1),
                               obs(3, sim: 0.1), obs(4, sim: 0.1),
                               obs(5, sim: 0.5, match: true, rect: farRect(5))])
        for frame in 1...4 {
            XCTAssertTrue(shouldObscure(track, onFrame: frame),
                          "frame \(frame): a four-frame sub-floor run must blur end to end — no frame in it "
                          + "may borrow clearance from another bridged frame")
        }
    }

    /// A flanker must itself render clear on its own evidence: an association-ambiguous observation ships
    /// obscured, so it cannot vouch for a neighbouring dip however high it scored. (Unchanged by G12: the
    /// ambiguous observation is itself a barrier, and the one genuine anchor left cannot qualify a segment.)
    func test_bridge_ambiguousFlankerDoesNotBridge() {
        let track = keptTrack([obs(0, sim: 0.5, ambiguous: true), obs(1, sim: 0.1),
                               obs(2, sim: 0.5, match: true)])
        XCTAssertTrue(shouldObscure(track, onFrame: 0), "ambiguous frames stay covered, as ever")
        XCTAssertTrue(shouldObscure(track, onFrame: 1),
                      "no bridge across a dip whose left flanker does not itself render clear")
    }

    // MARK: - Interior gaps on a kept track

    /// The recognised-person blink is unchanged: a gap between two corroborated sightings stays clear.
    func test_gap_betweenCorroboratedSightings_staysClear() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(2, sim: 0.5, match: true)])
        XCTAssertNil(obscuringBox(track, onFrame: 1),
                     "holding here would newly blur a recognised face across a detector blink")
    }

    /// A gap inside an uncorroborated stretch holds the previous box obscured — the A67 interior hold,
    /// extended to the frames of a kept track whose clearance the floor has withdrawn. (G12 restatement:
    /// the closing anchor sits behind a JUMP barrier, so the stretch's segment holds one anchor and
    /// backfill cannot clear it — contiguous, the two anchors would now legitimately open the stretch up.)
    func test_gap_insideAnUncorroboratedStretch_holdsObscured() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(1, sim: 0.07),
                               obs(3, sim: 0.07), obs(4, sim: 0.5, match: true, rect: farRect(4))])
        // The two sub-floor observations are unbridged (three frames of daylight between the genuine
        // sightings at 0 and 4), so the stretch blurs...
        XCTAssertTrue(shouldObscure(track, onFrame: 1))
        XCTAssertTrue(shouldObscure(track, onFrame: 3))
        // ...and the gap inside it holds the last box rather than opening a one-frame window.
        XCTAssertEqual(obscuringBox(track, onFrame: 2), rect(1),
                       "the gap frame must hold the previous box obscured, verbatim")
    }

    /// Mixed flanks fail closed: one corroborated neighbour is not enough to clear a frame that carries no
    /// evidence of its own. (Unchanged by G12: one anchor cannot qualify a segment.)
    func test_gap_withOneUncorroboratedSide_holdsObscured() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(2, sim: 0.07)])
        XCTAssertEqual(obscuringBox(track, onFrame: 1), rect(0),
                       "a gap flanked corroborated-left, sub-floor-right holds obscured — fail closed")
    }

    /// **A GAP IS NEVER BRIDGED CLEAR.** A bridged neighbour renders clear but is not evidence, so the gap
    /// beside it still holds — the bridge absorbs observed dips, never unobserved frames. (G12
    /// restatement: the right anchor sits behind a JUMP barrier so the dip is bridged, not backfilled;
    /// the companion test below pins the contiguous shape, where the gap now legitimately clears.)
    func test_gap_besideABridgedObservation_stillHoldsObscured() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(1, sim: 0.1),
                               obs(3, sim: 0.5, match: true, rect: farRect(3))])
        XCTAssertFalse(shouldObscure(track, onFrame: 1),
                       "the observed dip itself is bridged (two frames of daylight between the sightings)")
        XCTAssertEqual(obscuringBox(track, onFrame: 2), rect(1),
                       "the unobserved frame beside it is not — a detector gap is cleared only by "
                       + "neighbours that stand clear themselves, and a bridged frame does not")
    }

    /// **G12 — A GAP INSIDE A BACKFILLED SEGMENT DOES NOT FLICKER.** The same shape WITHOUT the barrier:
    /// the segment qualifies (two anchors), the observed dip clears by BACKFILL, and the unobserved frame
    /// between two frames the segment ships clear ships clear too — `obscuringBox` consults the same index
    /// as `shouldObscure`, so the render cannot blink blur-clear-blur inside a cleared stretch.
    func test_gap_insideABackfilledSegment_staysClear() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(1, sim: 0.1),
                               obs(3, sim: 0.5, match: true)])
        let timeline = VideoTrackTimeline(tracks: [track])
        XCTAssertFalse(shouldObscure(track, onFrame: 1), "the observed dip clears via backfill")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 2).isEmpty,
                      "the unobserved frame between two cleared frames must not flash a box")
        let stats = timeline.clearanceStats()
        XCTAssertEqual(stats.backfilledObservations, 1)
        XCTAssertEqual(stats.bridgeHeldObservations, 0,
                       "a backfilled observation must not count as bridged — the accounting lie the G12 "
                       + "gate found in the old else-arm")
    }

    /// PAST THE LAST SIGHTING a kept track still contributes nothing, even when its tail was demoted —
    /// there is no observation, so there is no box to show clear and none to hold; the deliberate,
    /// documented edge of the interior-only rule.
    func test_keptTrack_pastTheLastSighting_contributesNoBox() {
        let track = keptTrack([obs(0, sim: 0.5, match: true), obs(1, sim: 0.07)])
        XCTAssertTrue(shouldObscure(track, onFrame: 1), "the demoted tail blurs on its own frame")
        XCTAssertNil(obscuringBox(track, onFrame: 2), "but nothing is held past the last sighting")
        XCTAssertNil(obscuringBox(track, onFrame: 3))
    }

    // MARK: - The promotion floor (A87, finalize)

    /// A single matched observation no longer promotes a track — the pure chance-single-frame class. The
    /// device pull shows zero single-match promotions across all 8 kept tracks, so this costs nothing.
    func test_promotion_aSingleMatchDoesNotPromote() {
        XCTAssertEqual(VideoTrackAnalyser.minPromotionMatches, 2, "the floor this test is written against")
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        let frames: [[RecognizedFace]?] = [
            [face(rect: box, match: false, sim: 0.1)],
            [face(rect: box, match: true, sim: 0.6)],
            [face(rect: box, match: false, sim: 0.1)],
        ]
        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<3 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        XCTAssertEqual(timeline.tracks[0].verdict, .obscure,
                       "one matched frame is not enough evidence to name a whole track")
        XCTAssertNil(timeline.tracks[0].personID)
        for frame in 0..<3 {
            XCTAssertEqual(timeline.blurBoxes(onFrame: frame), [box])
        }
    }

    func test_promotion_twoMatchesPromote() {
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        let frames: [[RecognizedFace]?] = [
            [face(rect: box, match: true, sim: 0.6)],
            [face(rect: box, match: true, sim: 0.6)],
        ]
        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<2 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks[0].verdict, .keep)
        XCTAssertEqual(timeline.tracks[0].personID, personA)
        XCTAssertTrue(timeline.blurBoxes(onFrame: 0).isEmpty)
        XCTAssertTrue(timeline.blurBoxes(onFrame: 1).isEmpty)
    }

    // MARK: - G11: promotion is person-scoped

    /// **TWO MATCHES OF DIFFERENT PEOPLE NEVER PROMOTE — the Mary Anne shape, device-proven.** The old
    /// rule counted matches of ANY person against the floor and named the track after whoever matched
    /// LAST, so a walker was promoted as an absent enrolled person on two single-frame flukes against two
    /// different people. Person-scoped, each person has one qualifying match: nobody reaches the floor and
    /// the track obscures.
    func test_promotion_twoMatchesOfDifferentPeople_doNotPromote() {
        let personB = UUID()
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        let frames: [[RecognizedFace]?] = [
            [face(rect: box, match: true, sim: 0.6)],               // one fluke against personA
            [face(rect: box, match: true, sim: 0.6, of: personB)],  // one fluke against personB
            [face(rect: box, match: false, sim: 0.1)],
        ]
        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<3 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        XCTAssertEqual(timeline.tracks[0].verdict, .obscure,
                       "one fluke each against two people is not two pieces of evidence about one person")
        XCTAssertNil(timeline.tracks[0].personID)
        XCTAssertNil(timeline.tracks[0].personName)
        for frame in 0..<3 { XCTAssertEqual(timeline.blurBoxes(onFrame: frame), [box]) }
    }

    /// **AN EXACT TIE AT THE TOP PROMOTES NOBODY.** Two people with equal qualifying claims on one track
    /// is no identity at all — the fail-closed reading. The old rule would have kept this track under
    /// whichever of the two happened to match LAST.
    func test_promotion_exactTieAtTheTop_obscures() {
        let personB = UUID()
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        let frames: [[RecognizedFace]?] = [
            [face(rect: box, match: true, sim: 0.6)],
            [face(rect: box, match: true, sim: 0.6, of: personB)],
            [face(rect: box, match: true, sim: 0.6)],
            [face(rect: box, match: true, sim: 0.6, of: personB)],
        ]
        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<4 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        XCTAssertEqual(timeline.tracks[0].verdict, .obscure)
        XCTAssertNil(timeline.tracks[0].personID, "a 2:2 tie asserts no identity — fail closed")
        for frame in 0..<4 { XCTAssertEqual(timeline.blurBoxes(onFrame: frame), [box]) }
    }

    /// **SUB-FLOOR MATCHES CANNOT PROMOTE, AND THE ANALYSER TRUSTS THE ENGINE FOR IT.** Below the
    /// identification floor the engine never scores a face: it returns `isMatch: false` with
    /// `belowSizeFloor: true` (G10), so by construction no sub-floor observation can qualify — however
    /// often the person is really there. The analyser adds NO width term of its own (the floor guarantee
    /// lives in the engine, the single source), and this pins that a track made of nothing but such
    /// refusals seals obscure with no identity.
    func test_promotion_subFloorRefusals_neverPromote_theAnalyserTrustsTheEngine() {
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)   // width irrelevant: the FLAG is the fact
        let refused = RecognizedFace(rect: box, isMatch: false, personName: nil, similarity: 0,
                                     personID: nil, belowSizeFloor: true)
        let frames: [[RecognizedFace]?] = [[refused], [refused]]
        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<2 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        XCTAssertEqual(timeline.tracks[0].verdict, .obscure)
        XCTAssertNil(timeline.tracks[0].personID)
        XCTAssertEqual(timeline.tracks[0].observations.map(\.belowSizeFloor), [true, true],
                       "the refusal is sealed per observation, exactly as the engine flagged it")
        for frame in 0..<2 { XCTAssertEqual(timeline.blurBoxes(onFrame: frame), [box]) }
    }

    /// **THE SEAL AND THE IDENTITY COME FROM THE ONE ARGMAX.** P with two qualifying matches vs Q with one
    /// promotes P, names the track off P's own qualifying observation, AND seals P's bare-channel column
    /// as every observation's corroboration. Promoting the argmax while sealing the LAST match's column
    /// (what the removed last-match-wins fields would have fed) would put P's name over Q's evidence —
    /// misaligned, worse than the any-person rule this replaced. (G12 restatement: Q's frame now sits
    /// behind a GAP barrier — 28 dark frames — so no qualifying segment carries it and the evidence rules
    /// are what blur it; contiguous, a clean segment could legitimately backfill the frame.)
    func test_promotion_argmaxWins_andTheSealIsThatPersonsColumn() {
        let personB = UUID()
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        var frames: [[RecognizedFace]?] = [
            [face(rect: box, match: true, sim: 0.60, bareBests: [personA: 0.60, personB: 0.20])],
            [face(rect: box, match: true, sim: 0.58, bareBests: [personA: 0.58, personB: 0.21])],
        ]
        // Frames 2–29: the detector ran and found nobody (joinable inside the expiry horizon, over the
        // gap barrier).
        for _ in 2..<30 { frames.append([]) }
        // Q matches LAST — under the old rule this frame would have named the whole track.
        frames.append([face(rect: box, match: true, sim: 0.70, bareBests: [personA: 0.15, personB: 0.70],
                            of: personB, name: "Quinn")])
        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<frames.count { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        let track = timeline.tracks[0]
        XCTAssertEqual(track.verdict, .keep)
        XCTAssertEqual(track.personID, personA, "P's two qualifying matches beat Q's one — argmax, not last")
        XCTAssertEqual(track.personName, "Carl", "the name comes from a qualifying observation OF P")
        XCTAssertEqual(track.observations.map(\.corroboration), [0.60, 0.58, 0.15],
                       "every observation seals P's OWN bare-channel column — the same person the verdict "
                       + "asserts, never the last match's")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 0).isEmpty)
        XCTAssertTrue(timeline.blurBoxes(onFrame: 1).isEmpty)
        XCTAssertEqual(timeline.blurBoxes(onFrame: 30), [box],
                       "Q's frame carries no evidence FOR P (a match of a different person, bare 0.15) — "
                       + "it blurs under P's verdict")
    }

    /// **A MATCH THAT NAMES NOBODY COUNTS FOR NOBODY.** `RecognizedFace.personID` is optional-chained off
    /// the match result in the engine (`RecognitionEngine.recognise`), so an `isMatch` face with a nil id
    /// is constructible; it must feed no one's tally. Two of them plus one genuine qualifying match still
    /// promote nothing — under the old rule this track KEPT (three matches, identity from the last one).
    func test_promotion_matchWithNilPersonID_countsForNobody() {
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        let anonymousMatch = RecognizedFace(rect: box, isMatch: true, personName: nil,
                                            similarity: 0.6, personID: nil)
        let frames: [[RecognizedFace]?] = [
            [anonymousMatch],
            [anonymousMatch],
            [face(rect: box, match: true, sim: 0.6)],   // one genuine qualifying match of personA
        ]
        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<3 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        XCTAssertEqual(timeline.tracks[0].verdict, .obscure,
                       "two anonymous matches are evidence about NO person, and personA has only one")
        XCTAssertNil(timeline.tracks[0].personID)
    }

    /// **G11 CHANGES NO EPOCH INPUT AND NO DIAL** — the mirror of `RuleEpochReconcileTests`'
    /// `test_epochInputs_areTheRenderTimeDialsOnly`: person-scoping, like the promotion floor and the
    /// identification floor, is an ANALYSIS-time rule — sealed into the timeline, unreachable by a
    /// re-render — so no floor and no person-scope flag may appear in the epoch, and the promotion floor
    /// itself stays 2. (G12 later ADDED its render-time backfill dials — the count and the positive pins
    /// live in `RuleEpochReconcileTests`; what this keeps pinning is that the ANALYSIS dials stay out.)
    func test_epochInputs_carryNoPersonScopeFlag_andThePromotionFloorStaysTwo() {
        let joined = VideoVerdictRuleEpoch.inputs.joined(separator: " ")
        XCTAssertTrue(joined.contains("corroborationFloor="))
        XCTAssertTrue(joined.contains("maxHeldMisses="))
        XCTAssertFalse(joined.contains("identificationFloor"))
        XCTAssertFalse(joined.contains("minPromotionMatches"))
        XCTAssertEqual(VideoTrackAnalyser.minPromotionMatches, 2)
    }

    // MARK: - Sealing the corroboration score (Pass 1 end to end)

    /// **`finalize` SEALS EXACTLY THE PROMOTED PERSON'S BARE-CHANNEL SCORE, PER OBSERVATION.** The
    /// recognizer hands each face its per-person bare bests; the analyser retains them in memory and, once
    /// the track promotes to personA, seals `bareBests[personA]` (and nothing about anyone else) as each
    /// observation's corroboration. The contaminated reported similarity is sealed verbatim beside it and
    /// ignored by clearance; a frame whose only strength is a raw score against someone/something else
    /// blurs, and the render, the sealed record, and the A87 sizing all agree.
    func test_pass1_sealsPromotedPersonsBareChannel_andClearanceReadsIt() {
        let personB = UUID()
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        var frames: [[RecognizedFace]?] = [
            [face(rect: box, match: true, sim: 0.60, bareBests: [personA: 0.60, personB: 0.20])],
            [face(rect: box, match: true, sim: 0.58, bareBests: [personA: 0.58])],
            // The handoff-instant shape: no match, moderate BARE evidence for personA — clears.
            [face(rect: box, match: false, sim: 0.35, bareBests: [personA: 0.35])],
        ]
        // Frames 3–29: detector ran, found nobody (the track stays joinable inside the expiry horizon,
        // 45). G12 restatement: 27 dark frames exceed `ContinuityBackfill.maxGapFrames` (20), so the
        // stranger lands in its own anchorless segment and it is the FLOOR — the thing under test — that
        // covers it; a short gap would now let the anchors legitimately backfill the frame.
        for _ in 3..<30 { frames.append([]) }
        // Frame 30: the swapped-in stranger — reported similarity 0.50 (a raw tier-template / other-person
        // artefact, the impostor band), but bare-vs-personA is 0.10.
        frames.append([face(rect: box, match: false, sim: 0.50, bareBests: [personA: 0.10, personB: 0.50])])

        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<frames.count { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        let track = timeline.tracks[0]
        XCTAssertEqual(track.verdict, .keep)
        XCTAssertEqual(track.personID, personA)
        XCTAssertEqual(track.observations.map(\.corroboration), [0.60, 0.58, 0.35, 0.10],
                       "each observation seals the PROMOTED person's bare best — nobody else's")
        XCTAssertEqual(track.observations.map(\.similarity), [0.60, 0.58, 0.35, 0.50],
                       "the reported similarity is sealed verbatim beside it (append-only truth)")

        XCTAssertTrue(timeline.blurBoxes(onFrame: 0).isEmpty)
        XCTAssertTrue(timeline.blurBoxes(onFrame: 1).isEmpty)
        XCTAssertTrue(timeline.blurBoxes(onFrame: 2).isEmpty,
                      "moderate bare evidence for the promoted person clears — the handoff-instant shape")
        XCTAssertEqual(timeline.blurBoxes(onFrame: 30), [box],
                       "the stranger's 0.50 is not evidence for personA — the impostor band stays covered")

        let stats = timeline.clearanceStats()
        XCTAssertEqual(stats.floorDemotedObservations, 1, "frame 30, and only frame 30, was demoted")
        XCTAssertEqual(stats.bridgeHeldObservations, 0)
        XCTAssertEqual(stats.backfilledObservations, 0)
        XCTAssertEqual(stats.gapBarriers, 1, "the dark stretch is the barrier that isolates the stranger")
    }

    /// An OBSCURE track seals no corroboration: there is no promoted person to scope the evidence to, and
    /// the verdict blurs its every frame regardless.
    func test_pass1_obscureTrack_sealsNoCorroboration() {
        let personB = UUID()
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        let frames: [[RecognizedFace]?] = [
            [face(rect: box, match: false, sim: 0.28, bareBests: [personA: 0.28, personB: 0.22])],
            [face(rect: box, match: false, sim: 0.25, bareBests: [personA: 0.25])],
        ]
        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<2 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks[0].verdict, .obscure)
        XCTAssertEqual(timeline.tracks[0].observations.map(\.corroboration), [nil, nil])
    }

    // MARK: - A88: the sealed record is append-only truth

    /// An ambiguous observation on a KEPT track survives `finalize` exactly as recorded — similarity,
    /// `isMatch` and the ambiguity flag all untouched. The old rewrite made it a match at the track's best
    /// score, which is precisely the falsified record the corroboration floor cannot read through.
    func test_rewriteRemoval_ambiguousObservationSealsAsRecorded() {
        // Two tracks stand close (x=10 and x=18, IoU 0.43 — both over `continueIoU`). Frame 1's single
        // detection lands exactly between them, tied at IoU 0.667 against each, so it is flagged ambiguous
        // and joins one; the same box then matches confidently twice, so the winner is KEPT with the
        // non-matching ambiguous observation still inside it. Whichever track wins the tie, the winner is
        // the kept one — nothing below depends on which.
        let a = CGRect(x: 10, y: 10, width: 20, height: 20)
        let b = CGRect(x: 18, y: 10, width: 20, height: 20)
        let between = CGRect(x: 14, y: 10, width: 20, height: 20)
        let frames: [[RecognizedFace]?] = [
            [face(rect: a, match: false, sim: 0.1), face(rect: b, match: false, sim: 0.1)],
            [face(rect: between, match: false, sim: 0.1)],
            [face(rect: between, match: true, sim: 0.6)],
            [face(rect: between, match: true, sim: 0.6)],
        ]
        var analyser = VideoTrackAnalyser(recognizer: ProbeScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<4 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        let kept = timeline.tracks.filter { $0.verdict == .keep }
        XCTAssertEqual(kept.count, 1, "two confident matches must still produce exactly one keep track")
        let ambiguous = kept.flatMap(\.observations).filter(\.associationAmbiguous)
        XCTAssertEqual(ambiguous.count, 1,
                       "the near-tie fixture must genuinely seal ONE ambiguous observation on the kept "
                       + "track, or this test pins nothing")
        for obs in ambiguous {
            XCTAssertFalse(obs.isMatch, "an ambiguous observation must not be rewritten into a match")
            XCTAssertEqual(obs.similarity, 0.1,
                           "the recorded score must survive — not be inflated to the track's best")
            XCTAssertNil(obs.personID)
        }
        // And the frame stays covered: ambiguity obscures whatever the verdict says — including under
        // G12, whose index never contains an ambiguous observation.
        let backfill = timeline.continuityBackfill()
        for track in kept {
            for obs in track.observations where obs.associationAmbiguous {
                XCTAssertTrue(track.shouldObscure(onFrame: obs.frameIndex, backfill: backfill))
            }
        }
    }

    /// **THE KNOWN RESIDUAL, PINNED HONESTLY.** A timeline sealed BEFORE A88 may carry rewritten
    /// observations — matches at the track's best score on frames that never matched anything. The floor
    /// reads those falsified scores and cannot un-falsify them, so such a record ships clear. The exposure
    /// is bounded (old clips live only on the Light Table for the dwell; the field clip itself carried no
    /// rewrites, atBest=1), and `VideoIdentityProgressionReport`'s `atBest` field is the tell. Detecting
    /// rewritten records heuristically is a PROPOSAL, deliberately not implemented here.
    func test_legacyRewrittenRecord_residual_stillReadsClear() {
        let rewritten = keptTrack((0..<10).map { obs($0, sim: 0.62, match: true) })
        let timeline = VideoTrackTimeline(tracks: [rewritten])
        for frame in 0..<10 {
            XCTAssertTrue(timeline.blurBoxes(onFrame: frame).isEmpty,
                          "a legacy rewrite carries the track's best score on every frame — the floor "
                          + "cannot see through it, and this test says so out loud")
        }
    }

    // MARK: - Editorial reveal

    /// Show-anyway bypasses the floor by design: it is the user's explicit whole-track call, asserts no
    /// identity, and Stream publish re-obscures it regardless — there is no identity claim to corroborate.
    func test_editorialReveal_bypassesTheFloor() {
        let stranger = VideoTrack(id: UUID(),
                                  observations: (0..<5).map { obs($0, sim: 0.07) },
                                  personID: nil, personName: nil, verdict: .obscure)
        let revealed = VideoTrackTimeline(tracks: [stranger]).applyingEditorialReveal(trackID: stranger.id)

        for frame in 0..<5 {
            XCTAssertTrue(revealed.blurBoxes(onFrame: frame).isEmpty,
                          "frame \(frame): every observation is sub-floor and every one ships clear — the "
                          + "reveal is editorial, not evidential")
        }
        XCTAssertNil(revealed.tracks[0].personID, "and it asserts no identity")
    }

    /// The one thing a reveal does not override is association ambiguity — unchanged from before.
    func test_editorialReveal_ambiguousFrameStillBlurs() {
        let stranger = VideoTrack(id: UUID(),
                                  observations: [obs(0, sim: 0.07), obs(1, sim: 0.07, ambiguous: true)],
                                  personID: nil, personName: nil, verdict: .obscure)
        let revealed = VideoTrackTimeline(tracks: [stranger]).applyingEditorialReveal(trackID: stranger.id)
        XCTAssertTrue(revealed.blurBoxes(onFrame: 0).isEmpty)
        XCTAssertEqual(revealed.blurBoxes(onFrame: 1), [rect(1)])
    }

    // MARK: - Regression: the well-seen clip

    /// The 99fb4852 shape — one person, well seen, matched throughout (41/41 on the device replay). Every
    /// frame corroborates itself, so the floor changes nothing: all 41 clear, before and after.
    func test_regression_wellSeenSinglePersonClip_isUntouched() {
        let sims: [Double] = (0..<41).map { 0.4 + Double($0 % 5) * 0.05 }   // 0.40...0.60, all at/above floor
        let track = keptTrack(sims.enumerated().map { obs($0.offset, sim: $0.element, match: true) })
        let timeline = VideoTrackTimeline(tracks: [track])

        for frame in 0..<41 {
            XCTAssertTrue(timeline.blurBoxes(onFrame: frame).isEmpty,
                          "frame \(frame) of a well-seen clip must stay clear — the floor is not a recall tax "
                          + "on corroborated footage")
        }
        XCTAssertEqual(timeline.clearanceStats(), VideoTrackTimeline.ClearanceStats(segments: 1),
                       "nothing demoted, nothing bridged, nothing for the backfill to carry — the one "
                       + "continuity segment the promoted track forms holds only anchors")
    }

    // MARK: - The A87 sizing

    /// Every disposition counted exactly once — BACKFILLED first, then bridged, then demoted — and
    /// ambiguous observations skipped (obscured before the floor existed). The fixture stages all four:
    /// a backfilled dip inside a two-anchor segment, a bridged dip isolated by jump barriers, a demoted
    /// stretch behind a gap barrier, and an ambiguous observation. The partition invariant at the end is
    /// the one the diag line states.
    func test_clearanceStats_countBackfilledBridgedAndDemoted_andSkipAmbiguous() {
        let track = keptTrack([
            obs(0, sim: 0.5, match: true),                       // anchor, alone: jump barriers both sides
            obs(1, sim: 0.1, rect: farRect(1)),                  // BRIDGED: its own anchorless segment, but
                                                                 //   flankers at 0 and 2 with 1 frame of daylight
            obs(2, sim: 0.5, match: true),                       // anchor — opens the qualifying segment 2..4
            obs(3, sim: 0.1),                                    // BACKFILLED (two-anchor segment)
            obs(4, sim: 0.5, match: true),                       // anchor — closes it
            obs(40, sim: 0.07, rect: rect(4)),                   // DEMOTED: 35-frame gap barrier, anchorless
            obs(41, sim: 0.07, ambiguous: true, rect: rect(4))   // ambiguous: not counted
        ])
        let stats = VideoTrackTimeline(tracks: [track]).clearanceStats()
        XCTAssertEqual(stats.backfilledObservations, 1)
        XCTAssertEqual(stats.bridgeHeldObservations, 1)
        XCTAssertEqual(stats.floorDemotedObservations, 1)
        XCTAssertEqual(stats.ambiguityHolds, 1)
        XCTAssertEqual(stats.jumpBarriers, 2)
        XCTAssertEqual(stats.gapBarriers, 1)
        XCTAssertEqual(stats.segments, 4)
        XCTAssertEqual(stats.anchorlessSegments, 3)
        // THE PARTITION INVARIANT: demoted + bridged + backfilled = the evidence-less non-ambiguous
        // observations on kept tracks (three of them here), each in exactly one bucket.
        XCTAssertEqual(stats.floorDemotedObservations + stats.bridgeHeldObservations
                        + stats.backfilledObservations, 3)
    }

    /// Obscure and editorial tracks contribute nothing — the floor only ever takes back a KEPT track's
    /// clearance, so only kept tracks can have anything demoted or bridged.
    func test_clearanceStats_ignoreObscureAndEditorialTracks() {
        let stranger = VideoTrack(id: UUID(), observations: [obs(0, sim: 0.07)],
                                  personID: nil, personName: nil, verdict: .obscure)
        var editorial = VideoTrack(id: UUID(), observations: [obs(0, sim: 0.07)],
                                   personID: nil, personName: nil, verdict: .keep)
        editorial.editorialReveal = true
        let stats = VideoTrackTimeline(tracks: [stranger, editorial]).clearanceStats()
        XCTAssertEqual(stats, VideoTrackTimeline.ClearanceStats())
    }

    // MARK: - The A87 diag section

    /// **EVERY A87 FIELD REACHES THE LINE, INCLUDING ON A RENDER THAT THREW** — the same fixed-shape
    /// contract A69, A70 and A82F hold to: two device runs diff field-by-field, and a line whose fields
    /// come and go cannot be diffed at all. G12 adds its OWN sibling section beside A87 (so the A87
    /// section stays byte-identical between pre- and post-G12 lines) under the same fixed-shape contract.
    func test_a87DiagSection_presentWithNumbers_onCleanAndFailedLines() {
        let clean = VideoRenderWorker.diagLine(VideoRenderWorker.RenderDiag())
        XCTAssertTrue(clean.contains("A87[demoted=0 bridged=0]"),
                      "an all-zero A87 section still prints every field; got: \(clean)")
        XCTAssertTrue(clean.contains("G12[backfilled=0 segs=0 anchorless=0 heldAmb=0 heldJump=0 "
                                     + "heldGap=0 heldRival=0 heldEdge=0]"),
                      "an all-zero G12 section still prints every field; got: \(clean)")

        let measured = VideoRenderWorker.RenderDiag()
        measured.a87FloorDemoted = 272
        measured.a87BridgeHeld = 3
        measured.g12Backfilled = 619
        measured.g12Segments = 2
        measured.g12Anchorless = 1
        measured.g12HeldAmb = 4
        measured.g12HeldJump = 1
        measured.g12HeldGap = 2
        measured.g12HeldRival = 5
        measured.g12HeldEdge = 6
        let line = VideoRenderWorker.diagLine(measured)
        XCTAssertTrue(line.contains("A87[demoted=272 bridged=3]"),
                      "the A87 section stays byte-identical to its pre-G12 shape; got: \(line)")
        XCTAssertTrue(line.contains("G12[backfilled=619 segs=2 anchorless=1 heldAmb=4 heldJump=1 "
                                    + "heldGap=2 heldRival=5 heldEdge=6]"), "got: \(line)")
        XCTAssertTrue(line.contains("A82F["), "A87/G12 must not have displaced A82F")
        XCTAssertTrue(line.contains("P2[wall="), "A87/G12 must not have displaced P2")

        let failed = VideoRenderWorker.RenderDiag()
        failed.a87FloorDemoted = 41
        failed.g12Backfilled = 7
        failed.error = "the movie produced no frames"
        let failedLine = VideoRenderWorker.diagLine(failed)
        XCTAssertTrue(failedLine.contains("A87[demoted=41 bridged=0]"),
                      "the clearance section must survive a failure")
        XCTAssertTrue(failedLine.contains("G12[backfilled=7 segs=0 anchorless=0 heldAmb=0 heldJump=0 "
                                          + "heldGap=0 heldRival=0 heldEdge=0]"),
                      "the backfill section must survive a failure")
        XCTAssertTrue(failedLine.contains("OUTCOME=FAILED"))
    }
}

// MARK: - Scripted recognizer

/// Local scripted recognizer (the analyser suite's own is file-private). `nil` = the detector threw;
/// `[]` = it ran and found nothing.
private final class ProbeScriptedRecognizer: VideoFrameRecognizing, @unchecked Sendable {
    private let frames: [[RecognizedFace]?]
    private var index = 0
    init(frames: [[RecognizedFace]?]) { self.frames = frames }
    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]? {
        defer { index += 1 }
        return index < frames.count ? frames[index] : []
    }
}
