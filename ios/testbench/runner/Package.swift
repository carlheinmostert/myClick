// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TestBenchRunner",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        // The same RecognitionKit the iOS app ships, consumed as a local SwiftPM
        // package. This gives the bench the REAL MobileFaceNet embedder + Embedding
        // type so matching here is identical to matching on device.
        .package(path: "../../RecognitionKit")
    ],
    targets: [
        .executableTarget(
            name: "TestBenchRunner",
            dependencies: [
                .product(name: "RecognitionKit", package: "RecognitionKit")
            ],
            path: "Sources/TestBenchRunner"
        ),
        .testTarget(
            name: "TestBenchRunnerTests",
            dependencies: ["TestBenchRunner"],
            path: "Tests/TestBenchRunnerTests"
        )
    ]
)
