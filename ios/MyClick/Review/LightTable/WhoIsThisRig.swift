#if DEBUG
import SwiftUI
import CoreGraphics
import RecognitionKit

/// DEV-ONLY rig for the LIVE-SURFACE "WHO IS THIS?" TEACH FLOW (Carl item 52, PROTOCOL §4.7) — the permanent
/// sim-visible seed for the teach correction the camera-less simulator can otherwise never reach. The live teach
/// flow lives in `LightTableInspectEditor` (the loupe), which production only ever enters from a real captured
/// frame; on the camera-less sim that path is unreachable, so this rig stands the REAL loupe up directly from
/// seeded pocket data with a blurred detected face under the aperture centre and a two-member roster, so the
/// confirmationDialog, the un-blur, the "Show anyway" reveal, and the gesture survival can all be REAL-TAPPED and
/// frame-grabbed on the sim.
///
/// It seeds through the REAL `EncryptedPocketStore` (a throwaway temp dir, real crypto, real PNG/JPEG codec — the
/// device persist path) with a DEVICE-SHAPED original (`DeviceShapedImage.portrait()`), so what the loupe decrypts
/// and re-obscures is exactly what the device would. The `LightTableSession` is wired with a DETERMINISTIC fake
/// `FaceCorrecting` (no Vision/CoreML — the sim has neither a camera nor a reliable model load, and the teach
/// MACHINERY, not the embedder, is what this rig verifies) plus a two-member `rosterMembers` provider, so the
/// editor's `tapDetected` opens the "Who is this?" picker exactly as production does.
///
/// THE BLURRED FACE IS CENTRED ON PURPOSE. The seeded detected face's image-pixel rect covers the picture centre,
/// so a real synthesized tap at the aperture centre (zoom 1, pan 0, anchor centre) un-projects to an image point
/// INSIDE the rect (`LoupeProjection` -> `PhotoTapRouter.route` -> `.toggleDetected`) and routes to the teach
/// dialog deterministically — no guessing where the face is on screen.
///
/// THE TEACH READOUT. The rig's fake correction records every `teach` call into a shared, observable
/// `TeachLog`; a small overlay surfaces the count + the last identified person under the
/// `whoisthis-rig-teach-readout` accessibility id, so a rig run can assert "a name was picked -> a teach was logged"
/// (test b) and "Show anyway -> NO teach was logged" (test c) by reading that one element. The readout is rig-only
/// chrome — it never touches the production editor.
///
/// No production code path touches it: the whole file is `#if DEBUG`, it is gated behind the `-WhoIsThisRig` launch
/// argument, and it mints its own isolated store.
///
/// Launch args:
///   `-WhoIsThisRig`  show this rig instead of the camera; mount the real loupe over a seeded blurred detected
///                    face with a two-member roster + a deterministic teach collaborator.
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
                        // The teach readout, pinned bottom-leading off the chrome corners (the loupe's exit disc is
                        // top-trailing; the reset control top-leading). It OBSERVES the shared `TeachLog` directly
                        // (its own `@ObservedObject`), so a teach recorded deep in the editor's identify path
                        // re-renders the readout — a nested ObservableObject does NOT propagate through the parent
                        // model automatically. A rig asserts the teach count + last name under one accessibility id.
                        // Rig-only chrome.
                        VStack {
                            Spacer()
                            HStack {
                                TeachReadout(teachLog: model.teachLog)
                                Spacer()
                            }
                        }
                        .allowsHitTesting(false)   // never intercept the loupe's taps/gestures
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

/// The one-line teach readout — "teaches N · last <name>" — under a stable accessibility id, so a rig reads the
/// teach count and the last identified person without scraping the whole tree. It is its OWN view holding the
/// `TeachLog` as an `@ObservedObject` so a teach recorded inside the editor's identify path re-renders it live (a
/// nested ObservableObject does not propagate through the parent rig model's `@StateObject`). Rig-only chrome.
private struct TeachReadout: View {
    @ObservedObject var teachLog: TeachLog
    var body: some View {
        Text(teachLog.summary)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.black.opacity(0.6), in: Capsule())
            .padding(.leading, 12).padding(.bottom, 28)
            .accessibilityIdentifier("whoisthis-rig-teach-readout")
    }
}

/// A shared, observable record of the rig's teach calls. The fake `FaceCorrecting` writes to it; the readout reads
/// it. `count` is the number of teaches that ran (a name was picked); `lastPersonName` is the most recent
/// identified member. "Show anyway" never calls `teach`, so it never moves these — exactly the test-c distinction.
@MainActor
final class TeachLog: ObservableObject {
    @Published private(set) var count = 0
    @Published private(set) var lastPersonName = "-"

