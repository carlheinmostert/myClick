import CoreGraphics
import Foundation
import RecognitionKit

/// **RE-RUN PASS-1 ASSOCIATION OVER CLIPS ALREADY SHOT, UNDER RULES WE HAVE NOT SHIPPED.**
///
/// A70 proposed that the tracker's problem is the association METRIC rather than the region shape. The
/// arithmetic behind the proposal is sound as far as it goes: for any two boxes `IoU <= min(area)/max(area)`,
/// so under a pure linear scale change of factor k the very best IoU obtainable — perfectly concentric,
/// perfectly centred — is `1/k^2`, and with `VideoTrackAnalyser.continueIoU = 0.3` association becomes
/// MATHEMATICALLY IMPOSSIBLE once a box grows more than `1/sqrt(0.3) = 1.826x` linear, however well aimed.
///
/// **BUT THE FIVE-CLIP DEVICE BASELINE DOES NOT SHOW THAT BOUND BITING, AND AN EARLIER DRAFT OF THIS HEADER
/// CLAIMED IT DID.** That draft read the walk-toward-camera clip `2a1dcc0b` as containing a "107 -> 223 px
/// step, 2.08x, past the bound on its own". It is not a step: the baseline records each track's FIRST
/// observed width, so 107 is the width at frame 28 and 223 the width at frame 34 — six frames and five
/// association steps apart. The only two break boundaries in that clip with a measured width on BOTH sides
/// are the consecutive single-observation tracks at frames 34, 35 and 36: 223 -> 276 is k = 1.24 and
/// 276 -> 386 is k = 1.40, whose best-possible IoU under perfect aim is 0.65 and 0.51 — both far above the
/// 0.30 gate, for any box shape and any centring. Two of that clip's five breaks therefore CANNOT be scale
/// ceiling breaks. The remaining three compare a width the baseline never recorded (the predecessor's width
/// at its LAST frame) against the successor's first width, so the baseline cannot speak to them either way.
///
/// **SO THE QUESTION IS OPEN, AND THAT IS WHY THIS FILE EXISTS.** The baseline records frames and widths but
/// no box CENTRES, so it cannot separate a scale failure from a translation failure. A sealed timeline can:
/// it carries every observation's full rect. If the fragmentation turns out to be the `1/k^2` ceiling, then
/// swapping face boxes for body masks WITHOUT changing the metric fixes nothing, because the bound is a
/// property of IoU and not of what the box is drawn around, and a per-frame Vision person-instance request
/// is not needed for CORRECTNESS at all. If it turns out to be translation, a larger region (a body mask has
/// a smaller per-frame displacement measured in its own widths) would in fact soften it and the expensive
/// half of A70 is back on the table. This file is how that gets decided — offline, with no camera, no Vision
/// model and no device render, by replaying association over timelines ALREADY sealed on the phone.
///
/// **THE ANSWER COMES FROM A DEVICE RUN, NOT FROM THE TEST FIXTURES.** `VideoAssociationProbeTests`' `Walk`
/// fixture reproduces the measured clip's IoU partition exactly, but its box CENTRES are fitted parameters
/// the baseline does not constrain, and the scale-normalised answer swings between 1 track and 20 across
/// values that all reproduce that partition. The fixture guards the harness; it settles nothing. See the
/// fixture's own header for the arithmetic.
///
/// **THE SEALED TIMELINE CARRIES ENOUGH TO DO IT.** `VideoTrackObservation` persists `frameIndex` and
/// `rect` for every observation of every track, so the per-frame DETECTION SET is recoverable exactly: on
/// any frame, `VideoTrackAnalyser.ingest` turns each detection into exactly one observation — appended to a
/// track it continued, or carried by a track it minted — so the union of all observations at frame f IS
/// the detection set the recognizer returned at frame f. Nothing else is needed: association reads only
/// geometry. Identity, similarity and the keep/obscure verdict play no part in it.
///
/// **MEASUREMENT ONLY. IT CHANGES NOTHING THAT RENDERS.** Nothing in this file is called from Pass 1, Pass
/// 2, the obscure path or the recognition path. No verdict, no box and no rendered pixel depends on it.
///
/// **IT IS A DELIBERATE COPY OF THE LIVE RULE, NOT A SHARED IMPLEMENTATION, AND THAT IS THE DESIGN.** The
/// `.iou` case below re-implements `VideoTrackAnalyser`'s association — the expiry horizon, the expired
/// track that may WIN a detection but not be JOINED by it, the greedy overlap-descending assignment, the
/// near-tie ambiguity margin, and the synthetic whole-frame track that a fail-closed frame mints straight
/// into the candidate list. Extracting a shared function that both call would have been the usual instinct
/// and is the wrong one here: it would put a refactor through the one code path this work is forbidden to
/// disturb.
///
/// **ONLY THE SHAPE IS PINNED. THE CONSTANTS ARE NOT, AND THE DIFFERENCE MATTERS FOR A "BEFORE" ROW.** What
/// is copied is the ALGORITHM: which candidates exist, how they are ordered, how ties break, what an expired
/// winner does. Every NUMBER it runs on is read live from production — `VideoTrackAnalyser.continueIoU`
/// (`Rule.isControl`, `Report.defaultRules`), `VideoTrackAnalyser.trackExpiryFrames` (`replay`) and
/// `VideoTrackAnalyser.ambiguityMargin` (`replay`). That is deliberate: the CONTROL has to reproduce the
/// timelines the device sealed, and it can only do that while it runs on the constants the device ran on.
/// The cost is that tuning one of those constants moves the control row with it — retune
/// `trackExpiryFrames` from 45 to 30 and the "before" row of the next report is the 30-frame rule, agreeing
/// with production as always and no longer comparable with the previous report. So the report PRINTS all
/// three (`VideoAssociationProbeReport.constantsBlock`, and a `CONSTANTS` line in the machine-readable
/// half): two reports are comparable only where those values match, and now that is a thing a reader can
/// check rather than a thing they have to remember.
///
/// The duplication is guarded instead by `VideoAssociationProbeTests.test_control_reproducesRealAnalyser…`,
/// which drives the REAL `VideoTrackAnalyser` over scripted scenarios and asserts this replay reproduces its
/// partition exactly — so production drifting away from this copy fails a test rather than passing quietly.
/// The one thing genuinely shared is the overlap arithmetic itself: `BoxMerging.iou`, the same call the live
/// analyser makes, so the two can never disagree about what an overlap is.
enum VideoAssociationProbe {

