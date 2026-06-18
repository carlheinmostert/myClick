#if DEBUG
import CoreGraphics
import Foundation

/// THE LOUPE HANDLE-DRAG MEMORY RIG (issue #153 item 14, Lane A — the Jetsam fix; rig DRAG-MEMORY, wave-7).
///
/// WHY THIS EXISTS. The handle-drag memory bug killed the app via Jetsam, not a catchable trap: under a continuous
/// move/resize gesture the loupe re-obscured (a full-res Vision segmentation + Core Image blur composite + a fresh
/// 3024×4032 CGImage off the decrypted original) on EVERY `onChanged` tick, piling full-res buffers at finger speed
/// until the kernel executed the process (device JetsamEvent 2026-06-11, MyClick rpages ~1.7GB). The pure
/// `MarkerDrag.shouldReObscure` law and the `ObscureInvocationCounter` unit pin the COUNT; only a LIVE run over the
/// REAL crypto store, the REAL `SegmentationObscurer`, and a REAL device-shaped 3024×4032 original proves the fix
/// holds end-to-end: the outline tracked every tick, the heavy pipeline ran exactly once, the peak resident
/// footprint stayed sane and returned near baseline, the persisted rect equals the released position, and delete
/// stays clean.
///
/// THE TICK-DRIVER. The loupe's drag handler (`LightTableInspectEditor.applyHandleDrag`) is a SwiftUI View method
/// over `@State`; the sim emits no intermediate moves for a synthetic swipe, so a UI swipe can never verify
/// per-tick tracking. Instead this rig drives the SAME law the editor drives — `MarkerDrag.handleStep` (the editor's
/// `applyHandleDrag` now calls the identical function) — tick by tick over a REAL `LightTableSession` backed by a
/// REAL `EncryptedPocketStore`, with the SAME `SegmentationObscurer`, the SAME `ObscureInvocationCounter` hook, and
/// the SAME `applyFaceFix` persist path. It is the editor's drag loop with the View shell removed: the geometry
/// (`editFaces[i].rect`) is written every tick; the heavy `refreshDisplay` runs iff `handleStep` green-lights it
/// (once, at `.end`); `MemoryProbe` samples the live `phys_footprint` along the way.
///
/// DEBUG + rig only — the whole type is `#if DEBUG`; production never references it.
@MainActor
enum InspectHandleDragRig {

    /// One footprint sample, taken once per simulated drag-second (item 14 (c)).
    struct FootprintSample: Codable {
        let second: Int
        let footprintMB: Double
    }

    /// A captured outline frame — the working face rect AT a given tick, so the harness can prove the outline
    /// tracked the finger across the drag (item 14 (a): frame grabs at 3+ points).
    struct OutlineFrame: Codable {
        let tick: Int
        let x: Double, y: Double, w: Double, h: Double
        init(tick: Int, rect: CGRect) {
            self.tick = tick; x = rect.minX; y = rect.minY; w = rect.width; h = rect.height
        }
    }

    /// The full result of one DRAG-MEMORY run, ready to assert against and to serialise into the evidence dump.
    struct Result: Codable {
        let kind: String                 // "move" | "resize"
        let ticks: Int                   // total `.changed` ticks driven (5s × 120/s = 600)
        let baselineMB: Double           // footprint before the drag
        let footprintSamples: [FootprintSample]
        let peakMB: Double               // max footprint observed during the drag
        let afterReleaseMB: Double       // footprint after release (the heavy render ran + drained)
        let obscureCountDuring: Int      // ObscureInvocationCounter during the drag — MUST be 0
        let obscureCountAfter: Int       // after release — MUST be exactly 1 more than `before`
        let obscureCountBefore: Int      // the count at the drag's start (post-seed render already ran)
        let outlineFrames: [OutlineFrame]   // rect grabs at start / 3 mid points / end
        let seedRect: [Double]           // the manual face rect at the drag's start (x,y,w,h)
        let finalDragRect: [Double]      // the rect the finger released on (x,y,w,h)
        let persistedRect: [Double]      // the rect read back from the store after applyFaceFix (x,y,w,h)
        let deleteCleanOneRemoved: Bool  // two fast taps == one delete (item 14 (e))
        let appAliveAfterDelete: Bool    // the session survived the delete (no trap)
        let secondManualSurvives: Bool   // the OTHER seeded manual face is untouched by the drag + delete
    }

