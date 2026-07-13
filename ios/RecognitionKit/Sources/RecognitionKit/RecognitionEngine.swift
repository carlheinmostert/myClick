import CoreImage
import CoreGraphics
import Dispatch
import os
#if DEBUG
import Foundation   // NSLock for the DEBUG-only disjoint-slot-write assertion below; not linked in release.
#endif

/// One recognised (or unrecognised) face, in the UPRIGHT image's pixel space.
///
/// `rect` is in pixel coordinates with a top-left origin — the same space as `FaceBox.rect`,
/// measured against the upright image the engine detected in (orientation already applied).
public struct RecognizedFace: Sendable {
    /// Pixel coords, top-left origin, in the UPRIGHT image (same space as `FaceBox.rect`).
    public let rect: CGRect
    public let isMatch: Bool
    /// nil for a stranger; the matched person's name for a recognised face.
    public let personName: String?
    /// nil for a stranger; the matched roster person's STABLE server id (`EnrolledPerson.id` ==
    /// `person_id`) for a recognised face. This is the REAL person identity — distinct from the per-face
    /// review UUID the app mints downstream — and it is what the publish/distribute path keys on to resolve
    /// each recognised child's per-Click sharing consent (a nil id is a stranger/unidentified face that the
    /// shared-copy masker leaves obscured, fail-closed). Defaulted nil in the init so existing construction
    /// sites and the bench are unchanged.
    public let personID: UUID?
    public let similarity: Double
    /// True when this face was hidden because the crop/embed step could NOT run (no aligned crop, or
    /// `pipeline.embed` threw) — i.e. the embedder never produced a vector to match against, as opposed
    /// to a stranger the embedder DID evaluate and reject. Either way the face stays fail-closed
    /// (hidden); this only distinguishes WHY. The caller aggregates it: when EVERY detected face in a
    /// capture carries this flag, the embedding pipeline is wholly unavailable (e.g. the CoreML model
    /// failed to load) and the user should be told recognition is down rather than left to guess why
    /// their own people came back blurred (issue #59).
    public let embedFailed: Bool

    /// The best-matching roster person's name regardless of threshold — populated even when this face
    /// is a stranger (`isMatch == false`). Pure telemetry: the app reads `personName` (threshold-gated)
    /// and ignores this. The test-bench threshold sweep needs the best candidate for every face to
    /// compute precision/recall at thresholds the face would otherwise be classified a stranger under.
    /// Defaults to `nil` (safe default for existing construction sites; `nil` also when the roster is
    /// empty or the embed step failed).
    public let bestPersonName: String?
    /// The best cosine similarity over the whole roster, regardless of threshold. Defaults to `-1`
    /// (safe default; `-1` is also the empty-roster / embed-failed value).
    public let bestScore: Double

    /// Which crop path produced this face's embedding: `true` = eye-landmark ALIGNED (the canonical
    /// ArcFace path the matcher threshold is calibrated for), `false` = the square-margin FALLBACK
    /// (no eyes found, so an unaligned, looser crop whose match score craters — Refs #44/#98). `nil`
    /// when no crop was produced (embed failed) or for construction sites that don't track it. Pure
    /// telemetry: it never changes the match decision. The test bench surfaces it as a
    /// recognition-quality signal so a silent slide onto the cratering fallback path is caught (a
    /// face that SHOULD match but quietly fell back is a recall regression the score alone hides).
    public let eyesAligned: Bool?

    public init(rect: CGRect, isMatch: Bool, personName: String?, similarity: Double,
                embedFailed: Bool = false, bestPersonName: String? = nil, bestScore: Double = -1,
                eyesAligned: Bool? = nil, personID: UUID? = nil) {
        self.rect = rect
        self.isMatch = isMatch
        self.personName = personName
        self.personID = personID
        self.similarity = similarity
        self.embedFailed = embedFailed
        self.bestPersonName = bestPersonName
        self.bestScore = bestScore
        self.eyesAligned = eyesAligned
    }
}

