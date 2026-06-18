import SwiftUI
import CoreGraphics
import UIKit
import RecognitionKit

/// The six guided enrolment poses, in capture order.
enum EnrolmentPose: Int, CaseIterable, Identifiable {
    case straight, left, right, up, down, smile
    var id: Int { rawValue }

    var instruction: String {
        switch self {
        case .straight: return "Look straight at the camera"
        case .left:     return "Slowly turn your head LEFT"
        case .right:    return "Slowly turn your head RIGHT"
        case .up:       return "Tip your head UP"
        case .down:     return "Tip your head DOWN"
        case .smile:    return "Look straight and smile"
        }
    }

    var iconName: String {
        switch self {
        case .straight: return "face.smiling"
        case .left:     return "arrow.left"
        case .right:    return "arrow.right"
        case .up:       return "arrow.up"
        case .down:     return "arrow.down"
        case .smile:    return "face.smiling.inverse"
        }
    }
}

/// Guided enrolment: prompts one pose at a time, auto-captures a template when the head pose
/// matches and is held briefly, buzzes, and advances. Captures one embedding per pose so a
/// single pose can be redone. Not @MainActor; @Published mutations are dispatched to main.
final class EnrolmentModel: NSObject, ObservableObject {
    @Published var name: String = ""
    @Published var previewImage: CGImage?
    @Published private(set) var currentPose: EnrolmentPose = .straight
    @Published private(set) var captured: Set<EnrolmentPose> = []
    @Published private(set) var cameraIsFront: Bool = true

    let camera: CameraSession
    private let pipeline: RecognitionPipeline
    private let haptic = UINotificationFeedbackGenerator()

    // Canonical state guarded by `lock` (touched from the camera background queue + UI).
    private let lock = NSLock()
    private var templates: [EnrolmentPose: Embedding] = [:]
    private var workingPose: EnrolmentPose = .straight
    private var holdCount = 0
    private let holdFramesRequired = 4   // debounce: ignore blurry mid-movement frames

    init(pipeline: RecognitionPipeline) {
        self.pipeline = pipeline
        self.camera = CameraSession(position: .front)   // selfie by default; flip for others
        super.init()
        camera.delegate = self
        self.name = Self.defaultName()
    }

    /// A unique-ish default label so a just-created, un-renamed person is still distinguishable.
    /// The roster keys on a UUID, not the name, so this is for clarity, not key uniqueness.
    static func defaultName() -> String {
        "Member " + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(4).uppercased()
    }

    /// Clear all captured poses and start a fresh person with a new default name. Camera keeps running.
    func reset() {
        // Lock guards the shared state; @Published updates are intentionally outside the lock
        // so they happen on the main thread without holding the camera-queue lock.
        do {
            lock.lock()
            defer { lock.unlock() }
            templates.removeAll()
            workingPose = .straight
            holdCount = 0
        }
        captured = []
        currentPose = .straight
        name = Self.defaultName()
    }

    static let allPoses = EnrolmentPose.allCases

    static func isComplete(capturedCount: Int) -> Bool { capturedCount >= allPoses.count }

    /// Whether the live head pose satisfies a target pose. The front camera is mirrored, which
    /// flips apparent left/right, so we negate yaw for the front camera. Signs/thresholds are
    /// tuned on device (flip a single comparison if "left" triggers on a right turn, etc.).
    static func matches(_ pose: EnrolmentPose, yaw: Double, pitch: Double, cameraIsFront: Bool,
                        center: Double = 0.12, turn: Double = 0.22, nod: Double = 0.16,
                        smileCenter: Double = 0.30) -> Bool {
        // Tuned on device: front (mirrored) and rear cameras are mirror-opposite in yaw, and
        // the reported pitch reads inverted, so negate it for both.
        let y = cameraIsFront ? yaw : -yaw
        let p = -pitch
        switch pose {
        case .straight: return abs(y) < center && abs(p) < center
        case .smile:    return abs(y) < smileCenter && abs(p) < smileCenter   // lenient: smile shifts pose; not verified
        case .left:  return y < -turn
        case .right: return y >  turn
        case .up:    return p >  nod
        case .down:  return p < -nod
        }
    }

    func start() { haptic.prepare(); camera.configure(); camera.start() }
    func stop() { camera.stop() }

    func flipCamera() {
        camera.switchCamera()
        // camera.position updates on the camera queue; mirror it for the UI/label.
        DispatchQueue.main.async { self.cameraIsFront = (self.camera.position == .front) }
    }

    /// Re-capture a single pose: clear it and make it the current target.
    func redo(_ pose: EnrolmentPose) {
        lock.lock()
        templates[pose] = nil
        workingPose = pose
        holdCount = 0
        let capturedNow = Set(templates.keys)
        lock.unlock()
        captured = capturedNow
        currentPose = pose
    }

    func finishedPerson() -> EnrolledPerson? {
        lock.lock(); let t = templates; lock.unlock()
        guard Self.isComplete(capturedCount: t.count), !name.isEmpty else { return nil }
        let ordered = Self.allPoses.compactMap { t[$0] }
        return EnrolledPerson(name: name, templates: ordered)
    }

    /// Called per live frame on the camera background queue.
    private func offer(frame: CGImage, cameraIsFront: Bool) {
        DispatchQueue.main.async { self.previewImage = frame }

        lock.lock(); let target = workingPose; let done = templates.count >= Self.allPoses.count; lock.unlock()
        guard !done else { return }

        guard let faces = try? pipeline.detectFaces(in: frame),
              faces.count == 1,
              let yaw = faces[0].yaw, let pitch = faces[0].pitch else {
            lock.lock(); holdCount = 0; lock.unlock()   // no single clear face -> reset hold
            return
        }

        guard Self.matches(target, yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront) else {
            lock.lock(); holdCount = 0; lock.unlock()
            return
        }

        lock.lock(); holdCount += 1; let ready = holdCount >= holdFramesRequired; lock.unlock()
        guard ready,
              let crop = frame.cropping(to: faces[0].rect),
              let embedding = try? pipeline.embed(face: crop) else { return }

        let capturedNow: Set<EnrolmentPose>
        let nextPose: EnrolmentPose
        do {
            lock.lock()
            defer { lock.unlock() }
            templates[target] = embedding
            holdCount = 0
            workingPose = Self.allPoses.first { templates[$0] == nil } ?? target
            capturedNow = Set(templates.keys)
            nextPose = workingPose
        }

        DispatchQueue.main.async {
            self.captured = capturedNow
            self.currentPose = nextPose
            self.haptic.notificationOccurred(.success)   // buzz: this pose was captured
        }
    }
}

extension EnrolmentModel: CameraSessionDelegate {
    func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        // s.position is updated on this same camera queue, so reading it here is consistent.
        offer(frame: frame, cameraIsFront: s.position == .front)
    }
}
