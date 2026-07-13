import CoreGraphics
import Foundation
import RecognitionKit

/// Deep per-frame recognition used by Pass 1's IDENTIFY step (the "who is this?" audit). Production uses
/// `RecognitionEngine.recognizeStill` (the thorough tiled path); tests inject fixed faces.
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

/// Cheap per-frame LOCALISE step of Pass 1 (the "where are the faces?" change sensor). Production uses
/// `RecognitionEngine.locateFaces` (single-pass, downscaled); tests inject fixed boxes. Boxes are in the
/// SAME full-res upright pixel space as `VideoFrameRecognizing.recognize`.
protocol VideoFrameLocating {
    /// Fail-closed: `nil` means the detector threw (Pass 1 synthesises a whole-frame obscure for that frame).
    /// `[]` means "no faces here". Never collapse the two.
    func locate(in image: CGImage) -> [CGRect]?
}

extension RecognitionEngine: VideoFrameLocating {
    func locate(in image: CGImage) -> [CGRect]? {
        locateFaces(in: image, orientation: .up)
    }
}

/// Pass 1 of the video render pipeline (PROTOCOL §8.14–8.15, issue #665): stream frames once, associate
/// detections into person-tracks, decide one whole-clip keep-or-obscure verdict per track with
/// provisional-obscure + backtrack correction. Writes ONLY a compact `VideoTrackTimeline` — no pixels.
/// Pass 2 consumes the timeline to render.
///
/// SAMPLED RECOGNITION (the speed-up, spec `video-develop-sampled-recognition`): the expensive tiled
/// `recognizeStill` used to run on EVERY frame (80–92% of develop time). It now separates two costs:
///
///  - **LOCALISE — every frame (cheap).** A downscaled single-pass detector (`locate`) finds face boxes on
///    every frame, so no face-bearing region is ever un-localised, and doubles as the CHANGE SENSOR.
///  - **IDENTIFY — sampled (expensive).** The tiled `recognize` (detect + embed + roster-match) runs only on
///    an AUDIT frame: the first frame, any frame a change cue fires (new face / face-count change / crossing /
///    big motion), or a ~1-second timer floor (`auditIntervalFrames`). Between audits, tracks COAST on the
///    cheap localisation, carrying the last audit's verdict.
///
/// FAIL-CLOSED, held frame-by-frame (this is non-negotiable — sampling may only ever obscure MORE, never
/// less):
///  - A track is kept clear ONLY when a deep audit CONFIDENTLY recognised it; anything short of that (never
///    audited, audited-and-unmatched, association-ambiguous) obscures on every frame it appears.
///  - A NEW face is localised on its first frame and, having no confident keep verdict, is obscured
///    immediately — and its appearance is a change cue, so it is identified at once.
///  - A CROSSING is a change cue, forcing a re-identify so a kept track can't be continued onto the wrong
///    person through an overlap.
///  - A cheap-pass MISS is caught by the deep audit: when the full-res tiled detector finds a face the cheap
///    localiser did not find at the audit frame, the coasted frames since the last audit are whole-frame
///    obscured (offline develop finalises the plan before Pass 2 renders, so the correction reaches back and
///    no sharp frame is ever written).
///  - A detector error (cheap or deep) whole-frame obscures that frame.
///
/// Association is geometric (IoU continuity), mirroring enrolment's subject-track gate. Crossing / near-tie
/// IoU is marked `associationAmbiguous` and stays provisionally obscured until a later confident match on the
/// same track re-establishes identity; `finalize` then backtrack-corrects earlier ambiguous frames so the
/// whole-clip keep verdict applies.
struct VideoTrackAnalyser {
    /// Minimum IoU to continue an existing track. Same ballpark as enrolment's subject-track gate
    /// (`EnrolmentModel.subjectTrackIoU = 0.3`); tune on device / bench if needed.
    static let continueIoU: Double = 0.3
    /// When the top two candidate tracks are within this IoU margin of each other, association is
    /// ambiguous (crossing) — the detection is still attached to the best track but flagged so those
    /// frames stay provisionally obscured until identity re-establishes.
    static let ambiguityMargin: Double = 0.08