    /// One-line summary for the readout + the rig's single-element assertion.
    var summary: String { "teaches \(count) · last \(lastPersonName)" }

    func record(name: String) {
        count += 1
        lastPersonName = name.isEmpty ? "?" : name
    }
}

/// The rig's deterministic teach collaborator (item 52). It NEVER drives Vision/CoreML — the sim has no reliable
/// model load, and the teach MACHINERY (dialog -> identify -> un-blur -> persist), not the embedder, is what this
/// rig proves. Every `teach` records the call into the shared `TeachLog` (so the readout + the rig can see it) and
/// returns `.taught`, which `LightTableSession.identify` maps to `.taughtAndUnblurred` — the editor then un-blurs
/// the face with no error note. A real `CorrectionService` does the actual embedding off-rig.
private struct RigFaceCorrection: FaceCorrecting {
    let teachLog: TeachLog
    /// id -> name, so the recorded teach carries the picked member's name (matching `LightTableSession.identify`'s
    /// own name lookup) without the fake needing the roster wired twice.
    let names: [UUID: String]

    func teach(personID: UUID, faceRect: CGRect, in original: CGImage) -> CorrectionService.TeachOutcome {
        let name = names[personID] ?? ""
        // Record on the main actor (the readout + log are @MainActor). `teach` is called synchronously from the
        // editor's main-thread `identify`, so this hop lands on the same actor without reordering the outcome.
        Task { @MainActor in teachLog.record(name: name) }
        return .taught
    }
}

/// Seeds the rig's pocket through the real store and wires the session's teach collaborator. Holds the store
/// strongly so its temp dir survives the rig's lifetime; everything is thrown away when the process exits.
@MainActor
private final class WhoIsThisRigModel: ObservableObject {
    @Published var session: LightTableSession?
    @Published var frame: LightTableFrame?
    /// The shared teach record the readout reads and the fake correction writes. Held here so it outlives a single
    /// `body` evaluation and the published mutations drive the readout.
    let teachLog = TeachLog()
    private var store: EncryptedPocketStore?

    /// The two seeded roster members the "Who is this?" picker offers (only EXISTING people — the never-mint
    /// guarantee, §4.7). Two so the dialog is unmistakably a roster picker (not a single-name shortcut) and a rig
    /// can tap a specific name.
    private static let members: [(id: UUID, name: String)] = [
        (id: UUID(), name: "Ava"),
        (id: UUID(), name: "Mia"),
    ]

    func seed() {
        guard session == nil else { return }
        do {
            // A throwaway store in a temp dir — real crypto, real codec, the DEVICE persist path.
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("whoisthis-rig-\(UUID().uuidString)", isDirectory: true)
            let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
            self.store = store

            // DEVICE-SHAPED ORIGINAL (3024 x 4032 portrait), exactly what the camera persists.
            let original = DeviceShapedImage.portrait()
            let w = CGFloat(original.width), h = CGFloat(original.height)

            // ONE blurred DETECTED face, CENTRED so an aperture-centre tap lands inside it (see the type doc). It
            // is `isHidden = true` (obscured) and unmatched — a wrongly-obscured stranger, the exact case the
            // "Who is this?" correction exists for. ~46% of the shorter side, centred, so a centre tap is well
            // inside even with detector-box jitter.
            let side = min(w, h) * 0.46
            let faceRect = CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)
            let faces = [FaceRecord(rect: faceRect, isMatch: true, isHidden: true,   // TEMPSIM AI4 verify
                                    source: "detected", shape: "rect",
                                    name: "Mary Anne", similarity: 0.46)]            // TEMPSIM AI4 verify

            // The persisted render is the original re-obscured against the hidden face — the device persist path
            // (a hidden detected face contributes to the obscured render).
            let obscurer: ImageObscuring = SegmentationObscurer()
            let render = obscurer.obscure(original, blurring: [faceRect]) ?? original
            let id = try store.putUndecided(original: original, render: render, faces: faces)

            // The session, wired with the deterministic teach collaborator + the two-member roster provider, so the
            // loupe's `tapDetected` opens the "Who is this?" picker and a pick teaches-and-unblurs.
            let names = Dictionary(uniqueKeysWithValues: Self.members.map { ($0.id, $0.name) })
            let correction = RigFaceCorrection(teachLog: teachLog, names: names)
            let s = LightTableSession(store: store,
                                      correction: correction,
                                      rosterMembers: { Self.members })
            try s.load()
            s.currentIndex = 0
            self.session = s
            self.frame = s.negativeFrames.first(where: { $0.id == id }) ?? s.negativeFrames.first
        } catch {
            print("[WhoIsThisRig] seed failed: \(error)")
        }
    }
}
#endif
