import Vision
import CoreGraphics
import os

/// Injection seam for an independent face detector (spec section 4 item 6, "dual engine").
/// `FaceDetector` (Vision) is the only conformer today; a future CoreML detector
/// (YuNet / SCRFD / RetinaFace) adopts this so its boxes can be unioned with Vision's.
/// Conformers return [] for a genuine no-face image and throw only on a real failure.
public protocol FaceDetecting {
    func detectFaces(in image: CGImage) throws -> [FaceBox]
}

public struct FaceDetector: FaceDetecting {
    private static let log = Logger(subsystem: "camera.myclick", category: "RecognitionKit.FaceDetector")

    // False-positive rejection (Refs #127). Vision's `VNDetectFaceRectanglesRequest` occasionally
    // fires on non-face regions (the reported foot/leg). Every detection becomes a fail-closed blur
    // region, so a spurious box yields a spurious blur — fail-safe (no real person leaked) but it
    // erodes trust in the output. These three gates reject implausible detections at the SINGLE point
    // where an observation becomes a `FaceBox`, so every downstream consumer (live, still, tiled,
    // rotation, and secondary passes) inherits the filter. The hard constraint is recall: the gates
    // must drop non-faces WITHOUT lowering real-face recall (the #51 / #130 fail-open concern), so
    // the defaults are deliberately permissive first-guesses — TUNE on the bench, do not trust blindly.
    //
    /// Minimum `VNFaceObservation.confidence` to accept a detection. The cheapest precision lever.
    /// Vision reports a 0..1 confidence per box; a foot/leg false positive scores low, a real face
    /// high. Set low so only the most spurious boxes are dropped; raise it on the bench if non-faces
    /// still slip through, lower it if real faces start being missed. 0 disables the gate.
    let minConfidence: Float
    /// When true, additionally require the landmarks pass to find an eye/nose/mouth region for the
    /// face before accepting it (a foot yields no facial landmarks; a real face does). Stronger than
    /// the confidence floor but it depends on landmarks being populated — the Simulator's Revision2
    /// fallback may leave them empty, which is why this is OFF by default (enabling it on the
    /// Simulator would reject every face). Enable + validate on device via the bench.
    let requireLandmarks: Bool
    /// Minimum face-box shorter side as a fraction of the image's shorter side. A backstop against
    /// implausibly tiny detections that are almost always edge-crop noise. Independent of
    /// `TiledFaceDetector`'s per-TILE size gate (this is image-relative). 0 disables the gate.
    let minFaceFraction: CGFloat

    /// Default gates ship the confidence floor (cheapest lever, per the approved fix) with the
    /// landmark gate held behind it (off) and a permissive size backstop. `FaceDetector()` keeps the
    /// same construction site; only the confidence floor changes behaviour, and only by dropping the
    /// lowest-confidence (spurious) boxes.
    public init(minConfidence: Float = 0.3,
                requireLandmarks: Bool = false,
                minFaceFraction: CGFloat = 0.0) {
        self.minConfidence = minConfidence
        self.requireLandmarks = requireLandmarks
        self.minFaceFraction = minFaceFraction
    }

    // Smile-metric tuning (Refs #42). FIRST-GUESS values — calibrate against the gated debug readout, which
    // shows the raw `smile` number during real enrolments. The smile signal is corner LIFT (how far the mouth
    // corners sit above the lip centre) normalised by mouth width, optionally widened by the mouth aspect
    // ratio. Tune, don't trust blindly.
    /// Corner-lift / mouth-width ratio that maps to a full smile (1.0). A relaxed mouth sits near 0; a broad
    /// smile lifts the corners well above centre. Calibrate against the debug readout.
    static let smileLiftRef: Double = 0.10
    /// Mouth aspect ratio (width / height) that reads as a full smile for the secondary term. A neutral mouth
    /// is narrower/taller; a smile stretches wide. Calibrate against the debug readout.
    static let smileAspectRef: Double = 3.4
    /// Weight of the aspect-ratio term in the blended smile score (0 = lift only). Secondary by design.
    static let smileAspectWeight: Double = 0.35

