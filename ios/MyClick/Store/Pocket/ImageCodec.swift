import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// CGImage <-> Data. Originals are stored lossless (PNG) so a persisted frame
/// re-detects identically to the live path; cached renders are JPEG (display only).
enum ImageCodec {
    static func encodePNG(_ image: CGImage) throws -> Data {
        try encode(image, type: UTType.png, quality: nil)
    }

    static func encodeJPEG(_ image: CGImage, quality: Double = 0.9) throws -> Data {
        try encode(image, type: UTType.jpeg, quality: quality)
    }

    static func decode(_ data: Data) throws -> CGImage {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw StoreError.codec
        }
        return image
    }

    private static func encode(_ image: CGImage, type: UTType, quality: Double?) throws -> Data {
        // Leaf-level autoreleasepool (the burst-memory fix): CGImageDestinationAddImage/Finalize spawn
        // autoreleased ImageIO/CoreGraphics temporaries while it pulls a 12 MP source through the codec.
        // The per-photo save runs inside a Swift Task (a detached pocket-write task + MainActor hops), and Swift
        // installs NO autorelease pool per await-resumption, so without this those temporaries only drain at a
        // far-off top-level pool — accumulating across a burst. The pool must sit HERE, in the synchronous leaf
        // (an `autoreleasepool` cannot span an `await`). The returned `Data` is a value copy, safe out of the pool.
        try autoreleasepool {
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(
                out, type.identifier as CFString, 1, nil) else { throw StoreError.codec }
            var options: [CFString: Any] = [:]
            if let quality { options[kCGImageDestinationLossyCompressionQuality] = quality }
            CGImageDestinationAddImage(dest, image, options as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw StoreError.codec }
            return out as Data
        }
    }
}