    // MARK: - Change-cue thresholds (the sampled-recognition sensor). All bench-tunable.

    /// A cheap box that continues a track but overlaps its previous box by LESS than this forces a deep audit
    /// ("big motion" cue): fast motion is exactly where a carried keep verdict is most at risk of sliding onto
    /// the wrong face, so we re-identify rather than coast. Above `continueIoU` (still the same track) but a
    /// conservative floor for "the box moved a lot".
    static let motionContinueIoU: Double = 0.5
    /// Two detections in the SAME frame overlapping each other by MORE than this are crossing / merging — force
    /// a deep re-check so a kept track can't be continued onto the wrong person through the overlap.
    static let crossingIoU: Double = 0.35
    /// A deep-audit face counts as "cheap-missed" when NO cheap box on the audit frame overlaps it by at least
    /// this. Loose enough to tolerate downscale/rescale rounding between the cheap and deep boxes, tight enough
    /// that a genuinely-missed face (no nearby cheap box) is caught and the coasted gap whole-frame obscured.
    static let missOverlapIoU: Double = 0.2

    /// Default ~1-second timer-floor cadence when the caller does not derive it from the clip's frame rate
    /// (30 ≈ 1 s at 30 fps). Production passes the fps-derived value from `VideoRenderWorker`.
    static let defaultAuditIntervalFrames: Int = 30

    private let recognizer: any VideoFrameRecognizing
    /// Cheap every-frame localiser (the change sensor). `nil` ⇒ no sensor available, so Pass 1 falls back to a
    /// deep audit on EVERY frame — the original (pre-sampling) behaviour, still fully fail-closed, just slower.
    /// This is what keeps the existing recognizer-only tests and callers byte-for-byte unchanged.
    private let localiser: (any VideoFrameLocating)?
    /// Deep-audit at least this often (the ~1 s timer floor), even when no change cue fires, to catch slow drift.
    private let auditIntervalFrames: Int

    private var openTracks: [MutableTrack] = []
    private var nextFrameIndex = 0
    /// Frame index of the last DEEP audit (identify). `-1` before the first audit.
    private var lastAuditFrame = -1
    /// Cheap-box count on the previous localised frame, for the face-count-change cue. `-1` forces a cue (used
    /// after a cheap-detector error so the next frame re-audits).
    private var lastCheapCount = -1

