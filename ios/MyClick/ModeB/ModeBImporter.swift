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

    /// One per-image progress tick for the ATTENDED foreground import (ADR-0026, item #19). Fires on the main
    /// actor after each image is attempted, carrying everything the Light Table's canonical filling-grid
    /// progress surface needs: how many are done, how many failed (so failures render as ERROR cells rather
    /// than vanishing), and a ROLLING estimate of the time left. This is ADDITIVE to the legacy
    /// `onProgress(done, total)` closure (kept for the existing tests / call sites); the UI consumes this richer
    /// tick, tests keep consuming the simple one.
    struct ProgressTick: Equatable {
        /// Photos ATTEMPTED-and-finished so far (1...total), including fail-closed skips — the same count the
        /// legacy `onProgress.done` carries, so the bar advances steadily past a skipped photo.
        let done: Int
        let total: Int
        /// Cumulative photos that FAILED closed (recognise/obscure/seal returned nothing). Each one is an ERROR
        /// cell on the grid, never a silent skip.
        let failed: Int
        /// A rolling estimate of the SECONDS of work left (moving mean of per-image durations x remaining), or
        /// nil while it is still too noisy to be honest — the first one or two images, or when the per-image
        /// timings vary too wildly to project. The UI degrades to "Importing N of M…" with no time when nil.
        let etaSeconds: Double?
        /// The CURRENTLY-active photo's own progress through its lifecycle, 0…1 (K19). The active photo is the
        /// one at grid index `done` (0-based). It advances in HONEST stages as the importer works that single
        /// image: decode done -> `decodeFraction`, recognise/obscure done -> `sealFraction`, sealed to the pocket
        /// -> 1.0 (at which point `done` increments and the NEXT photo's fraction restarts at 0). This is what
        /// fills the active grid tile's perimeter progress ring 0->1, once, before the next tile begins — the
        /// grid of tiles IS the progress bar (Carl's intent). Defaulted to 0 for the seeded initial tick.
        var activeFraction: Double = 0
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
        let snapshot = await context.currentContext()
        switch ModeBGate.decide(snapshot) {
        case .blocked(let reason):
            return .blocked(reason: reason)
        case .proceed(let roster, let banner, let clickIDs):
            var sealed = 0
            var failed = 0
            lastSealedRender = nil
            let total = batch.count
            let batchToken = UUID()
            let recognizer = self.recognizer        // captured by value for the detached compute (no main-actor self)
            let obscurer = self.obscurer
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
                                    activeFraction: 0))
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
                                        activeFraction: 0))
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
                                    activeFraction: Self.decodeFraction))
                // Heavy CPU (recognise + obscure + bridge faces) OFF the main thread. Returns a small value
                // bundle (render + face records) or nil to fail closed — see `computeSeal`.
                let sealable = await Task.detached(priority: .userInitiated) {
                    Self.computeSeal(image, roster: roster, recognizer: recognizer,
                                     obscurer: obscurer, style: style)
                }.value
                // Recognise + obscure done — advance the active ring to its second stage (K19).
                onTick(ProgressTick(done: offset, total: total, failed: failed,
                                    etaSeconds: eta.secondsRemaining(remaining: total - offset),
                                    activeFraction: Self.sealFraction))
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
                                    activeFraction: 0))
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
        let writtenID: UUID? = await Task.detached(priority: .userInitiated) {
            defer { sharedObscurerContext.clearCaches() }
            do {
                return try store.putUndecided(original: original, render: sealable.render,
                                              faces: sealable.faces,
                                              mode: ProvenanceStamp.Mode.import.rawValue,
                                              clickRefs: clickIDs, styleToken: styleToken)
            } catch {
                Self.log.error("Mode B: failed to write imported photo to the pocket — dropping it (still fail-closed; no unobscured original written)")
                return nil
            }
        }.value
        guard let id = writtenID else { return false }
        session.appendPersisted(id: id, render: sealable.render, faces: sealable.faces,
                                styleToken: styleToken)   // back on the main actor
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
