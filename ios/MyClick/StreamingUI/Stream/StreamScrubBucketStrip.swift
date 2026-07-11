import SwiftUI
import UIKit

// MARK: - StreamScrubBucketStrip (X21 — Option C)
//
// Sticky glass strip pinned under the safe area while the timeline-spine thumb is scrubbing. Shows the
// active bucket's time label (`StreamViewModel.scrubBucketLabel`) and settles out ~0.3s on release.
// NOT a spine-attached caption and NOT in-feed header emphasis — a dedicated top-of-feed overlay so
// scrub context stays visible even when the active bucket header has scrolled off-screen.

/// Settle / appear durations for the scrub strip. Factored so tests can pin the contract without hosting UI.
enum StreamScrubBucketStripTiming {
    /// Appear while the thumb is down.
    static let appearDuration: TimeInterval = 0.18
    /// Settle back after thumb release (~0.3s; may coincide with the spine idle-collapse).
    static let settleDuration: TimeInterval = 0.3
    /// Reduce Motion — opacity only, slightly snappier, no scale.
    static let reduceMotionDuration: TimeInterval = 0.25
}

/// The glass strip chrome. Parent supplies the live `label` + `isDragging` (grid path observes the spine
/// scroll bridge so fraction ticks don't invalidate the whole Stream).
struct StreamScrubBucketStrip: View {
    let label: String
    let isDragging: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false
    @State private var lastAnnouncedLabel = ""

    var body: some View {
        stripContent
            .opacity(presented && !label.isEmpty ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(!(presented && !label.isEmpty))
            .onChange(of: isDragging) { _, dragging in
                let duration = reduceMotion
                    ? StreamScrubBucketStripTiming.reduceMotionDuration
                    : (dragging
                       ? StreamScrubBucketStripTiming.appearDuration
                       : StreamScrubBucketStripTiming.settleDuration)
                withAnimation(.easeOut(duration: duration)) {
                    presented = dragging
                }
                if !dragging { lastAnnouncedLabel = "" }
            }
            .onChange(of: label) { _, new in
                guard isDragging, !new.isEmpty, new != lastAnnouncedLabel else { return }
                lastAnnouncedLabel = new
                UIAccessibility.post(notification: .announcement, argument: new)
            }
            .onAppear {
                if isDragging { presented = true }
            }
    }

    private var stripContent: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Text(label)
                .font(.system(size: 12.5, weight: .semibold))
                .tracking(0.2)
                .foregroundStyle(StreamingTheme.Palette.lit)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 8)
        .padding(.trailing, 12)
        // Clear the expanded spine rail so the label sits over the photo grid, matching the mockup.
        .padding(.leading, StreamingTheme.Metrics.spineWidth + 12)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .background {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(StreamingTheme.Palette.panel.opacity(0.55))
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(StreamingTheme.Palette.hairline2)
                        .frame(height: 1)
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier("stream-scrub-bucket-strip")
    }
}

/// Observes `StreamSpineScrollBridge` so FEED→THUMB fraction writes invalidate ONLY this strip during a
/// grid scrub (same X31 isolation pattern as `StreamGridSpineChrome`).
struct StreamScrubBucketStripHost: View {
    @ObservedObject var model: StreamViewModel
    @ObservedObject var scroll: StreamSpineScrollBridge
    var isDragging: Bool
    /// Eager-feed path: pass the local `@State` fraction so we don't need the spine bridge.
    var fractionOverride: CGFloat? = nil

    var body: some View {
        let frac = fractionOverride ?? scroll.fraction
        let label = model.scrubBucketLabel(forFraction: frac)
        StreamScrubBucketStrip(label: label, isDragging: isDragging)
    }
}