/// The ONE shared recognition engine. Composes RecognitionKit's building blocks
/// (`RecognitionPipeline`, `TiledFaceDetector`, `FaceDetector`, `ImageRotation`,
/// `RotatedBoxMapping`, `BoxMerging`) into the two recognition paths the product runs:
///
///  - `recognizeLive`   — the FAST single-pass path the live viewfinder uses.
///  - `recognizeStill`  — the THOROUGH multi-pass path the shutter still uses.
///
/// Both paths share ONE per-face crop -> embed -> match kernel, so the crop is defined exactly
/// once. The engine knows nothing about cameras, app state, crypto, storage, UI, or obscuring —
/// it turns (image, orientation, roster) into `[RecognizedFace]`. The phone app's processors and
/// the test bench both drive this same code, so the bench measures what the phone will run.
///
/// Orientation is applied ONCE at the top of each path: `(image, orientation)` becomes an upright
/// CGImage and ALL detection, cropping, and returned rects live in that upright pixel space.
/// `.up` is a no-op, so an already-upright frame (as the app passes) is byte-identical to passing
/// the raw CGImage straight through.
///
/// Fail-closed: a detector throw returns nil (the caller treats nil as "cannot decide" and hides).
/// A face that can't be cropped or embedded is returned as a non-match with whatever similarity the
/// (skipped) match would give, i.e. a stranger.
public struct RecognitionEngine {
    private let pipeline: RecognitionPipeline
    private let tiledDetector: any TiledFaceDetecting
    private let baseDetector: FaceDetector
    private let rotationAngles: [Double]
    private let mergeIoUThreshold: Double
    private let secondaryDetectors: [FaceDetecting]

    /// Observability for the still path's recall passes. The rotation and secondary-detector passes
    /// are fail-soft (`try?` + silent `return`): a throw there contributes no boxes but never fails the
    /// capture, so a broken pass silently degrades recall with no trace. These log lines make such a
    /// drop visible without changing behaviour (the passes stay fail-soft, the still stays fail-closed
    /// on a tiled throw). `Logger` is `Sendable`/thread-safe, so it is safe to call from inside the
    /// `concurrentPerform` fan-out. Refs #184.
    private static let log = Logger(subsystem: "camera.myclick.recognitionkit", category: "engine")

    /// Mirrors `CaptureProcessor`'s init defaults so the bench and the app compose the engine
    /// identically.
    public init(pipeline: RecognitionPipeline,
                tiledDetector: any TiledFaceDetecting = TiledFaceDetector(),
                baseDetector: FaceDetector = FaceDetector(),
                rotationAngles: [Double] = [30, -30, 90, -90],
                mergeIoUThreshold: Double = RecognitionKitConstants.defaultIoUMergeThreshold,
                secondaryDetectors: [FaceDetecting] = []) {
        self.pipeline = pipeline
        self.tiledDetector = tiledDetector
        self.baseDetector = baseDetector
        self.rotationAngles = rotationAngles
        self.mergeIoUThreshold = mergeIoUThreshold
        self.secondaryDetectors = secondaryDetectors
    }

    // MARK: - Public paths

    /// FAST single-pass path (live viewfinder equivalent). Runs the pipeline's own single-pass detect
    /// once on the upright image, then the shared crop -> embed -> match kernel per face. Returns EVERY
    /// detected face (matches AND strangers).
    ///
    /// FAIL-CLOSED CONTRACT — the two return cases are NOT interchangeable:
    ///   * `nil`  = detection FAILED (the detector threw). The caller MUST fail closed: treat the frame
    ///              as undecidable and obscure everything. This is the privacy-critical signal.
    ///   * `[]`   = detection SUCCEEDED and found no faces. The frame is clean.
    ///
    /// Do NOT collapse the two with `?? []` at the call site: that silently turns a detector crash into
    /// "no faces here" and emits an unobscured frame, defeating the guarantee. Pattern-match / `guard
    /// let ... else` and fail closed on nil instead. (Issue #611: a type-enforced result enum is the
    /// stronger fix but changes the caller API surface — tracked as a follow-up spanning the caller
    /// files; the current callers, `FrameProcessor.process` and the bench `EngineDriver`, both already
    /// `guard let` and fail closed.)
    ///
    /// Detection here goes through `pipeline.detectFaces` (not the still path's tiled/base detectors):
    /// this is the verbatim relocation of `FrameProcessor`'s old single-pass detect, and in
    /// `DefaultRecognitionPipeline` that IS a `FaceDetector`, so production behaviour is unchanged while
    /// an injected pipeline (tests) still drives detection.
    public func recognizeLive(in image: CGImage,
                              orientation: CGImagePropertyOrientation,
                              against roster: [EnrolledPerson]) -> [RecognizedFace]? {
        let upright = Self.makeUpright(image, orientation: orientation)
        let faces: [FaceBox]
        do {
            faces = try pipeline.detectFaces(in: upright)
        } catch {
            return nil   // detector failed: cannot decide -> fail closed
        }
        return faces.map { recognise($0, in: upright, against: roster) }
    }

