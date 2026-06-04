import Foundation
import AppKit
import Vision
import CoreGraphics

// MARK: - Annotated image renderer
//
// Draws bounding boxes and recognition labels over a source image.

func renderAnnotatedImage(
    sourceURL: URL,
    faceResults: [FaceResult],
    label pipelineLabel: String
) throws -> NSImage {
    guard let sourceImage = NSImage(contentsOf: sourceURL) else {
        throw RenderError.cannotLoadImage(sourceURL)
    }

    let size = sourceImage.size
    let resultImage = NSImage(size: size)

    resultImage.lockFocus()
    defer { resultImage.unlockFocus() }

    // Draw the source image.
    sourceImage.draw(in: NSRect(origin: .zero, size: size))

    let ctx = NSGraphicsContext.current!.cgContext

    for face in faceResults {
        guard face.box.count == 4 else { continue }
        let nx = face.box[0], ny = face.box[1]
        let nw = face.box[2], nh = face.box[3]

        // Vision uses a coordinate system with origin at bottom-left.
        // NSImage drawing also has origin at bottom-left, so no flip needed.
        let rect = CGRect(
            x: nx * size.width,
            y: ny * size.height,
            width: nw * size.width,
            height: nh * size.height
        )

        let isRecognised = face.decision == "recognised"
        let boxColour: CGColor = isRecognised
            ? CGColor(red: 0.2, green: 0.8, blue: 0.2, alpha: 1)
            : CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)

        ctx.setStrokeColor(boxColour)
        ctx.setLineWidth(3)
        ctx.stroke(rect)

        // Label
        let label = "\(face.decision) d=\(String(format: "%.2f", face.score))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold),
            .foregroundColor: NSColor.white,
            .backgroundColor: isRecognised ? NSColor.systemGreen : NSColor.systemRed
        ]
        let attrStr = NSAttributedString(string: label, attributes: attrs)
        let labelPoint = CGPoint(x: rect.minX + 4, y: rect.maxY + 2)
        attrStr.draw(at: labelPoint)
    }

    // Pipeline label in top-left corner.
    let headerAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
        .foregroundColor: NSColor.white,
        .backgroundColor: NSColor(calibratedWhite: 0, alpha: 0.6)
    ]
    NSAttributedString(string: pipelineLabel, attributes: headerAttrs)
        .draw(at: CGPoint(x: 8, y: size.height - 20))

    return resultImage
}

func saveJPEG(_ image: NSImage, to url: URL) throws {
    guard let tiff = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff),
          let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.88])
    else {
        throw RenderError.cannotEncodeJPEG
    }
    try jpeg.write(to: url)
}

enum RenderError: Error {
    case cannotLoadImage(URL)
    case cannotEncodeJPEG
}