    /// Full dependency-injection init. `localiser: nil` (the default) selects the pre-sampling behaviour —
    /// a deep audit on every frame — so existing tests and callers that pass only a `recognizer` are unchanged.
    init(recognizer: any VideoFrameRecognizing = RecognitionEngine(
            pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
         localiser: (any VideoFrameLocating)? = nil,
         auditIntervalFrames: Int = VideoTrackAnalyser.defaultAuditIntervalFrames) {
        self.recognizer = recognizer
        self.localiser = localiser
        self.auditIntervalFrames = max(1, auditIntervalFrames)
    }

    /// Convenience for production: one `RecognitionEngine` drives BOTH the cheap localise and the deep audit.
    /// `auditIntervalFrames` is the ~1 s timer floor (derive from the clip's frame rate at the call site).
    init(engine: RecognitionEngine,
         auditIntervalFrames: Int = VideoTrackAnalyser.defaultAuditIntervalFrames) {
        self.init(recognizer: engine, localiser: engine, auditIntervalFrames: auditIntervalFrames)
    }

    /// Ingest one upright frame. Runs the cheap localiser every frame; runs the deep audit only on the first
    /// frame, on a change cue, or on the ~1 s timer floor. Fail-closed throughout (see the type doc): a
    /// detector throw (cheap or deep) whole-frame obscures that frame; a cheap-pass miss caught by an audit
    /// whole-frame obscures the coasted gap.
    mutating func ingest(frame: CGImage, roster: [EnrolledPerson]) {
        let frameIndex = nextFrameIndex
        nextFrameIndex += 1
        let size = CGSize(width: frame.width, height: frame.height)

        guard let localiser else {
            // No cheap sensor: deep-audit every frame (original pre-sampling behaviour).
            deepAudit(frame: frame, frameIndex: frameIndex, roster: roster, cheapBoxes: nil, size: size)
            lastAuditFrame = frameIndex
            return
        }

        guard let cheapBoxes = localiser.locate(in: frame) else {
            // Cheap detector threw: cannot localise → whole-frame obscure (fail-closed). Force a re-audit next
            // frame by invalidating the count baseline; do NOT advance lastAuditFrame (this was not an identify).
            appendWholeFrameObscure(frames: [frameIndex], size: size)
            lastCheapCount = -1
            return
        }

        let mustAudit = frameIndex == 0
            || lastAuditFrame < 0
            || (frameIndex - lastAuditFrame) >= auditIntervalFrames   // ~1 s timer floor
            || changeCue(cheapBoxes: cheapBoxes)                      // new / count / crossing / motion

        if mustAudit {
            deepAudit(frame: frame, frameIndex: frameIndex, roster: roster, cheapBoxes: cheapBoxes, size: size)
            lastAuditFrame = frameIndex
        } else {
            // Coast: attach the cheap boxes as localisation-only observations (no identity). Tracks carry their
            // last audit's verdict; an un-audited / unmatched track stays obscure (fail-closed default).
            associate(detections: cheapBoxes.map(Detection.init(rect:)), frameIndex: frameIndex,
                      allowIdentity: false)
        }
        lastCheapCount = cheapBoxes.count
    }

    /// Close Pass 1: emit the final timeline with whole-clip verdicts and backtrack correction.
    ///
    /// Backtrack rule (PROTOCOL §8.15): once a track is confidently recognised, earlier frames that were
    /// provisionally obscured solely for association ambiguity are corrected to KEEP — the whole-clip verdict
    /// applies to every frame the track appears in (including the cheap COAST frames between audits). A
    /// never-resolved track (and every synthetic whole-frame-obscure track) stays obscure for its entire span.
    mutating func finalize(rosterVersionStamp: String? = nil) -> VideoTrackTimeline {
        let tracks: [VideoTrack] = openTracks.map { mutable in
            let keep = mutable.personID != nil
            var observations = mutable.observations
            if keep {
                observations = observations.map { obs in
                    guard obs.associationAmbiguous else { return obs }
                    return VideoTrackObservation(
                        frameIndex: obs.frameIndex,
                        rect: obs.rect,
                        isMatch: true,
                        similarity: max(obs.similarity, mutable.bestSimilarity),
                        personID: mutable.personID,
                        personName: mutable.personName,
                        associationAmbiguous: false)
                }
            }
            return VideoTrack(
                id: mutable.id,
                observations: observations,
                personID: keep ? mutable.personID : nil,
                personName: keep ? mutable.personName : nil,
                verdict: keep ? .keep : .obscure)
        }
        openTracks = []
        nextFrameIndex = 0
        lastAuditFrame = -1
        lastCheapCount = -1
        return VideoTrackTimeline(tracks: tracks, rosterVersionStamp: rosterVersionStamp)
    }

    // MARK: - Deep audit (identify + catch cheap-pass misses)

    /// Run the expensive tiled recognizer on this frame: (a) identify each face (keep vs obscure) and (b) catch
    /// faces the cheap localiser missed. `cheapBoxes` is what the cheap pass found on THIS frame (nil in the
    /// no-localiser fallback), used only for the miss comparison.
    private mutating func deepAudit(frame: CGImage, frameIndex: Int, roster: [EnrolledPerson],
                                    cheapBoxes: [CGRect]?, size: CGSize) {
        guard let recognized = recognizer.recognize(in: frame, against: roster) else {
            // Deep detector threw: cannot decide → whole-frame obscure (fail-closed).
            appendWholeFrameObscure(frames: [frameIndex], size: size)
            return
        }

        associate(detections: recognized.map(Detection.init(face:)), frameIndex: frameIndex, allowIdentity: true)

        // MISS-DETECTION (spec §Design.1b + §4): if the full-res tiled detector found a face the cheap pass did
        // NOT find at this same frame, the cheap sensor is under-detecting in this scene, so the coasted frames
        // since the last audit cannot be trusted → whole-frame obscure that gap. Offline develop finalises the
        // plan before Pass 2 renders, so this correction reaches back and no sharp frame is ever written.
        guard let cheapBoxes else { return }
        let cheapMissed = recognized.contains { face in
            !cheapBoxes.contains { BoxMerging.iou($0, face.rect) >= Self.missOverlapIoU }
        }
        if cheapMissed, lastAuditFrame >= 0, frameIndex - lastAuditFrame > 1 {
            appendWholeFrameObscure(frames: Array((lastAuditFrame + 1)..<frameIndex), size: size)
        }
    }

    // MARK: - Change cues (the sampled-recognition sensor)

    /// True when the cheap boxes signal a scene change that could alter WHO is present, so the frame needs a
    /// deep audit: a face-count change, a new face (attaches to no track), big motion (attaches only weakly), or
    /// a crossing (near-tie continuation, or two boxes overlapping each other). Pure geometry over the cheap
    /// boxes and the open tracks' last observations — cheap, so it can gate every frame.
    private func changeCue(cheapBoxes: [CGRect]) -> Bool {
        if cheapBoxes.count != lastCheapCount { return true }   // face-count change

        // Crossing / merge: any two current boxes overlap each other strongly.
        if cheapBoxes.count > 1 {
            for i in 0..<(cheapBoxes.count - 1) {
                for j in (i + 1)..<cheapBoxes.count where BoxMerging.iou(cheapBoxes[i], cheapBoxes[j]) > Self.crossingIoU {
                    return true
                }
            }
        }

        let lasts = openTracks.compactMap { $0.isSynthetic ? nil : $0.observations.last?.rect }
        for box in cheapBoxes {
            var best = 0.0, second = 0.0
            for r in lasts {
                let overlap = BoxMerging.iou(box, r)
                if overlap > best { second = best; best = overlap }
                else if overlap > second { second = overlap }
            }
            if best < Self.continueIoU { return true }        // NEW face / continuity broken by a big jump
            if best < Self.motionContinueIoU { return true }  // BIG motion (continues, but weakly)
            if second > 0, best - second <= Self.ambiguityMargin { return true }  // ambiguous continuation (crossing)
        }
        return false
    }

    // MARK: - Association (shared by deep audit + coast)

    /// Attach frame detections to open tracks by IoU continuity, mint new tracks for unassociated detections,
    /// and flag near-tie continuations as `associationAmbiguous`. Identity (personID/name) is set ONLY when
    /// `allowIdentity` is true (deep audit) AND the detection matched — cheap coast detections never carry
    /// identity, so a track's keep verdict can only ever come from a confident deep audit (fail-closed).
    /// Synthetic whole-frame-obscure tracks never participate in association.
    private mutating func associate(detections: [Detection], frameIndex: Int, allowIdentity: Bool) {
        var trackTaken = Set<UUID>()
        var detectionTaken = Set<Int>()
        var pairs: [(det: Int, trackIdx: Int, iou: Double)] = []
        for (di, det) in detections.enumerated() {
            for (ti, track) in openTracks.enumerated() where !track.isSynthetic {
                guard let last = track.observations.last else { continue }
                let overlap = BoxMerging.iou(det.rect, last.rect)
                if overlap >= Self.continueIoU {
                    pairs.append((di, ti, overlap))
                }
            }
        }
        pairs.sort { $0.iou > $1.iou }

        for pair in pairs {
            guard !detectionTaken.contains(pair.det), !trackTaken.contains(openTracks[pair.trackIdx].id)
            else { continue }
            let rivals = pairs.filter {
                $0.det == pair.det && $0.trackIdx != pair.trackIdx && !trackTaken.contains(openTracks[$0.trackIdx].id)
            }
            let ambiguous = rivals.contains { pair.iou - $0.iou <= Self.ambiguityMargin }
            let det = detections[pair.det]
            openTracks[pair.trackIdx].observations.append(Self.observation(
                frameIndex: frameIndex, det: det, ambiguous: ambiguous))
            if allowIdentity, det.isMatch {
                openTracks[pair.trackIdx].personID = det.personID
                openTracks[pair.trackIdx].personName = det.personName
                openTracks[pair.trackIdx].bestSimilarity = max(
                    openTracks[pair.trackIdx].bestSimilarity, det.similarity)
            }
            detectionTaken.insert(pair.det)
            trackTaken.insert(openTracks[pair.trackIdx].id)
        }

        for (di, det) in detections.enumerated() where !detectionTaken.contains(di) {
            var track = MutableTrack(id: UUID())
            if allowIdentity, det.isMatch {
                track.personID = det.personID
                track.personName = det.personName
                track.bestSimilarity = det.similarity
            }
            track.observations.append(Self.observation(frameIndex: frameIndex, det: det, ambiguous: false))
            openTracks.append(track)
        }
    }

    /// Append a synthetic, non-associable track that obscures the WHOLE frame on each of `frames` (fail-closed
    /// cover for a detector error or a caught cheap-pass miss). `personID == nil` ⇒ `finalize` gives it the
    /// obscure verdict; its full-frame rect then blurs those frames in Pass 2.
    private mutating func appendWholeFrameObscure(frames: [Int], size: CGSize) {
        guard !frames.isEmpty else { return }
        var synthetic = MutableTrack(id: UUID())
        synthetic.isSynthetic = true
        let rect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        for f in frames {
            synthetic.observations.append(VideoTrackObservation(
                frameIndex: f, rect: rect, isMatch: false, similarity: -1,
                personID: nil, personName: nil, associationAmbiguous: false))
        }
        openTracks.append(synthetic)
    }

    // MARK: - Internals

    /// One frame detection, unifying the cheap localiser's boxes (no identity) and the deep recognizer's faces.
    private struct Detection {
        let rect: CGRect
        let isMatch: Bool
        let similarity: Double
        let personID: UUID?
        let personName: String?

        /// Cheap localisation-only detection: a box with no identity (never sets a track's keep verdict).
        init(rect: CGRect) {
            self.rect = rect
            self.isMatch = false
            self.similarity = -1
            self.personID = nil
            self.personName = nil
        }

        /// Deep-audit detection carrying the recognizer's verdict + identity.
        init(face: RecognizedFace) {
            self.rect = face.rect
            self.isMatch = face.isMatch
            self.similarity = face.similarity
            self.personID = face.personID
            self.personName = face.personName
        }
    }

    private struct MutableTrack {
        let id: UUID
        var observations: [VideoTrackObservation] = []
        var personID: UUID?
        var personName: String?
        var bestSimilarity: Double = -1
        /// A whole-frame-obscure filler track (detector error / caught cheap-pass miss). Never associated to,
        /// never contributes to change cues — it exists only to force fail-closed coverage on its frames.
        var isSynthetic: Bool = false
    }

    private static func observation(frameIndex: Int, det: Detection, ambiguous: Bool)
        -> VideoTrackObservation {
        VideoTrackObservation(
            frameIndex: frameIndex,
            rect: det.rect,
            isMatch: det.isMatch,
            similarity: det.similarity,
            personID: det.personID,
            personName: det.personName,
            associationAmbiguous: ambiguous)
    }
}
