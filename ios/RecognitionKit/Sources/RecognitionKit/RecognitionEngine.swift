import CoreImage
import CoreGraphics
import Dispatch
import Foundation   // NSLock — the A70 timing sink's guard, and the DEBUG disjoint-slot-write assertion.
import os

/// A70 — WHERE ONE `recognizeStill` CALL'S TIME WENT, accumulated across a whole video render's Pass 1.
///
/// Pass 1 is ~690 ms/frame on the clips that provoked this, and the reason it is measured rather than argued
/// about is that the answer decides how much of it a detection-cadence change could actually recover: time in
/// DETECTION is recoverable by running the passes less often; time in EMBED + MATCH scales with how many
/// faces were found and is not.
///
///   * `detectFanOut` — WALL time of the whole `concurrentPerform` block: tiled pass, in-plane rotation
///     passes and secondary detectors, all running CONCURRENTLY.
///   * `detectTiled` / `detectRotations` — CPU time inside those slots. THEY DO NOT SUM TO `detectFanOut`,
///     and must never be read as if they do: they overlap in wall-clock by construction. They answer a
///     different question — which pass is the expensive one — and a rotations figure several times the
///     fan-out wall is the normal, correct reading on a multi-core device.
///   * `merge` — `BoxMerging.nonMaxSuppress` over the reassembled candidate list.
///   * `embedMatch` — the per-face crop -> embed -> match kernel over the merged boxes.
///
/// Reference type because `RecognitionEngine` is a struct copied by value into `VideoTrackAnalyser`; a
/// value-typed counter would be incremented on a copy nobody reads. `@unchecked Sendable` with a lock
/// because the detect slots are written from inside `DispatchQueue.concurrentPerform` — five uncontended
/// lock acquisitions per frame against a ~690 ms/frame recognition is unmeasurable.
public final class RecognitionStageTimings: @unchecked Sendable {
    private let lock = NSLock()
    private var _detectFanOut = 0.0
    private var _detectTiled = 0.0
    private var _detectRotations = 0.0
    private var _merge = 0.0
    private var _embedMatch = 0.0

    public init() {}

    public var detectFanOut: Double { lock.lock(); defer { lock.unlock() }; return _detectFanOut }
    public var detectTiled: Double { lock.lock(); defer { lock.unlock() }; return _detectTiled }
    public var detectRotations: Double { lock.lock(); defer { lock.unlock() }; return _detectRotations }
    public var merge: Double { lock.lock(); defer { lock.unlock() }; return _merge }
    public var embedMatch: Double { lock.lock(); defer { lock.unlock() }; return _embedMatch }

    public func addDetectFanOut(_ s: Double) { lock.lock(); _detectFanOut += s; lock.unlock() }
    public func addDetectTiled(_ s: Double) { lock.lock(); _detectTiled += s; lock.unlock() }
    public func addDetectRotations(_ s: Double) { lock.lock(); _detectRotations += s; lock.unlock() }
    public func addMerge(_ s: Double) { lock.lock(); _merge += s; lock.unlock() }
    public func addEmbedMatch(_ s: Double) { lock.lock(); _embedMatch += s; lock.unlock() }

