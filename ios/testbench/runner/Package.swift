// swift-tools-version: 5.7
import PackageDescription

let package = Package(
    name: "TestBenchRunner",
    platforms: [
        .macOS(.v12)
    ],
    targets: [
        .executableTarget(
            name: "TestBenchRunner",
            path: "Sources/TestBenchRunner"
        )
    ]
)
