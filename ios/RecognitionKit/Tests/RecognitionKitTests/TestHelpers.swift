import XCTest
import CoreImage
import CoreGraphics

/// A single shared `CIContext` for fixture decoding. `CIContext` is expensive to
/// construct and documented as thread-safe to share, so building a fresh one per
/// `loadFixture` call was pure waste (and another simultaneous-render contributor
/// under CI contention, Refs #280). One shared instance for the whole suite.
private let sharedFixtureCIContext = CIContext()

/// Loads a fixture by base name across HEIC/JPEG/PNG, applies EXIF orientation
/// (camera HEICs are often rotated), and SKIPS the test if the file is absent.
///
/// Shared across the RecognitionKit test suite (Refs #187) — this used to be a
/// verbatim copy in each test file. Lift the call to a top-level `try` in the
/// test body so a missing fixture's `XCTSkip` propagates as a SKIP instead of
/// being caught (and recorded as a failure) by an enclosing throwing assertion.
func loadFixture(_ base: String) throws -> CGImage {
    let exts = ["jpg", "jpeg", "JPG", "JPEG", "heic", "HEIC", "png", "PNG"]
    var url: URL?
    for e in exts {
        if let u = Bundle.module.url(forResource: base, withExtension: e) { url = u; break }
    }
    guard let found = url else {
        throw XCTSkip("fixture \(base) not present; drop local face images to run this test")
    }
    let ci = try XCTUnwrap(CIImage(contentsOf: found, options: [.applyOrientationProperty: true]))
    return try XCTUnwrap(sharedFixtureCIContext.createCGImage(ci, from: ci.extent))
}
