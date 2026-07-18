#if DEBUG
import SwiftUI
import Foundation

/// DEVICE-TRUTH DUMP for the loupe geometry (issue #153 items 22 / 12 / 25, build-394 device repro).
///
/// WHY THIS EXISTS. Three loupe symptoms reproduce ONLY on Carl's iPhone 17 Pro and never on the sim, even with
/// device-shaped seeds on a 16e sim: (22) the photo overflows horizontally at fit; (12) the exit xmark never
/// renders visibly though the sim measures it present + contrasted; (25) the frame chip seats oddly low. The
/// hypothesis is that the safe-area / geometry the loupe RECEIVES on device differs from the sim, skewing chrome
/// placement and the fit pipeline — or the displayed image's reported size differs from what the fit math uses.
///
/// This writes a single JSON file of NUMBERS ONLY (never image pixels / content — privacy law) into the app's
/// Documents directory when the loupe opens under the `-LoupeDiagnostic` launch argument, so the exact geometry
/// the real loupe resolves over a real pocket frame can be pulled off the device and compared against the sim's
/// equivalents. Gated `#if DEBUG` + launch-arg, so it is absent from release and dormant in normal dev runs.
enum LoupeDiagnostic {
    /// True when the device-truth dump is requested. Launch-arg gated (NOT a sim check — this MUST run on
    /// device), so it stays off in every normal launch.
    static var enabled: Bool {
        ProcessInfo.processInfo.arguments.contains("-LoupeDiagnostic")
    }

    /// The fixed filename written into Documents, so the pull side knows exactly what to copy.
    static let filename = "loupe-device-truth.json"

    /// The loupe container's named coordinate space — mirrors `LightTableInspectEditor.loupeSpace` (which is
    /// private). Shared here so the frame chip inside `NegativeTrimFrame` can report into the SAME space the
    /// editor collects from, without exposing the editor's private constant.
    static let loupeSpace: AnyHashable = "loupeContainer"

    /// One captured snapshot of every geometry value the loupe seams read. All `Codable` so the whole thing
    /// serialises to JSON in one shot. Rects/sizes/insets are flattened to plain number dictionaries because
    /// CoreGraphics types aren't `Codable` — `r(_:)`, `s(_:)`, `i(_:)` below do the flattening.
    struct Snapshot: Codable {
        let capturedAt: String

        // The two safe-area readings — the WHOLE point of the dump. `threadedSafeArea` is what the host passed
        // in (the table's top-level GeometryReader insets); `nestedSafeArea` is what the loupe's OWN nested
        // GeometryReader reports at the inspectOverlay depth. The fix story assumes nested == .zero on device
        // exactly as on the sim; if it doesn't, the threaded path is feeding the wrong numbers.
        let screen: [String: Double]
        // The TRUE screen size the loupe actually laid out against (`LoupeFrame.loupeScreenSize` output): the host
        // size when the nested reader's `screen` disagrees (device), else the nested `screen` (sim). The wave-6
        // restructure lays EVERYTHING against this, so a reader can compare the chrome's region-local extent to it.
        let resolvedScreen: [String: Double]
        let threadedSafeArea: [String: Double]
        let nestedSafeArea: [String: Double]

        // The film-frame region (LoupeFrame.region output) and the picture aperture inside it.
        let frameRegion: [String: Double]
        let aperture: [String: Double]

        // The displayed image — the ONE honest size every fit seam reads. We label which render is loaded:
        // "original" if the decrypted original is in hand, "persisted-render" if only the persisted obscured
        // render is showing (the fallback before decrypt). PIXEL DIMENSIONS ONLY — no content.
        let displayedImageSource: String
        let displayedImagePixels: [String: Double]
        let originalPixels: [String: Double]?      // the decrypted original's dimensions, if loaded
        let persistedRenderPixels: [String: Double] // frame.render dimensions (always available)

        // The aspect-fit rect of the photo inside the aperture at rest — the marker basis + the on-screen photo
        // extent the picture is drawn at. If the photo overflows (item 22), this is where the lie shows: a fit
        // rect wider than the aperture, or a fit that doesn't match the drawn image.
        let aspectFitRect: [String: Double]

        // The rest-state photo transforms.
        let fitZoom: Double
        let zoom: Double
        let frameScale: Double

