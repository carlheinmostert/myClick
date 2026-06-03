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
            resources: [.process("Resources/MobileFaceNet.mlmodel")]
        ),
        .testTarget(
            name: "RecognitionKitTests",
            dependencies: ["RecognitionKit"],
            resources: [.process("Fixtures")]
        )
    ]
)
