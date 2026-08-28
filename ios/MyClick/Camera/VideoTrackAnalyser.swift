import CoreGraphics
import Foundation
import RecognitionKit

/// Per-frame recognition used by Pass 1. Production uses `RecognitionEngine`; tests inject fixed faces.
/// Not `Sendable`: `RecognitionEngine` is a value type holding non-Sendable Vision collaborators; the
/// worker runs Pass 1 on a single serial queue, so concurrent access is not required.
protocol VideoFrameRecognizing {
    /// Fail-closed: `nil` means "cannot decide" (Pass 1 synthesises a whole-frame obscure).
    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]?
}

extension RecognitionEngine: VideoFrameRecognizing {
    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]? {
        recognizeStill(in: image, orientation: .up, against: roster)
    }
}

/// Pass 1 of the video render pipeline (PROTOCOL §8.14–8.15): stream frames once to detect faces,
/// associate them into person-tracks, match each observation against the roster, then produce one
/// whole-clip keep-or-obscure verdict per track. The verdict decides WHO a track is; which frames
/// render clear is decided per observation at render time (A87 — `VideoTrack.shouldObscure`), off the
/// evidence each observation actually recorded — a qualifying match of the promoted person, or the
/// corroboration score `finalize` seals per observation (the bare-channel cosine against that person).
///
/// Writes ONLY a compact `VideoTrackTimeline` — no pixels, and APPEND-ONLY TRUTH (A88): `finalize`
/// seals every observation exactly as Pass 1 recorded it. Pass 2 consumes the timeline to render.
///
/// Association is geometric (IoU continuity), mirroring enrolment's subject-track gate. Crossing /
/// near-tie IoU is marked `associationAmbiguous`; those observations render obscured whatever the
/// track's verdict, and the flag is sealed as raised — the pre-A88 backtrack rewrite that cleared it
/// (and inflated the observation's similarity to the track's best) falsified the exact record the A87
/// corroboration floor reads, so it is gone.
///
/// A track stops being JOINABLE once the detector has not seen it for `trackExpiryFrames` (A67). That horizon
/// is what keeps a track from spanning a whole clip — and what lets `VideoTrack.obscuringBox` hold a box
/// across a gap of ANY length inside a track's span without holding a stale one for minutes. An expired track
/// still competes for detections; it just cannot absorb one (see `AssociationCandidate`).
struct VideoTrackAnalyser {
    /// Minimum IoU to continue an existing track. Same ballpark as enrolment's subject-track gate
    /// (`EnrolmentModel.subjectTrackIoU = 0.3`); tune on device / bench if needed.
    static let continueIoU: Double = 0.3
    /// When the top two candidate tracks are within this IoU margin of each other, association is
    /// ambiguous (crossing) — the detection is still attached to the best track but flagged, and the
    /// flag is sealed as raised (A88): those observations render obscured on any non-editorial track,
    /// permanently, whatever the track's verdict says. Widening this margin therefore costs PERMANENT
    /// blur on the flagged frames, not a temporary hold — the pre-A88 backtrack that lifted the flag
    /// once identity re-established is gone (it falsified the record the corroboration floor reads).
    static let ambiguityMargin: Double = 0.08

