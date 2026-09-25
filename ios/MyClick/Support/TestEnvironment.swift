/// Centralised test-environment detection. Replaces seven scattered
/// `NSClassFromString("XCTestCase") != nil` checks across Camera, Enrolment,
/// and Viewfinder — one definition, one place to change.
enum TestEnvironment {
    /// True when the process was launched by XCTest (hosted unit / UI tests).
    /// Checked at camera-session startup to skip hardware paths that crash the
    /// test runner (`AVCaptureSession`, `AVAudioPlayer`, etc.).
    static let isRunningUnderXCTest: Bool = NSClassFromString("XCTestCase") != nil
}
