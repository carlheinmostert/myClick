#if DEBUG
import SwiftUI

// MARK: - StreamingUIRig — the dev-gated entry into the PRODUCTION Streaming surfaces
//
// This is the PRODUCTION streaming UI (StreamingUI/), not the throwaway prototype. It is reached on the
// camera-less simulator exactly like every other dev rig in MyClickApp.rootView: a `#if DEBUG` +
// launch-argument gate that swaps this root in instead of the camera scene (which fatal-errors on a
// camera-less sim). It is ADDITIVE and ISOLATED — it touches no crypto, no relay, no Supabase, no
// networking, and changes nothing about the real Light Table, camera, or capture pipeline.
//
// Launch arguments:
//   -StreamingUI          land on the chooser
//   -StreamingUIPublish   land straight on the Publish (Light Table) surface  (for screenshots)
//   -StreamingUIStream    land straight on the Stream (receive) surface       (for screenshots)
//   -StreamingUILapsed    make this viewer a lapsed (non-entitled) member, to show the count-only gate
//
// Composition root: the Mock relay client + the local-only read store are created ONCE here and handed
// to both view-models. The day the backend RPCs land, the ONLY change is swapping
// `MockStreamRelayApiClient()` for the real `SupabaseStreamRelayApiClient()` — no view changes.

struct StreamingUIRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-StreamingUI")
            || ProcessInfo.processInfo.arguments.contains("-StreamingUIPublish")
            || ProcessInfo.processInfo.arguments.contains("-StreamingUIStream")
    }

    enum Surface { case chooser, publish, stream }
    static var launchSurface: Surface {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-StreamingUIPublish") { return .publish }
        if args.contains("-StreamingUIStream") { return .stream }
        return .chooser
    }

    var body: some View {
        StreamingUIRoot(initial: Self.launchSurface)
    }
}

struct StreamingUIRoot: View {
    enum Route: Hashable { case publish, stream }
    @State private var route: Route?

    // The composition root — one mock relay + one local read store for the whole session.
    @StateObject private var readState = ReadStateStore()
    private let api: MockStreamRelayApiClient

    /// Blast-radius copy for the first-publish confirm (mock subscriber counts).
    private let blastRadius: [ClickID: Int]

    init(initial: StreamingUIRig.Surface) {
        let lapsed = ProcessInfo.processInfo.arguments.contains("-StreamingUILapsed")
        let client = MockStreamRelayApiClient(entitlement: lapsed ? .lapsed : .active)
        self.api = client
        self.blastRadius = [client.familyID: 4, client.class3BID: 22, client.swimSquadID: 9]
        switch initial {
        case .publish: _route = State(initialValue: .publish)
        case .stream: _route = State(initialValue: .stream)
        case .chooser: _route = State(initialValue: nil)
        }
    }

    var body: some View {
        ZStack {
            StreamingTheme.Palette.bg.ignoresSafeArea()
            switch route {
            case .publish:
                PublishView(api: api, blastRadius: blastRadius, onBack: { route = nil })
                    .transition(.move(edge: .trailing))
            case .stream:
                StreamView(api: api, readState: readState, onBack: { route = nil })
                    .transition(.move(edge: .trailing))
            case nil:
                chooser
            }
        }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.25), value: route)
    }

    private var chooser: some View {
        VStack(spacing: 28) {
            Spacer()
            VStack(spacing: 6) {
                Text("myClick Streaming")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(StreamingTheme.Palette.ink)
                Text("Production UI · mock relay · swappable api seam")
                    .font(.system(size: 13))
                    .foregroundStyle(StreamingTheme.Palette.inkFaint)
                    .multilineTextAlignment(.center)
            }
            VStack(spacing: 14) {
                chooserButton(
                    title: "Publish — Light Table",
                    sub: "One photo, page sideways, destination bands, flick down to publish",
                    accessibility: "streaming-open-publish"
                ) { route = .publish }
                chooserButton(
                    title: "Stream — receive",
                    sub: "Vertical feed, coverage-heatmap spine, pinch ladder, Action toolbar",
                    accessibility: "streaming-open-stream"
                ) { route = .stream }
            }
            .padding(.horizontal, 22)
            Spacer()
            Text("Dev-gated · production architecture · Mock relay behind StreamRelayApiClient")
                .font(.system(size: 11))
                .foregroundStyle(StreamingTheme.Palette.inkFaint)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.bottom, 14)
        }
    }

    private func chooserButton(title: String, sub: String, accessibility: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(StreamingTheme.Palette.ink)
                Text(sub)
                    .font(.system(size: 12))
                    .foregroundStyle(StreamingTheme.Palette.inkDim)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(StreamingTheme.Palette.panel)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(StreamingTheme.Palette.hairline, lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibility)
    }
}
#endif
