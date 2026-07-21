import CoreGraphics
import Foundation
import os
import RecognitionKit

/// Mode B's only new orchestration (spec §6): resolve the active context the same way the camera does,
/// gate on it, then seal each imported image through the EXISTING capture pipeline. One original is held
/// in memory at a time; the original lands in the encrypted pocket and is shredded on develop, exactly
/// like an OS-owned capture. No provenance here (Plan 2).
@MainActor
final class ModeBImporter {
    enum Result: Equatable {
        case imported(count: Int, banner: String?)
        case blocked(reason: String)
        /// The user cancelled mid-batch (ADR-0026): the photo in flight was finished, then the run stopped.
        /// `count` is everything actually sealed before the stop — non-destructive by construction (it all
        /// STAYS in the pocket / on the Light Table); `failed` is how many of the attempted photos failed
        /// closed. A `.cancelled` is NOT an error — the caller surfaces a plain "Stopped — kept N" note.
        case cancelled(count: Int, failed: Int)
    }

    /// Pre-batch cold-start stages that run BEFORE the filling grid appears. The first imported photo used to
    /// absorb roster resolve + MobileFaceNet load + Vision/Core Image compile into a silent ~10s stall on cell 1;
    /// these stages surface that work as an honest pre-progress panel, then hand off to the attended grid.
    enum WarmUpStage: Int, CaseIterable, Equatable {
        case roster = 0
        case faceModel = 1
        case pipeline = 2

        /// Short title for the pre-progress panel.
        var title: String {
            switch self {
            case .roster: return "Loading who's in this Click"
            case .faceModel: return "Preparing face recognition"
            case .pipeline: return "Warming up the pipeline"
            }
        }

        /// One plain sentence under the title — founder voice, no marketing-speak.
        var detail: String {
            switch self {
            case .roster:
                return "Checking which faces stay visible for this import."
            case .faceModel:
                return "Loading the on-device face model onto this phone."
            case .pipeline:
                return "Getting Vision and obscuring ready so the first photo isn't the cold start."
            }
        }

        /// Determinate bar position when this stage BEGINS (0, 1/3, 2/3). Completing the last stage reaches 1.0.
        var startFraction: Double {
            Double(rawValue) / Double(Self.allCases.count)
        }

        /// Determinate bar position when this stage ENDS (1/3, 2/3, 1.0).
        var endFraction: Double {
            Double(rawValue + 1) / Double(Self.allCases.count)
        }
    }

    /// Whether the tick is still in the pre-grid warm-up, or in the attended per-photo import.
    enum Phase: Equatable {
        case warmingUp(WarmUpStage)
        case importing
    }

    /// One progress tick for Mode B import. During `.warmingUp` the Light Table shows a traditional pre-progress
    /// panel (stage text + bar). Once `.importing`, ADR-0026's attended filling grid takes over — no global
    /// "N of M" header; the cells themselves are the progress surface. Additive to the legacy `onProgress`
    /// closure (kept for existing tests / call sites).
    struct ProgressTick: Equatable {
        /// Photos ATTEMPTED-and-finished so far (1...total), including fail-closed skips — the same count the
        /// legacy `onProgress.done` carries, so the bar advances steadily past a skipped photo. Stays 0 during
        /// warm-up (no photo has been attempted yet).
        let done: Int
        let total: Int
        /// Cumulative photos that FAILED closed (recognise/obscure/seal returned nothing). Each one is an ERROR
        /// cell on the grid, never a silent skip.
        let failed: Int
        /// A rolling estimate of the SECONDS of work left (moving mean of per-image durations x remaining), or
        /// nil while it is still too noisy to be honest — the first one or two images, or when the per-image
        /// timings vary too wildly to project. Always nil during warm-up.
        let etaSeconds: Double?
        /// The CURRENTLY-active photo's own progress through its lifecycle, 0…1 (K19). Meaningful only in
        /// `.importing`. Defaulted to 0 for the seeded initial / warm-up ticks.
        var activeFraction: Double = 0
        /// Pre-grid warm-up vs attended import. Default `.importing` so existing call sites / tests that build
        /// ticks without a phase keep compiling and keep driving the grid.
        var phase: Phase = .importing
        /// 0…1 progress across the warm-up stages. Meaningful only in `.warmingUp`; ignored by the grid.
        var warmUpFraction: Double = 0
    }

