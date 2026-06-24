#if DEBUG
import SwiftUI

/// THROWAWAY UI PROTOTYPE — myClick "Streaming" (post-v1.0) surfaces.
///
/// This is NOT production. It is a dev-gated, in-memory, mock-data SwiftUI prototype so Carl can FEEL the
/// two Streaming surfaces on the iPhone 17 Pro simulator before any of the protocol-gated crypto/relay work
/// begins. It touches no crypto, no group keys, no relay, no Supabase, no networking. Nothing here changes
/// the real Light Table, camera, capture pipeline, or any existing view.
///
/// It is reached on the camera-less simulator exactly like every other dev rig in MyClickApp.rootView:
/// a `#if DEBUG` + launch-argument gate that swaps this root view in instead of the camera scene (which
/// fatal-errors on a camera-less sim). Launch with `-StreamingPrototype` to land on the chooser.
///
/// Surfaces (both behavioural references are the HTML prototypes Carl approved — see
/// docs/mockups/streaming-bands-PROTOTYPE.html and docs/mockups/streaming-stream-PROTOTYPE.html, and the
/// locked rules in docs/myclick-streaming.md §13 and §15):
///   1. PUBLISH (Light Table) — `PublishPrototypeView`: one large photo, page sideways, destination bands
///      along the bottom, arm-on-bands, one downward flick publishes to all armed bands, up-flick shreds,
///      retract a glyph out of a band.
///   2. STREAM (receive)      — `StreamPrototypeView`: vertical feed (newest top), left-edge coverage
///      heatmap spine + scrubber, pinch zoom-out ladder, floating Action toolbar (Download / Retract).
///
/// Monochrome + a single white accent throughout (house rule: NO colour-coding in app UI).
struct StreamingPrototypeRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-StreamingPrototype")
    }

    /// Which surface to open directly (optional deep-launch so a screenshot rig can land straight on one).
    enum Surface { case chooser, publish, stream }
    static var launchSurface: Surface {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-StreamingPublish") { return .publish }
        if args.contains("-StreamingStream") { return .stream }
        return .chooser
    }

    var body: some View {
        StreamingPrototypeRoot(initial: Self.launchSurface)
    }
}

/// The prototype root: a tiny chooser so a person poking at the sim can flip between the two surfaces,
/// plus optional direct-launch into one (for screenshots).
struct StreamingPrototypeRoot: View {
    enum Route: Hashable { case publish, stream }
    @State private var route: Route?

    init(initial: StreamingPrototypeRig.Surface) {
        switch initial {
        case .publish: _route = State(initialValue: .publish)
        case .stream: _route = State(initialValue: .stream)
        case .chooser: _route = State(initialValue: nil)
        }
    }

    var body: some View {
        ZStack {
            ProtoColor.bg.ignoresSafeArea()
            switch route {
            case .publish:
                PublishPrototypeView(onBack: { route = nil })
                    .transition(.move(edge: .trailing))
            case .stream:
                StreamPrototypeView(onBack: { route = nil })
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
                    .foregroundStyle(ProtoColor.ink)
                Text("Throwaway UI prototype · mock data · feel the gestures")
                    .font(.system(size: 13))
                    .foregroundStyle(ProtoColor.inkFaint)
                    .multilineTextAlignment(.center)
            }
            VStack(spacing: 14) {
                chooserButton(
                    title: "Publish — Light Table",
                    sub: "One photo, page sideways, destination bands, flick down to publish",
                    accessibility: "proto-open-publish"
                ) { route = .publish }
                chooserButton(
                    title: "Stream — receive",
                    sub: "Vertical feed, coverage-heatmap spine, pinch ladder, Action toolbar",
                    accessibility: "proto-open-stream"
                ) { route = .stream }
            }
            .padding(.horizontal, 22)
            Spacer()
            Text("Dev-gated prototype · not the real app")
                .font(.system(size: 11))
                .foregroundStyle(ProtoColor.inkFaint)
                .padding(.bottom, 14)
        }
    }

    private func chooserButton(title: String, sub: String, accessibility: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ProtoColor.ink)
                Text(sub)
                    .font(.system(size: 12))
                    .foregroundStyle(ProtoColor.inkDim)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(ProtoColor.panel)
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(ProtoColor.hairline, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibility)
    }
}
#endif