    /// Throws if Vision fails. Callers treat a throw as "cannot decide" and fail closed;
    /// a genuine no-face image returns an empty array (not a throw).
    ///
    /// Runs TWO Vision passes on the same frame: `VNDetectFaceRectanglesRequest` for pose
    /// (yaw/pitch/roll — the head angle enrolment's pose gate needs) and
    /// `VNDetectFaceLandmarksRequest` over those same faces for the eye-centre landmarks
    /// `FaceAlignment` uses to rotate/scale the face to a canonical pose before embedding.
    /// The landmarks request is NOT a pose superset — it returns eye/nose/mouth regions but
    /// leaves yaw/pitch nil on device, which silently broke enrolment when #44 collapsed both
    /// passes into the landmarks request alone. Splitting them restores pose AND keeps the
    /// alignment landmarks. When landmarks are absent for a face the eye points come back nil
    /// and alignment degrades to a standardised square-margin crop.
    ///
    /// Only the RECTANGLES pass is load-bearing enough to throw: it is what finds the faces. A
    /// failure of the LANDMARKS pass is fail-soft (logged, faces kept with nil eyes) — see the
    /// note at that call site for why throwing there cost the whole frame.
    public func detectFaces(in image: CGImage) throws -> [FaceBox] {
        // Two Vision passes on the same frame:
        //  Stage 1 — VNDetectFaceRectanglesRequest: populates yaw/pitch/roll (the head angle enrolment's
        //            pose check needs). The landmarks request does NOT populate pose — #44 wrongly assumed
        //            it was a superset, which silently broke enrolment (yaw/pitch came back nil on device).
        //  Stage 2 — VNDetectFaceLandmarksRequest over the SAME faces (inputFaceObservations), for the
        //            eye-centre landmarks FaceAlignment uses. Order matches stage 1. Fail-soft: a throw
        //            here degrades alignment, it does not lose the faces stage 1 already found.
        // Rev3 on device (Neural Engine); Rev2 only when the engine is absent (Simulator, Vision error
        // code 9) so unit tests still run. Rev2 yields no pitch — acceptable; enrolment is device-only
        // and never runs on the Simulator.
        //
        // Neural-Engine availability is fixed for the life of the process, so the Rev3-vs-Rev2 decision is
        // probed exactly ONCE per launch (Self.supportsRevision3, a lazy static) and reused. A single
        // VNImageRequestHandler is built per call — no more constructing a Rev3 handler, running it to
        // failure, then constructing a SECOND handler for the Rev2 fallback every call (Refs #82). The
        // chosen revision is identical to the old code's outcome (Rev3 on device, Rev2 on Simulator), so
        // detection output is byte-for-byte unchanged on both.
        let rev3 = Self.supportsRevision3
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        let rects = VNDetectFaceRectanglesRequest()
        rects.revision = rev3 ? VNDetectFaceRectanglesRequestRevision3 : VNDetectFaceRectanglesRequestRevision2
        try handler.perform([rects])
        // GATE 1 — confidence floor (Refs #127). Drop the lowest-confidence boxes (foot/leg false
        // positives) before they cost a landmarks pass or become a blur region. 0 disables.
        let confident = (rects.results ?? []).filter { $0.confidence >= minConfidence }
        let poseFaces = Self.sizeFiltered(confident, image: image, minFraction: minFaceFraction)
        guard !poseFaces.isEmpty else { return [] }
        let lm = VNDetectFaceLandmarksRequest()
        lm.revision = rev3 ? VNDetectFaceLandmarksRequestRevision3 : VNDetectFaceLandmarksRequestRevision2
        lm.inputFaceObservations = poseFaces
        // FAIL-SOFT on the LANDMARKS pass. Stage 1 has already found the faces; stage 2 only REFINES them
        // (eye centres for `FaceAlignment`, the smile metric). A throw here used to fail the whole detector,
        // which the still path reads as "detection failed" — `RecognitionEngine.recognizeStill` returns nil
        // and `ModeBImporter`/the capture path fall back to obscuring the WHOLE FRAME. So a working
        // rectangles pass that found two real faces was being thrown away, and the photo came back a single
        // blanked-out rectangle. Measured on the iOS 26 Simulator: rectangles Rev2 returns 2 observations at
        // confidence 1.000, then landmarks Rev2 throws Vision error 9 ("Could not create inference context"),
        // because the Simulator has no Neural Engine to host the landmarks model.
        //
        // Degrading instead of throwing is the behaviour the rest of this file already assumes: `boxes(...)`
        // documents that an unmatched face comes back with nil eyes and `FaceAlignment` falls back to the
        // square-margin crop. Empty landmarks are simply the case where NO face matched. On device the
        // landmarks pass succeeds, so this path is never taken and output is byte-identical. Fail loud: the
        // failure is logged at error level rather than swallowed, so a landmarks pass that starts failing on
        // real hardware is visible as a recall-quality event rather than a silent alignment regression.
        var landmarkResults: [VNFaceObservation] = []
        var landmarksFailed = false
        do {
            try handler.perform([lm])
            landmarkResults = lm.results ?? []
        } catch {
            landmarksFailed = true
            Self.log.error("landmarks pass threw \(String(describing: error), privacy: .public); keeping the \(poseFaces.count, privacy: .public) detected face box(es) with no eye landmarks (alignment degrades to the square-margin crop)")
        }
        // GATE 3 is a PER-FACE precision filter ("this observation carries no facial landmarks, so it is
        // probably a foot"). When the landmarks pass failed WHOLESALE it carries no such signal — every face
        // would look landmark-less and be dropped, which is FAIL-OPEN (a real face left unobscured). So the
        // gate is skipped when the pass itself failed; it still applies normally when the pass succeeded.
        return Self.boxes(pose: poseFaces, landmarks: landmarkResults, image: image,
                          requireLandmarks: requireLandmarks && !landmarksFailed)
    }