    /// The per-stage fractions the active photo's perimeter ring passes through as ONE image is processed. Each
    /// image does the same three awaited steps (decode -> recognise/obscure -> seal to pocket); reporting the
    /// ring at these boundaries is honest per-photo progress (not a cosmetic spinner) without inventing sub-step
    /// timings we don't have. The ring fills in three real beats, then the next tile starts.
    private static let decodeFraction = 0.33
    private static let sealFraction = 0.7

    /// The OBSCURED render of the LAST photo successfully sealed in the most recent `importImages` run — the
    /// "last introduced onto the Light Table" for the Mode B path (#329), so the viewfinder's Light Table icon
    /// can preview the just-imported batch the same way it previews the last capture. Never the raw original
    /// (it is the same obscured render written to the pocket). nil if the last run sealed nothing.
    private(set) var lastSealedRender: CGImage?

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "myClick", category: "ModeB")

    private let context: ModeBContextProviding
    private let recognizer: StillRecognizing
    private let obscurer: ImageObscuring
    private let store: EncryptedPocketStore
    private let session: LightTableSession
    private let checkpoint: ImportCheckpointStore?

    init(context: ModeBContextProviding, recognizer: StillRecognizing, obscurer: ImageObscuring,
         store: EncryptedPocketStore, session: LightTableSession,
         checkpoint: ImportCheckpointStore? = nil) {
        self.context = context
        self.recognizer = recognizer
        self.obscurer = obscurer
        self.store = store
        self.session = session
        self.checkpoint = checkpoint
    }

    /// Import a picked batch, recognising + obscuring each image and sealing it into the encrypted pocket.
    ///
    /// OFF THE MAIN THREAD: the heavy per-image work (recognise with `CaptureProcessor` + obscure) is pure CPU
    /// and runs on a background executor (`Task.detached(.userInitiated)`), so the camera/Light Table UI stays
    /// responsive — you can scroll and the spinner animates — instead of freezing for the whole batch. The pocket
    /// WRITE (`putUndecided` — three JPEG encodes + AES seal + four file writes per photo) ALSO runs off-main,
    /// mirroring the capture path's burst-perf treatment of the same work; only the SwiftUI mutation
    /// (`appendPersisted`) hops back to the main actor. Because we `await` the off-main work BETWEEN images and append on the main actor each time, every
    /// sealed photo lands on the Light Table the instant it finishes — the batch visibly trickles in one-by-one
    /// rather than appearing all at once at the end.
    ///
    /// PROGRESS: `onProgress(done, total)` fires on the main actor after EACH image is attempted — `done` counts
    /// 1...N over `total == images.count`, so a progress affordance can advance steadily even past a skipped
    /// (fail-closed) photo. It is DEFAULTED to a no-op so existing call sites / tests compile unchanged. The
    /// returned `.imported(count:)` reflects only the photos actually SEALED — a fail-closed skip advances the
    /// bar but does not inflate the count.
    ///
    /// `onTick(ProgressTick)` is the RICHER, additive callback the Light Table's filling-grid progress surface
    /// consumes (ADR-0026): same `done`/`total` plus the cumulative FAILED count (for ERROR cells) and a ROLLING
    /// time estimate. Also defaulted to a no-op.
    ///
    /// ATTENDED + CANCELLABLE (ADR-0026, item #19). Mode B is a foreground, attended batch, so this loop runs to
    /// completion under the caller's awaited `Task`. CANCEL is finish-current-then-stop: we check
    /// `Task.isCancelled` BETWEEN images (after the in-flight photo is fully sealed), so a cancel never tears a
    /// half-written photo and everything already sealed STAYS — non-destructive by construction. A cancel returns
    /// `.cancelled(count:failed:)` with what was kept.
    ///
    /// RESUME (ADR-0026): after each sealed photo we stamp a tiny done-count checkpoint next to the pocket, so a
    /// forced suspend that kills the run leaves the sealed photos on disk (the pocket journal IS the durable
    /// record — `session.load()` brings them back) and the checkpoint records how far the batch got. The picked
    /// source can't survive a process kill, so resume means "the sealed prints are already on the table" — we
    /// never re-import them. The checkpoint clears on a clean finish.
    ///
    /// LAZY SOURCE (HIGH-2 / #19 OOM fix): `batch` is a `ModeBImportBatch` — a `count` plus a per-index async
    /// `decode` — NOT a pre-decoded `[CGImage]`. We DECODE one original inside the loop, process it, seal it,
    /// and let it fall out of scope before pulling the next, so at most ONE full-resolution bitmap is resident
    /// at a time (a 24-MP photo is ~96 MB decoded; a few hundred at once is gigabytes the A14 floor doesn't
    /// have). A decode that returns nil fails that one photo closed (an ERROR cell), exactly like a recognise/
    /// obscure miss — never importing a mis-oriented or unobscured frame.
    func importImages(_ batch: ModeBImportBatch,
                      onProgress: @MainActor (_ done: Int, _ total: Int) -> Void = { _, _ in },
                      onTick: @MainActor (_ tick: ProgressTick) -> Void = { _ in }) async -> Result {
        let total = batch.count
        // RELEASE THE SOURCE COPIES on every exit path (AN3/OCD60). The Files picker's batch still holds
        // tracked temp copies of any photo not yet decoded — cleartext originals on disk (see
        // `ModeBImportBatch.cleanup`). A `defer` covers a `.blocked` gate, a cancel during any warm-up
        // stage, a mid-batch cancel, and the clean `.imported` finish alike. A no-op for sources with
        // nothing on disk (the Photos picker's item providers, the in-memory convenience overload).
        defer { batch.cleanup() }
        // PRE-PROGRESS (warm-up): surface the cold-start work that used to hide inside photo 1 — roster,
        // face-model load, Vision/obscure compile — before the attended grid appears. Cancel during warm-up
        // stops cleanly with nothing sealed (no photo has started yet).
        onTick(Self.warmUpTick(stage: .roster, total: total))
        let snapshot = await context.currentContext()
        if Task.isCancelled {
            return .cancelled(count: 0, failed: 0)
        }
        switch ModeBGate.decide(snapshot) {
        case .blocked(let reason):
            return .blocked(reason: reason)
        case .proceed(let roster, let banner, let clickIDs):
            onTick(Self.warmUpTick(stage: .faceModel, total: total))
            await Task.detached(priority: .userInitiated) {
                Self.warmFaceModel()
            }.value
            if Task.isCancelled {
                return .cancelled(count: 0, failed: 0)
            }
            onTick(Self.warmUpTick(stage: .pipeline, total: total))
            let obscurer = self.obscurer
            await Task.detached(priority: .userInitiated) {
                Self.warmPipeline(obscurer: obscurer)
            }.value
            if Task.isCancelled {
                return .cancelled(count: 0, failed: 0)
            }
            // Warm-up done — hand off to the attended grid. Seed done=0 so cell 1 becomes active immediately.
            onTick(ProgressTick(done: 0, total: total, failed: 0, etaSeconds: nil,
                                activeFraction: 0, phase: .importing))

            var sealed = 0
            var failed = 0
            lastSealedRender = nil
            let batchToken = UUID()
            let recognizer = self.recognizer        // captured by value for the detached compute (no main-actor self)
            var eta = RollingETA()                   // moving-mean estimate of the time left
            // The checkpoint is best-effort: a write failure must never abort an import (it only loses the
            // resume hint), so all checkpoint I/O is `try?`. Cleared on every exit path below.
            try? checkpoint?.begin(token: batchToken, total: total)
            // The style this BATCH develops in — read once at batch start so an 800-photo school import
            // renders uniformly even if Settings changes mid-import.
            let style = AppSettings.storedObscureStyle()
            for offset in 0..<total {                // incremental: one original at a time (spec §6, §12)
                let started = Date()
                // The active photo's ring restarts at 0 as this image's lifecycle begins (K19). `done == offset`
                // here (nothing new sealed yet this pass), so the grid's active tile is index `offset`.
                onTick(ProgressTick(done: offset, total: total, failed: failed,
                                    etaSeconds: eta.secondsRemaining(remaining: total - offset),
                                    activeFraction: 0, phase: .importing))
                // DECODE this one original now (lazy load + decode, orientation baked in). One bitmap resident
                // at a time — the whole selection is never decoded up front. A nil decode fails this photo
                // closed below (an ERROR cell), never importing a mis-oriented / unobscured frame.
                guard let image = await batch.decode(offset) else {
                    failed += 1
                    eta.record(Date().timeIntervalSince(started))
                    let done = offset + 1
                    onProgress(done, total)
                    onTick(ProgressTick(done: done, total: total, failed: failed,
                                        etaSeconds: eta.secondsRemaining(remaining: total - done),
                                        activeFraction: 0, phase: .importing))
                    try? checkpoint?.advance(token: batchToken, done: done)
                    if Task.isCancelled {
                        try? checkpoint?.clear()
                        return .cancelled(count: sealed, failed: failed)
                    }
                    continue
                }
                // Decode done — fill the active ring to its first stage (K19). Honest beat: the pixels exist.
                onTick(ProgressTick(done: offset, total: total, failed: failed,
                                    etaSeconds: eta.secondsRemaining(remaining: total - offset),
                                    activeFraction: Self.decodeFraction, phase: .importing))
                // Heavy CPU (recognise + obscure + bridge faces) OFF the main thread. Returns a small value
                // bundle (render + face records) or nil to fail closed — see `computeSeal`.
                let sealable = await Task.detached(priority: .userInitiated) {
                    Self.computeSeal(image, roster: roster, recognizer: recognizer,
                                     obscurer: obscurer, style: style)
                }.value
                // Recognise + obscure done — advance the active ring to its second stage (K19).
                onTick(ProgressTick(done: offset, total: total, failed: failed,
                                    etaSeconds: eta.secondsRemaining(remaining: total - offset),
                                    activeFraction: Self.sealFraction, phase: .importing))
                // Store write OFF-main, then the SwiftUI append back on the main actor — see `persist`.
                if let sealable, await persist(sealable, original: image, clickIDs: clickIDs,
                                               styleToken: style.token) {
                    sealed += 1
                    // Track the last successfully sealed obscured render — the "last introduced onto the table"
                    // for the viewfinder's Light Table icon thumbnail (#329). Obscured render only, never raw.
                    lastSealedRender = sealable.render
                } else {
                    // A fail-closed skip is a VISIBLE failure (ADR-0026: ERROR cell), never a silent drop.
                    failed += 1
                }
                // Fold this image's wall-clock into the rolling estimate, then emit both callbacks.
                eta.record(Date().timeIntervalSince(started))
                let done = offset + 1
                // Progress is per ATTEMPT (advances even on a fail-closed skip), so the bar reaches N of N. The
                // active photo's ring is now FULL (this tile is done); the next pass restarts the next tile at 0.
                onProgress(done, total)
                onTick(ProgressTick(done: done, total: total, failed: failed,
                                    etaSeconds: eta.secondsRemaining(remaining: total - done),
                                    activeFraction: 0, phase: .importing))
                // Stamp how far we got AFTER surfacing this image — the sealed prints (the durable record) are
                // already on disk, so this is purely the resume hint.
                try? checkpoint?.advance(token: batchToken, done: done)
                // CANCEL is finish-current-then-stop: the photo above is fully sealed; bail before the next one.
                // Everything sealed so far stays (non-destructive). Clear the checkpoint — there is nothing to
                // resume, the kept prints live in the pocket.
                if Task.isCancelled {
                    try? checkpoint?.clear()
                    return .cancelled(count: sealed, failed: failed)
                }
            }
            try? checkpoint?.clear()                 // clean finish — no resume hint to leave behind
            return .imported(count: sealed, banner: banner)
        }
    }

    /// Convenience overload for callers that ALREADY hold decoded images in memory (the unit tests, and any
    /// future in-memory source). Wraps the array in a trivial `ModeBImportBatch` whose `decode` just returns
    /// the pre-supplied image, then runs the one true loop above. The lazy production path (the pickers) calls
    /// the batch form directly so it NEVER materialises the whole selection at once (HIGH-2 / #19) — this
    /// overload is only for inputs that are already fully in memory by construction, so it adds no new pressure.
    func importImages(_ images: [CGImage],
                      onProgress: @MainActor (_ done: Int, _ total: Int) -> Void = { _, _ in },
                      onTick: @MainActor (_ tick: ProgressTick) -> Void = { _ in }) async -> Result {
        let batch = ModeBImportBatch(count: images.count) { index in
            images.indices.contains(index) ? images[index] : nil
        }
        return await importImages(batch, onProgress: onProgress, onTick: onTick)
    }

    /// Seed tick for one warm-up stage. `warmUpFraction` is the stage's START so the bar advances as each
    /// stage begins; the final hand-off to `.importing` is what completes the pre-progress visually.
    private static func warmUpTick(stage: WarmUpStage, total: Int) -> ProgressTick {
        ProgressTick(done: 0, total: total, failed: 0, etaSeconds: nil,
                     activeFraction: 0, phase: .warmingUp(stage),
                     warmUpFraction: stage.startFraction)
    }

    /// Load MobileFaceNet onto the Neural Engine / GPU. Best-effort: a load failure leaves the model nil so
    /// the first real embed retries (same contract as `loadIfNeeded`). Never throws into the import loop —
    /// recognition still fail-closes per face if the model is unavailable.
    private nonisolated static func warmFaceModel() {
        do {
            try MobileFaceNetEmbedder.shared.prepare()
        } catch {
            log.error("Mode B warm-up: face model prepare failed — first photo will retry load (\(error.localizedDescription, privacy: .public))")
        }
    }

    /// Force a first Vision face-detect + person-segmentation obscure on a tiny blank bitmap so GPU/Neural
    /// Engine pipelines compile before photo 1. Best-effort: failures are logged; the real per-photo path
    /// still fail-closes on its own.
    private nonisolated static func warmPipeline(obscurer: ImageObscuring) {
        let size = 64
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: size * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = ctx.makeImage() else {
            log.error("Mode B warm-up: could not build a dummy bitmap for pipeline warm-up")
            return
        }
        do {
            _ = try FaceDetector().detectFaces(in: image)
        } catch {
            log.error("Mode B warm-up: Vision detect failed (\(error.localizedDescription, privacy: .public))")
        }
        // A non-empty blur box forces the segmentation / Core Image path (empty boxes short-circuit to identity).
        let box = CGRect(x: 8, y: 8, width: 24, height: 24)
        _ = obscurer.obscure(image, blurring: [box], style: .mosaic(.square), quality: .develop)
    }

    /// The result of the off-main heavy step for one image: the OBSCURED render to write + the bridged face
    /// records. A value type with no reference to main-actor state, so it crosses the actor boundary cleanly.
    private struct Sealable {
        let render: CGImage
        let faces: [FaceRecord]
    }

    /// The HEAVY, main-actor-free half of the seal recipe (recognise -> obscure -> bridge faces). Pure CPU —
    /// it touches no actor-isolated state, so it runs on a background executor via `Task.detached`. Mirrors the
    /// capture path's recipe (ViewfinderModel ~1089–1115). Fail-closed: a recognition MISS obscures the WHOLE
    /// frame; an obscure/render FAILURE returns nil so the caller SKIPS the photo entirely — we NEVER write the
    /// unobscured original (doing so would leak the exact faces that needed hiding; the shutter path refuses it
    /// too, ViewfinderModel:918). `nonisolated static` so it has no implicit `self` to hop back to the main actor.
    private nonisolated static func computeSeal(_ image: CGImage, roster: [EnrolledPerson],
                                                recognizer: StillRecognizing, obscurer: ImageObscuring,
                                                style: ObscureStyle) -> Sealable? {
        let item = recognizer.process(image, roster: roster)
            ?? ReviewItem(id: UUID(), original: image,
                          faces: [ReviewFace(rect: CGRect(origin: .zero,
                                                          size: CGSize(width: image.width, height: image.height)),
                                             isMatch: false, isHidden: true)])
        guard let render = obscurer.obscure(image, blurring: item.blurRects,
                                            style: style, quality: .develop) else {
            log.error("Mode B: obscure produced no render (faces present) — skipping to fail closed; the unobscured original is never written")
            return nil
        }
        return Sealable(render: render, faces: item.faces.map(FaceBridge.record))
    }

    /// Seal one computed photo: write the obscured render + encrypted original to the pocket OFF the main actor
    /// (the write is heavy — three JPEG encodes + AES seal + four file writes per photo — so it gets the same
    /// `Task.detached` treatment the capture path uses, ViewfinderModel ~1118), then hop back to the main actor
    /// for the one SwiftUI mutation (`appendPersisted`). Returns true when sealed, false when the write threw
    /// (the photo is dropped — still fail-closed, nothing unobscured is written). The `clearCaches()` defer drops
    /// the shared CoreImage GPU caches after each write so they don't ratchet up across a large school batch.
    private func persist(_ sealable: Sealable, original: CGImage, clickIDs: [UUID],
                         styleToken: String) async -> Bool {
        let store = self.store   // Sendable (all-immutable members); captured by value into the detached write
        let receipt: PocketAppendReceipt? = await Task.detached(priority: .userInitiated) {
            defer { sharedObscurerContext.clearCaches() }
            do {
                return try store.putUndecidedWithReceipt(
                    original: original, render: sealable.render, faces: sealable.faces,
                    mode: ProvenanceStamp.Mode.import.rawValue,
                    clickRefs: clickIDs, styleToken: styleToken)
            } catch {
                Self.log.error("Mode B: failed to write imported photo to the pocket — dropping it (still fail-closed; no unobscured original written)")
                return nil
            }
        }.value
        guard let receipt else { return false }
        session.appendPersisted(receipt, render: sealable.render,
                                faces: sealable.faces)   // back on the main actor
        return true
    }
}

