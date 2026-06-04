import Foundation

// MARK: - Pipeline output models

struct FaceResult: Codable {
    /// Normalised bounding box [x, y, width, height] in Vision coordinate space
    /// (origin at bottom-left, values 0–1).
    let box: [Double]
    let decision: String  // "recognised" | "stranger"
    let score: Double
    /// Name of the matched person for a recognised face; nil for a stranger.
    let name: String?
}

struct PhotoSidecar: Codable {
    let photo: String
    let hash: String
    let viewfinder: [FaceResult]
    let postshutter: [FaceResult]
}

struct ManifestEntry: Codable {
    let testCase: Int?
    let photo: String
    let sidecarPath: String
    let viewfinderImagePath: String
    let postshutterImagePath: String
}

struct Manifest: Codable {
    let timestamp: String
    let rosterNames: [String]?
    let entries: [ManifestEntry]
}
