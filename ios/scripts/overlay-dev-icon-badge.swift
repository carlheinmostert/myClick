#!/usr/bin/swift
//
// overlay-dev-icon-badge.swift — draw CFBundleVersion on the dev app icon.
//
// Loads the committed production icon master, adds the red bottom banner + white
// build number (same layout as the old "DEV" badge). Writes AppIcon-Dev and
// BrandIcon-Dev PNGs. Uses AppKit only — no pip deps, runs under xcodebuild.
//
// Usage: overlay-dev-icon-badge.swift <base-icon.png> <build-number> <out-app-icon> <out-brand-icon> [<out-brand-icon-120>]

import AppKit
import Foundation

func usage() -> Never {
    fputs(
        "usage: overlay-dev-icon-badge.swift <base-icon.png> <build-number> <out-app-icon> <out-brand-icon> [<out-brand-icon-120>]\n",
        stderr
    )
    exit(1)
}

guard CommandLine.arguments.count >= 5 else { usage() }

let basePath = CommandLine.arguments[1]
let label = CommandLine.arguments[2].trimmingCharacters(in: .whitespacesAndNewlines)
let outputPaths = Array(CommandLine.arguments[3...4])
let laIconPath = CommandLine.arguments.count > 5 ? CommandLine.arguments[5] : nil

guard !label.isEmpty, label.allSatisfy(\.isNumber) else {
    fputs("error: build number must be non-empty digits\n", stderr)
    exit(1)
}

guard let baseImage = NSImage(contentsOfFile: basePath) else {
    fputs("error: could not load base icon at \(basePath)\n", stderr)
    exit(1)
}

let pixelWidth = 1024
let pixelHeight = 1024
let canvasSize = NSSize(width: pixelWidth, height: pixelHeight)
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

guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
    fputs("error: could not create sRGB color space\n", stderr)
    exit(1)
}

guard let context = CGContext(
    data: nil,
    width: pixelWidth,
    height: pixelHeight,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("error: could not allocate bitmap context\n", stderr)
    exit(1)
}

// Core Graphics origin is bottom-left; flip to match AppKit top-left drawing.
context.translateBy(x: 0, y: CGFloat(pixelHeight))
context.scaleBy(x: 1, y: -1)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)

let drawRect = NSRect(origin: .zero, size: canvasSize)
// Single-argument draw preserves PNG orientation; `from: .zero` (empty source rect)
// mis-draws the bitmap when compositing into a manually flipped CGContext.
baseImage.draw(in: drawRect)

devBand.setFill()
NSBezierPath(rect: NSRect(x: 0, y: canvasSize.height - bandHeight, width: canvasSize.width, height: bandHeight)).fill()

let textOrigin = NSPoint(
    x: (canvasSize.width - textSize.width) / 2,
    y: canvasSize.height - bandHeight + (bandHeight - textSize.height) / 2
)
(label as NSString).draw(at: textOrigin, withAttributes: textAttributes)

NSGraphicsContext.restoreGraphicsState()

guard let cgImage = context.makeImage() else {
    fputs("error: could not finalize bitmap\n", stderr)
    exit(1)
}

let rep = NSBitmapImageRep(cgImage: cgImage)
guard let pngData = rep.representation(using: .png, properties: [:]) else {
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

if let laIconPath {
    let laSide = 120
    guard let laContext = CGContext(
        data: nil,
        width: laSide,
        height: laSide,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("error: could not allocate LA icon bitmap context\n", stderr)
        exit(1)
    }
    laContext.interpolationQuality = .high
    laContext.draw(cgImage, in: CGRect(x: 0, y: 0, width: laSide, height: laSide))
    guard let laCGImage = laContext.makeImage() else {
        fputs("error: could not finalize LA icon bitmap\n", stderr)
        exit(1)
    }
    let laRep = NSBitmapImageRep(cgImage: laCGImage)
    guard let laPNG = laRep.representation(using: .png, properties: [:]) else {
        fputs("error: could not encode LA icon PNG\n", stderr)
        exit(1)
    }
    let laURL = URL(fileURLWithPath: laIconPath)
    try? FileManager.default.createDirectory(
        at: laURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    do {
        try laPNG.write(to: laURL, options: .atomic)
    } catch {
        fputs("error: could not write \(laIconPath): \(error)\n", stderr)
        exit(1)
    }
}

fputs("overlay-dev-icon-badge: wrote build \(label) to \(outputPaths.joined(separator: ", "))\n", stderr)
