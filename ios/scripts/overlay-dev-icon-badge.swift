#!/usr/bin/swift
//
// overlay-dev-icon-badge.swift — draw CFBundleVersion on the dev app icon.
//
// Loads the committed production icon master, adds the red bottom banner + white
// build number (same layout as the old "DEV" badge). Writes AppIcon-Dev and
// BrandIcon-Dev PNGs. Uses AppKit only — no pip deps, runs under xcodebuild.
//
// Usage: overlay-dev-icon-badge.swift <base-icon.png> <build-number> <out-app-icon> <out-brand-icon>

import AppKit
import Foundation

func usage() -> Never {
    fputs(
        "usage: overlay-dev-icon-badge.swift <base-icon.png> <build-number> <out-app-icon> <out-brand-icon>\n",
        stderr
    )
    exit(1)
}

guard CommandLine.arguments.count == 5 else { usage() }

let basePath = CommandLine.arguments[1]
let label = CommandLine.arguments[2].trimmingCharacters(in: .whitespacesAndNewlines)
let outputPaths = [CommandLine.arguments[3], CommandLine.arguments[4]]

guard !label.isEmpty, label.allSatisfy(\.isNumber) else {
    fputs("error: build number must be non-empty digits\n", stderr)
    exit(1)
}

guard let baseImage = NSImage(contentsOfFile: basePath) else {
    fputs("error: could not load base icon at \(basePath)\n", stderr)
    exit(1)
}

let canvasSize = NSSize(width: 1024, height: 1024)
let bandHeight = canvasSize.height * 0.20
let devBand = NSColor(calibratedRed: 214 / 255, green: 40 / 255, blue: 40 / 255, alpha: 1)

func fontSize(for label: String, bandHeight: CGFloat) -> CGFloat {
    switch label.count {
    case ...4: return bandHeight * 0.60
    case 5: return bandHeight * 0.52
    case 6: return bandHeight * 0.44
    default: return max(bandHeight * 0.36, bandHeight * 0.60 - 0.06 * bandHeight * CGFloat(label.count - 4))
    }
}

let font = NSFont.systemFont(ofSize: fontSize(for: label, bandHeight: bandHeight), weight: .bold)
let textAttributes: [NSAttributedString.Key: Any] = [
    .font: font,
    .foregroundColor: NSColor.white,
]
let textSize = (label as NSString).size(withAttributes: textAttributes)

let outputImage = NSImage(size: canvasSize)
outputImage.lockFocus()

let drawRect = NSRect(origin: .zero, size: canvasSize)
baseImage.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)

devBand.setFill()
NSBezierPath(rect: NSRect(x: 0, y: 0, width: canvasSize.width, height: bandHeight)).fill()

let textOrigin = NSPoint(
    x: (canvasSize.width - textSize.width) / 2,
    y: (bandHeight - textSize.height) / 2
)
(label as NSString).draw(at: textOrigin, withAttributes: textAttributes)

outputImage.unlockFocus()

guard
    let tiff = outputImage.tiffRepresentation,
    let rep = NSBitmapImageRep(data: tiff),
    let pngData = rep.representation(using: .png, properties: [:])
else {
    fputs("error: could not encode PNG\n", stderr)
    exit(1)
}

for path in outputPaths {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    do {
        try pngData.write(to: url, options: .atomic)
    } catch {
        fputs("error: could not write \(path): \(error)\n", stderr)
        exit(1)
    }
}

fputs("overlay-dev-icon-badge: wrote build \(label) to \(outputPaths.joined(separator: ", "))\n", stderr)