    // MARK: - Rules

    /// A candidate association rule. The probe's whole output is "what would the tracks have been under
    /// this rule", so every row of the report is one of these.
    enum Rule: Equatable, Hashable, Sendable {
        /// TODAY'S RULE at an arbitrary threshold: IoU between the detection and the track's LAST observed
        /// rect. `threshold == VideoTrackAnalyser.continueIoU` is the CONTROL — it must reproduce the sealed
        /// timeline exactly, and if it does not, nothing else in the report means anything.
        case iou(threshold: Double)

        /// PREDICT FORWARD, THEN GATE IN UNITS OF THE FACE'S OWN SIZE.
        ///
        /// The track is extrapolated to the current frame from its recent centroid velocity and its recent
        /// scale trend; the detection is then judged on how far it lands from that prediction MEASURED IN
        /// PREDICTED FACE WIDTHS, plus a band on how far its size departs from the predicted size. Neither
        /// test has the `1/k^2` ceiling: a face that doubles in width while its centre goes where the last
        /// few frames said it would is a near-perfect continuation under this rule and an impossible one
        /// under IoU.
        ///
        /// `centroidTolerance` is in predicted face-widths (`sqrt(predicted area)`) per frame of gap.
        /// `scaleBand` is the allowed linear size ratio between detection and prediction, per frame of gap —
        /// `2.0` means "may be up to twice, or half, the size we predicted".
        case scaleNormalised(centroidTolerance: Double, scaleBand: Double)

        /// Short label for a table row, in the C locale so the decimal separator is a dot on every device
        /// (the same reason `VideoSweepCadenceReport.decimalLocale` is spelled out there).
        var label: String {
            switch self {
            case .iou(let t):
                return String(format: "IoU@%.2f", locale: nil, t)
            case .scaleNormalised(let c, let s):
                return String(format: "SN c=%.2f b=%.1f", locale: nil, c, s)
            }
        }

        /// True for the one rule that must reproduce the sealed timeline exactly.
        var isControl: Bool {
            if case .iou(let t) = self { return t == VideoTrackAnalyser.continueIoU }
            return false
        }
    }

