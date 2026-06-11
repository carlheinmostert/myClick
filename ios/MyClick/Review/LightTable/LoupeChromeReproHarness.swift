#if DEBUG
import SwiftUI
import CoreGraphics

/// DEV-ONLY rig that reproduces the LOUPE CHROME + DELETE-HANDLE bugs (issue #153 items 12 + 14) the way the
/// PRODUCTION HOST mounts the loupe — the divergence the wave-5 `LoupeShapeReproHarness` masked.
///
/// WHY THIS EXISTS, AND WHY IT DIFFERS FROM THE SHAPE RIG. `LoupeShapeReproHarness` mounts the editor inside a
/// `Color.black.ignoresSafeArea()` GeometryReader and passes THAT reader's `safeAreaInsets`. A GeometryReader
/// whose content ignores the safe area reports the REAL device insets — so the shape rig always saw correct
/// insets and the chrome looked fine, masking the device bug. The PRODUCTION host (`ViewfinderView`) mounts
/// `LightTableView` as a `.overlay` that RESPECTS the safe area (no `.ignoresSafeArea` on the overlay), and the
/// table's own top-level GeometryReader — the one whose `safeAreaInsets` is threaded into the loupe as
/// `safeArea` — sits INSIDE that safe-area-respecting overlay. On a real device that reader reports
/// `safeAreaInsets == .zero`, so the loupe's chrome (`.padding(.top, safeArea.top + margin)`) collapses to the
/// very top of the glass, UNDER the Dynamic Island — the exit xmark and the frame chip vanish (item 12). The
/// handles are mis-placed by the same collapse (item 14).
///
/// This rig replicates THAT mount exactly: a safe-area-respecting `.overlay` wrapping the editor, threaded with
/// the wrapper's own `geo.safeAreaInsets`. It also paints a measurement HUD of the threaded `safeArea.top` so a
/// screenshot states the value in one read, and seeds a MANUAL face so a real tap selects it and the
/// move/resize/delete handle row renders — the real touch path for the delete-crash repro (no direct
/// `deleteSelected()` call; the wave-5 rig's blind spot).
///
/// Launch arg: `-LoupeChromeRepro`.
struct LoupeChromeReproHarness: View {
    @StateObject private var model = ChromeReproModel()

    var body: some View {
        ZStack {
            // A neutral under-surface so the rig is obviously "the camera replaced", like the shape rig.
            Color(white: 0.12).ignoresSafeArea()

            Text("loupe chrome repro")
                .foregroundStyle(.white.opacity(0.4))
        }
        // THE PRODUCTION MOUNT, FAITHFULLY. `ViewfinderView` presents `LightTableView` as a `.overlay` with NO
        // `.ignoresSafeArea` (so the surface respects the safe area). We reproduce that wrapper here and put the
        // editor + its own measuring GeometryReader inside it, threading THAT reader's insets — exactly the host
        // chain (`LightTableView`'s body GeometryReader -> `inspectOverlay(safeArea: geo.safeAreaInsets)`).
        .overlay {
            if let session = model.session, let frame = model.frame {
                GeometryReader { geo in
                    // `-ZeroInsets` FORCES `safeArea == .zero`, reproducing what the production host's
                    // GeometryReader threads into the loupe ON DEVICE (where a safe-area-respecting overlay's
                    // nested reader reports zeros) — the sim's reader reports REAL insets, so this is the only
                    // way to surface the device chrome-collapse + handle-misplacement on the sim.
                    let zeroInsets = ProcessInfo.processInfo.arguments.contains("-ZeroInsets")
                    let threaded = zeroInsets ? EdgeInsets() : geo.safeAreaInsets
                    ZStack {
                        LightTableInspectEditor(
                            session: session,
                            initialFrame: frame,
                            frameNumberFor: { _ in "01" },
                            positionLabelFor: { _ in "1 / 1" },
                            liveFrame: nil,
                            safeArea: threaded,
                            onClose: {}
                        )
                        // MEASUREMENT HUD — the threaded inset the loupe actually receives, stated in points so a
                        // single screenshot says whether the host chain delivered real insets or zeros. Centred,
                        // non-interactive, accessibility-id'd so the sim rig can read it without OCR.
                        Text(String(format: "safeTop=%.0f safeBottom=%.0f",
                                    threaded.top, threaded.bottom))
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundStyle(.yellow)
                            .padding(8)
                            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                            .accessibilityIdentifier("chromeReproSafeAreaHUD")
                            .allowsHitTesting(false)
                    }
                }
                // NO `.ignoresSafeArea()` — the host's overlay respects the safe area (see the type comment), so
                // the wrapper's GeometryReader sees what the device's real layout gives it, just like production.
            } else {
                Color.black.ignoresSafeArea()
                    .overlay(Text("seeding…").foregroundStyle(.white))
            }
        }
        .task { model.seed() }
    }
}

@MainActor
private final class ChromeReproModel: ObservableObject {
    @Published var session: LightTableSession?
    @Published var frame: LightTableFrame?
    private var store: EncryptedPocketStore?

    func seed() {
        guard session == nil else { return }
        do {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("loupe-chrome-repro-\(UUID().uuidString)", isDirectory: true)
            let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
            self.store = store

            // A device-shaped portrait original, identical provenance to the shape rig.
            let original = DeviceShapedImage.portrait()
            let w = CGFloat(original.width), h = CGFloat(original.height)

            // Seed ONE MANUAL (hidden, blur-only) face centred on the subject so a real tap selects it and the
            // move/resize/delete handle row renders — the real touch path for the item-14 delete-crash repro.
            let side: CGFloat = w * 0.30
            let manual = FaceRecord(rect: CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side),
                                    isMatch: false, isHidden: true, source: "manual", shape: "ellipse")
            let id = try store.putUndecided(original: original, render: original, faces: [manual])

            let s = LightTableSession(store: store)
            try s.load()
            s.currentIndex = 0
            self.session = s
            self.frame = s.negativeFrames.first(where: { $0.id == id }) ?? s.negativeFrames.first
        } catch {
            print("[LoupeChromeRepro] seed failed: \(error)")
        }
    }
}
#endif
