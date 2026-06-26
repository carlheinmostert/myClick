#if DEBUG
import SwiftUI
import CoreGraphics

/// DEV-ONLY rig (build 901) for the publish TELEPORT animation — the only way to SEE the time-based teleport on
/// a camera-less Simulator, where the flick gesture can't be driven. It stands up the REAL `PublishBandRack`
/// (which reports each lane's middle via `TeleportGeometryKey`) + the REAL root `TeleportRootOverlay`, in the
/// same `LightTableView.teleportSpace`, over a seeded "strip photo" rect (which reports `stripPhotoRect`), and
/// AUTO-FIRES `flickPublish` shortly after appear — bypassing the gesture. So the drain, the converging
/// channel, the bottom-up reconstitution, the `!teleporting` in-lane skip, the handoff, AND the build-901
/// consume-on-success / restore-on-failure (the REAL `onPublishOutcome` resolve path) all run on production code.
///
/// Build 906: the rig mirrors the new HELD-OPEN-SLOT choreography. On flick the seeded photo is HIDDEN (opacity
/// 0, its slot held in place) and the draining clone stands in over a transparent background; the slot only
/// CLOSES on the REAL `onTeleportEnd` (drain finished) — success → photo gone (heal), failure → photo reappears.
/// So the rig verifies both the drain-renders-at-rect-transparent AND the heal-tied-to-drain-completion timing.
///
/// Gated behind `-TeleportSimDemo`. `-TeleportSimFail` makes the My Photos save FAIL so the restore-on-failure
/// path can be verified (the photo must STAY). INERT on a normal launch and on device.
struct TeleportSimRig: View {
    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains("-TeleportSimDemo") }
    private static var failMode: Bool { ProcessInfo.processInfo.arguments.contains("-TeleportSimFail") }

    /// A tiny reference box the model's callbacks write to (captured in `init` before `self`).
    final class Outcome: ObservableObject {
        // Build 906: the seeded photo's SLOT is held OPEN through the whole drain. While `teleporting`, the real
        // seeded photo is HIDDEN and the overlay's draining clone stands in (in place, transparent). The slot
        // only closes at `onTeleportEnd` (the drain finished): success → photo gone (heal); failure → photo
        // reappears. This mirrors the real strip: heal tied to drain-completion, not to flick or upload.
        @Published var teleporting = false   // flick → the real photo is hidden under the draining clone
        @Published var drained = false       // drain finished → the slot may close
        @Published var consumed = false      // success → the photo left the table (stays gone)
        var pendingSuccess: Bool?            // delivery outcome that resolved before the drain finished
    }

    @StateObject private var model: LightTablePublishModel
    @StateObject private var outcome = Outcome()
    private let clickID: UUID
    private let thumb: CGImage
    private let frame: LightTableFrame
    @State private var fired = false
    @State private var lastRect: CGRect?   // the latest captured strip-photo rect (frozen onto the teleport)

    // STABLE ids (build 902 fix): the SwiftUI View struct re-inits frequently, so `let x = UUID()` would mint a
    // NEW id every init — the armed set (keyed by the FIRST struct's id) would then never match the CURRENT
    // struct's id and a Click lane would read as un-armed. Fixed constants keep clickID + frame id stable across
    // re-inits so multi-arm is real. (The real LightTableView uses stable session frames — this is rig-only.)
    private static let fixedClickID = UUID(uuidString: "0000C71C-0000-0000-0000-0000000000C1")!
    private static let fixedFrameID = UUID(uuidString: "0000F4A3-0000-0000-0000-0000000000F1")!

    init() {
        let cid = Self.fixedClickID
        let t = DeviceShapedImage.portrait()
        let fail = Self.failMode
        let box = Outcome()
        self.clickID = cid
        self.thumb = t
        self.frame = LightTableFrame(id: Self.fixedFrameID, thumbnail: t, contributingClickIDs: [cid])
        _outcome = StateObject(wrappedValue: box)
        _model = StateObject(wrappedValue: LightTablePublishModel(
            relay: MockStreamRelayApiClient(),
            clickName: { _ in "MostertVille" },
            saveToMyPhotos: { _ in
                try? await Task.sleep(nanoseconds: 300_000_000)
                return !fail   // -TeleportSimFail → the save fails → restore path
            },
            onPublishOutcome: { _, success in
                // The REAL production resolve path fired (all armed destinations resolved). Mirror the host's
                // consume/restore: success → photo removed; failure → photo restored. Gated by `drained` below so
                // it can never close the slot before the drain finishes (the build-906 invariant).
                if box.drained { box.consumed = success; box.teleporting = false }
                else { box.pendingSuccess = success }
            },
            onTeleportEnd: { _ in
                // Build 906: the DRAIN finished. The slot may now close. If delivery already resolved, apply it;
                // otherwise the seeded photo reappears (slot held until the outcome lands — restore-on-failure).
                box.drained = true
                if let s = box.pendingSuccess { box.consumed = s; box.teleporting = false; box.pendingSuccess = nil }
                else { box.teleporting = false }   // outcome pending → un-hide (the slot reopens to the photo)
            }))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(white: 0.04).ignoresSafeArea()

                let photoW: CGFloat = 240, photoH: CGFloat = 333
                let photoRect = CGRect(x: (geo.size.width - photoW) / 2, y: 90, width: photoW, height: photoH)
                // The seeded "strip photo" + its held-open SLOT. Build 906: the SLOT stays in place through the
                // whole drain (it is only REMOVED when `consumed` lands at drain-end). While `teleporting`, the
                // real photo is HIDDEN (opacity 0) — exactly the real plate's hide gate — and the overlay's
                // draining clone stands in at the same rect over a transparent background. On success it stays
                // gone (heal); on failure `teleporting` clears and the photo reappears in its still-open slot.
                if !outcome.consumed {
                    Image(decorative: thumb, scale: 1, orientation: .up)
                        .resizable().scaledToFill()
                        .frame(width: photoW, height: photoH)
                        .clipped()
                        .opacity(outcome.teleporting ? 0 : 1)   // hidden under the draining clone; reappears on failure
                        .position(x: photoRect.midX, y: photoRect.midY)
                        .background {
                            GeometryReader { g in
                                let f = g.frame(in: .named(LightTableView.teleportSpace))
                                Color.clear
                                    .onAppear { lastRect = f }
                                    .onChange(of: f) { _, nf in lastRect = nf }
                                    .preference(key: TeleportGeometryKey.self,
                                                value: TeleportGeometry(stripPhotoRect: f))
                            }
                            .frame(width: photoW, height: photoH)
                            .position(x: photoRect.midX, y: photoRect.midY)
                        }
                }

                // Screenshot status readout.
                VStack {
                    Text(outcome.consumed ? "PHOTO: GONE (slot healed)"
                                          : outcome.teleporting ? "PHOTO: draining (slot held open)"
                                          : "PHOTO: on table")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(8).background(.black.opacity(0.6))
                        .accessibilityIdentifier("teleport-sim-status")
                    Spacer()
                }
                .padding(.top, 8)

                VStack {
                    Spacer()
                    PublishBandRack(model: model, frame: frame, thumbnail: { _ in thumb })
                }
            }
            .overlayPreferenceValue(TeleportGeometryKey.self) { geometry in
                if let teleport = model.teleport {
                    TeleportRootOverlay(teleport: teleport, geometry: geometry, thumbnail: { _ in thumb })
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: LightTableView.teleportSpace)
        }
        .onAppear {
            guard !fired else { return }
            fired = true
            model.setCurrentFrame(frame)
            model.toggleArm(clickID, for: frame)
            model.toggleArm(model.myPhotosID, for: frame)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                outcome.teleporting = true           // HIDE the real photo; the draining clone stands in (slot held open)
                _ = model.flickPublish(frame, photoRect: lastRect)   // freeze the rect so the drain anchors to the slot
            }
        }
    }
}
#endif