    /// GATE 2 — image-relative size backstop (Refs #127). Rejects boxes whose shorter side is below
    /// `minFraction` of the image's shorter side: implausibly tiny detections are almost always
    /// edge-crop noise, not faces. `minFraction <= 0` disables the gate (returns the input unchanged).
    private static func sizeFiltered(_ faces: [VNFaceObservation],
                                     image: CGImage,
                                     minFraction: CGFloat) -> [VNFaceObservation] {
        guard minFraction > 0 else { return faces }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let minSide = min(w, h) * minFraction
        return faces.filter { obs in
            // boundingBox is normalised [0,1]; convert the shorter side to pixels.
            let bb = obs.boundingBox
            let shorter = min(bb.width * w, bb.height * h)
            return shorter >= minSide
        }
    }

    /// Process-wide cached answer to "can this device run Vision's Revision3 face requests?".
    /// Neural-Engine availability never changes at runtime, so we probe ONCE per launch — the first
    /// time any `FaceDetector` calls `detectFaces(in:)` — and reuse the result for every later call.
    ///
    /// This is a NEURAL-ENGINE capability probe, not an OS-version probe. Rev3 shipped in iOS 15, so
    /// an `#available(iOS 15, *)` check reads true on the iOS-17+ Simulator — yet Rev3 face requests
    /// still fail there because the Simulator has no Neural Engine. Only actually RUNNING a Rev3
    /// request tells us whether it works, so the probe runs a Rev3 `VNDetectFaceRectanglesRequest`
    /// over a 1x1 throwaway image: on device it succeeds (true); where the engine is absent
    /// (Simulator) it throws (false).
    ///
    /// Robustness (Refs #567): the fallback is triggered by ANY probe failure, not by matching a
    /// specific error. The earlier code special-cased the undocumented Vision error `code == 9` — a
    /// private constant Apple can change between releases; if it ever changed, the throw would escape
    /// and detection would fail silently. We no longer depend on that value: any thrown error (or a
    /// probe image we cannot even build) means "Rev3 is not usable here, use Rev2". The outcome on
    /// every supported OS is unchanged — device succeeds → Rev3; Simulator throws → Rev2 — so
    /// detection output is byte-for-byte identical, without the brittle error-code match.
    ///
    /// Lazy `static let` gives us the once-per-process, thread-safe initialisation for free.
    static let supportsRevision3: Bool = {
        var pixel: [UInt8] = [0]
        guard let ctx = CGContext(data: &pixel,
                                  width: 1, height: 1,
                                  bitsPerComponent: 8, bytesPerRow: 1,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let probeImage = ctx.makeImage() else {
            // Cannot build the probe image — assume the engine is absent and use the Rev2 path.
            return false
        }
        let probe = VNDetectFaceRectanglesRequest()
        probe.revision = VNDetectFaceRectanglesRequestRevision3
        let handler = VNImageRequestHandler(cgImage: probeImage, orientation: .up, options: [:])
        do {
            try handler.perform([probe])
            return true
        } catch {
            // ANY probe failure means the Rev3 engine is not usable here (typically the Simulator,
            // which has no Neural Engine). Fall to the Rev2 path rather than letting the error escape
            // — no dependency on the exact (undocumented) Vision error code that surfaces.
            return false
        }
    }()

    // Pose (yaw/pitch/roll) + rect from the rectangles observation (reliably populated); eye centres from
    // the matched landmarks observation (same order via inputFaceObservations). Eyes nil if unmatched ->
    // FaceAlignment falls back to the square-margin crop.
    //
    // GATE 3 — landmark gate (Refs #127). When `requireLandmarks` is true, a face is dropped entirely
    // unless its matched landmarks observation actually carries facial landmark regions (a foot/leg
    // false positive yields none; a real face does). Held behind the confidence floor and off by
    // default because the Simulator's Revision2 fallback may leave landmarks empty — enabling it there
    // would reject every face. Validate on device via the bench before turning it on.
    private static func boxes(pose: [VNFaceObservation], landmarks: [VNFaceObservation], image: CGImage,
                              requireLandmarks: Bool) -> [FaceBox] {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        // Pair each pose rectangle to its landmarks observation by GEOMETRY (max IoU), not by list
        // index. VNDetectFaceLandmarksRequest does NOT guarantee its results preserve the
        // `inputFaceObservations` order, so index pairing can cross two faces — each gets the other's
        // eyes, and the eye-aligned crop then lands on the wrong face. Observed on the bench (IMG_1844
        // / case 5): the live path tagged the left box with the right face's identity while the still
        // path was correct. Both passes' bounding boxes live in the same normalised [0,1] space, so
        // max-IoU pairs them safely; single-face and correctly-ordered multi-face are unchanged.
        let pairing = pairLandmarksToPoses(poseBoxes: pose.map { $0.boundingBox },
                                           landmarkBoxes: landmarks.map { $0.boundingBox })
        return pose.enumerated().compactMap { (i, obs) -> FaceBox? in
            let lmObs: VNFaceObservation? = pairing[i].map { landmarks[$0] }
            if requireLandmarks && !hasFacialLandmarks(lmObs) { return nil }
            let bb = obs.boundingBox
            // Shared Vision normalised -> pixel y-flip (Refs #349).
            let rect = VisionGeometry.pixelRect(fromNormalized: bb, imageWidth: w, imageHeight: h)
            let eyes = lmObs.map { eyeCentres($0, boundingBox: $0.boundingBox, imageW: w, imageH: h) } ?? (nil, nil)
            let smile = lmObs.flatMap { smileMetric($0) }
            return FaceBox(rect: rect.integral.intersection(bounds),
                           yaw: obs.yaw?.doubleValue,
                           pitch: obs.pitch?.doubleValue,
                           roll: obs.roll?.doubleValue,
                           leftEye: eyes.0,
                           rightEye: eyes.1,
                           smile: smile)
        }
    }

    /// For each pose rectangle, the index of the landmarks observation that overlaps it most
    /// (max IoU), or nil when nothing overlaps — eyes then unavailable, so `FaceAlignment` falls
    /// back to the square-margin crop. Pairs by geometry rather than list index because
    /// `VNDetectFaceLandmarksRequest` does not guarantee its result order matches the input
    /// observations; index pairing crosses two nearby faces and swaps their eyes (the IMG_1844
    /// live/still identity mismatch). Inputs are in the same normalised space, so IoU is comparable.
    ///
    /// The pairing is one-to-one (greedy-EXCLUSIVE): a landmarks observation, once assigned to a
    /// pose, is consumed and cannot be reused (Refs #612). Without this, two siblings photographed
    /// close together — whose pose boxes overlap the SAME landmarks observation most — both pair to
    /// it; the second child then inherits the first child's eye points, `FaceAlignment.alignByEyes`
    /// centres the 112×112 crop on the wrong eyes, the embedding craters (cosine ≈ 0), and an
    /// enrolled child is misclassified a stranger and obscured. Greedy-exclusive is the standard
    /// practical approximation to optimal bipartite assignment for the typical 1–5 face count here;
    /// the full Hungarian algorithm is unnecessary at this scale.
    ///
    /// Complexity is O(poses × landmarks): each pose scans the still-unconsumed landmark boxes.
    /// Acceptable for the expected n (a parent + a handful of children). A dense Mode B school
    /// import (20–40 faces) would make this the place to add a spatial pre-filter (only compare a
    /// face to landmark boxes whose rectangles intersect); not needed at current scale — Refs #524.
    static func pairLandmarksToPoses(poseBoxes: [CGRect], landmarkBoxes: [CGRect]) -> [Int?] {
        var consumed = Set<Int>()
        return poseBoxes.map { pose in
            var bestIdx: Int?
            var bestIoU = 0.0
            for (j, lm) in landmarkBoxes.enumerated() where !consumed.contains(j) {
                let overlap = BoxMerging.iou(pose, lm)
                if overlap > bestIoU { bestIoU = overlap; bestIdx = j }
            }
            if let idx = bestIdx { consumed.insert(idx) }
            return bestIdx
        }
    }

    /// True when the landmarks observation carries at least one populated facial landmark region
    /// (eyes / nose / mouth). A non-face detection (a foot) returns no landmarks; a real face does.
    /// nil or a landmarks object with no populated regions reads as "no landmarks".
    private static func hasFacialLandmarks(_ obs: VNFaceObservation?) -> Bool {
        guard let landmarks = obs?.landmarks else { return false }
        let regions: [VNFaceLandmarkRegion2D?] = [
            landmarks.leftEye, landmarks.rightEye, landmarks.nose, landmarks.outerLips, landmarks.innerLips
        ]
        return regions.contains { ($0?.pointCount ?? 0) > 0 }
    }

    /// Eye-centre points in image-pixel coordinates with a top-left origin (the same space as
    /// `FaceBox.rect`). Vision landmark regions are normalised [0,1] RELATIVE TO THE FACE
    /// BOUNDING BOX, bottom-left origin; we map each point through the bounding box and then
    /// flip Y into the top-left pixel space. Returns nil for an eye whose region is empty (the
    /// Revision2 fallback may not populate every region), which makes `FaceAlignment` fall back
    /// to the square-margin crop for that face.
    private static func eyeCentres(_ obs: VNFaceObservation,
                                   boundingBox bb: CGRect,
                                   imageW w: CGFloat,
                                   imageH h: CGFloat) -> (CGPoint?, CGPoint?) {
        guard let landmarks = obs.landmarks else { return (nil, nil) }
        func centre(of region: VNFaceLandmarkRegion2D?) -> CGPoint? {
            guard let region, region.pointCount > 0 else { return nil }
            let pts = region.normalizedPoints
            var sx: CGFloat = 0, sy: CGFloat = 0
            for p in pts { sx += p.x; sy += p.y }
            let n = CGFloat(pts.count)
            // Mean of the region's points = its centre, normalised within the bounding box.
            let nx = sx / n, ny = sy / n
            // Region-normalised -> image-normalised (bottom-left) -> pixel top-left.
            let imgX = (bb.minX + nx * bb.width) * w
            let imgY = (1 - (bb.minY + ny * bb.height)) * h
            return CGPoint(x: imgX, y: imgY)
        }
        return (centre(of: landmarks.leftEye), centre(of: landmarks.rightEye))
    }

    /// A 0..1 smile signal from the mouth's `outerLips` region. Returns nil when `outerLips` is empty (the
    /// Revision2 fallback may not populate it), which makes enrolment treat the smile factor as absent.
    ///
    /// `outerLips.normalizedPoints` are in the FACE BOUNDING-BOX space (bottom-left origin, higher y = higher
    /// on the face), so a real smile lifts the corner points ABOVE the lip centre. We work directly in that
    /// normalised space: lift and width are both box-relative ratios, so no pixel mapping is needed.
    ///   - corners: leftmost and rightmost points by x (the mouth corners).
    ///   - centre:  the mean of all points (the lip centre).
    ///   - lift:    `(meanCornerY - centreY) / mouthWidth` — positive when the corners sit above centre.
    /// A secondary mouth-aspect term (width / height) nudges wide grins up. Both are normalised to 0..1 by
    /// the tunable `smileLiftRef` / `smileAspectRef` and blended by `smileAspectWeight`, then clamped.
    private static func smileMetric(_ obs: VNFaceObservation) -> Double? {
        guard let region = obs.landmarks?.outerLips, region.pointCount > 0 else { return nil }
        let pts = region.normalizedPoints
        guard pts.count >= 3 else { return nil }

        var minX = pts[0].x, maxX = pts[0].x
        var minY = pts[0].y, maxY = pts[0].y
        var leftCorner = pts[0], rightCorner = pts[0]
        var sx: CGFloat = 0, sy: CGFloat = 0
        for p in pts {
            if p.x < minX { minX = p.x; leftCorner = p }
            if p.x > maxX { maxX = p.x; rightCorner = p }
            minY = min(minY, p.y); maxY = max(maxY, p.y)
            sx += p.x; sy += p.y
        }
        let n = CGFloat(pts.count)
        let centreY = sy / n
        let mouthWidth = maxX - minX
        let mouthHeight = maxY - minY
        let eps: CGFloat = 1e-4
        guard mouthWidth > eps else { return nil }

        let cornerYAvg = (leftCorner.y + rightCorner.y) / 2
        // SIGN NOTE (unresolved — Refs #562, requires-device-test): normalizedPoints use a bottom-left
        // origin (higher y = higher on the face), so on that reasoning a smile should make `lift` POSITIVE
        // (corners above centre). But the sign is NOT provable from code alone — it depends on how Vision
        // orders/orients the `outerLips` points on-device, which cannot be observed on the Simulator. It is
        // left AS-IS deliberately: flipping it blind could invert the enrolment quality signal (good smiling
        // captures rejected, poor ones kept). Resolve by reading the Diagnostics pose HUD's live `smile`
        // value while smiling vs neutral on a device; if it reads LOW for an obvious grin, flip the sign on
        // THIS one line (as `matches()` documents) and delete this note. Do not flip without that check.
        let lift = Double((cornerYAvg - centreY) / max(mouthWidth, eps))

        let liftTerm = max(0, min(1, lift / smileLiftRef))
        // Secondary: a wide grin stretches the mouth (high width/height). Normalised against a neutral-ish ref.
        let aspect = Double(mouthWidth / max(mouthHeight, eps))
        let aspectTerm = max(0, min(1, aspect / smileAspectRef))

        let blended = (1 - smileAspectWeight) * liftTerm + smileAspectWeight * aspectTerm
        return max(0, min(1, blended))
    }
}
