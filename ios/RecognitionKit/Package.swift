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
                // (see Vendor/YuNet/). SwiftPM compiles the .mlpackage to .mlmodelc at build time and
                // `YuNetFaceDetector` loads it from Bundle.module — same mechanism as MobileFaceNet.
                .process("Resources/YuNetFace.mlpackage")
            ]
        ),
        .testTarget(
            name: "RecognitionKitTests",
            dependencies: ["RecognitionKit"],
            resources: [.process("Fixtures")]
        )
    ]
)