    /// **A67 — HOW LONG A TRACK STAYS JOINABLE AFTER THE DETECTOR LAST SAW IT, in source frames.**
    /// The one number to tune when a bench exists. It is a FRAME count, not a duration: `ingest` is handed no
    /// timestamps, and threading PTS through Pass 1 to make it a duration is a bigger change than this is.
    /// Capture pins 30 fps for Good and Best and 60 for Better, so 45 frames is 1.5 s on the usual clip and
    /// 0.75 s on a 60 fps one.
    ///
    /// WHY A TRACK MUST EXPIRE AT ALL. `openTracks` was never pruned and IoU runs against `observations.last`,
    /// so a track last seen at frame 0 was still a live candidate at frame 900. A DIFFERENT person standing
    /// where the first one stood inherited their track — and with it their whole-clip verdict. The worst
    /// direction is the quiet one: if the newcomer is RECOGNISED, `finalize` gives the merged track a `keep`
    /// verdict, and the earlier stranger's frames come out CLEAR. Expiry is what stops one track spanning a
    /// clip. It is also what makes the unbounded in-span hold below safe: with no expiry, a track observed at
    /// frames 0 and 900 would hold a stale box across all 899 frames between them.
    ///
    /// WHY 45. Carl's own footage measured `A67[missedTrackFrames=33 longestGap=19 heldTrackFrames=14]` on a
    /// 92-frame clip: the longest run of frames the detector lost somebody it was mid-way through following
    /// was 19. 45 sits at 2.4x that, so the gaps this is meant to bridge are bridged with margin, while the
    /// window in which a stranger can inherit somebody's identity is 1.5 s rather than the whole clip. The
    /// upper bound is the one that is reasoned rather than measured: a walker covers roughly two metres in
    /// 1.5 s, which at ordinary framing is most of the frame width, so a DIFFERENT face landing inside the
    /// same box (IoU >= `continueIoU`) that soon means two people swapped places almost exactly — far rarer
    /// than the head-turn this bridges. **Confidence: moderate on the lower bound (one measured clip, one
    /// scene, one photographer) and low on the upper (reasoned, not measured).** Both want a bench run.
    ///
    /// THE TRADE, PLAINLY. Raise it and more real gaps stay covered, at the cost of a longer window for a
    /// wrong association. Lower it and associations get safer, at the cost of gaps past the horizon splitting
    /// into two tracks — the frames past the trailing hold in such a gap ship uncovered.
    ///
    /// IT ALSO CAPS A DIAGNOSTIC. `VideoTrackTimeline.MissedFrameStats.longestGap` can no longer exceed this
    /// by construction, because a longer gap is no longer one track. `expiredTrackCount` is the number to read
    /// instead when asking whether this value is biting.
    static let trackExpiryFrames = 45

    /// **A87/G11 — THE PROMOTION FLOOR: how many QUALIFYING MATCHES OF ONE ROSTER PERSON a track needs
    /// before `finalize` gives it a keep verdict.** One matched frame used to promote a whole track, which
    /// left the verdict standing on a single sample — the pure chance-single-frame class of false keep.
    /// Two kills that class at zero measured recall cost: across all 8 kept tracks on the device pull
    /// there is no single-match promotion, so nothing that keeps today stops keeping. G11 then made the
    /// count PERSON-SCOPED: matches of DIFFERENT people never add up (device-proven: a walker was promoted
    /// as an absent enrolled person on two any-person flukes), the promoted identity is the unique
    /// per-person argmax of qualifying matches, and an exact tie at the top promotes nobody — fail closed.
    /// This is a floor on the VERDICT; the per-observation corroboration floor (`VideoTrack.shouldObscure`)
    /// then decides which of a kept track's frames actually render clear.
    static let minPromotionMatches = 2

    private let recognizer: any VideoFrameRecognizing
    /// Tracks a new detection may JOIN. Expired tracks still compete for detections but cannot be joined —
    /// see `AssociationCandidate`.
    private var openTracks: [MutableTrack] = []
    /// Tracks the horizon above has closed. They keep every observation they gathered (Pass 2 needs them) and
    /// are re-merged in creation order by `finalize`. They stay in the association list as blockers: a
    /// detection can still WIN one, it just starts a fresh track instead of continuing it.
    private var expiredTracks: [MutableTrack] = []
    /// Creation order, so splitting the list in two cannot reorder the timeline `finalize` emits — the box
    /// arrays `blurBoxes` returns are in track order, and so are the poster's markers.
    private var nextTrackSequence = 0
    private var nextFrameIndex = 0

    /// A67 SIZING — how many tracks the expiry horizon closed on this clip. Instrumentation only.
    ///
    /// The number that says whether `trackExpiryFrames` is biting, and the reason it is needed is that the
    /// obvious diagnostic stopped being able to say: `longestGap` is now bounded by the horizon by
    /// construction, so it can never again report a gap the horizon refused to bridge. A high count against a
    /// low track count means people are being dropped and re-acquired rather than followed.
    private(set) var expiredTrackCount = 0

