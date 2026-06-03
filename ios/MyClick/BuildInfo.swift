import Foundation

enum BuildInfo {
    /// Bumped on every device deploy so the running build is confirmable on-screen.
    static let number = 56
    static var label: String { "build \(number)" }
}