    /// Zero the accumulators, so a sink reused across renders reports one clip rather than every clip since
    /// it was made.
    public func reset() {
        lock.lock()
        _detectFanOut = 0; _detectTiled = 0; _detectRotations = 0; _merge = 0; _embedMatch = 0
        lock.unlock()
    }
}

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

    /// Per-person best BARE-channel cosine, keyed by `EnrolledPerson.id` — `MatchResult.bareBests`
    /// passed through verbatim. The corroboration evidence channel for video clearance (PROTOCOL 8.15
    /// rule 1): Pass 1 of the video render retains it in memory and seals, per observation on a
    /// promoted track, ONLY the one entry for the person the track was promoted to. `nil` when this
    /// construction site supplies no per-person evidence (the embed-failure paths, and test doubles
    /// built before the channel existed) — the analyser then seals no corroboration score and
    /// render-time clearance falls back to the sealed reported similarity, the legacy channel.
    public let bareBests: [UUID: Double]?

    /// G10 — true when this face's detected box was NARROWER than `Matcher.identificationFloorPx`, so the
    /// engine refused to score it: embed+match never ran, no identity was computed, and nothing may be
    /// taught from it. The face itself is fully detected and stays fail-closed obscured. DISTINCT from
    /// `embedFailed` on purpose: the embedder is healthy here — it was never consulted — so this flag must
    /// not feed the issue-#59 "recognition is down" banner (which aggregates `embedFailed`). Defaulted
    /// `false` so every existing construction site (app, bench, test doubles) compiles unchanged — the
    /// same discipline as `personID` / `bareBests` / `eyesAligned`.
    public let belowSizeFloor: Bool

    public init(rect: CGRect, isMatch: Bool, personName: String?, similarity: Double,
                embedFailed: Bool = false, bestPersonName: String? = nil, bestScore: Double = -1,
                eyesAligned: Bool? = nil, personID: UUID? = nil, bareBests: [UUID: Double]? = nil,
                belowSizeFloor: Bool = false) {
        self.rect = rect
        self.isMatch = isMatch
        self.personName = personName
        self.personID = personID
        self.similarity = similarity
        self.embedFailed = embedFailed
        self.bestPersonName = bestPersonName
        self.bestScore = bestScore
        self.eyesAligned = eyesAligned
        self.bareBests = bareBests
        self.belowSizeFloor = belowSizeFloor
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

    /// A70 INSTRUMENTATION ONLY — where `recognizeStill` accumulates its stage timings, or nil (the default,
    /// and what the live viewfinder path and the bench both use) for no measurement at all.
    ///
    /// Set AFTER construction rather than through `init`, on a local copy: the video render worker takes an
    /// engine it did not build, copies the struct, attaches a sink, and hands the copy to Pass 1. That keeps
    /// the measurement entirely inside one render — no construction site changes, and the still-capture
    /// path's own engine can never share an accumulator with a render.
    ///
    /// Nothing in the recognition decision reads this, and nothing may start to.
    public var stageTimings: RecognitionStageTimings?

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
        // A70: the fan-out's WALL time. Read `detectTiled` / `detectRotations` against this, never as a sum
        // of it — the slots run concurrently, so on a multi-core device their total legitimately exceeds it.
        let _fanOut0 = CFAbsoluteTimeGetCurrent()
        slots.withUnsafeMutableBufferPointer { slotBuf in
            failedSlots.withUnsafeMutableBufferPointer { failBuf in
                DispatchQueue.concurrentPerform(iterations: slotCount) { i in
                    #if DEBUG
                    recordSlotWrite(i)
                    #endif
                    switch i {
                    case tiledIndex:
                        // Tiled pass on the upright full-res frame.
                        // A70: timed on BOTH exits (the `catch` falls through to the add below), so a clip
                        // whose tiled pass keeps throwing still reports what the throwing calls cost.
                        let _t0 = CFAbsoluteTimeGetCurrent()
                        defer { stageTimings?.addDetectTiled(CFAbsoluteTimeGetCurrent() - _t0) }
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
                        // A70: covers the rotate AND the detect on the rotated frame, on every exit
                        // including the two fail-soft `return`s — a rotation that keeps failing is not free,
                        // and a split that only measured the succeeding passes would hide that.
                        let _t0 = CFAbsoluteTimeGetCurrent()
                        defer { stageTimings?.addDetectRotations(CFAbsoluteTimeGetCurrent() - _t0) }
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

        stageTimings?.addDetectFanOut(CFAbsoluteTimeGetCurrent() - _fanOut0)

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
        // A70: the two are timed apart because they answer different questions — NMS scales with the
        // CANDIDATE count (how hard the passes worked), embed+match with the MERGED count (how many faces
        // are actually there), and a cadence change moves only the first.
        let _m0 = CFAbsoluteTimeGetCurrent()
        let merged = BoxMerging.nonMaxSuppress(candidates, iouThreshold: mergeIoUThreshold)
        stageTimings?.addMerge(CFAbsoluteTimeGetCurrent() - _m0)
        let _e0 = CFAbsoluteTimeGetCurrent()
        let recognised = merged.map { recognise($0, in: upright, against: roster) }
        stageTimings?.addEmbedMatch(CFAbsoluteTimeGetCurrent() - _e0)
        return recognised
    }

    // MARK: - Shared crop -> embed -> match kernel

    /// The ONE place a face is cropped, embedded, and matched. Used by both paths so the crop is
    /// defined exactly once. The crop is STANDARDISED and (when eye landmarks are present) ALIGNED
    /// via `FaceAlignment` — a fixed square margin around the box, plus a similarity transform that
    /// rotates/scales the eyes to canonical positions before embedding (issue #44). Enrolment runs
    /// the SAME `FaceAlignment.alignedCrop`, so templates and probes share one canonical space.
    /// Fail-closed: a face that can't be cropped or embedded is a stranger (isMatch=false, no name)
    /// with similarity 0. A face NARROWER than the identification floor is refused BEFORE any of
    /// that — detected and obscured, never scored (see the gate below).
    private func recognise(_ box: FaceBox,
                           in upright: CGImage,
                           against roster: [EnrolledPerson]) -> RecognizedFace {
        // G10 — THE IDENTIFICATION FLOOR, ahead of crop/embed/match. Below `identificationFloorPx`
        // the embedding carries no identity signal (see the constant's calibration note), so the
        // engine refuses to score rather than scoring noise: no embed, no match, no telemetry best
        // (`bestScore` stays the empty sentinel -1), no bare-channel evidence for the video
        // corroboration seal (`bareBests` nil), and no identity for anything downstream to key on.
        // The face itself stays a fully-detected stranger — hidden, fail-closed. AT the floor
        // (width == 40) is SCORED: the refusal is strictly `<`, pinned by test.
        //
        // CRITICALLY `embedFailed` stays false: the embedder is healthy, it was simply never asked.
        // Reusing that flag would trip the issue-#59 "recognition is down" banner (CaptureProcessor
        // computes `recognitionUnavailable` from allSatisfy(\.embedFailed)) on any capture whose
        // every face is merely distant.
        if box.rect.width < Matcher.identificationFloorPx {
            return RecognizedFace(rect: box.rect, isMatch: false, personName: nil, similarity: 0,
                                  embedFailed: false, bestPersonName: nil, bestScore: -1,
                                  eyesAligned: nil, personID: nil, bareBests: nil,
                                  belowSizeFloor: true)
        }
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
        // for calibration telemetry — populated even sub-threshold, ignored by the app. `bareBests`
        // is the per-person corroboration evidence channel the video render's Pass 1 retains
        // (PROTOCOL 8.15 rule 1); everything else ignores it.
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
                              personID: result.isMatch ? result.person?.id : nil,
                              bareBests: result.bareBests)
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
}
