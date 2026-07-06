import SwiftUI

/// Offline Mode (K14) chrome for the viewfinder: the reconnect dialog (tap the offline My Clicks
/// button), the "Offline mode engaged" banner, and the enter/exit observation. Extracted into ONE
/// `ViewModifier` so the very large `ViewfinderView.body` chain stays type-checkable (the compiler
/// times out if these are all inlined). See docs/engineering/offline-mode-design.md.
struct OfflineModeChrome: ViewModifier {
    @ObservedObject var connectivity: ConnectivityModel
    @Binding var showOfflineOptions: Bool
    @Binding var showOfflineBanner: Bool
    @Binding var showHub: Bool
    let bannerTopPadding: CGFloat

    func body(content: Content) -> some View {
        content
            .confirmationDialog("You're offline",
                                isPresented: $showOfflineOptions,
                                titleVisibility: .visible) {
                Button("Try to reconnect") { Task { await connectivity.reengage() } }
                Button("Open My Clicks") { showHub = true }
                Button("Not now", role: .cancel) { }
            } message: {
                Text("myClick is running on your last-known Clicks. You can take photos and save them to your Photos, but you can't publish or stream to your Click until you're back online.")
            }
            .onChange(of: connectivity.mode) { _, mode in
                switch mode {
                case .offlineEngaged: showOfflineBanner = true
                case .online:         showOfflineBanner = false
                case .retrying:       break
                }
            }
            .overlay(alignment: .top) {
                if showOfflineBanner {
                    OfflineModeBanner(
                        isRetrying: connectivity.mode == .retrying,
                        onRetry: { Task { await connectivity.reengage() } },
                        onDismiss: { showOfflineBanner = false })
                        .padding(.top, bannerTopPadding)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: showOfflineBanner)
    }
}

/// The one-shot "Offline mode engaged" banner (Feature K14 — Offline Mode).
///
/// Shown over the camera the moment we enter offline mode. States the fact plainly and warns about the
/// limit — you can take photos and save them to your own Photos, but you can't publish or stream to your
/// Click until you're back online. One blue action ("Try again") re-engages online mode; a plain dismiss
/// tucks the banner away (the offline indicator stays on the My Clicks button regardless).
///
/// Monochrome / single-accent, blue only for the action — matches the app's design law. See
/// docs/engineering/offline-mode-design.md.
struct OfflineModeBanner: View {
    /// True while a re-engage attempt is in flight — swaps the action for a calm progress state.
    let isRetrying: Bool
    /// Re-engage online mode (Carl's "Try again" / tap-to-reconnect).
    let onRetry: () -> Void
    /// Tuck the banner away. Offline mode itself is unchanged — the top-button indicator remains.
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Offline mode engaged")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer(minLength: 8)
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }

            Text("You can take photos and save them to your Photos using your last-known Clicks. You won't be able to publish or stream to your Click until you're back online.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                if isRetrying {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("Reconnecting")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                } else {
                    // Blue is the one sanctioned action accent (design law — data/labels stay white).
                    Button("Try again", action: onRetry)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                }
            }
        }
        .padding(16)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.18), lineWidth: 1))
        .padding(.horizontal, 16)
        .frame(maxWidth: 460)
        .accessibilityElement(children: .contain)
    }
}
