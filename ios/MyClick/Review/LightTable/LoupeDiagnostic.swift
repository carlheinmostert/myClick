#if DEBUG
import SwiftUI
import Foundation
import UIKit

/// DEVICE-TRUTH DUMP for the loupe geometry (issue #153 items 22 / 12 / 25, build-394 device repro)
/// and AN-T4 chrome / Live key-photo face numbers.
///
/// WHY THIS EXISTS. Three loupe symptoms reproduce ONLY on Carl's iPhone 17 Pro and never on the sim, even with
/// device-shaped seeds on a 16e sim: (22) the photo overflows horizontally at fit; (12) the exit xmark never
/// renders visibly though the sim measures it present + contrasted; (25) the frame chip seats oddly low. The
/// hypothesis is that the safe-area / geometry the loupe RECEIVES on device differs from the sim, skewing chrome
/// placement and the fit pipeline — or the displayed image's reported size differs from what the fit math uses.
///
/// AN-T4 ADDITION. The same dump also records the bottom chrome stack (the aperture reserve, both rows' seats,
/// how much picture each row covers, the band's scrim extent, and the measured transport height) and the Live
/// key-photo face spaces (poster vs movie extent, editFaces vs displayFaces, sx/sy, whether Reset / Make Key
/// Photo just ran). Fresh Live Photos fail the same way as legacy ones — this is the on-device
/// evidence capture for that path.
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

    /// What caused this write. `loupeOpen` is the settled first layout; the other two overwrite after a
    /// deliberate key-photo prompt choice so AN-T4 Reset / Make Key Photo can be captured on glass.
    enum Trigger: String, Codable {
        case loupeOpen
        case makeKeyPhoto
        case reset
    }

    /// One face sample — id + rect only. Cap at 1–2 faces in the dump builder; never full face sets.
    struct FaceSample: Codable, Equatable {
        let id: String
        let rect: [String: Double]
    }

    /// Bottom chrome numbers that diagnose AN-T4 (hoodie cut by transport), C3 (the photo resizing under the
    /// band) and the SCREEN-BOTTOM STACK that replaced C3's loupe half. `stackHeight` is gone: the reserve is a
    /// constant zero and the only number worth recording is `chromeBottomReserve`, which a second derived field
    /// could only ever disagree with.
    struct ChromeDump: Codable, Equatable {
        /// What the photo aperture gave up to chrome. MUST read 0 — a non-zero here is the reserve coming back,
        /// which is the thing the founder rejected twice.
        let chromeBottomReserve: Double
        let photoBottomY: Double
        /// How many points of the PICTURE each chrome row covers. Both are legitimate now (the rows are
        /// screen-bottom overlays and the founder accepted the overlap), so they are a measurement rather than
        /// an alarm — but they are the numbers that say how much photo a given shape loses under chrome, and
        /// `transportPictureOverlap` is the AN-T4 one specifically.
        let bandPictureOverlap: Double
        let transportPictureOverlap: Double
        let transportBottomY: Double?
        let bandBottomY: Double?
        /// The Lens/Provenance band's LEFT edge and WIDTH — which must equal the FITTED PICTURE's, or the band's
        /// scrim is painting black onto the frosted backdrop either side of the photo. Recorded because that is
        /// exactly what C3 shipped (the band was seated at `screen.width`) and the dump could not show it.
        let bandMinX: Double?
        let bandWidth: Double?
        /// How much of the band's scrim actually PAINTED, and how far above the band's bottom edge it stopped.
        /// The vertical half of the same guarantee `bandMinX` / `bandWidth` cover horizontally: with the row
        /// anchored to the screen's floor it usually sits below the picture, and the gradient must not draw on
        /// the frosted backdrop. A `bandScrimHeight` of 0 with a positive `bandPictureOverlap` (or the reverse)
        /// is the contradiction to look for.
        let bandScrimHeight: Double?
        let bandScrimBottomInset: Double?
        /// The transport row's COMPOSED height (`LoupeChromeStack.transportHeight`) — the floor the mounted row
        /// is expected to measure. It was called `reservedTransportHeight` while the aperture actually reserved
        /// it; it reserves nothing now, and a field name that still said "reserved" would be the one number in
        /// this dump that lies.
        let composedTransportHeight: Double
        /// Measured on-screen transport row height from the preference reporter, when available.
        let measuredTransportHeight: Double?
        let hasTransport: Bool
        let hasBand: Bool
        let region: [String: Double]
        /// Portrait / landscape / flat / unknown from the region aspect (not device accelerometer).
        let regionOrientation: String
        let interfaceOrientation: String
    }

    /// Live / video face coordinate spaces — especially the Reset / Make Key Photo rebuild path.
    struct FacesDump: Codable, Equatable {
        let posterPx: [String: Double]
        let movieExtent: [String: Double]?
        let sx: Double?
        let sy: Double?
        let editFaces: [FaceSample]
        let displayFaces: [FaceSample]
        let liveScrubParked: Bool
        /// `makeKeyPhoto` / `reset` when that branch just ran; null on the initial loupe-open dump.
        let keyPhotoBranch: String?
        /// True when `displayFaces` came from the track projection (not the editFaces fallback).
        let usingTrackProjection: Bool
    }

    /// One captured snapshot of every geometry value the loupe seams read. All `Codable` so the whole thing
    /// serialises to JSON in one shot. Rects/sizes/insets are flattened to plain number dictionaries because
    /// CoreGraphics types aren't `Codable` — `r(_:)`, `s(_:)`, `i(_:)` below do the flattening.
    struct Snapshot: Codable {
        let capturedAt: String
        let trigger: String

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

        // A66 — THE DEVELOPING CLIP'S PICTURE AGAINST THE CHROME DRAWN ON IT, both as the loupe COMPUTES them
        // (not as they measure after layout), so a device reading can say which of the two is wrong.
        //
        // THE SYMPTOM: on a clip that is still rendering, the picture sits flush with the screen's RIGHT edge and
        // clips the white frame and part of the blue ring, while the LEFT edge is clean. Two things were already
        // ruled out by reading — the ring is inset by half its stroke on both surfaces, and the geometry path
        // traces symmetric — so the next move is a measurement rather than another guess.
        //
        // WHAT TO READ. `loupePictureRect` is the aspect-fit picture; `loupeRenderChromeRect` is what the ring is
        // actually drawn against (`RenderProgressChrome.chromeRect`, which deliberately returns the APERTURE until
        // the first live frame lands, and the picture thereafter). Three questions the pair answers that neither
        // answers alone:
        //   1. Is the picture itself off-centre in the aperture? — compare `loupePictureRect.midX` against
        //      `aperture.midX`. A right-shifted picture is a fit-rect bug, not a chrome bug.
        //   2. Is the chrome tracing something WIDER than the picture? — compare the two `w` values. Equal widths
        //      with a clipped right edge means neither rect is at fault and the clip is happening further out.
        //   3. Does either exceed the glass? — compare `x + w` against `resolvedScreen.w`. This is the one the
        //      item-22 device coordinate lie would show: a nested GeometryReader reporting 583.5x892 against a
        //      real 402x874 makes every derived rect too wide, and only on device.
        // `null` for both on a clip that is not rendering — there is no chrome to describe.
        let loupePictureRect: [String: Double]?
        let loupeRenderChromeRect: [String: Double]?
        /// Whether a live render frame had arrived when this was captured — i.e. whether `loupeRenderChromeRect`
        /// is the picture or the fallback aperture. Without it the two rects being equal is ambiguous.
        let loupeRenderHasLiveFrame: Bool?

        // Misc context to disambiguate which frame / how many.
        let frameNumber: String
        let positionLabel: String
        let negativeCount: Int
        let currentIndex: Int

        // The named geometry constants in play, so the analysis doesn't have to re-derive them from source.
        let constants: [String: Double]

        // AN-T4: bottom chrome stack + face spaces (Reset / Make Key Photo).
        let chrome: ChromeDump
        let faces: FacesDump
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

    /// Pure chrome dump builder — unit-tested without a device. `placement` stays optional so a caller that has
    /// not laid out yet can still write a dump; production always has one (both rows are placed unconditionally,
    /// from the region floor).
    static func chromeDump(chromeBottomReserve: CGFloat,
                           photoBottomY: CGFloat,
                           placement: LoupeChromeStack.Placement?,
                           hasTransport: Bool,
                           hasBand: Bool,
                           measuredTransportHeight: CGFloat?,
                           region: CGRect,
                           interfaceOrientation: UIInterfaceOrientation) -> ChromeDump {
        let regionOrientation: String
        if region.width > region.height + 0.5 {
            regionOrientation = "landscape"
        } else if region.height > region.width + 0.5 {
            regionOrientation = "portrait"
        } else {
            regionOrientation = "square"
        }
        return ChromeDump(
            chromeBottomReserve: Double(chromeBottomReserve),
            photoBottomY: Double(photoBottomY),
            bandPictureOverlap: Double(placement?.bandPictureOverlap ?? 0),
            transportPictureOverlap: Double(placement?.transportPictureOverlap ?? 0),
            transportBottomY: placement.map { Double($0.transportBottomY) },
            bandBottomY: placement.map { Double($0.bandBottomY) },
            bandMinX: placement.map { Double($0.bandMinX) },
            bandWidth: placement.map { Double($0.bandWidth) },
            bandScrimHeight: placement.map { Double($0.bandScrim.height) },
            bandScrimBottomInset: placement.map { Double($0.bandScrim.bottomInset) },
            composedTransportHeight: Double(LoupeChromeStack.transportHeight),
            measuredTransportHeight: measuredTransportHeight.map { Double($0) },
            hasTransport: hasTransport,
            hasBand: hasBand,
            region: r(region),
            regionOrientation: regionOrientation,
            interfaceOrientation: interfaceOrientationLabel(interfaceOrientation)
        )
    }

    /// Pure faces dump builder — unit-tested. Caps each face list at `maxFaces` (default 2) so the JSON stays
    /// small and readable on a device pull. `movieExtent` nil / zero → no sx/sy (editFaces fallback path).
    static func facesDump(posterPx: CGSize,
                          movieExtent: CGSize?,
                          editFaces: [(id: UUID, rect: CGRect)],
                          displayFaces: [(id: UUID, rect: CGRect)],
                          liveScrubParked: Bool,
                          keyPhotoBranch: String?,
                          usingTrackProjection: Bool,
                          maxFaces: Int = 2) -> FacesDump {
        var sx: Double?
        var sy: Double?
        var movieDict: [String: Double]?
        if let movie = movieExtent, movie.width > 0, movie.height > 0,
           posterPx.width > 0, posterPx.height > 0 {
            movieDict = s(movie)
            sx = Double(posterPx.width / movie.width)
            sy = Double(posterPx.height / movie.height)
        }
        return FacesDump(
            posterPx: s(posterPx),
            movieExtent: movieDict,
            sx: sx,
            sy: sy,
            editFaces: sampleFaces(editFaces, max: maxFaces),
            displayFaces: sampleFaces(displayFaces, max: maxFaces),
            liveScrubParked: liveScrubParked,
            keyPhotoBranch: keyPhotoBranch,
            usingTrackProjection: usingTrackProjection
        )
    }

    private static func sampleFaces(_ faces: [(id: UUID, rect: CGRect)], max: Int) -> [FaceSample] {
        Array(faces.prefix(max)).map { FaceSample(id: $0.id.uuidString, rect: r($0.rect)) }
    }

    private static func interfaceOrientationLabel(_ o: UIInterfaceOrientation) -> String {
        switch o {
        case .portrait: return "portrait"
        case .portraitUpsideDown: return "portraitUpsideDown"
        case .landscapeLeft: return "landscapeLeft"
        case .landscapeRight: return "landscapeRight"
        case .unknown: return "unknown"
        @unknown default: return "unknown"
        }
    }

    /// Write the snapshot to Documents/loupe-device-truth.json. Loud on failure (print) — this is a dev rig, a
    /// silent write failure would waste a whole device pull. Encodes pretty-printed so the pulled file is human
    /// readable. Returns the URL written (or nil on failure) for the log line. Overwrites on every call so a
    /// later Reset / Make Key Photo dump replaces the loupe-open snapshot.
    @discardableResult
    static func write(_ snapshot: Snapshot) -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            print("[LoupeDiagnostic] no Documents directory — dump skipped")
            LoupeTapDiag.log("device-truth FAILED no Documents directory")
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
            try data.write(to: url, options: .atomic)
            print("[LoupeDiagnostic] wrote device-truth dump (\(snapshot.trigger)) to \(url.path)")
            return url
        } catch {
            print("[LoupeDiagnostic] failed to write dump: \(error)")
            LoupeTapDiag.log("device-truth FAILED encode/write error=\(error.localizedDescription)")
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
    /// Transport row (Live scrub / video controls) — its measured height against the composed 65pt floor is
    /// what diagnoses a row that overflows its seat (AN-T4).
    case transport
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
