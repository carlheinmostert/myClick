import SwiftUI

/// AN5 / OCD61 — the launch-reconcile MEDIA GATE chrome for the viewfinder (PROTOCOL §8.4).
///
/// When the capture-scratch journal could not be reconciled at launch (`ViewfinderModel.captureReconcileBlocked`),
/// myClick cannot prove there is no stranded unobscured video/Live original on disk. The frame-inaccessible
/// pipelines that write such a file — Video and Live — are PAUSED (enforced in `ViewfinderModel` and the pill);
/// stills stay available. This modifier is the loud, honest surface that explains the pause and offers the two
/// ways back: a plain Retry (re-run reconciliation) and a rarely-needed, confirming Reset (wipe the safety
/// record + purge the scratch directory) for the stuck case where Retry keeps failing.
///
/// Folded into ONE `ViewModifier` — the same pattern `OfflineModeChrome` uses — so the very large
/// `ViewfinderView.body` chain stays type-checkable.
struct CaptureReconcileMediaGateChrome: ViewModifier {
    @ObservedObject var model: ViewfinderModel
    /// Top inset so the banner clears the status bar / Dynamic Island, matching `OfflineModeChrome`.
    let bannerTopPadding: CGFloat

    /// True while a Retry / Reset attempt is in flight — swaps the action for a calm progress state.
    @State private var isWorking = false
    /// Whether the guarded Reset confirmation is up. Reset is destructive-in-the-safe-direction, so it always
    /// confirms before running.
    @State private var showResetConfirm = false

    func body(content: Content) -> some View {
        content
            // NOTE: aligned `.top` like `OfflineModeChrome`. Both banners visible at once (offline AND a
            // launch-reconcile failure on the same launch) is a rare double-fault; if it happens they stack at
            // the same inset. Not de-conflicted here — this pause is the more urgent of the two and reads first.
            .overlay(alignment: .top) {
                if model.captureReconcileBlocked {
                    CaptureReconcileMediaGateBanner(
                        isWorking: isWorking,
                        onRetry: { run(reset: false) },
                        onReset: { showResetConfirm = true })
                        .padding(.top, bannerTopPadding)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: model.captureReconcileBlocked)
            .confirmationDialog("Reset the safety record?",
                                isPresented: $showResetConfirm,
                                titleVisibility: .visible) {
                Button("Reset and clear", role: .destructive) { run(reset: true) }
                Button("Not now", role: .cancel) { }
            } message: {
                Text("This clears myClick's record of unprocessed video and Live Photo originals and deletes any left in temporary storage. It's safe — those files are unfinished and can't be recovered — but only do this if Try again keeps failing.")
            }
    }

    /// Drive a Retry or Reset on the model, guarding against overlapping taps. The model updates
    /// `captureReconcileBlocked` itself, so on success the banner animates away.
    private func run(reset: Bool) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            if reset { await model.resetCaptureJournal() } else { await model.retryCaptureReconcile() }
            isWorking = false
        }
    }
}

/// The banner shown over the camera while Video + Live are paused by the launch-reconcile media gate
/// (AN5 / OCD61). Founder voice: plain, warm, honest about the limit — myClick couldn't safely put the
/// unprocessed original somewhere private, so those two are paused; photos still work.
///
/// No dismiss control: this is a fail-LOUD state, not a nudge. It stays until reconciliation actually
/// succeeds (Retry / Reset), then the gate opens and the banner leaves on its own. Monochrome / single-accent
/// — `Color.accentColor` for the one primary action, white for text, per the app's design law.
struct CaptureReconcileMediaGateBanner: View {
    /// True while a Retry / Reset is running — shows a calm progress state instead of the actions.
    let isWorking: Bool
    /// Re-run reconciliation (the primary way back).
    let onRetry: () -> Void
    /// Open the guarded Reset confirmation (the rare support recovery).
    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Video and Live are paused")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer(minLength: 8)
            }

            Text("myClick couldn't safely store the unprocessed original from a video or Live Photo, so it's paused both to keep anything unobscured off your device. You can still take photos. This usually clears on its own — try again in a moment.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 16) {
                // Rare support recovery — kept visually secondary (subdued, not the accent) and confirming.
                Button("Reset", action: onReset)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.7))
                    .disabled(isWorking)
                    .accessibilityHint("Clears the safety record and deletes any unprocessed originals. Only if Try again keeps failing.")
                Spacer()
                if isWorking {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("Checking")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                } else {
                    // The single sanctioned action accent (AccentColor — brand blue #2F6BFF). Never hardcoded.
                    Button("Try again", action: onRetry)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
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
