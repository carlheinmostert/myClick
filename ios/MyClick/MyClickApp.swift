import SwiftUI
import RecognitionKit

@main
struct MyClickApp: App {
    @StateObject private var viewfinder = ViewfinderModel()
    @StateObject private var settings = AppSettings()

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                ViewfinderView(model: viewfinder, queue: viewfinder.reviewQueue, settings: settings)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            NavigationLink {
                                RosterListView(
                                    store: viewfinder.store,
                                    pipeline: DefaultRecognitionPipeline(threshold: RecognitionConfig.default.matchThreshold),
                                    onChange: { viewfinder.refreshRoster() }
                                )
                            } label: {
                                // Icon-only People glyph (issue #9, Carl: both orientations). The old
                                // "People" Text clipped when counter-rotated inside the fixed-width nav-bar
                                // chip (build 55). An SF Symbol fits its square slot cleanly at any rotation,
                                // so the clip disappears by construction and it stays consistent with the
                                // build-56 rule (glyphs counter-rotate, text labels don't). Counter-rotated
                                // via the shared glyphRotation so it stays upright as the device turns.
                                Image(systemName: "person.2")
                                    .rotationEffect(viewfinder.glyphRotation)
                                    .animation(.easeInOut(duration: 0.25), value: viewfinder.glyphRotation)
                            }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            NavigationLink {
                                SettingsView(settings: settings)
                            } label: {
                                Image(systemName: "gearshape")
                                    .rotationEffect(viewfinder.glyphRotation)
                                    .animation(.easeInOut(duration: 0.25), value: viewfinder.glyphRotation)
                            }
                        }
                    }
            }
            // Inject app settings into the whole navigation stack so destinations pushed from the toolbar
            // (People -> Enroll) can read the gated developer readout flag via @EnvironmentObject.
            .environmentObject(settings)
        }
    }
}
