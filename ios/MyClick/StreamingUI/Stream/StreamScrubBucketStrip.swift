import SwiftUI
import UIKit

// MARK: - StreamScrubBucketStrip (X21 — Option C)
//
// Sticky glass strip pinned under the safe area while the timeline is being scrubbed — either via the
// left-spine thumb OR normal finger-drag scroll on the feed. Shows the active bucket's time label
// (`StreamViewModel.scrubBucketLabel`) and settles out ~0.3s when motion stops. NOT a spine-attached
// caption and NOT in-feed header emphasis — a dedicated top-of-feed overlay so scrub context stays
// visible even when the active bucket header has scrolled off-screen.
//
// Island clearance matches provenance / laser-beam discipline: always apply floored safe-top so a
// nested GeometryReader reporting `.zero` insets cannot park the strip under the Dynamic Island.

/// Settle / appear durations for the scrub strip. Factored so tests can pin the contract without hosting UI.
enum StreamScrubBucketStripTiming {
    /// Appear while scrubbing / scrolling.
    static let appearDuration: TimeInterval = 0.18
    /// Settle back after release / scroll idle (~0.3s; may coincide with the spine idle-collapse).
    static let settleDuration: TimeInterval = 0.3
    /// Reduce Motion — opacity only, slightly snappier, no scale.
    static let reduceMotionDuration: TimeInterval = 0.25
}

/// Pure layout for pinning the strip under the Dynamic Island (X21 Fail on 1616).
enum StreamScrubBucketStripLayout {
    /// Same floor as `ProvenanceLoupeChrome` / Light Table laser beam — clears Island when safeTop under-reports.
    static let islandHeightFloorFraction: CGFloat = 0.055

    /// Top inset from glass top to the strip's leading edge. Always clears Island; never skips when nested
    /// readers report zero insets.
    static func topInset(safeTop: CGFloat, screenHeight: CGFloat) -> CGFloat {
        max(safeTop, screenHeight * islandHeightFloorFraction)
    }

    /// Small gap between the left timeline spine's trailing edge and the strip's leading edge, so the two are
    /// visibly separated rather than flush.
    static let spineClearanceGap: CGFloat = 12

    /// Leading inset for the WHOLE strip (glass + hairline + label), so it starts to the RIGHT of the left
    /// timeline spine and the two never overlap (build 1638 fix: the strip's left edge overlapped the spine
    /// column at the top-left). Equal to the spine's column width plus `spineClearanceGap`. Reuses the shared
    /// `StreamingTheme.Metrics.spineWidth` rather than a magic number, so the inset tracks the spine if its width
    /// ever changes. Applied OUTSIDE the glass background (unlike the old inner text-only padding, which left the
    /// glass extending full-width under the spine).
    static var leadingInset: CGFloat { StreamingTheme.Metrics.spineWidth + spineClearanceGap }

    /// Whether the strip should be presented — spine thumb scrub OR normal feed scroll (finger drag).
    static func isActive(isDraggingThumb: Bool, feedIsScrolling: Bool) -> Bool {
        isDraggingThumb || feedIsScrolling
    }
}

/// The glass strip chrome. Parent supplies the live `label` + `isActive` (grid path observes the spine
/// scroll bridge so fraction ticks don't invalidate the whole Stream).
struct StreamScrubBucketStrip: View {
    let label: String
    let isActive: Bool
    /// Glass-top → strip-top clearance (Island). Parent computes via `StreamScrubBucketStripLayout.topInset`.
    var topInset: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false
    @State private var lastAnnouncedLabel = ""

    var body: some View {
        stripContent
            // Clear the left spine so the WHOLE strip — glass, hairline, and label — starts to the right of it and
            // the two never overlap (build 1638 fix). Applied OUTSIDE the glass background here, unlike the old
            // inner text-only padding that left the glass full-width under the spine.
            .padding(.leading, StreamScrubBucketStripLayout.leadingInset)
            .padding(.top, topInset)
            .opacity(presented && !label.isEmpty ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(!(presented && !label.isEmpty))
            .onChange(of: isActive) { _, active in
                let duration = reduceMotion
                    ? StreamScrubBucketStripTiming.reduceMotionDuration
                    : (active
                       ? StreamScrubBucketStripTiming.appearDuration
                       : StreamScrubBucketStripTiming.settleDuration)
                withAnimation(.easeOut(duration: duration)) {
                    presented = active
                }
                if !active { lastAnnouncedLabel = "" }
            }
            .onChange(of: label) { _, new in
                guard isActive, !new.isEmpty, new != lastAnnouncedLabel else { return }
                lastAnnouncedLabel = new
                UIAccessibility.post(notification: .announcement, argument: new)
            }
            .onAppear {
                if isActive { presented = true }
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
        // A small internal breathing gap on the leading side so a very long, down-scaled label never butts
        // against the glass's left edge. The spine clearance itself now lives OUTSIDE the glass background
        // (`body`'s `.padding(.leading, StreamScrubBucketStripLayout.leadingInset)`), so the glass panel no
        // longer extends under the spine — this inner padding is purely intra-glass spacing.
        .padding(.leading, 12)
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
    var isActive: Bool
    var topInset: CGFloat = 0
    /// Eager-feed path: pass the local `@State` fraction so we don't need the spine bridge.
    var fractionOverride: CGFloat? = nil

    var body: some View {
        let frac = fractionOverride ?? scroll.fraction
        let label = model.scrubBucketLabel(forFraction: frac)
        StreamScrubBucketStrip(label: label, isActive: isActive, topInset: topInset)
    }
}
