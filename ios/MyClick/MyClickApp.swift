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
                                    pipeline: DefaultRecognitionPipeline(threshold: RecognitionConfig.matchThreshold),
                                    onChange: { viewfinder.refreshRoster() }
                                )
                            } label: {
                                // NOT counter-rotated (build 55): rotating this pill's text just clips
                                // it inside the fixed-width chip (Carl's device feedback). Left upright in
                                // the portrait frame; a nicer landscape treatment is a parked follow-up.
                                Text("People")
                            }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            NavigationLink {
                                SettingsView(settings: settings)
                            } label: {
                                Image(systemName: "gearshape")
                            }
                        }
                    }
            }
        }
    }
}
