#if DEBUG
import SwiftUI

/// THE CLICKS-PILL VISUAL RIG (Clicks UX wave 2; item 19 hub). Mounts the REAL `ViewfinderView` on the
/// camera-less Simulator with its `ViewfinderModel` seeded directly with a contributing-Clicks set — so
/// the My Clicks BUTTON (glyph + count + owed badge) is screenshot-able without a backend or a camera.
///
/// Why a rig: the real contributing-Clicks union needs a signed-in account plus the Supabase staging
/// branch, neither of which a plain sim has. The rig calls the DEBUG-only `debugSeedContributingClicks`
/// seam to publish a `.ready` outcome with the seeded Clicks — exactly what `refreshRoster()` would
/// publish on a real device — then mounts the real view, so what renders is the production button, not a
/// mock. Gated by `-ClicksPillRig`; pair with `-ClicksPillOpen` to auto-present the hub sheet on launch, or
/// `-ClicksPillEmpty` to seed ZERO contributing Clicks (the everyone-blurred state).
///
/// The camera-less path is automatic on a plain interactive Simulator (`SimRig.active`), so the real
/// `CameraSession` the model builds takes the hardware-free seeded-still path and the view renders.
struct ClicksPillRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-ClicksPillRig")
    }

    @StateObject private var model = ViewfinderModel()
    @StateObject private var settings = AppSettings()
    /// `ViewfinderView` reads `@EnvironmentObject AuthSessionModel` (the soft-gate card's "Try again" and
    /// the People route bind to it). The rig provides one; its account id stays nil — the seeded `.ready`
    /// outcome keeps the soft-gate card down, so the pill is the only Clicks surface on screen.
    @StateObject private var session = AuthSessionModel()

    /// Seed ZERO Clicks under `-ClicksPillEmpty` (the everyone-gets-blurred state), otherwise two.
    private var seededClicks: [BackendRosterProvider.ClickRef] {
        if ProcessInfo.processInfo.arguments.contains("-ClicksPillEmpty") { return [] }
        return [
            BackendRosterProvider.ClickRef(clickID: UUID(), name: "My family"),
            BackendRosterProvider.ClickRef(clickID: UUID(), name: "Greenfield 3B"),
        ]
    }

    var body: some View {
        NavigationStack {
            ViewfinderView(model: model, queue: model.reviewQueue, settings: settings)
                .tint(.white)
                .toolbar(.hidden, for: .navigationBar)
        }
        .environmentObject(settings)
        .environmentObject(session)
        // K14: ViewfinderView reads `connectivity` via @EnvironmentObject (offline indicator).
        .environmentObject(ConnectivityModel())
        .task {
            // Re-assert the seed a few times over the first ~2s so the rig's seeded `.ready` outcome wins
            // the race against the view's own onAppear `refreshRoster()` (which lands fail-closed on the
            // sim — no account — and would otherwise clear the contributing set and raise the soft-gate
            // card). Cheap, idempotent, DEBUG-only; the last assertion is what the screenshot captures.
            for delayMs in [300, 700, 1200, 1800] {
                try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
                await MainActor.run { model.debugSeedContributingClicks(seededClicks) }
            }
        }
    }
}
#endif