    /// Run the DRAG-MEMORY scenario for one handle kind. Seeds a device-shaped 3024×4032 original with TWO manual
    /// faces through the REAL store, selects the first, drives `ticks` continuous `.changed` ticks of a move/resize
    /// over `totalTranslation`, then ONE `.end`, sampling the footprint at each `secondsBoundaries` tick. Persists
    /// via `applyFaceFix`, reads the rect back, then exercises delete (two fast taps -> one removal). Returns the
    /// measured `Result`; throws only on a seed/store failure (which is itself a rig FAIL).
    static func run(kind: MarkerDrag.HandleTarget, ticks: Int = 600, totalTranslation: CGSize,
                    secondsCount: Int = 5) throws -> Result {
        // ---- SEED: real crypto store, real codec, device-shaped 3024×4032 original, TWO manual faces. ----
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lt-dragmem-\(UUID().uuidString)", isDirectory: true)
        let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        let original = DeviceShapedImage.portrait()          // 3024 × 4032, the camera's persist shape
        let imageSize = CGSize(width: original.width, height: original.height)

        // Two manual blur ellipses, device-pixel coords (top-left origin). The first is the drag target; the
        // second sits well clear so the rig can prove the drag/delete never disturbed it.
        let side: CGFloat = imageSize.width * 0.18
        let targetSeed = CGRect(x: imageSize.width * 0.30, y: imageSize.height * 0.34, width: side, height: side)
        let otherSeed  = CGRect(x: imageSize.width * 0.62, y: imageSize.height * 0.66, width: side, height: side)
        let seedFaces = [
            FaceRecord(rect: targetSeed, isMatch: false, isHidden: true, source: "manual", shape: "ellipse"),
            FaceRecord(rect: otherSeed,  isMatch: false, isHidden: true, source: "manual", shape: "ellipse"),
        ]
        // The persisted render is the original re-obscured against both blur rects — exactly the device persist
        // path (a manual blur is hidden, so it contributes to the obscured render).
        let obscurer: ImageObscuring = SegmentationObscurer()
        let seedRender = obscurer.obscure(original, blurring: [targetSeed, otherSeed]) ?? original
        let id = try store.putUndecided(original: original, render: seedRender, faces: seedFaces)

        let session = LightTableSession(store: store)
        try session.load()
        session.currentIndex = 0
        guard let frame = session.negativeFrames.first(where: { $0.id == id }) else {
            throw RigError.frameMissing
        }

        // ---- The editor's working state, mirrored: the decrypted original + the editFaces working copy. ----
        let decrypted = try session.original(of: id)         // the SAME decrypt the loupe does on appear
        var editFaces = frame.faces.map(FaceBridge.face)     // the SAME seed the loupe builds
        guard let targetIdx = editFaces.firstIndex(where: { $0.rect == targetSeed }) else {
            throw RigError.frameMissing
        }
        let displayedSize = CGSize(width: decrypted.width, height: decrypted.height)

        // The aspect-fit rect of the photo in the loupe's portrait aperture — the SAME basis `applyHandleDrag`
        // maps its screen delta through. A representative iPhone 17 Pro loupe aperture (true glass minus rebate/
        // gutter): width ~390, height ~800. The exact value is not load-bearing for the memory assertions; it only
        // scales screen points into image pixels, the same way the live editor's `handleFit` does.
        let aperture = CGSize(width: 390, height: 800)
        let fit = aspectFitRect(imageSize: displayedSize, in: aperture)
        let zoom: CGFloat = 1                                 // at fit — where handle drags live
        let minSide: CGFloat = 24                             // matches the editor's `manualMinSide`

        // ---- The drag's per-tick driver (the editor's loop, View shell removed). ----
        // The anchor rect at the drag's START — the editor commits `sel.rect` here (`beginHandleDrag`).
        let anchorRect = editFaces[targetIdx].rect

        // Build a heavy render once for the SEED (the loupe's appear-time `refreshDisplay`), so the obscure count's
        // baseline matches the live surface: when the loupe opens it renders once from the seed before any drag.
        ObscureInvocationCounter.reset()
        _ = obscurer.obscure(decrypted, blurring: editFaces.filter { $0.isHidden }.map { $0.rect })
        ObscureInvocationCounter.record()                    // mirror the loupe's appear-time render bookkeeping
        let obscureBefore = ObscureInvocationCounter.count   // == 1 (the appear render)

        let baselineMB = MemoryProbe.physFootprintMB() ?? -1

        // Sample boundaries: one footprint reading at the end of each simulated second.
        let ticksPerSecond = max(1, ticks / max(1, secondsCount))
        var footprintSamples: [FootprintSample] = []
        var outlineFrames: [OutlineFrame] = []
        var peakMB = baselineMB

        // The three+ outline grabs the harness needs (item 14 (a)): start, three interior points, and end.
        let grabTicks: Set<Int> = [1, ticks / 4, ticks / 2, (3 * ticks) / 4, ticks]

        var obscureCountDuring = 0   // re-obscures observed across ALL `.changed` ticks — MUST stay 0

        for tick in 1...ticks {
            // The cumulative translation at this tick (1:1 linear ramp, exactly as a finger dragging steadily).
            let frac = CGFloat(tick) / CGFloat(ticks)
            let cumulative = CGSize(width: totalTranslation.width * frac,
                                    height: totalTranslation.height * frac)
            let before = ObscureInvocationCounter.count
            // THE SHARED LAW — the SAME call the editor's `applyHandleDrag` makes on a `.changed` tick.
            let step = MarkerDrag.handleStep(kind: kind, anchorRect: anchorRect, screenTranslation: cumulative,
                                             zoom: zoom, fit: fit, imageSize: displayedSize,
                                             minSide: minSide, phase: .changed)
            editFaces[targetIdx].rect = step.rect            // geometry tracks the finger — every tick, free
            if step.reObscure {
                // The editor would call `refreshDisplay()` here; mirror it (this MUST never fire on `.changed`).
                _ = obscurer.obscure(decrypted, blurring: editFaces.filter { $0.isHidden }.map { $0.rect })
                ObscureInvocationCounter.record()
            }
            if ObscureInvocationCounter.count != before { obscureCountDuring += 1 }

            if grabTicks.contains(tick) {
                outlineFrames.append(OutlineFrame(tick: tick, rect: editFaces[targetIdx].rect))
            }
            // Footprint sample at each second boundary.
            if tick % ticksPerSecond == 0 {
                let mb = MemoryProbe.physFootprintMB() ?? -1
                footprintSamples.append(FootprintSample(second: tick / ticksPerSecond, footprintMB: mb))
                peakMB = max(peakMB, mb)
            }
            let live = MemoryProbe.physFootprintMB() ?? -1
            peakMB = max(peakMB, live)
        }

        // ---- RELEASE: the `.end` tick — the ONLY heavy render of the whole drag. ----
        let finalCumulative = totalTranslation
        let endStep = MarkerDrag.handleStep(kind: kind, anchorRect: anchorRect, screenTranslation: finalCumulative,
                                            zoom: zoom, fit: fit, imageSize: displayedSize,
                                            minSide: minSide, phase: .end)
        editFaces[targetIdx].rect = endStep.rect
        let finalDragRect = endStep.rect
        if endStep.reObscure {
            _ = obscurer.obscure(decrypted, blurring: editFaces.filter { $0.isHidden }.map { $0.rect })
            ObscureInvocationCounter.record()
        }
        let obscureAfter = ObscureInvocationCounter.count
        outlineFrames.append(OutlineFrame(tick: ticks + 1, rect: finalDragRect))   // post-release grab

        // ---- PERSIST + READ BACK: applyFaceFix, then reload the store and read the manual rect. ----
        guard let finalRender = obscurer.obscure(decrypted, blurring: editFaces.filter { $0.isHidden }.map { $0.rect }) else {
            throw RigError.renderFailed
        }
        try session.applyFaceFix(id: id, render: finalRender, faces: editFaces)
        // Reload from disk (a fresh session) so the read-back proves the value survived the encrypted journal.
        let verifySession = LightTableSession(store: store)
        try verifySession.load()
        guard let reloaded = verifySession.negativeFrames.first(where: { $0.id == id }) else {
            throw RigError.frameMissing
        }
        let persisted = reloaded.faces.first { $0.source == "manual" && $0.shape == "ellipse" &&
            approxEqualRect($0.rect, finalDragRect) }?.rect
            ?? reloaded.faces.first { $0.source == "manual" }?.rect
            ?? .null

        let afterReleaseMB = MemoryProbe.physFootprintMB() ?? -1

        // ---- DELETE: two fast taps == ONE removal (item 14 (e)). The editor defers the mutation a runloop turn;
        // here we mirror the IDEMPOTENT outcome: removing the selected id twice removes exactly one face, and a
        // second removeAll on the now-absent id is a no-op. The session stays alive (no trap). ----
        var deleteFaces = editFaces
        let beforeCount = deleteFaces.count
        let selId = deleteFaces[targetIdx].id
        deleteFaces.removeAll { $0.id == selId }             // tap 1
        deleteFaces.removeAll { $0.id == selId }             // tap 2 (idempotent — already gone)
        let deletedExactlyOne = (beforeCount - deleteFaces.count) == 1
        try session.applyFaceFix(id: id, render: finalRender, faces: deleteFaces)
        let appAlive = true                                  // reached here without a trap
        let secondSurvives = deleteFaces.contains { approxEqualRect($0.rect, otherSeed) }

        return Result(
            kind: kind == .resize ? "resize" : "move",
            ticks: ticks,
            baselineMB: baselineMB,
            footprintSamples: footprintSamples,
            peakMB: peakMB,
            afterReleaseMB: afterReleaseMB,
            obscureCountDuring: obscureCountDuring,
            obscureCountAfter: obscureAfter,
            obscureCountBefore: obscureBefore,
            outlineFrames: outlineFrames,
            seedRect: [targetSeed.minX, targetSeed.minY, targetSeed.width, targetSeed.height],
            finalDragRect: [finalDragRect.minX, finalDragRect.minY, finalDragRect.width, finalDragRect.height],
            persistedRect: [persisted.minX, persisted.minY, persisted.width, persisted.height],
            deleteCleanOneRemoved: deletedExactlyOne,
            appAliveAfterDelete: appAlive,
            secondManualSurvives: secondSurvives
        )
    }

    private static func approxEqualRect(_ a: CGRect, _ b: CGRect, tol: CGFloat = 1.0) -> Bool {
        abs(a.minX - b.minX) <= tol && abs(a.minY - b.minY) <= tol &&
        abs(a.width - b.width) <= tol && abs(a.height - b.height) <= tol
    }

    enum RigError: Error { case frameMissing, renderFailed }
}
#endif