    /// A70 SIZING — how many frames took the fail-closed branch of `ingest`, i.e. the detector returned nil
    /// and the whole frame was put on a synthetic obscure track. Instrumentation only: nothing reads it back
    /// and a non-zero value alters no code path.
    ///
    /// It is the number that most cheaply distinguishes two clips whose obscure cost differs 3x with nothing
    /// else to explain it. A whole-frame box is the WIDEST box the obscurer can be handed, and the feather
    /// radius scales with box width, so a clip that fails closed often is paying for two full-resolution
    /// morphology + Gaussian chains on nearly every frame while one that never does may not even enter the
    /// obscurer (`SegmentationObscurer.render` early-returns on an empty box set).
    private(set) var failClosedFrames = 0

    init(recognizer: any VideoFrameRecognizing = RecognitionEngine(
        pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold))) {
        self.recognizer = recognizer
    }

    /// Convenience for production: wrap a `RecognitionEngine`.
    init(engine: RecognitionEngine) {
        self.init(recognizer: engine)
    }

    /// Ingest one upright frame. Fail-closed: a detector throw (`nil`) records a whole-frame obscure
    /// observation on a synthetic track so Pass 2 blurs the entire frame.
    mutating func ingest(frame: CGImage, roster: [EnrolledPerson]) {
        let frameIndex = nextFrameIndex
        nextFrameIndex += 1

        // A67 — EXPIRE FIRST, BEFORE ANYTHING IS MATCHED. A track the detector has not seen for
        // `trackExpiryFrames` stops being JOINABLE, so a new detection standing where somebody used to stand
        // starts its own track instead of inheriting theirs. It stays in the association list — see the
        // candidate comment below. Runs on the fail-closed path too (it is ahead of that branch's early
        // return), so a clip that fails closed for a long stretch still ages its real tracks out rather than
        // leaving them joinable behind the synthetic ones.
        expireStaleTracks(atFrame: frameIndex)

        guard let recognized = recognizer.recognize(in: frame, against: roster) else {
            failClosedFrames += 1        // A70 sizing only — the fail-closed behaviour below is unchanged
            var synthetic = MutableTrack(id: UUID(), sequence: takeSequence())
            synthetic.observations.append(VideoTrackObservation(
                frameIndex: frameIndex,
                rect: CGRect(x: 0, y: 0, width: frame.width, height: frame.height),
                isMatch: false,
                similarity: -1,
                personID: nil,
                personName: nil,
                associationAmbiguous: false))
            synthetic.bareBests.append(nil)   // the detector decided nothing — no per-person evidence
            openTracks.append(synthetic)
            return
        }

        // A67 REPAIR — EXPIRED TRACKS STILL COMPETE. Association is a greedy assignment over a candidate list,
        // and taking a candidate OUT of that list does not merely drop one pairing: it re-runs the whole
        // assignment, so a detection that used to land on the expired track lands on the next-best OPEN one
        // instead. That is a fail-OPEN, and a quiet one. A couple of qualifying matches of ONE person
        // promote an ENTIRE track (`finalize` keeps when a single roster person accounts for at least
        // `minPromotionMatches` qualifying matches — the person-scoped G11 rule),
        // so confident matches re-routed onto a stranger who has been in shot for two seconds hand their
        // whole span a `keep` verdict — and though the A87 floor would still demote the stranger's own
        // sub-floor frames at render, the verdict itself must not be up for inheritance.
        //
        // So expiry changes exactly one thing and not two: an expired track can still WIN a detection (which
        // keeps the assignment identical to the pre-horizon one), it just cannot ABSORB it. The winning
        // detection starts a fresh track carrying only its own frame. Net effect against no-expiry: the
        // expired track keeps its obscure verdict instead of being promoted, every other track's verdict is
        // untouched, and no box that existed before the horizon disappears.
        let candidates = associationCandidates()

        var trackTaken = Set<UUID>()
        var detectionTaken = Set<Int>()
        var pairs: [(det: Int, cand: Int, iou: Double)] = []
        for (di, face) in recognized.enumerated() {
            for (ci, candidate) in candidates.enumerated() {
                let overlap = BoxMerging.iou(face.rect, candidate.rect)
                if overlap >= Self.continueIoU {
                    pairs.append((di, ci, overlap))
                }
            }
        }
        pairs.sort { $0.iou > $1.iou }

        for pair in pairs {
            guard !detectionTaken.contains(pair.det), !trackTaken.contains(candidates[pair.cand].id)
            else { continue }
            let rivals = pairs.filter {
                $0.det == pair.det && $0.cand != pair.cand && !trackTaken.contains(candidates[$0.cand].id)
            }
            let ambiguous = rivals.contains { pair.iou - $0.iou <= Self.ambiguityMargin }
            let face = recognized[pair.det]
            detectionTaken.insert(pair.det)
            trackTaken.insert(candidates[pair.cand].id)
            guard let trackIdx = candidates[pair.cand].openIndex else {
                // The winner is EXPIRED — mint rather than continue. Appending here cannot invalidate the
                // `openIndex` values already held in `candidates`: a Swift array append does not move existing
                // elements, and `candidates` was built once, before this loop.
                let track = Self.newTrack(sequence: takeSequence(), frameIndex: frameIndex,
                                          face: face, ambiguous: ambiguous)
                openTracks.append(track)
                continue
            }
            openTracks[trackIdx].observations.append(Self.observation(
                frameIndex: frameIndex, face: face, ambiguous: ambiguous))
            openTracks[trackIdx].bareBests.append(face.bareBests)
            // G11 — no identity is written here. The old last-match-wins `MutableTrack.personID` let the
            // most recent match of ANYBODY name the whole track; identity is now derived at `finalize`
            // from the sealed observations themselves (the per-person qualifying tally).
        }

        for (di, face) in recognized.enumerated() where !detectionTaken.contains(di) {
            let track = Self.newTrack(sequence: takeSequence(), frameIndex: frameIndex,
                                      face: face, ambiguous: false)
            openTracks.append(track)
        }
    }

    /// Close Pass 1: emit the final timeline with whole-clip verdicts.
    ///
    /// Verdict rule (PROTOCOL §8.15, amended 2026-08-12; person-scoped since G11): a track is KEPT when a
    /// SINGLE roster person accounts for at least `minPromotionMatches` QUALIFYING matches on it — an
    /// observation that both cleared the threshold (`isMatch`) and names a person (`personID != nil`).
    /// Matches of different people never add up (the old any-person count promoted a walker as an absent
    /// enrolled person on two flukes, device-proven), a match carrying no personID counts toward NO ONE,
    /// and an exact tie at the top promotes nobody — fail closed, the track obscures. The verdict names
    /// WHO the track is — which frames render clear is decided per observation at render time by the A87
    /// corroboration floor (`VideoTrack.shouldObscure`).
    ///
    /// THE SEALED RECORD IS APPEND-ONLY TRUTH (A88). Observations are sealed exactly as Pass 1 recorded
    /// them — similarity, `isMatch`, `associationAmbiguous`, all untouched. This function used to rewrite
    /// a kept track's ambiguous observations to matches carrying `max(own, bestSimilarity)` and clear the
    /// flag ("backtrack correction"), which made a never-matched observation indistinguishable from the
    /// one that promoted the track — and falsified the exact record the corroboration floor reads, so the
    /// floor was defeatable while it existed. Timelines sealed BEFORE this change may still carry such
    /// rewritten observations; `VideoIdentityProgressionReport`'s `atBest` field is the tell for them.
    ///
    /// THE CORROBORATION SCORE IS FILLED HERE, AND THAT IS NOT A REWRITE (PROTOCOL §8.15 rule 3). The
    /// floor's evidence must be scoped to the person the track was promoted to, and that person is not
    /// known until this function decides the verdict — so each observation's per-person bare-channel
    /// bests are retained in memory across Pass 1 and exactly ONE entry (the promoted person's) is
    /// sealed per observation, as the separate `corroboration` field. The recorded evidence — match
    /// state, reported similarity, ambiguity flag — is untouched; a field written once at seal time
    /// from scores Pass 1 already computed falsifies nothing. `-1` seals "evidence was supplied and the
    /// promoted person had no bare capture in it" (fail-closed sub-floor); `nil` seals "no per-person
    /// evidence existed" (legacy-shaped record — the floor falls back to the reported similarity).
    mutating func finalize(rosterVersionStamp: String? = nil) -> VideoTrackTimeline {
        // A67 — the two lists rejoined in the order Pass 1 first saw each track, so expiring a track cannot
        // reorder the timeline. Track order is the order of `blurBoxes`' array and of the poster's markers.
        let merged = (expiredTracks + openTracks).sorted { $0.sequence < $1.sequence }
        let tracks: [VideoTrack] = merged.map { mutable in
            // G11 — PROMOTION BY QUALIFYING MATCHES, PERSON-SCOPED. A qualifying match both cleared the
            // threshold (`isMatch`) and names a roster person; a match sealed with `personID == nil`
            // (constructible — the engine optional-chains `result.person?.id`) counts toward NO ONE.
            // Sub-floor observations need no extra term here: the engine already returns them
            // `isMatch == false` (G10, `Matcher.identificationFloorPx`), so they can never qualify —
            // the size-floor guarantee lives in the ENGINE, the single source, never re-derived from
            // widths here.
            let qualifying = mutable.observations.filter { $0.isMatch && $0.personID != nil }
            var tally: [UUID: Int] = [:]
            for observation in qualifying { tally[observation.personID!, default: 0] += 1 }
            // The promoted identity is the UNIQUE argmax at or above the floor. An exact tie at the top
            // is two people with equal claims, which is no identity at all — nil, the track obscures
            // (fail closed). The old rule counted matches of ANY person against the floor and named the
            // track after whoever matched LAST.
            let promoted: UUID? = {
                guard let top = tally.values.max(), top >= Self.minPromotionMatches,
                      tally.values.filter({ $0 == top }).count == 1
                else { return nil }
                return tally.first { $0.value == top }?.key
            }()
            var observations = mutable.observations
            if let promoted {
                // Parallel by construction — every append site appends to both. A hand-rolled mismatch
                // must fail loud, not seal a misaligned evidence column.
                precondition(mutable.bareBests.count == observations.count,
                             "bareBests (\(mutable.bareBests.count)) out of step with observations "
                             + "(\(observations.count)) — every append site must append both")
                // The seal reads the SAME `promoted` value the identity below is fed from, so the
                // evidence column and the asserted identity cannot misalign — promoting the argmax while
                // sealing some other person's column would put one person's name over another person's
                // evidence, worse than the any-person rule this replaced.
                for i in observations.indices {
                    observations[i].corroboration = mutable.bareBests[i].map { $0[promoted] ?? -1 }
                }
            }
            return VideoTrack(
                id: mutable.id,
                observations: observations,
                personID: promoted,
                // The name travels with the identity: read off a qualifying observation OF the promoted
                // person, never off some other match the track happens to hold.
                personName: promoted.flatMap { p in qualifying.first { $0.personID == p }?.personName },
                verdict: promoted != nil ? .keep : .obscure)
        }
        openTracks = []
        expiredTracks = []
        nextTrackSequence = 0
        nextFrameIndex = 0
        return VideoTrackTimeline(tracks: tracks, rosterVersionStamp: rosterVersionStamp)
    }

    // MARK: - Internals

    /// A67 — move every track whose last sighting is older than `trackExpiryFrames` off the JOINABLE list.
    /// It stays an association candidate (see `associationCandidates`); it simply can no longer be continued.
    ///
    /// The comparison is against the track's LAST observation, which is the same rect IoU association reads,
    /// so "still joinable" and "still matchable" are the same fact rather than two that can drift. A track
    /// with no observations cannot exist (every construction site appends one immediately), and the
    /// `guard let` treats one as expired rather than immortal — the fail-closed way round.
    private mutating func expireStaleTracks(atFrame frameIndex: Int) {
        guard !openTracks.isEmpty else { return }
        var stillOpen: [MutableTrack] = []
        stillOpen.reserveCapacity(openTracks.count)
        for track in openTracks {
            guard let last = track.observations.last,
                  frameIndex - last.frameIndex <= Self.trackExpiryFrames else {
                expiredTracks.append(track)
                expiredTrackCount += 1
                continue
            }
            stillOpen.append(track)
        }
        openTracks = stillOpen
    }

    /// Every track a detection may be associated with this frame, open first then expired, each carrying the
    /// rect association measures against. Both lists are here because leaving the expired ones out would
    /// re-route their detections onto live tracks — see the comment in `ingest`.
    private func associationCandidates() -> [AssociationCandidate] {
        var candidates: [AssociationCandidate] = []
        candidates.reserveCapacity(openTracks.count + expiredTracks.count)
        for (index, track) in openTracks.enumerated() {
            guard let last = track.observations.last else { continue }
            candidates.append(AssociationCandidate(id: track.id, rect: last.rect, openIndex: index))
        }
        for track in expiredTracks {
            guard let last = track.observations.last else { continue }
            candidates.append(AssociationCandidate(id: track.id, rect: last.rect, openIndex: nil))
        }
        return candidates
    }

    private mutating func takeSequence() -> Int {
        defer { nextTrackSequence += 1 }
        return nextTrackSequence
    }

    /// One track a detection may be associated with on this frame.
    private struct AssociationCandidate {
        /// The track's identity, which is what `trackTaken` de-duplicates on — indices are not stable across
        /// the two lists this is built from.
        let id: UUID
        /// The track's last observed rect: the same rect `expireStaleTracks` measures the horizon against.
        let rect: CGRect
        /// Index into `openTracks`, or nil when this candidate is EXPIRED. Nil means "may win, may not be
        /// joined" — the detection that wins it starts a fresh track.
        let openIndex: Int?
    }

    private struct MutableTrack {
        let id: UUID
        /// Creation order across BOTH lists — see `finalize`.
        let sequence: Int
        var observations: [VideoTrackObservation] = []
        /// Per observation, the frame's per-person BARE-channel bests (`RecognizedFace.bareBests`) —
        /// IN MEMORY ONLY, parallel to `observations` (same index, appended together at every site).
        /// Retained until `finalize` because the corroboration score is person-scoped and the person a
        /// track is promoted to is not known until then; `finalize` seals exactly ONE entry per
        /// observation (the promoted person's) and the rest is discarded with this struct. `nil` for an
        /// observation whose construction site supplied no per-person evidence (the fail-closed
        /// synthetic frame, embed-failure faces, pre-channel test doubles).
        var bareBests: [[UUID: Double]?] = []
        // G11 — no `personID`/`personName` fields. They were last-match-wins (any match overwrote them),
        // which let two single-frame flukes against DIFFERENT people name a track after whoever matched
        // last. Identity is now derivable from `observations` alone, so it was removed from the type
        // rather than worked around: `finalize` computes it from the per-person qualifying tally.
    }

    /// A brand-new track carrying exactly one observation. Both minting sites go through this — the detection
    /// that matched nothing, and the one whose best candidate had expired — so they cannot drift on what a
    /// fresh track records. No identity is seeded here (G11): identity is derived at `finalize` from the
    /// sealed observations, so there is no last-match-wins field for a minting site to write.
    private static func newTrack(sequence: Int, frameIndex: Int, face: RecognizedFace, ambiguous: Bool)
        -> MutableTrack {
        var track = MutableTrack(id: UUID(), sequence: sequence)
        track.observations.append(observation(frameIndex: frameIndex, face: face, ambiguous: ambiguous))
        track.bareBests.append(face.bareBests)
        return track
    }

    private static func observation(frameIndex: Int, face: RecognizedFace, ambiguous: Bool)
        -> VideoTrackObservation {
        VideoTrackObservation(
            frameIndex: frameIndex,
            rect: face.rect,
            isMatch: face.isMatch,
            similarity: face.similarity,
            personID: face.personID,
            personName: face.personName,
            associationAmbiguous: ambiguous,
            // G10 — SEAL the engine's identification-floor refusal into the record (ruling R6: sealed
            // once at analysis time, never re-derived at render time, so a floor recalibration cannot
            // re-describe an old render). true-or-nil, the `corroboration` / `editorialReveal` idiom:
            // nil covers both "at/above the floor" and every record sealed before the flag existed.
            belowSizeFloor: face.belowSizeFloor ? true : nil)
    }
}