/// A small moving-mean estimator for the import's "about N min left" (ADR-0026, item #19). Per-image durations
/// in a school batch are uneven (a 20-face class photo costs far more than an empty hallway), so a flat
/// average swings wildly early on. This keeps a bounded recent window and only projects once it has enough
/// samples and the spread is tame enough to be honest; otherwise it returns nil and the UI shows the count with
/// no time. Pure value math — no I/O, trivially testable.
struct RollingETA {
    /// Recent per-image wall-clock durations (seconds), newest last, bounded so an 800-photo batch tracks the
    /// CURRENT pace rather than being dragged by the first slow photos.
    private var window: [Double] = []
    private let windowSize = 12
    /// Below this many samples the mean is too noisy to project an honest time (the "first 1-2 images" degrade).
    private let minSamples = 2
    /// If the recent spread (max/min) is wider than this, the timings are too variable to commit to a number.
    private let maxSpread = 6.0

    mutating func record(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        window.append(seconds)
        if window.count > windowSize { window.removeFirst(window.count - windowSize) }
    }

    /// The estimated seconds of work left for `remaining` images, or nil while it is still too noisy to be
    /// honest (too few samples, or the recent durations vary too wildly). Degrades gracefully — the UI drops the
    /// time and keeps the count.
    func secondsRemaining(remaining: Int) -> Double? {
        guard remaining > 0, window.count >= minSamples else { return nil }
        let lo = window.min() ?? 0, hi = window.max() ?? 0
        // High-variance guard: only suppress when we have a real spread (lo > 0) and it is wide.
        if lo > 0, hi / lo > maxSpread { return nil }
        let mean = window.reduce(0, +) / Double(window.count)
        let est = mean * Double(remaining)
        return est.isFinite ? est : nil
    }
}

