#if DEBUG
import SwiftUI
import CoreGraphics
import RecognitionKit

/// DEV-ONLY rig for the "WHO IS THIS?" teach flow on the LIVE review surface (Carl item 52, PROTOCOL §4.7) —
/// the permanent sim-visible seed for the dialog the camera-less simulator can otherwise never reach.
///
/// WHY THIS EXISTS. Item 52's teach flow lives on `LightTableInspectEditor`: a tap on an OBSCURED detected
/// face opens the "Who is this?" roster picker, picking a name teaches the member's profile against the
/// in-memory decrypted original AND un-blurs the face, "Show anyway" reveals without teaching. The gate that
/// opens the dialog (`tapDetected` -> `whoIsThisFaceId`) requires THREE things at once: the tapped face is
/// `isHidden`, the editor is `editable` (the original decrypted), AND `session.rosterMembers()` is non-empty.
/// The prior `LoupeShapeReproHarness` builds `LightTableSession(store:)` with NO correction collaborator and
/// NO roster, so `rosterMembers()` is empty — an obscured-face tap there falls straight through to the plain
/// reveal toggle and the dialog NEVER opens. So item 52 could not be verified by real synthesized taps. This
/// rig mounts the SAME live `LightTableInspectEditor` with all three preconditions satisfied, so the dialog,
/// the member buttons, and the un-blur are frame-grabbable and real-tappable on the camera-less sim.
///
/// HOW IT MIRRORS PRODUCTION. It builds a real throwaway `EncryptedPocketStore` (temp dir, real crypto, real
/// codec — the device persist path) and seeds ONE undecided frame via `putUndecided`, carrying a DETECTED,
/// `isHidden` face at a known rect over a `DeviceShapedImage` portrait. It constructs the LIVE
/// `LightTableSession(store:correction:rosterMembers:)` with a 2+ named roster and a DEBUG `FaceCorrecting`
/// collaborator (`WhoIsThisRigCorrector`) that returns a SCRIPTED outcome — exactly the seam
/// `LightTableSession.identify` drives, so the editor's un-blur + honest-note paths run end to end without a
/// model that won't load on the sim. The editor decrypts the seeded original on appear (so `identify` has an
/// in-memory frame), and `editable` is true. No production code path touches it: gated behind the
/// `-WhoIsThisRig` launch argument and `#if DEBUG`, with its own isolated store.
///
/// CAMERA-LESS GATING. `LightTableSession`/`LightTableInspectEditor` need no camera, so no `SimRig` force is
/// required for them. But `-WhoIsThisRig` is added to `SimRig.launchArguments` so that any incidental
/// `CameraSession` construction at the app root (or a future push that arms the camera) takes the same
/// hardware-free path the other rigs rely on — belt-and-braces, matching the `-CompassCardRig` precedent.
///
/// Launch args:
///   `-WhoIsThisRig`        show this rig instead of the camera; the scripted teach is the HAPPY path
///                          (`.taught` -> the face un-blurs, no honest note).
///   `-WhoIsThisRigRefuse`  script the proximity-guard refusal (`.faceNotConfirmed`) instead, so a rig can
///                          assert the honest "Couldn't read that face" note AND that the face STAYS blurred.
struct WhoIsThisRig: View {
    @StateObject private var model = WhoIsThisRigModel()

    /// Whether the rig is requested (read at the app root so the production scene is otherwise untouched).
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-WhoIsThisRig")
    }

    var body: some View {
        Group {
            if let session = model.session, let frame = model.frame {
                GeometryReader { geo in
                    ZStack {
                        Color.black.ignoresSafeArea()
                        LightTableInspectEditor(
                            session: session,
                            initialFrame: frame,
                            frameNumberFor: { _ in "01" },
                            positionLabelFor: { _ in "1 / 1" },
                            liveFrame: nil,
                            safeArea: geo.safeAreaInsets,
                            onClose: {}
                        )
                    }
                }
            } else {
                Color.black.ignoresSafeArea()
                    .overlay(Text("seeding…").foregroundStyle(.white))
            }
        }
        .task { model.seed() }
    }
}

