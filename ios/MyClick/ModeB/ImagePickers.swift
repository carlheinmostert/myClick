import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import ImageIO

/// Pure decode used by both pickers and unit-tested directly.
enum ImageDecoding {
    static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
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