    /// THOROUGH multi-pass path (shutter still equivalent). Relocates `CaptureProcessor.process`'s
    /// detection: the tiled pass, the in-plane rotation passes (`ImageRotation` + `RotatedBoxMapping`),
    /// the temporal/burst union (gated, see below), the secondary-detector union, the concurrent
    /// fan-out, and the final `BoxMerging` NMS. Then the shared crop -> embed -> match kernel per
    /// merged face. (No head-fallback, no ReviewItem — those stay app-side.) Returns nil if the tiled
    /// pass throws (fail-closed).
    ///
    /// - Parameter recentLiveBoxes: face boxes carried forward from recent live-preview frames,
    ///   normalised to the live frame's [0,1] space (origin top-left). Unioned into the candidate set
    ///   ONLY when `temporalUnionEnabled` is true. The normalisation makes the scale to the still
    ///   resolution-independent, but it assumes the live preview and the still share aspect ratio and
    ///   orientation; that mapping is not yet verified on device, which is why the union is gated off
    ///   by default. Over-detection here is otherwise safe (fail-closed + reviewable); a mis-placed box
    ///   is the one failure we will not risk. The bench passes none, so the default leaves it unaffected.
    public func recognizeStill(in image: CGImage,
                               orientation: CGImagePropertyOrientation,
                               against roster: [EnrolledPerson],
                               recentLiveBoxes: [CGRect] = [],
                               temporalUnionEnabled: Bool = false) -> [RecognizedFace]? {
        let upright = Self.makeUpright(image, orientation: orientation)
        let originalSize = CGSize(width: upright.width, height: upright.height)

        // Parallel fan-out of the independent recall passes (mirrors CaptureProcessor). Each
        // iteration writes ONLY its own preallocated slot, so completion order is irrelevant and the
        // reassembled candidate list is byte-identical to the serial order: tiled, then rotations in
        // `rotationAngles` order, then secondaries in array order. Detectors are stateless (fresh
        // VNImageRequestHandler per call; pure CG/CI rotation) so concurrent calls are safe.
        //
        // FAIL-CLOSED: a tiled-pass throw fails the whole still (returns nil). Rotation / secondary
        // failures contribute nothing (fail-soft) — they can only ever ADD candidate boxes, which can
        // only ever cause MORE coverage, never less.
        let nRotations = rotationAngles.count
        let nSecondary = secondaryDetectors.count
        let tiledIndex = 0
        let rotationBase = 1
        let secondaryBase = rotationBase + nRotations
        let slotCount = secondaryBase + nSecondary

        var slots = Array<[FaceBox]>(repeating: [], count: slotCount)
        // The tiled pass's failure flag is written into its OWN preallocated slot (`failedSlots[tiledIndex]`)
        // rather than a shared `var`: the tiled case (iteration i == tiledIndex == 0) is the only writer,
        // and a write to a disjoint array element is not a captured-mutable-`var` capture, so Swift 6 strict
        // concurrency accepts it (a plain captured `var` is a compile error under
        // SWIFT_STRICT_CONCURRENCY=complete). The flag is read out of the slot only AFTER the
        // concurrentPerform barrier returns, which establishes happens-before for the write — so the
        // fail-closed behaviour is byte-identical (#333).
        var failedSlots = Array<Bool>(repeating: false, count: slotCount)

        #if DEBUG
        // DEBUG-ONLY instrumentation. Guards the SAFETY invariant below at runtime: it records every
        // slot index written and asserts none is written twice. Lock-guarded because the recording
        // itself runs concurrently; compiled out entirely in release (no lock, no Set, no overhead),
        // and it never touches `slotBuf`/`failedSlots`, so it cannot change detection results.
        let writtenSlotsLock = NSLock()
        var writtenSlots = Set<Int>()
        func recordSlotWrite(_ index: Int) {
            writtenSlotsLock.lock()
            let inserted = writtenSlots.insert(index).inserted
            writtenSlotsLock.unlock()
            assert(inserted, "concurrentPerform slot \(index) written more than once — slot-write invariant violated")
        }
        #endif

        // SAFETY: each iteration i writes ONLY to slots[i] (slotBuf[i]) and, for the tiled case, to its own
        // failedSlots[i] (failBuf[i]); the index ranges below are disjoint and together partition
        // 0..<slotCount, so no two iterations ever touch the same slot and completion order is irrelevant.
        // The failure flag is written only by the i == tiledIndex iteration (into its own slot) and read
        // only after the barrier. Do NOT add a write to a shared slot (or to any captured state other than
        // slotBuf[i] / failBuf[i]) without updating this invariant — the DEBUG assert above will catch a
        // duplicate slot write, but only in DEBUG.
        slots.withUnsafeMutableBufferPointer { slotBuf in
            failedSlots.withUnsafeMutableBufferPointer { failBuf in
                DispatchQueue.concurrentPerform(iterations: slotCount) { i in
                    #if DEBUG
                    recordSlotWrite(i)
                    #endif
                    switch i {
                    case tiledIndex:
                        // Tiled pass on the upright full-res frame.
                        do { slotBuf[tiledIndex] = try tiledDetector.detectFaces(in: upright) }
                        catch {
                            // Mark the still fail-closed (the flag below returns nil), but LOG the
                            // swallowed error first: a tiled pass that starts failing consistently
                            // (memory pressure, a CoreML/Vision fault, a bad tile size) otherwise
                            // degrades recall invisibly — no counter, no trace — exactly on the
                            // difficult many-faces scenes the tiled path exists for. `Logger` is
                            // Sendable/thread-safe, so logging from inside the concurrentPerform
                            // fan-out is safe (issue #528).
                            Self.log.error("tiled detection pass threw \(String(describing: error), privacy: .public); still fail-closed (returning nil, recognition degraded)")
                            failBuf[tiledIndex] = true
                        }
                    case secondaryBase..<slotCount:
                        // Second detector / dual engine. Runs on the upright full-res frame; fail-soft
                        // (try?) so a bad model contributes nothing.
                        let s = i - secondaryBase
                        guard let boxes = try? secondaryDetectors[s].detectFaces(in: upright) else {
                            // Fail-soft (try?): this secondary detector threw and contributes no boxes.
                            // Behaviour is unchanged (still fail-closed via the tiled pass); log so a broken
                            // secondary pass is visible as a recall-degrading event rather than silent. Refs #184.
                            Self.log.error("secondary detect pass failed (index \(s, privacy: .public)); contributing no boxes (recall degraded)")
                            return
                        }
                        var out: [FaceBox] = []
                        for b in boxes {
                            let r = b.rect.integral.intersection(CGRect(origin: .zero, size: originalSize))
                            guard !r.isEmpty else { continue }
                            out.append(FaceBox(rect: r, yaw: b.yaw, pitch: b.pitch, roll: b.roll))
                        }
                        slotBuf[i] = out
                    default:
                        // Rotation pass: detect on one in-plane rotation of the FULL frame, map back.
                        let a = i - rotationBase
                        let angle = rotationAngles[a]
                        // Fail-soft: a rotation failure OR a detector throw on the rotated frame contributes
                        // no boxes (recall degraded) but never fails the still. Split the guard so the cause
                        // is distinguishable in logs; behaviour is unchanged. Refs #184.
                        guard let rotated = ImageRotation.rotate(upright, degrees: angle, context: Self.rotationContext) else {
                            Self.log.error("rotation pass failed: could not rotate frame by \(angle, privacy: .public)deg; contributing no boxes (recall degraded)")
                            return
                        }
                        guard let boxes = try? baseDetector.detectFaces(in: rotated.image) else {
                            Self.log.error("rotation pass failed: detect on \(angle, privacy: .public)deg-rotated frame threw; contributing no boxes (recall degraded)")
                            return
                        }
                        var out: [FaceBox] = []
                        for b in boxes {
                            let mapped = RotatedBoxMapping.unmap(b.rect, degrees: angle,
                                                                originalSize: originalSize,
                                                                rotatedSize: rotated.size)
                                .integral.intersection(CGRect(origin: .zero, size: originalSize))
                            guard !mapped.isEmpty else { continue }
                            out.append(FaceBox(rect: mapped, yaw: b.yaw, pitch: b.pitch, roll: b.roll))
                        }
                        slotBuf[i] = out
                    }
                }
            }
        }

        if failedSlots[tiledIndex] { return nil }   // detection failed -> fail closed

        // Deterministic reassembly: tiled, then rotations (rotationAngles order), then temporal
        // (gated), then secondaries (array order). Identical to the serial candidate list, so NMS
        // output is unchanged.
        var candidates: [FaceBox] = slots[tiledIndex]
        for a in 0..<nRotations { candidates.append(contentsOf: slots[rotationBase + a]) }

        // Temporal/burst union (gated OFF by default). Scale normalised live boxes into still pixel
        // coords and union them in BEFORE the secondaries, exactly where the serial pipeline placed
        // them. Empty / out-of-frame boxes are dropped. Off by default, so the bench (which passes
        // none) and any caller that leaves the flag off are byte-for-byte unchanged.
        if temporalUnionEnabled {
            for n in recentLiveBoxes {
                let r = CGRect(x: n.minX * originalSize.width, y: n.minY * originalSize.height,
                               width: n.width * originalSize.width, height: n.height * originalSize.height)
                    .integral.intersection(CGRect(origin: .zero, size: originalSize))
                guard !r.isEmpty else { continue }
                candidates.append(FaceBox(rect: r))
            }
        }

        for s in 0..<nSecondary { candidates.append(contentsOf: slots[secondaryBase + s]) }

        // Merge all passes into one box per face (NMS), then decide per merged face.
        let merged = BoxMerging.nonMaxSuppress(candidates, iouThreshold: mergeIoUThreshold)
        return merged.map { recognise($0, in: upright, against: roster) }
    }

