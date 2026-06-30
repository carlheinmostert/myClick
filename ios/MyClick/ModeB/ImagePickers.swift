import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import ImageIO
import CoreImage
import os

/// Pure decode used by both pickers and unit-tested directly.
enum ImageDecoding {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "myClick", category: "ModeB.decode")

    /// A shared CoreImage context for baking EXIF orientation into the pixels. No GPU surprises in a tight batch:
    /// `useSoftwareRenderer` is left default (Metal/GPU when available); the context is reused so each decode does
    /// not allocate one.
    private static let orientContext = CIContext(options: nil)

    /// Decode picked image bytes into an UPRIGHT, full-resolution `CGImage` with EXIF orientation BAKED IN.
    ///
    /// PRIVACY-LOAD-BEARING (wave-lighttable item 10). `CGImageSourceCreateImageAtIndex` returns the SENSOR-NATIVE
    /// pixels and ignores the file's `kCGImagePropertyOrientation` tag — a photo shot in portrait (or any non-`.up`
    /// orientation) decodes ROTATED 90deg. Mode B then runs face detection + obscuring on those mis-oriented pixels,
    /// so a face the photographer saw upright is searched for sideways and can be MISSED — i.e. left UNobscured. We
    /// therefore read the orientation tag and apply it so the pixels are upright BEFORE the image is handed to
    /// `ModeBImporter.importImages` (detection/obscuring/display all run on the correctly-oriented frame).
    ///
    /// FAIL LOUD (no silent fallbacks): every failure path logs at error level rather than returning a quiet nil, so
    /// a dropped photo in a school batch leaves a trace. A nil result means the photo is SKIPPED — never imported
    /// mis-oriented, never imported unobscured.
    static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            log.error("Mode B decode failed: CGImageSourceCreateWithData returned nil (corrupt/empty representation, \(data.count, privacy: .public) bytes) — skipping this photo")
            return nil
        }
        guard let base = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            log.error("Mode B decode failed: CGImageSourceCreateImageAtIndex(0) returned nil (no decodable image, \(data.count, privacy: .public) bytes) — skipping this photo")
            return nil
        }
        // Read the file's EXIF orientation tag (1 == up). Absent / un-typed defaults to `.up`, in which case the
        // base pixels are already upright and we return them unchanged (no needless CoreImage round-trip).
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let rawOrientation = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        guard rawOrientation != 1, let cgOrientation = CGImagePropertyOrientation(rawValue: rawOrientation) else {
            return base
        }
        // BAKE the orientation into the pixels: rotate/flip so the frame is upright, then materialise a fresh
        // CGImage. Mirrors the capture path's `CIImage(...).oriented(...)` (CapturedFrame.decode).
        let oriented = CIImage(cgImage: base).oriented(cgOrientation)
        guard let upright = orientContext.createCGImage(oriented, from: oriented.extent) else {
            log.error("Mode B decode failed: could not render the orientation-corrected frame (orientation \(rawOrientation, privacy: .public)) — skipping this photo rather than importing it mis-oriented")
            return nil
        }
        return upright
    }
}

/// A LAZY picked batch (HIGH-2 / #19 OOM fix). The pickers return ONE of these instead of a fully-decoded
/// `[CGImage]`: a known `count` plus a per-index async `decode` that loads + decodes ONE original on demand.
/// `ModeBImporter` already processes one original at a time (ADR-0026 §6, §12), so it now pulls each image
/// inside its loop — keeping a single decoded full-resolution bitmap in memory at any moment.
///
/// WHY: the old `([CGImage]) -> Void` eagerly decoded the WHOLE selection up front (every picked photo
/// materialised as a full-res `CGImage` simultaneously), which OOM-kills a 300-photo import on the A14 /
/// iPhone 12 floor — the exact school use case (#19). A 24-MP photo is ~96 MB of decoded RGBA; a few hundred
/// at once is multiple gigabytes the device does not have. Yielding lightweight handles (Photos item
/// providers / file URLs) and decoding lazily caps the resident set at one image.
///
/// `decode` is `@Sendable` and `nonisolated`: it does file/Photos I/O + a CPU decode, so the importer can
/// run it off the main actor. A failed load/decode returns nil — the importer fail-closes that one photo
/// (an ERROR cell), never importing a mis-oriented or unobscured frame. `count` drives the progress total.
struct ModeBImportBatch {
    let count: Int
    /// Load + decode the image at `index` (0..<count) to an upright full-resolution `CGImage`, or nil to
    /// fail-close that single photo. Called once per image from inside the importer loop — never all at once.
    let decode: @Sendable (_ index: Int) async -> CGImage?