/// The durable resume hint for an in-flight Mode B import (ADR-0026, item #19): a tiny JSON marker written
/// alongside the encrypted pocket recording how far the current batch got. It is NOT a new persistence model —
/// the sealed photos themselves are the durable record (the pocket journal; `session.load()` brings them back),
/// and this is purely a hint so a relaunch after a forced suspend knows a batch was interrupted rather than
/// re-importing (the in-memory source images can't survive a kill anyway). Excluded from backup; cleared on a
/// clean finish or a cancel. All callers treat its I/O as best-effort (`try?`).
struct ImportCheckpointStore {
    private let url: URL

    init(directory: URL) {
        self.url = directory.appendingPathComponent("import-checkpoint.json")
    }

    private struct Checkpoint: Codable {
        let token: String
        let total: Int
        var done: Int
    }

    /// Stamp the start of a batch (done == 0). Marks the file excluded-from-backup so the resume hint never rides
    /// an iCloud/iTunes backup.
    func begin(token: UUID, total: Int) throws {
        try write(Checkpoint(token: token.uuidString, total: total, done: 0))
    }

    /// Record progress for the named batch. A token mismatch (a different batch is mid-flight) is ignored.
    func advance(token: UUID, done: Int) throws {
        guard var cp = try? read(), cp.token == token.uuidString else { return }
        cp.done = done
        try write(cp)
    }

    /// Drop the hint — a clean finish or a cancel.
    func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// The persisted done-count for an interrupted batch, or nil when none is outstanding. Reading it on launch
    /// is how a resume distinguishes "a batch was cut short" from "no import was running".
    func outstanding() -> (token: String, total: Int, done: Int)? {
        guard let cp = try? read() else { return nil }
        return (cp.token, cp.total, cp.done)
    }

    private func read() throws -> Checkpoint? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Checkpoint.self, from: Data(contentsOf: url))
    }

    private func write(_ cp: Checkpoint) throws {
        try JSONEncoder().encode(cp).write(to: url, options: .atomic)
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
    }
}
