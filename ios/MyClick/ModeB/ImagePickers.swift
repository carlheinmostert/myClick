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

/// Photos picker (camera roll + albums). Returns decoded CGImages.
struct PhotosImportPicker: UIViewControllerRepresentable {
    let onPicked: ([CGImage]) -> Void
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
        let onPicked: ([CGImage]) -> Void
        init(onPicked: @escaping ([CGImage]) -> Void) { self.onPicked = onPicked }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            let providers = results.map(\.itemProvider)
            Task {
                var images: [CGImage] = []
                for p in providers where p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let data = try? await p.loadImageData(), let cg = ImageDecoding.decode(data) {
                        images.append(cg)
                    }
                }
                await MainActor.run { self.onPicked(images) }
            }
        }
    }
}

/// Files picker (where a photographer's AirDrop / WeTransfer / SD-card delivery lands).
struct FilesImportPicker: UIViewControllerRepresentable {
    let onPicked: ([CGImage]) -> Void
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        vc.allowsMultipleSelection = true
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: ([CGImage]) -> Void
        init(onPicked: @escaping ([CGImage]) -> Void) { self.onPicked = onPicked }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            let images = urls.compactMap { url -> CGImage? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return ImageDecoding.decode(data)
            }
            onPicked(images)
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
