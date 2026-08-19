#if DEBUG
import Foundation
import CoreGraphics
import os

/// Feeds a staged Mode-B fixture image through the REAL import path (`ViewfinderModel.importImages` →
/// `ModeBImporter`: recognise at still fidelity → obscure → seal into the encrypted pocket → append to
/// the Light Table). DEBUG-only — the `#if DEBUG` wrap is the whole gate; there is no simulator
/// condition (removed 2026-07-27, `9184de82`). See `ABTestEntry` for what actually contains this,
/// and ADR-0053 §4-§5. No shortcut recogniser, no fake pocket — the same
/// collaborators a shutter/import in production uses, so the A-B run asserts real behaviour.
@MainActor
enum ABFixtureImporter {
    private static let log = Logger(subsystem: "camera.myclick", category: "ABFixtureImporter")

    /// Decode a staged fixture off disk using `ImageDecoding.decode` — the SAME orientation-aware decoder
    /// the real Mode B import path uses (`ImagePickers.swift`). PRIVACY-LOAD-BEARING: a staged fixture like
    /// `IMG_1844.HEIC` carries its orientation in an EXIF/HEIC tag, not in the pixels; the bare
    /// `CGImageSourceCreateImageAtIndex` decode (e.g. `ImageCodec.decode`, which powers the pocket's own
    /// encode/decode round-trip and is NOT orientation-aware) would hand face detection a sideways frame,
    /// risking a missed face left unobscured. A missing file or a decode failure both fold to `nil` so the
    /// caller has one fail-closed branch. `nonisolated`: pure file I/O + codec work, touches no actor
    /// state, so it can run (and be unit-tested) off the main actor.
    nonisolated static func decodeFixture(at url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return ImageDecoding.decode(data)
    }

    /// Run the staged `-ABImportFixture` (if any) through `ViewfinderModel.importImages`. This is the
    /// PRODUCTION assembly point (`ViewfinderModel.swift:2667`) — it wires the real pocket, Light Table
    /// session, backend roster resolver and still-fidelity recogniser, exactly as a shutter press or a
    /// user-driven Mode B import does. (`ModeBImporter`'s own `[CGImage]` convenience overload is a
    /// lower-level unit-test seam that bypasses that wiring entirely — NOT what this rig wants.)
    /// A no-op when no fixture was staged for this launch (`config.importFixture == nil`).
    static func run(_ config: ABTestConfig, viewfinder: ViewfinderModel, staging: ABRigStaging = ABRigStaging()) async {
        guard let name = config.importFixture else { return }
        guard let cg = decodeFixture(at: staging.fixtureURL(name)) else {
            log.fault("ABFixtureImporter: could not decode staged fixture \(name, privacy: .public)")
            return
        }
        let batch = ModeBImportBatch(count: 1) { index in index == 0 ? cg : nil }
        let result = await viewfinder.importImages(batch)
        if case .blocked(let reason) = result {
            log.fault("ABFixtureImporter: import blocked — \(reason, privacy: .public)")
        }
    }
}
#endif