/// Seeds the rig's pocket + session through the real store. Holds the store strongly so its temp dir survives
/// the rig's lifetime; everything is thrown away when the process exits.
@MainActor
private final class WhoIsThisRigModel: ObservableObject {
    @Published var session: LightTableSession?
    @Published var frame: LightTableFrame?
    private var store: EncryptedPocketStore?

    /// The two named roster members the picker offers. Stable UUIDs so the dialog's per-member
    /// accessibilityIdentifier (`who-is-this-member-<uuid>`) is deterministic across launches and a rig can
    /// target the first one. Two members proves the picker lists a real choice (not a single forced name).
    static let memberA = (id: UUID(uuidString: "A0000000-0000-0000-0000-000000000001")!, name: "Ada")
    static let memberB = (id: UUID(uuidString: "B0000000-0000-0000-0000-000000000002")!, name: "Bea")

    func seed() {
        guard session == nil else { return }
        do {
            // A throwaway store in a temp dir: real crypto, real codec — the DEVICE persist path.
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("who-is-this-rig-\(UUID().uuidString)", isDirectory: true)
            let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
            self.store = store

            // DEVICE-SHAPED ORIGINAL. The exact tall-portrait pixel shape the camera persists, so the editor
            // decrypts and re-obscures a real device-shaped frame (and `identify` has an in-memory frame to crop).
            let original = DeviceShapedImage.portrait()

            // A DETECTED, OBSCURED face centred on the bright "subject" (image-pixel coords, top-left origin).
            // `isHidden: true` + `source: "detected"` is exactly the precondition `tapDetected` gates the
            // dialog on; the centred rect lands on the subject so a rig taps a clearly-blurred region. The
            // render seeded here is the obscured one — for the rig it is the same image (the visible-vs-blurred
            // distinction is not what this rig verifies; the teach dialog + un-blur is).
            let faceRect = Self.centredFaceRect(in: original)
            let faces = [FaceRecord(rect: faceRect, isMatch: false, isHidden: true,
                                    source: "detected", shape: "rect")]
            let id = try store.putUndecided(original: original, render: original, faces: faces)

            // The DEBUG correction collaborator: scripted outcome, no Vision/CoreML model (which won't load on
            // the sim). `-WhoIsThisRigRefuse` scripts the proximity-guard refusal so the honest-note path is
            // also exercisable; otherwise the happy `.taught` path.
            let outcome: CorrectionService.TeachOutcome =
                ProcessInfo.processInfo.arguments.contains("-WhoIsThisRigRefuse") ? .faceNotConfirmed : .taught
            let correction = WhoIsThisRigCorrector(scripted: outcome)

            // The LIVE session, wired EXACTLY as `ViewfinderModel` wires it: the same correction collaborator
            // + a live roster snapshot. A non-empty roster is what makes `rosterMembers()` non-empty and so the
            // dialog reachable.
            let s = LightTableSession(store: store,
                                      correction: correction,
                                      rosterMembers: { [Self.memberA, Self.memberB] })
            try s.load()
            s.currentIndex = 0
            self.session = s
            self.frame = s.negativeFrames.first(where: { $0.id == id }) ?? s.negativeFrames.first
        } catch {
            print("[WhoIsThisRig] seed failed: \(error)")
        }
    }

    /// A centred face rect inside the device-shaped portrait, ~30% of the width, on the bright centre subject —
    /// large enough that a rig's coordinate tap lands inside the obscured region at any reasonable loupe scale.
    private static func centredFaceRect(in image: CGImage) -> CGRect {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let side = w * 0.3
        return CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)
    }
}

/// A DEBUG `FaceCorrecting` that returns a SCRIPTED `TeachOutcome` — no Vision/CoreML, no roster write. It
/// stands in for the real `CorrectionService` so the LIVE `LightTableSession.identify` -> editor un-blur /
/// honest-note paths run end to end on the camera-less sim, where the real correction pipeline's model would
/// not load. It teaches NOTHING and writes NOTHING; it only reports the outcome the rig asked for, which is
/// exactly the seam `identify` consumes (`correction.teach(...) -> TeachOutcome`).
private struct WhoIsThisRigCorrector: FaceCorrecting {
    let scripted: CorrectionService.TeachOutcome
    func teach(personID: UUID, faceRect: CGRect, in original: CGImage) -> CorrectionService.TeachOutcome {
        scripted
    }
}
#endif
