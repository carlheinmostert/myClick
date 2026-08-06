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
/// Gated behind `-TeleportSimDemo`. `-TeleportSimFail` makes the My Photos save FAIL so the restore-on-failure
/// path can be verified (the photo must STAY). INERT on a normal launch and on device.
struct TeleportSimRig: View {
    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains("-TeleportSimDemo") }
    private static var failMode: Bool { ProcessInfo.processInfo.arguments.contains("-TeleportSimFail") }

    /// A tiny reference box the model's `onPublishOutcome` closure writes to (captured in `init` before `self`).
    final class Outcome: ObservableObject {
        @Published var consuming = false   // flick → outcome: the photo is hidden
        @Published var consumed = false    // success → the photo left the table (stays gone)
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
                // consume/restore: success → photo removed; failure → photo restored.
                box.consuming = false
                box.consumed = success
            },
            // Isolated defaults suite so this dev rig never reads or writes the real user's armed intent (K28).
            armedStore: ArmedClicksStore(
                defaults: UserDefaults(suiteName: "teleportSimRig.armed") ?? .standard)))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(white: 0.04).ignoresSafeArea()

                let photoW: CGFloat = 240, photoH: CGFloat = 333
                let photoRect = CGRect(x: (geo.size.width - photoW) / 2, y: 90, width: photoW, height: photoH)
                // The seeded "strip photo". OPTIMISTIC REMOVAL (build 902): it is REMOVED from the view the
                // instant we flick (`consuming`), exactly like the real strip negative leaving the strip; it
                // stays gone on success, and RETURNS on failure (`consuming` cleared, `consumed` false). The
                // drain reads the FROZEN rect we snapshot at flick, so it survives the removal.
                if !outcome.consuming && !outcome.consumed {
                    Image(decorative: thumb, scale: 1, orientation: .up)
                        .resizable().scaledToFill()
                        .frame(width: photoW, height: photoH)
                        .clipped()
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
                    Text(outcome.consumed ? "PHOTO: GONE (consumed)"
                                          : outcome.consuming ? "PHOTO: in-flight (hidden)"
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
                    // The rig docks the rack at the bottom and hands it a representative Streams-band CEILING
                    // (~33% of the glass, what `PublishBandRackMount` measures on a real Light Table). The rack
                    // then fits itself to its content below that, exactly as it does in the real surface — so the
                    // rig keeps exercising the shipped thing rather than a fixed slab.
                    //
                    // (The comment here used to say the 33% made the rack "split into header + two halves". That
                    // was already stale before this change: the rack is handle + header + note + lanes + chips —
                    // see `StreamsPanelHeight` — and there were never two halves.)
                    PublishBandRack(model: model, frame: frame,
                                    bandCeiling: geo.size.height * 0.33,
                                    thumbnail: { _ in thumb })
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
                outcome.consuming = true             // OPTIMISTIC: the photo leaves the view immediately
                _ = model.flickPublish(frame, photoRect: lastRect)   // freeze the rect so the drain survives
            }
        }
    }
}
#endif
