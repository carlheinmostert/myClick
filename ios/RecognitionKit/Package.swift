// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RecognitionKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "RecognitionKit", targets: ["RecognitionKit"])
    ],
    targets: [
        .target(
            name: "RecognitionKit",
            resources: [
                .process("Resources/MobileFaceNet.mlmodel"),
                // YuNet secondary face detector (#130). Converted from the vendored MIT-licensed ONNX
                // (see Vendor/YuNet/). MUST be `.copy`, NOT `.process`: SwiftPM's process rule flattens
                // an .mlpackage's internal directory (Manifest.json + Data/.../model.mlmodel + weights)
                // into the bundle ROOT, so no `YuNetFace.*` resource survives for the loader to find and
                // YuNet silently no-ops (fail-soft). `.copy` ships the .mlpackage verbatim as a directory;
                // `YuNetFaceDetector` resolves it via Bundle.module and compiles it on the fly with
                // MLModel.compileModel — the same on-the-fly path MobileFaceNetEmbedder uses.
                .copy("Resources/YuNetFace.mlpackage")
            ]
        ),
        .testTarget(
            name: "RecognitionKitTests",
            dependencies: ["RecognitionKit"],
            resources: [.process("Fixtures")]
        )
    ]
)