        // The resolved on-screen frames of the chrome (item 12 exit xmark + item 25 frame chip), reported up via
        // GeometryReader preferences in the loupe's own coordinate space. `.null` (all NaN) means the element
        // never rendered a frame — the smoking gun for item 12 if the exit disc is missing.
        //
        // EACH CHROME RECT IS REPORTED IN BOTH SPACES (issue #153 item 22 wave-6 — unambiguous assertions). The
        // `…Rect` fields are in LOUPE (true-glass) space, which after the restructure spans the real glass; the
        // `…RectRegionLocal` companions subtract the region origin so a reader can assert containment directly
        // against `frameRegion.size` (x>=0 && x+w<=frameRegion.w) without re-deriving the offset.
        let exitButtonRect: [String: Double]
        let exitButtonRectRegionLocal: [String: Double]
        let frameChipRect: [String: Double]
        let frameChipRectRegionLocal: [String: Double]

        // The photo layer's actual on-screen extent (the drawn Image's frame in loupe space) — what the picture
        // REALLY occupies, vs. what aspectFitRect predicts. A divergence here is item 22 made concrete. Reported in
        // both loupe space and region-local (so `|photoLayerRectRegionLocal.midX - apertureMidX| < 2` is a direct read).
        let photoLayerRect: [String: Double]
        let photoLayerRectRegionLocal: [String: Double]

        // Misc context to disambiguate which frame / how many.
        let frameNumber: String
        let positionLabel: String
        let negativeCount: Int
        let currentIndex: Int

        // The named geometry constants in play, so the analysis doesn't have to re-derive them from source.
        let constants: [String: Double]
    }

    /// Flatten a CGRect / CGSize / EdgeInsets to a plain `[String: Double]` for Codable JSON. A `.null` /
    /// non-finite rect serialises as NaN-bearing entries the reader can detect ("the element never rendered").
    static func r(_ rect: CGRect) -> [String: Double] {
        ["x": Double(rect.origin.x), "y": Double(rect.origin.y),
         "w": Double(rect.size.width), "h": Double(rect.size.height),
         "midX": Double(rect.midX), "midY": Double(rect.midY)]
    }
    static func s(_ size: CGSize) -> [String: Double] {
        ["w": Double(size.width), "h": Double(size.height)]
    }
    static func i(_ insets: EdgeInsets) -> [String: Double] {
        ["top": Double(insets.top), "bottom": Double(insets.bottom),
         "leading": Double(insets.leading), "trailing": Double(insets.trailing)]
    }

    /// Write the snapshot to Documents/loupe-device-truth.json. Loud on failure (print) — this is a dev rig, a
    /// silent write failure would waste a whole device pull. Encodes pretty-printed so the pulled file is human
    /// readable. Returns the URL written (or nil on failure) for the log line.
    @discardableResult
    static func write(_ snapshot: Snapshot) -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            print("[LoupeDiagnostic] no Documents directory — dump skipped")
            return nil
        }
        let url = docs.appendingPathComponent(filename)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            // Allow NaN/Infinity to encode as numbers so a `.null` (never-rendered) chrome frame survives the
            // round-trip as a detectable signal rather than throwing the whole encode.
            encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf",
                                                                          negativeInfinity: "-inf",
                                                                          nan: "nan")
            let data = try encoder.encode(snapshot)
            try FileProtection.writeProtected(data, to: url)
            print("[LoupeDiagnostic] wrote device-truth dump to \(url.path)")
            return url
        } catch {
            print("[LoupeDiagnostic] failed to write dump: \(error)")
            return nil
        }
    }
}

/// Reports the EXIT button's and frame CHIP's on-screen frames up to the loupe so the diagnostic can record where
/// the chrome actually landed (items 12 / 25). Keyed by element; merged into one dictionary at the container.
/// Measured in the loupe's named coordinate space so it survives the transforms between the container and the glyph.
enum LoupeChromeElement: String, Hashable {
    case exit
    case chip
    case photo
}

struct LoupeChromeFramePreference: PreferenceKey {
    static var defaultValue: [LoupeChromeElement: CGRect] { [:] }
    static func reduce(value: inout [LoupeChromeElement: CGRect], nextValue: () -> [LoupeChromeElement: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Report this view's frame (in `space`) up under `element`, only when the diagnostic is enabled, so the
    /// preference plumbing is a no-op in normal builds.
    @ViewBuilder
    func reportLoupeChromeFrame(_ element: LoupeChromeElement, in space: AnyHashable) -> some View {
        if LoupeDiagnostic.enabled {
            self.background(
                GeometryReader { g in
                    Color.clear.preference(key: LoupeChromeFramePreference.self,
                                           value: [element: g.frame(in: .named(space))])
                }
            )
        } else {
            self
        }
    }
}
#endif