    // MARK: - Cheap localisation (video Pass-1 change sensor, PROTOCOL §8.14)

    /// CHEAP localisation-only pass for video develop's Pass 1: answers "where are the faces?", NOT "who are
    /// they?". Runs a SINGLE-PASS base detector on a DOWNSCALED copy of the upright frame and returns face
    /// boxes in the FULL-RES upright pixel space (the same space `recognizeStill` returns). No tiling, no
    /// rotation passes, no crop/embed/match — deliberately the cheapest possible "is a face here" pass, so it
    /// can run on EVERY frame as the change sensor that decides when the expensive `recognizeStill` deep audit
    /// must run (spec: "separate cheap localisation from expensive identification").
    ///
    /// FAIL-CLOSED CONTRACT — identical to the recognize paths, and for the same reason:
    ///   * `nil`  = detection FAILED (the base detector threw). The caller MUST fail closed (whole-frame obscure).
    ///   * `[]`   = detection SUCCEEDED and found no faces. The frame is clean.
    /// Do NOT collapse the two with `?? []`; a `nil` swallowed into `[]` turns a detector crash into "no faces"
    /// and emits an unobscured frame.
    ///
    /// `downscaleLongestSide` bounds the detector input's longest side (`0` = never downscale). Smaller = faster
    /// but a too-small input can miss tiny/distant faces — the one dial here with a fail-closed cost, so it is
    /// bench-gated (spec D3). Faces the shrink misses are caught by the full-res tiled `recognizeStill` audit and
    /// backtrack-obscured; the localiser only needs to be a reliable CHANGE sensor, not a complete detector.
    public func locateFaces(in image: CGImage,
                            orientation: CGImagePropertyOrientation = .up,
                            downscaleLongestSide: CGFloat = RecognitionKitConstants.defaultVideoLocaliseLongestSide)
        -> [CGRect]? {
        let upright = Self.makeUpright(image, orientation: orientation)
        let longest = CGFloat(max(upright.width, upright.height))
        let scale = (downscaleLongestSide > 0 && longest > downscaleLongestSide) ? downscaleLongestSide / longest : 1.0

        // Downscale for detection ONLY (full-res pixels are still what Pass 2 blurs). A downscale hiccup is not a
        // privacy event — fall back to detecting on the full-res upright frame (more work, never LESS recall).
        let detectImage: CGImage
        let effectiveScale: CGFloat
        if scale < 1.0, let small = Self.downscaleForLocalisation(upright, scale: scale) {
            detectImage = small
            effectiveScale = scale
        } else {
            detectImage = upright
            effectiveScale = 1.0
        }

        let boxes: [FaceBox]
        do { boxes = try baseDetector.detectFaces(in: detectImage) }
        catch { return nil }   // detector threw: cannot decide -> caller fails closed

        guard effectiveScale < 1.0 else { return boxes.map(\.rect) }
        // Scale boxes back to full-res upright pixel space; clamp to the frame so a rounded edge never escapes it.
        let inv = 1.0 / effectiveScale
        let full = CGRect(x: 0, y: 0, width: upright.width, height: upright.height)
        return boxes.map {
            $0.rect.applying(CGAffineTransform(scaleX: inv, y: inv)).integral.intersection(full)
        }
    }