    var isEmpty: Bool { count == 0 }

    /// An empty batch (a cancelled / empty pick) — a no-op for the importer.
    static let empty = ModeBImportBatch(count: 0, decode: { _ in nil })
}

/// Photos picker (camera roll + albums). Returns a LAZY `ModeBImportBatch` — it captures the picked item
/// providers and decodes each image on demand inside the importer loop, so the whole selection is NEVER
/// resident as decoded bitmaps at once (HIGH-2 / #19 OOM fix).
struct PhotosImportPicker: UIViewControllerRepresentable {
    let onPicked: (ModeBImportBatch) -> Void
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 0   // unlimited
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: (ModeBImportBatch) -> Void
        init(onPicked: @escaping (ModeBImportBatch) -> Void) { self.onPicked = onPicked }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            // Keep only the image-bearing providers — lightweight handles, NOT decoded pixels. `NSItemProvider`
            // is Sendable; the array is captured into the `@Sendable` decode closure below.
            let providers = results.map(\.itemProvider)
                .filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
            // Lazy: load this one provider's bytes, then decode (orientation baked in). One image at a time.
            let batch = ModeBImportBatch(count: providers.count) { index in
                guard providers.indices.contains(index) else { return nil }
                guard let data = try? await providers[index].loadImageData() else { return nil }
                return ImageDecoding.decode(data)
            }
            onPicked(batch)
        }
    }
}

/// Files picker (where a photographer's AirDrop / WeTransfer / SD-card delivery lands). Returns a LAZY
/// `ModeBImportBatch` over the picked file URLs — each image is read + decoded on demand inside the importer
/// loop, so a large delivery never materialises every decoded bitmap at once (HIGH-2 / #19 OOM fix).
struct FilesImportPicker: UIViewControllerRepresentable {
    let onPicked: (ModeBImportBatch) -> Void
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        vc.allowsMultipleSelection = true
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: (ModeBImportBatch) -> Void
        init(onPicked: @escaping (ModeBImportBatch) -> Void) { self.onPicked = onPicked }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            // `asCopy: true` gives us app-owned temp copies, so the URLs stay readable for the whole import.
            // Read + decode each lazily — one image's bytes in memory at a time.
            let batch = ModeBImportBatch(count: urls.count) { index in
                guard urls.indices.contains(index) else { return nil }
                guard let data = try? Data(contentsOf: urls[index]) else { return nil }
                return ImageDecoding.decode(data)
            }
            onPicked(batch)
        }
    }
}

/// Data-returning Photos picker for the provenance REPORT: the report reads metadata from the raw bytes,
/// which the decode-and-drop import pickers discard. Loads the full file representation (not a decoded
/// CGImage) so EXIF/XMP survives to the reader.
struct PhotosDataPicker: UIViewControllerRepresentable {
    let onPicked: ([Data]) -> Void
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 0
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: ([Data]) -> Void
        init(onPicked: @escaping ([Data]) -> Void) { self.onPicked = onPicked }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            let providers = results.map(\.itemProvider)
            Task {
                var datas: [Data] = []
                for p in providers where p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let data = try? await p.loadImageData() { datas.append(data) }   // raw bytes, metadata intact
                }
                await MainActor.run { self.onPicked(datas) }
            }
        }
    }
}

/// Data-returning Files picker counterpart for the report.
struct FilesDataPicker: UIViewControllerRepresentable {
    let onPicked: ([Data]) -> Void
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        vc.allowsMultipleSelection = true
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: ([Data]) -> Void
        init(onPicked: @escaping ([Data]) -> Void) { self.onPicked = onPicked }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPicked(urls.compactMap { try? Data(contentsOf: $0) })
        }
    }
}

private extension NSItemProvider {
    /// Load an item's image bytes via the data-representation API, bridged to async.
    func loadImageData() async throws -> Data? {
        try await withCheckedThrowingContinuation { cont in
            self.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, err in
                if let err { cont.resume(throwing: err) } else { cont.resume(returning: data) }
            }
        }
    }
}