    // MARK: - Fixed harness constants

    /// How many of a track's most recent observations the prediction fits velocity and scale trend over.
    ///
    /// FIXED, NOT SWEPT, and worth saying why, because the brief for this probe is explicit that choosing
    /// constants is the thing it exists to inform. This one cannot move the finding: the defect the probe is
    /// aimed at is one person cut into fragments of 6, 5, 6, 1, 1 and 1 observations, so on the fragments
    /// that matter there are at most a handful of points to fit anything over and every value from 2 upwards
    /// sees the same ones. The two constants a sweep WOULD move — the centroid tolerance and the scale band
    /// — are swept.
    static let predictionWindow = 4

    /// The most the scale extrapolation may multiply or divide a track's last size by, whatever the trend
    /// and however long the gap. A track growing 1.3x per frame, extrapolated unclamped across a 20-frame
    /// gap, predicts a face 190 times its last size and would then gate against a prediction no detection
    /// could satisfy. Fixed for the same reason as `predictionWindow`: every measured fragment boundary is
    /// one frame wide, where the clamp cannot bind.
    static let scaleExtrapolationClamp: Double = 4

    /// The most frames of gap that widen the gate. Both tolerances are per-frame rates, so a gap of `dt`
    /// frames allows `dt` times the drift — which past a few frames stops being a tolerance and becomes an
    /// open door. Capped here.
    ///
    /// FIXED RATHER THAN SWEPT, and it cannot move the finding: in the five-clip device baseline 10 of the
    /// 13 handoffs are zero-gap and all six walk-clip fragments are frame-adjacent, so the measured defect
    /// lives entirely at `dt == 1`, where this constant multiplies by one whatever its value.
    static let gapScalingCap = 4

    // MARK: - Inputs

    /// One frame of the clip as the replay sees it, reconstructed from the sealed timeline.
    struct FrameInput: Equatable, Sendable {
        let index: Int
        /// Every detection the recognizer returned on this frame, in a canonical geometric order (see
        /// `reconstructFrames`).
        let rects: [CGRect]
        /// True when this frame is the FAIL-CLOSED one: the detector returned nil and `ingest` minted a
        /// synthetic whole-frame track and returned WITHOUT running association at all. Replayed the same
        /// way, because replaying it as an ordinary detection would let a whole-frame box absorb a real
        /// track — an event that never happened on the device.
        let isFailClosed: Bool
    }

    /// An observation reduced to the facts association uses, ordered so two partitions can be compared.
    /// `CGRect` is not `Hashable` on every SDK this builds against, so partition comparison goes through a
    /// sorted array of these rather than a set of rects.
    struct ObservationKey: Equatable, Comparable, Sendable {
        let frame: Int
        let x: Double
        let y: Double
        let w: Double
        let h: Double

        init(frame: Int, rect: CGRect) {
            self.frame = frame
            self.x = Double(rect.origin.x)
            self.y = Double(rect.origin.y)
            self.w = Double(rect.size.width)
            self.h = Double(rect.size.height)
        }

        var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }

        static func < (a: ObservationKey, b: ObservationKey) -> Bool {
            if a.frame != b.frame { return a.frame < b.frame }
            if a.x != b.x { return a.x < b.x }
            if a.y != b.y { return a.y < b.y }
            if a.w != b.w { return a.w < b.w }
            return a.h < b.h
        }
    }

    // MARK: - Output

    /// What one rule did to one clip.
    struct ClipResult: Sendable {
        let clipID: UUID
        let rule: Rule
        /// `maxFrameIndex + 1` of the sealed timeline — the frames the replay walked.
        let frameCount: Int
        /// Tracks the sealed timeline actually has. The control's `stats.trackCount` must equal this.
        let sealedTrackCount: Int
        /// Fragmentation numbers for the REPLAYED partition, computed by
        /// `VideoTrackTimeline.missedFrameStats()` over a timeline rebuilt from it — so the probe's handoffs
        /// and observations-per-track are the SAME arithmetic the A82 meter reports, not a second
        /// implementation that could drift from it.
        let stats: VideoTrackTimeline.MissedFrameStats
        /// Detections that more than one still-unclaimed candidate PASSED THE GATE for at the moment of
        /// assignment — i.e. the rule had a genuine choice and the greedy step picked one.
        ///
        /// **IT COUNTS THE OPPORTUNITY FOR AN IDENTITY SWAP. IT CANNOT COUNT THE SWAPS.** The live code
        /// gives a whole track its `personID` from its qualifying matched observations (since G11 at least
        /// `VideoTrackAnalyser.minPromotionMatches` of them for a SINGLE person — the unique argmax, ties
        /// promoting nobody), so a detection landing on the wrong
        /// track at a crossing hands one person's frames the other person's keep-or-obscure verdict — the
        /// A87 corroboration floor then bounds what that wrong verdict can SHOW at render time, but the
        /// verdict itself is still the swap this counts opportunities for. This number says the rule was in
        /// a position to do that and how often. It does NOT say whether it did: `ReplayTrack` carries frames
        /// and rects and no identity at all (deliberately — association reads only geometry), so a rule that
        /// swaps two people at every crossing produces the same `trackCount`, the same `observationCounts`,
        /// the same handoffs and the same `contestedDetections` as a rule that gets every crossing right.
        /// Only the sealed timeline's own `personID`s could tell those apart, and nothing here reads them.
        ///
        /// **IT ALSO CANNOT SEE THE COMMONEST WRONG MERGE**, which is the one with no competition: a
        /// stranger's first detection landing on a departed person's still-unexpired track, where that track
        /// is the SOLE admissible candidate. `rivals` is empty, so this stays 0 while the track count falls.
        /// Read together with the per-clip table, never as a safety gate on its own.
        let contestedDetections: Int
        /// Detections production's own near-tie test (`VideoTrackAnalyser.ambiguityMargin`) would have
        /// flagged `associationAmbiguous`, or NIL when the rule has no such test.
        ///
        /// NIL RATHER THAN ZERO FOR `.scaleNormalised`, and that is the whole reason it is optional. The
        /// margin is a distance in IoU units and has no meaning against the scale-normalised cost, so it is
        /// not computed for those rules — and "not measured" printed as `0` next to an IoU row's `13` reads
        /// as "this rule eliminated every near-tie", which is the opposite of what happened. An unmeasured
        /// safety number must not be able to flatter the rule it was not measured for.
        let marginAmbiguousDetections: Int?
        /// Tracks the expiry horizon closed during the replay.
        let expiredTrackCount: Int
        /// The replayed partition: one sorted `ObservationKey` list per track, the outer list sorted too, so
        /// two partitions compare by content and not by the order two algorithms happened to emit tracks in.
        let partition: [[ObservationKey]]
        /// True when `partition` is IDENTICAL to the sealed timeline's own partition. Meaningful for the
        /// CONTROL and for the control alone: any other rule is EXPECTED to differ, and a `true` here for a
        /// non-control rule only means that rule happened to agree on this clip.
        let matchesSealedPartition: Bool
        /// Frames where the fail-closed heuristic fired on one observation while OTHER observations also
        /// existed on that frame. Production cannot produce that — the fail-closed branch returns before any
        /// other detection is recorded — so a non-zero count means the heuristic misfired and the replay of
        /// that frame is not what the device did.
        ///
        /// **IT FAILS THE CONTROL ON ITS OWN, and `matchesSealedPartition` is not allowed to overrule it.**
        /// A misfired frame is replayed by minting one track per detection; on a frame where production also
        /// minted one track per detection (an empty candidate list — every clip's frame 0) the partitions
        /// come out identical anyway. So a match here proves the answers agreed, not that the replay ran the
        /// clip the device's way, and both the report's verdict and `VideoAssociationProbeDump.Outcome`
        /// require this to be zero before either says the control passed.
        ///
        /// The heuristic misfires more easily than its shape suggests: `similarity == -1` is what
        /// `Matcher.match` returns for EVERY face when the roster is empty, so on a roster-less render the
        /// sentinel clause discriminates nothing and only "one observation, box at the origin, encloses every
        /// other box" is left doing the work.
        let failClosedFrameConflicts: Int
    }

    // MARK: - Frame reconstruction

    /// Rebuild the per-frame detection sets from a sealed timeline.
    ///
    /// EVERY frame from 0 to `maxFrameIndex` is emitted, including frames no track was observed on. That is
    /// not padding: `ingest` runs `expireStaleTracks(atFrame:)` on every frame it is handed, whether or not
    /// the recognizer found anybody, so a replay that skipped empty frames would age tracks out later than
    /// the device did and could keep joinable a track that had already expired.
    ///
    /// THE ORDER OF DETECTIONS WITHIN A FRAME IS NOT RECORDED ANYWHERE and cannot be recovered — an
    /// observation carries no detection index. They are emitted in a canonical geometric order (x, then y,
    /// then size). This is the one fact the sealed timeline loses, and the honest statement of what it costs
    /// is narrower than "nothing": the greedy assignment is sorted on a TOTAL order (cost, then detection,
    /// then candidate), so its outcome is independent of input order EXCEPT where two pairs have
    /// bit-identical cost — and at a bit-identical tie even the track COUNT can move.
    ///
    /// The counterexample, so nobody has to re-derive it: detections D1, D2 and candidates C1, C2 where
    /// `IoU(D1,C1) == IoU(D1,C2) == IoU(D2,C1)` exactly and `IoU(D2,C2)` is below the gate. Emitted as
    /// (D1, D2) the pairs sort (D1,C1), (D1,C2), (D2,C1); greedy joins D1 to C1, skips the rest, and D2
    /// mints — one new track. Emitted as (D2, D1) they sort (D2,C1), (D1,C1), (D1,C2); greedy joins D2 to
    /// C1 and D1 to C2 — no new track. Same detections, different track count.
    ///
    /// It needs bit-identical `Double` overlap between two different pairings, which real geometry
    /// essentially never produces, and the CONTROL CHECK is what catches it if it ever does: a tie broken
    /// the other way from the device makes the replayed partition differ from the sealed one and the report
    /// says FAIL rather than printing a number nobody can trust. That is the guard — not an absolute about
    /// order-independence that this code does not deliver.
    static func reconstructFrames(_ timeline: VideoTrackTimeline) -> [FrameInput] {
        guard let maxFrame = timeline.maxFrameIndex else { return [] }
        let union = VideoSweepCadenceReplay.unionOfObservationRects(timeline)
        let failClosedTrackIDs = Set(
            timeline.tracks
                .filter { VideoSweepCadenceReplay.isWholeFrameFailClosed($0, clipUnion: union) }
                .map(\.id))

        var byFrame = [Int: [(key: ObservationKey, failClosed: Bool)]](minimumCapacity: maxFrame + 1)
        for track in timeline.tracks {
            let failClosed = failClosedTrackIDs.contains(track.id)
            for obs in track.observations {
                byFrame[obs.frameIndex, default: []]
                    .append((key: ObservationKey(frame: obs.frameIndex, rect: obs.rect), failClosed: failClosed))
            }
        }

        return (0...maxFrame).map { frame in
            let sorted = (byFrame[frame] ?? []).sorted { $0.key < $1.key }
            return FrameInput(index: frame,
                              rects: sorted.map { $0.key.rect },
                              isFailClosed: sorted.contains { $0.failClosed })
        }
    }

    /// The sealed timeline's own partition, in the same canonical form the replay produces, so the control
    /// check is a plain equality rather than a bespoke comparison.
    static func sealedPartition(_ timeline: VideoTrackTimeline) -> [[ObservationKey]] {
        canonicalise(timeline.tracks.map { track in
            track.observations.map { ObservationKey(frame: $0.frameIndex, rect: $0.rect) }
        })
    }

    /// Sort each track's observations, then sort the tracks against each other, so a partition is a value
    /// that compares by content and not by track order or track identity.
    static func canonicalise(_ partition: [[ObservationKey]]) -> [[ObservationKey]] {
        partition.map { $0.sorted() }.sorted { a, b in
            for (x, y) in zip(a, b) where x != y { return x < y }
            return a.count < b.count
        }
    }

    // MARK: - Replay

    /// A track as the replay carries it. Mirrors `VideoTrackAnalyser.MutableTrack` minus everything
    /// association does not read: no identity, no similarity, no verdict.
    struct ReplayTrack: Sendable {
        private(set) var frames: [Int]
        private(set) var rects: [CGRect]

        var lastFrame: Int { frames[frames.count - 1] }
        var lastRect: CGRect { rects[rects.count - 1] }

        init(frame: Int, rect: CGRect) {
            frames = [frame]
            rects = [rect]
        }

        mutating func append(frame: Int, rect: CGRect) {
            frames.append(frame)
            rects.append(rect)
        }

        var keys: [ObservationKey] {
            zip(frames, rects).map { ObservationKey(frame: $0, rect: $1) }
        }
    }

    /// One track a detection may be associated with on this frame. `openIndex` nil means EXPIRED: it may
    /// still WIN the detection, but the winner mints a fresh track instead of continuing it — the exact
    /// asymmetry `VideoTrackAnalyser.associationCandidates` documents. It changes the track count, so
    /// leaving it out would make the control disagree with the device.
    private struct Candidate {
        let openIndex: Int?
        let track: ReplayTrack
        /// Stable identity within this frame for the `trackTaken` set, since indices are not comparable
        /// across the two candidate lists.
        let key: Int
    }

    /// Replay one sealed timeline under one rule. Pure: no I/O, no clock, no randomness, and the timeline is
    /// not mutated.
    static func replay(_ timeline: VideoTrackTimeline, clipID: UUID, rule: Rule) -> ClipResult {
        let frames = reconstructFrames(timeline)
        let frameCount = (timeline.maxFrameIndex ?? -1) + 1

        var openTracks: [ReplayTrack] = []
        var expiredTracks: [ReplayTrack] = []
        var expiredTrackCount = 0
        var contestedDetections = 0
        // NIL for any rule production's near-tie margin does not apply to — see `marginAmbiguousDetections`.
        // Starting it at nil rather than 0 is what keeps "not measured" from being printed as "measured, and
        // it was none".
        var marginAmbiguousDetections: Int? = { if case .iou = rule { return 0 } else { return nil } }()
        var failClosedFrameConflicts = 0

        for frame in frames {
            // 1. EXPIRE FIRST, exactly as `ingest` does, and ahead of the fail-closed early return, so a
            //    clip that fails closed for a stretch still ages its real tracks out.
            var stillOpen: [ReplayTrack] = []
            stillOpen.reserveCapacity(openTracks.count)
            for track in openTracks {
                if frame.index - track.lastFrame > VideoTrackAnalyser.trackExpiryFrames {
                    expiredTracks.append(track)
                    expiredTrackCount += 1
                } else {
                    stillOpen.append(track)
                }
            }
            openTracks = stillOpen

            // 2. FAIL-CLOSED FRAME — mint the synthetic whole-frame track and run NO association. It goes
            //    onto `openTracks`, not into a sideline, because that is where `ingest` puts it: the
            //    synthetic track is a candidate on every later frame until it expires. Its box is the whole
            //    picture, so its IoU against any real face is that face's share of the frame area and it
            //    effectively never wins — but "effectively never" is not "never", and the control has to be
            //    able to reproduce the case where it does.
            if frame.isFailClosed {
                if frame.rects.count > 1 { failClosedFrameConflicts += 1 }
                for rect in frame.rects { openTracks.append(ReplayTrack(frame: frame.index, rect: rect)) }
                continue
            }
            if frame.rects.isEmpty { continue }

            // 3. CANDIDATES — open first, then expired, matching production's ordering so that where the
            //    total order below falls through to the candidate index it falls the same way.
            var candidates: [Candidate] = []
            candidates.reserveCapacity(openTracks.count + expiredTracks.count)
            for (i, track) in openTracks.enumerated() {
                candidates.append(Candidate(openIndex: i, track: track, key: candidates.count))
            }
            for track in expiredTracks {
                candidates.append(Candidate(openIndex: nil, track: track, key: candidates.count))
            }

            // 4. ADMISSIBLE PAIRS. `cost` is LOWER-IS-BETTER for every rule, so one greedy loop serves all
            //    of them; for IoU it is the negated overlap, which orders identically to production's
            //    descending sort.
            var pairs: [(det: Int, cand: Int, cost: Double)] = []
            for (di, rect) in frame.rects.enumerated() {
                for (ci, candidate) in candidates.enumerated() {
                    if let c = cost(rule: rule, detection: rect, candidate: candidate.track,
                                    atFrame: frame.index) {
                        pairs.append((di, ci, c))
                    }
                }
            }
            // A TOTAL ORDER, where production sorts on cost alone with an unstable sort. Production builds
            // its array detection-major, candidate-minor, and Swift's sort is insertion sort at the sizes a
            // frame produces, so in practice the two orders agree; making it total here removes the one
            // source of nondeterminism a diagnostic must not have. Where two pairs have bit-identical cost
            // and production's sort happened to order them the other way, the control check is what says so.
            pairs.sort { a, b in
                if a.cost != b.cost { return a.cost < b.cost }
                if a.det != b.det { return a.det < b.det }
                return a.cand < b.cand
            }

            var detectionTaken = Set<Int>()
            var trackTaken = Set<Int>()
            for pair in pairs {
                guard !detectionTaken.contains(pair.det),
                      !trackTaken.contains(candidates[pair.cand].key) else { continue }
                let rivals = pairs.filter {
                    $0.det == pair.det && $0.cand != pair.cand
                        && !trackTaken.contains(candidates[$0.cand].key)
                }
                if !rivals.isEmpty { contestedDetections += 1 }
                // Production's flag, in production's units: with cost == -IoU, `winner.iou - rival.iou <=
                // margin` is `rival.cost - winner.cost <= margin`. Only for `.iou`, where the margin means
                // something; for every other rule the counter stays nil rather than being left at zero.
                if case .iou = rule,
                   rivals.contains(where: { $0.cost - pair.cost <= VideoTrackAnalyser.ambiguityMargin }) {
                    marginAmbiguousDetections = (marginAmbiguousDetections ?? 0) + 1
                }
                detectionTaken.insert(pair.det)
                trackTaken.insert(candidates[pair.cand].key)

                let rect = frame.rects[pair.det]
                guard let openIndex = candidates[pair.cand].openIndex else {
                    // The winner is EXPIRED — mint rather than continue.
                    openTracks.append(ReplayTrack(frame: frame.index, rect: rect))
                    continue
                }
                openTracks[openIndex].append(frame: frame.index, rect: rect)
            }

            for (di, rect) in frame.rects.enumerated() where !detectionTaken.contains(di) {
                openTracks.append(ReplayTrack(frame: frame.index, rect: rect))
            }
        }

        let partition = canonicalise((expiredTracks + openTracks).map(\.keys))
        return ClipResult(
            clipID: clipID,
            rule: rule,
            frameCount: frameCount,
            sealedTrackCount: timeline.tracks.count,
            stats: statsFor(partition),
            contestedDetections: contestedDetections,
            marginAmbiguousDetections: marginAmbiguousDetections,
            expiredTrackCount: expiredTrackCount,
            partition: partition,
            matchesSealedPartition: partition == sealedPartition(timeline),
            failClosedFrameConflicts: failClosedFrameConflicts)
    }

    /// Fragmentation numbers for a replayed partition, computed by rebuilding a `VideoTrackTimeline` from it
    /// and calling `missedFrameStats()`.
    ///
    /// GOING THE LONG WAY ROUND ON PURPOSE. Counting handoffs here directly would be a dozen lines and a
    /// second implementation of a definition that already exists — and a before/after comparison in which
    /// the two sides count handoffs by different code is worth nothing. The verdict stamped on the rebuilt
    /// tracks is irrelevant: `observationCounts` and `handoffGaps`, the only fields read out of the result,
    /// are computed from spans alone and never look at it.
    static func statsFor(_ partition: [[ObservationKey]]) -> VideoTrackTimeline.MissedFrameStats {
        let tracks = partition.map { keys in
            VideoTrack(id: UUID(),
                       observations: keys.map {
                           VideoTrackObservation(frameIndex: $0.frame, rect: $0.rect,
                                                 isMatch: false, similarity: -1,
                                                 personID: nil, personName: nil,
                                                 associationAmbiguous: false)
                       },
                       personID: nil, personName: nil, verdict: .obscure)
        }
        return VideoTrackTimeline(tracks: tracks).missedFrameStats()
    }

    // MARK: - The rules themselves

    /// IoU of a detection against a track's LAST observed rect — today's rule, isolated so the bound it
    /// obeys is testable on its own. `1/k^2` is not a claim about this function, it is a theorem about it.
    /// Returns the NEGATED overlap (lower is better) or nil when the pairing is refused.
    static func iouCost(detection: CGRect, lastRect: CGRect, threshold: Double) -> Double? {
        let overlap = BoxMerging.iou(detection, lastRect)
        return overlap >= threshold ? -overlap : nil
    }

    /// A track's predicted centroid and size at a frame it was not observed on.
    struct Prediction: Equatable, Sendable {
        let centroid: CGPoint
        /// `sqrt(area)` — one number for "how big", so a box that changes aspect ratio does not read as a
        /// scale change on the width alone.
        let scale: Double
        /// Frames since the track's last observation, at least 1.
        let dt: Int
    }

    /// Extrapolate a track forward to `frame`.
    ///
    /// With ONE observation there is no trend to fit, and the prediction is the last observation held still
    /// — which is exactly what IoU does, so a one-observation track is judged on distance and size alone.
    /// That is the honest floor: a fragment seen once tells you nothing about where it was going. Nil when
    /// the track has no observations, when `frame` is not after its last one, or when its last box is
    /// degenerate.
    static func predict(frames: [Int], rects: [CGRect], atFrame frame: Int) -> Prediction? {
        guard let lastFrame = frames.last, let lastRect = rects.last, frame > lastFrame else { return nil }
        let lastScale = scale(of: lastRect)
        guard lastScale > 0 else { return nil }
        let dt = frame - lastFrame
        let held = Prediction(centroid: CGPoint(x: lastRect.midX, y: lastRect.midY),
                              scale: lastScale, dt: dt)

        let firstIdx = max(0, frames.count - predictionWindow)
        guard frames.count - firstIdx >= 2 else { return held }
        let span = Double(lastFrame - frames[firstIdx])
        let firstScale = scale(of: rects[firstIdx])
        guard span > 0, firstScale > 0 else { return held }

        let vx = Double(lastRect.midX - rects[firstIdx].midX) / span
        let vy = Double(lastRect.midY - rects[firstIdx].midY) / span
        let perFrameScaleRate = pow(lastScale / firstScale, 1 / span)
        let growth = min(max(pow(perFrameScaleRate, Double(dt)), 1 / scaleExtrapolationClamp),
                         scaleExtrapolationClamp)

        return Prediction(
            centroid: CGPoint(x: lastRect.midX + CGFloat(vx * Double(dt)),
                              y: lastRect.midY + CGFloat(vy * Double(dt))),
            scale: lastScale * growth,
            dt: dt)
    }

    /// `sqrt(area)` of a rect, 0 for a degenerate one.
    static func scale(of rect: CGRect) -> Double {
        let area = Double(rect.width) * Double(rect.height)
        return area > 0 ? area.squareRoot() : 0
    }

    /// The scale-normalised gate's two residuals for one pairing, or nil when either box is degenerate.
    /// Returned rather than folded into an accept/reject so a test can assert on the residuals themselves
    /// and not only on the verdict they produce.
    static func scaleNormalisedResiduals(detection: CGRect, prediction: Prediction)
        -> (distance: Double, logScale: Double)? {
        let detScale = scale(of: detection)
        guard detScale > 0, prediction.scale > 0 else { return nil }
        let dx = Double(detection.midX - prediction.centroid.x)
        let dy = Double(detection.midY - prediction.centroid.y)
        return ((dx * dx + dy * dy).squareRoot() / prediction.scale,
                abs(log(detScale / prediction.scale)))
    }

    /// The cost of pairing `detection` with `candidate` at `frame` under `rule`, or nil when the rule
    /// refuses the pairing. Lower is better for every rule.
    static func cost(rule: Rule, detection: CGRect, candidate: ReplayTrack, atFrame frame: Int) -> Double? {
        switch rule {
        case .iou(let threshold):
            return iouCost(detection: detection, lastRect: candidate.lastRect, threshold: threshold)

        case .scaleNormalised(let centroidTolerance, let scaleBand):
            guard let prediction = predict(frames: candidate.frames, rects: candidate.rects, atFrame: frame),
                  let r = scaleNormalisedResiduals(detection: detection, prediction: prediction)
            else { return nil }
            // Both tolerances are PER FRAME OF GAP, capped at `gapScalingCap` frames — see that constant.
            let allowance = Double(min(prediction.dt, gapScalingCap))
            guard r.distance <= centroidTolerance * allowance,
                  r.logScale <= log(scaleBand) * allowance else { return nil }
            // One dimensionless cost from two dimensionless residuals, weighted equally. It orders only
            // pairings the gate has ALREADY admitted, so its exact shape moves nothing the report reports
            // except which of two admissible tracks a contested detection lands on.
            return r.distance + r.logScale
        }
    }
}