    /// Downscale a frame for `locateFaces` (Lanczos for detection quality, falling back to an affine transform).
    /// Returns `nil` on render failure so the caller detects on the full-res frame instead (recall-preserving —
    /// a downscale failure must never SHRINK coverage). Uses its own non-caching CIContext.
    private static func downscaleForLocalisation(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let source = CIImage(cgImage: image)
        let scaled: CIImage
        if let lanczos = CIFilter(name: "CILanczosScaleTransform", parameters: [
            kCIInputImageKey: source, kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0,
        ])?.outputImage {
            scaled = lanczos
        } else {
            scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let w = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let h = max(1, Int((CGFloat(image.height) * scale).rounded()))
        return localiseDownscaleContext.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: w, height: h))
    }

    // MARK: - Shared crop -> embed -> match kernel

    /// The ONE place a face is cropped, embedded, and matched. Used by both paths so the crop is
    /// defined exactly once. The crop is STANDARDISED and (when eye landmarks are present) ALIGNED
    /// via `FaceAlignment` — a fixed square margin around the box, plus a similarity transform that
    /// rotates/scales the eyes to canonical positions before embedding (issue #44). Enrolment runs
    /// the SAME `FaceAlignment.alignedCrop`, so templates and probes share one canonical space.
    /// Fail-closed: a face that can't be cropped or embedded is a stranger (isMatch=false, no name)
    /// with similarity 0.
    private func recognise(_ box: FaceBox,
                           in upright: CGImage,
                           against roster: [EnrolledPerson]) -> RecognizedFace {
        // `alignedCropReportingEyeAlignment` returns WHICH crop path ran: the eye-landmark aligned
        // path (the canonical ArcFace framing) or the square-margin fallback. The path is pure
        // telemetry here — it never steers the decision — but it is surfaced so a silent slide onto
        // the cratering fallback is observable (Refs #44/#98).
        guard let aligned = FaceAlignment.alignedCropReportingEyeAlignment(upright, box) else {
            // No crop at all -> hide (stranger), embedFailed, alignment path unknown.
            return RecognizedFace(rect: box.rect, isMatch: false, personName: nil, similarity: 0, embedFailed: true)
        }
        let embedding: Embedding
        do {
            embedding = try pipeline.embed(face: aligned.crop)
        } catch {
            // Crop produced (so the path IS known) but the embedder failed. Flag embedFailed so a
            // whole-capture embedder outage is distinguishable from a real stranger (issue #59).
            // Log the swallowed CoreML inference failure so a silently-degraded recogniser (every
            // face then fail-closed to no-match/obscured) is observable rather than invisible (#334).
            Self.log.error("embed failed: CoreML inference threw \(String(describing: error), privacy: .public); face fail-closed to stranger (recognition degraded)")
            return RecognizedFace(rect: box.rect, isMatch: false, personName: nil, similarity: 0,
                                  embedFailed: true, eyesAligned: aligned.eyesAligned)
        }
        let result = pipeline.match(embedding, against: roster)
        // `personName`/`isMatch`/`similarity` stay exactly threshold-gated (production behaviour
        // unchanged). `bestPersonName`/`bestScore` carry the Matcher's UNCONDITIONAL best candidate
        // for calibration telemetry — populated even sub-threshold, ignored by the app.
        return RecognizedFace(rect: box.rect,
                              isMatch: result.isMatch,
                              personName: result.isMatch ? result.person?.name : nil,
                              similarity: result.similarity,
                              bestPersonName: result.bestPerson?.name,
                              bestScore: result.bestScore,
                              eyesAligned: aligned.eyesAligned,
                              // The matched person's REAL server id, ONLY when this is a threshold-gated match
                              // (mirrors `personName`): a stranger carries nil so the publish/distribute path
                              // treats it as unidentified → fail-closed obscured. `result.person` is the same
                              // `EnrolledPerson` whose `.id` is the server `person_id`.
                              personID: result.isMatch ? result.person?.id : nil)
    }

    // MARK: - Orientation

    /// Turns `(image, orientation)` into an upright CGImage. `.up` is a no-op (returns the same image
    /// untouched), so an already-upright frame is byte-identical to passing the raw CGImage through.
    /// Otherwise the EXIF orientation is baked in via CoreImage so all downstream detection, cropping,
    /// and returned rects share one upright pixel space.
    private static func makeUpright(_ image: CGImage,
                                    orientation: CGImagePropertyOrientation) -> CGImage {
        guard orientation != .up else { return image }
        let oriented = CIImage(cgImage: image).oriented(orientation)
        // Fall back to the raw image if rendering somehow fails; a failed orient is never worth
        // dropping the frame, and downstream detection still runs on real pixels.
        return uprightContext.createCGImage(oriented, from: oriented.extent) ?? image
    }

    /// One CIContext for orientation baking, reused across calls to avoid re-allocating GPU/CPU state.
    /// `.cacheIntermediates: false` (burst CoreImage leak fix): orientation baking is a one-shot render
    /// per still that reuses nothing, so the default intermediate cache only accumulates across a burst.
    private static let uprightContext = CIContext(options: [.cacheIntermediates: false])

    /// One CIContext shared by all rotation passes (and all captures). `ImageRotation.rotate` otherwise
    /// defaults to constructing a fresh CIContext per call — expensive (it compiles GPU pipelines and
    /// allocates) and paid once per rotation angle on every still. CIContext.createCGImage is
    /// thread-safe, so a single shared context is safe to use from the concurrent rotation slots above.
    /// Output is byte-identical; only the per-call setup is saved. Kept separate from `uprightContext`
    /// so orientation baking and rotation rendering never contend on the same context.
    ///
    /// `.cacheIntermediates: false` (burst CoreImage leak fix — device-confirmed): each capture's
    /// rotation passes render up to N full-frame ~12MP rotated images, all UNIQUE inputs (a new still
    /// every shutter), so the default intermediate cache reuses nothing and only ACCUMULATES — a
    /// rapid-fire-with-a-face burst drove the "CoreImage" VM category to ~2.26 GB and Jetsam-killed the
    /// app at build 440. This was the ONLY capture-path CIContext still caching; disabling it stops the
    /// pile-up at the source (one-shot renders have nothing to reuse anyway), matching every other
    /// capture-path context (`sharedObscurerContext`, `CapturedFrame.decodeContext`, `CameraSession`).
    private static let rotationContext = CIContext(options: [.cacheIntermediates: false])

    /// One non-caching CIContext for the `locateFaces` per-frame downscale. Kept separate from
    /// `uprightContext` / `rotationContext` so video localisation never contends with orientation baking or
    /// rotation rendering, and (like them) `.cacheIntermediates: false` because every frame is a unique
    /// one-shot render — the default intermediate cache would only pile up across a clip's hundreds of frames.
    private static let localiseDownscaleContext = CIContext(options: [.cacheIntermediates: false])
}
