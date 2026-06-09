import Foundation
import AppKit
import Vision
import CoreImage
import CoreGraphics

// MARK: - Annotated image renderer
//
// Renders the obscured output a capture would produce: every "stranger" face is
// pixellated (recognised faces are left clear), then bounding boxes and labels
// are drawn on top. The base image is loaded upright (EXIF orientation applied)
// so the boxes — which come from detection in the same upright space — line up.

func renderAnnotatedImage(
    sourceURL: URL,
    faceResults: [FaceResult],
    label pipelineLabel: String
) throws -> NSBitmapImageRep {
    // Load the base image in the SAME upright space the engine detected in: apply
    // the file's EXIF orientation to the raw pixels. FaceResult boxes are normalised
    // bottom-left in this upright space, so the drawn rects line up.
    guard let rawCG = loadRawCGImage(sourceURL) else {
        throw RenderError.cannotLoadImage(sourceURL)
    }
    let baseCI = CIImage(cgImage: rawCG).oriented(exifOrientation(of: sourceURL))
    let extent = baseCI.extent
    let w = extent.width, h = extent.height

    // Obscure each stranger face by compositing a pixellated patch of that
    // region back over the base. Vision's normalised box and CIImage both use a
    // bottom-left origin, so no flip is needed here.
    var composited = baseCI
    for face in faceResults where face.decision == "stranger" {
        guard face.box.count == 4 else { continue }
        let rect = CGRect(
            x: CGFloat(face.box[0]) * w,
            y: CGFloat(face.box[1]) * h,
            width: CGFloat(face.box[2]) * w,
            height: CGFloat(face.box[3]) * h
        )
        composited = obscure(region: rect, in: composited)
    }

    guard let cg = sharedCIContext.createCGImage(composited, from: extent) else {
        throw RenderError.cannotEncodeJPEG
    }
    // Drop the CIContext's cached intermediate buffers after each full-res render. A shared/global
    // CIContext reused across many large images accumulates GPU/IOSurface buffers the autorelease pool
    // never frees — the batch ballooned to multi-GB. clearCaches() bounds it to one render's working set.
    sharedCIContext.clearCaches()

    let size = NSSize(width: w, height: h)
    // Draw into an EXPLICIT 1x bitmap rep instead of NSImage.lockFocus(). lockFocus allocates a backing
    // store at the screen's retina scale (2x => 4x the pixels), and the NSImage plus its cached lockFocus
    // context were not freed per image — the batch leaked ~1GB/image and spiked ~2GB per render. An
    // explicit 1x rep, JPEG-encoded directly from it (no tiffRepresentation round-trip), bounds the
    // render to one frame's working set.
    guard let rep = NSBitmapImageRep(
              bitmapDataPlanes: nil, pixelsWide: Int(w), pixelsHigh: Int(h),
              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let nsCtx = NSGraphicsContext(bitmapImageRep: rep)
    else {
        throw RenderError.cannotEncodeJPEG
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    defer { NSGraphicsContext.restoreGraphicsState() }

    // Draw the obscured base (non-flipped, bottom-left origin — same as the old lockFocus context).
    NSImage(cgImage: cg, size: size).draw(in: NSRect(origin: .zero, size: size))

    let ctx = nsCtx.cgContext

    for face in faceResults {
        guard face.box.count == 4 else { continue }
        let rect = CGRect(
            x: CGFloat(face.box[0]) * w,
            y: CGFloat(face.box[1]) * h,
            width: CGFloat(face.box[2]) * w,
            height: CGFloat(face.box[3]) * h
        )

        let isRecognised = face.decision == "recognised"
        let boxColour: CGColor = isRecognised
            ? CGColor(red: 0.2, green: 0.8, blue: 0.2, alpha: 1)
            : CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)

        ctx.setStrokeColor(boxColour)
        ctx.setLineWidth(3)
        ctx.stroke(rect)

        let label = "\(face.decision) d=\(String(format: "%.2f", face.score))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold),
            .foregroundColor: NSColor.white,
            .backgroundColor: isRecognised ? NSColor.systemGreen : NSColor.systemRed
        ]
        NSAttributedString(string: label, attributes: attrs)
            .draw(at: CGPoint(x: rect.minX + 4, y: rect.maxY + 2))
    }

    // Pipeline label in top-left corner.
    let headerAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
        .foregroundColor: NSColor.white,
        .backgroundColor: NSColor(calibratedWhite: 0, alpha: 0.6)
    ]
    NSAttributedString(string: pipelineLabel, attributes: headerAttrs)
        .draw(at: CGPoint(x: 8, y: h - 20))

    return rep
}

/// Pixellates a single rectangular region of a CIImage and composites it back
/// over the original, leaving the rest of the image untouched.
private func obscure(region: CGRect, in image: CIImage) -> CIImage {
    let scale = max(max(region.width, region.height) / 8, 4)
    guard let pixellated = CIFilter(name: "CIPixellate", parameters: [
        kCIInputImageKey: image,
        kCIInputScaleKey: scale,
        kCIInputCenterKey: CIVector(x: region.midX, y: region.midY)
    ])?.outputImage else { return image }
    return pixellated.cropped(to: region).composited(over: image)
}

func saveJPEG(_ rep: NSBitmapImageRep, to url: URL) throws {
    // Encode straight from the bitmap rep — no tiffRepresentation -> NSBitmapImageRep(data:) round-trip,
    // which held two extra full-res uncompressed copies per save.
    guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else {
        throw RenderError.cannotEncodeJPEG
    }
    try jpeg.write(to: url)
}

enum RenderError: Error {
    case cannotLoadImage(URL)
    case cannotEncodeJPEG
}
