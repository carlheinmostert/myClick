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
    /// Release whatever SOURCE material this batch still holds ON DISK (AN3/OCD60). The Files picker's
    /// batch tracks temp copies of the picked originals — cleartext photos, potentially of unconsented
    /// children — and its `decode` deletes each one eagerly the moment it is read; this closure deletes
    /// the REMAINDER (photos never reached because the gate blocked or the run was cancelled).
    /// `ModeBImporter.importImages` invokes it in a `defer`, so EVERY exit path releases the remainder.
    /// Defaults to a no-op for sources with nothing on disk to release (the Photos picker's item
    /// providers, the in-memory test batches).
    let cleanup: @Sendable () -> Void

    init(count: Int,
         decode: @escaping @Sendable (_ index: Int) async -> CGImage?,
         cleanup: @escaping @Sendable () -> Void = {}) {
        self.count = count
        self.decode = decode
        self.cleanup = cleanup
    }

    var isEmpty: Bool { count == 0 }

    /// An empty batch (a cancelled / empty pick) — a no-op for the importer.
    static let empty = ModeBImportBatch(count: 0, decode: { _ in nil })
}

/// The owned namespace for the Files pickers' Mode B temp copies, and the holder-side half of their
/// lifecycle: mint, claim (move + harden), delete. The other half — the launch backstop that reaps a
/// copy a crash or force-quit stranded — is `LightTablePlaybackTemp.sweepOrphans`, which matches this
/// namespace's `filenamePrefix` (one reaper for all of the app's owned temp namespaces).
///
/// **What these files are.** `UIDocumentPickerViewController(forOpeningContentTypes:asCopy: true)`
/// hands the delegate app-OWNED temp copies of every picked original — CLEARTEXT photos, potentially
/// of unconsented children — and iOS never deletes them for us. The system creates that copy BEFORE
/// the app ever sees the URL, so protection between pick and delegate delivery is OS-controlled; our
/// bound starts at the delegate. From there the lifecycle is deliberately short: claim (move onto a
/// minted URL here, set complete file protection + backup exclusion), read once, delete eagerly.
enum ModeBImportTemp {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "myClick", category: "ModeB.pickerTemp")

    /// The prefix that makes a claimed picker copy OURS. Deliberately distinctive, exactly like
    /// `LightTablePlaybackTemp.filenamePrefix`: `temporaryDirectory` is shared with system and
    /// framework machinery, and the launch sweep matches on this prefix — a crash between pick and
    /// decode still gets the copy reaped next launch.
    static let filenamePrefix = "myclick-modeb-import-"

    /// Mint a FRESH, never-before-used URL for one claimed copy (minted the way
    /// `LightTablePlaybackTemp.url` mints): the prefix marks it for the sweep, the UUID makes two
    /// mints collide never, and the original's extension rides along purely so an orphan is legible
    /// in a sweep log.
    static func url(pathExtension: String,
                    in directory: URL = FileManager.default.temporaryDirectory) -> URL {
        let name = "\(filenamePrefix)\(UUID().uuidString)" + (pathExtension.isEmpty ? "" : ".\(pathExtension)")
        return directory.appendingPathComponent(name)
    }

    /// MOVE one iOS-delivered picker copy onto a minted URL we own, then harden it (complete file
    /// protection + backup exclusion). Returns the URL the caller must TRACK for deletion: the owned
    /// URL on success, the DELIVERED original on a failed move — a failed move must never mean an
    /// untracked cleartext copy, so the original stays in the batch and is deleted after use like
    /// any other. Fail loud: a failed move is logged at error level, never swallowed.
    static func claim(_ original: URL,
                      in directory: URL = FileManager.default.temporaryDirectory) -> URL {
        let owned = url(pathExtension: original.pathExtension, in: directory)
        do {
            try FileManager.default.moveItem(at: original, to: owned)
        } catch {
            log.error("Mode B picker temp: could not move a picked copy into the owned namespace (\(error.localizedDescription, privacy: .public)) — keeping the DELIVERED URL tracked so the copy is still deleted after use")
            harden(original)
            return original
        }
        harden(owned)
        return owned
    }

    /// Complete file protection + excluded-from-backup on a tracked copy, matching the
    /// `LightTablePlaybackTemp` / capture-scratch doctrine for plaintext-on-disk. The file already
    /// exists (iOS wrote it before the delegate ran), so protection is applied via
    /// `FileManager.setAttributes` — the write-time `.completeFileProtection` option is not available
    /// to a move. Each half fails loud on error (logged, then continue) — the eager delete after
    /// decode is still the primary bound, and a copy that could not be hardened must still be
    /// imported and deleted rather than stranded.
    private static func harden(_ url: URL) {
        do {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                                  ofItemAtPath: url.path)
        } catch {
            log.error("Mode B picker temp: could not set complete file protection on \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public) — continuing; the eager delete after decode is still the bound")
        }
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try target.setResourceValues(values)
        } catch {
            log.error("Mode B picker temp: could not set backup exclusion on \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public) — continuing; the eager delete after decode is still the bound")
        }
    }

    /// Delete one tracked copy if it still exists. A missing file is FINE — `decode`'s eager delete
    /// and the batch `cleanup` both cover every URL, and whichever runs second finds nothing. A FAILED
    /// delete of a file that does exist is logged at error level (fail loud, never swallowed); the
    /// launch sweep reaps it next run.
    static func delete(_ url: URL) {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return }
        do {
            try manager.removeItem(at: url)
        } catch {
            log.error("Mode B picker temp: could not delete \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public) — the launch sweep will reap it")
        }
    }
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
/// loop, so a large delivery never materialises every decoded bitmap at once (HIGH-2 / #19 OOM fix). The
/// `asCopy: true` temp copies the delegate receives are claimed into `ModeBImportTemp`'s owned namespace and
/// never outlive their use: deleted eagerly per photo on decode, remainder released by the batch's `cleanup`
/// on every importer exit, launch sweep as the crash backstop (AN3/OCD60).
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
        /// Where claimed copies land. `temporaryDirectory` in production; injected by the lifecycle
        /// tests so they never plant into (or sweep) the shared tmp root.
        private let directory: URL
        init(onPicked: @escaping (ModeBImportBatch) -> Void,
             movingInto directory: URL = FileManager.default.temporaryDirectory) {
            self.onPicked = onPicked
            self.directory = directory
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            // `asCopy: true` hands us app-OWNED temp copies of the picked originals — cleartext photos,
            // potentially of unconsented children, that iOS will never delete for us (AN3/OCD60). Their
            // lifecycle is therefore OURS, and it is deliberately short: each copy is CLAIMED now (moved
            // onto a minted `myclick-modeb-import-` URL + hardened, so the launch sweep can recognise a
            // stranded one), deleted by `decode` the moment its bytes are read, and any remainder is
            // deleted by `cleanup` when the importer exits on ANY path. A failed move keeps the DELIVERED
            // URL tracked in the batch — still deleted after use; never an untracked cleartext copy.
            //
            // TEMPORARY AN8 probe (#942 follow-up): record the DIRECTORY the OS staged these copies in —
            // BEFORE `claim` moves them out — so the AN8 launch sweep can be narrowed from its safe
            // superset to the one real landing dir. Directory + extension + count ONLY; never a filename or
            // contents. DEBUG-only. Remove this call and `FilesImportLandingProbe` once the dir is pinned.
            #if DEBUG
            FilesImportLandingProbe.record(urls)
            #endif
            let tracked = urls.map { ModeBImportTemp.claim($0, in: directory) }
            // Read + decode each lazily — one image's bytes in memory at a time — then delete the copy
            // immediately: eager delete by the holder is the PRIMARY mechanism, the sweep only a backstop.
            let batch = ModeBImportBatch(count: tracked.count, decode: { index in
                guard tracked.indices.contains(index) else { return nil }
                let url = tracked[index]
                let data = try? Data(contentsOf: url)
                // Delete on BOTH read success and failure — the copy has served its one purpose either way.
                ModeBImportTemp.delete(url)
                guard let data else { return nil }
                return ImageDecoding.decode(data)
            }, cleanup: {
                // Whatever `decode` has not already deleted — a blocked gate, a warm-up or mid-batch
                // cancel — goes now. Missing files are fine: decode got there first.
                for url in tracked { ModeBImportTemp.delete(url) }
            })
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

/// Data-returning Files picker counterpart for the report. Its `asCopy: true` temp copies are drained
/// EAGERLY: each one's bytes are read and the copy is deleted before the delegate returns — the report
/// consumes `[Data]` only (`ProvenanceReportView`), so nothing downstream ever sees the URLs and there
/// is no later owner to delete them (AN3/OCD60).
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
            // Read each `asCopy: true` temp copy's bytes NOW, then delete the copy — on read success and
            // failure alike — before the delegate returns. The URLs go nowhere (the report reads metadata
            // from the bytes), so this delegate is the copies' one and only holder.
            onPicked(urls.compactMap { url in
                let data = try? Data(contentsOf: url)
                ModeBImportTemp.delete(url)
                return data
            })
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
