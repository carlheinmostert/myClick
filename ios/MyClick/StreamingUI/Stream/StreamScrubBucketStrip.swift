import SwiftUI
import UIKit

// MARK: - StreamScrubBucketStrip (X21 — Option C)
//
// A compact glass CAPTION that floats at the top of the feed while the timeline is being scrubbed — either via
// the left-spine thumb OR normal finger-drag scroll on the feed. Shows the active bucket's short time label
// (`StreamViewModel.scrubBucketLabel`, e.g. "Today · Morning · 8 photos") and settles out ~0.3s when motion
// stops. NOT a spine-attached caption and NOT in-feed header emphasis — a dedicated top-of-feed overlay so scrub
// context stays visible even when the active bucket header has scrolled off-screen.
//
// LAYOUT (build 1638 follow-up): the caption is a COMPACT capsule hugging the (now-short) label, pinned to the
// LEADING edge just right of the spine — it reads as a caption over the grid content, not a full-width frosted
// BAR with the label jammed against the far-right edge (the misalignment Carl flagged). It covers only a small
// top-left area rather than bisecting the whole first row.
//
// Island clearance matches provenance / laser-beam discipline: always apply floored safe-top so a
// nested GeometryReader reporting `.zero` insets cannot park the strip under the Dynamic Island.

/// Settle / appear durations for the scrub strip. Factored so tests can pin the contract without hosting UI.
enum StreamScrubBucketStripTiming {
    /// Appear while scrubbing / scrolling.
    static let appearDuration: TimeInterval = 0.18
    /// Settle back after release / scroll idle (~0.3s; may coincide with the spine idle-collapse). This is the
    /// FADE-OUT duration itself — it now runs AFTER the AF16 linger below, not the moment scrolling stops.
    static let settleDuration: TimeInterval = 0.3
    /// Reduce Motion — opacity only, slightly snappier, no scale.
    static let reduceMotionDuration: TimeInterval = 0.25
    /// AF16 — how long the cue LINGERS fully visible after scrolling STOPS before its gentle fade begins. A
    /// single knob for the post-scroll hold (was: fade immediately on scroll-idle). The strip holds visible for
    /// this long, then fades over `settleDuration` / `reduceMotionDuration`.
    static let lingerDuration: TimeInterval = 3.0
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

/// AF12 — one ACTIVE display filter, as a compact MONOCHROME glyph for the scrub cue. `symbol` is an SF Symbol
/// name (mirroring the toolbar filter chips 1:1 so the same filter reads the same everywhere); `label` is the
/// spoken accessibility word. `id == symbol` (each active filter contributes a distinct symbol). A pure display
/// descriptor — no colour (the house monochrome rule), no state.
struct StreamScrubFilterGlyph: Identifiable, Equatable {
    let symbol: String
    let label: String
    var id: String { symbol }
}

/// The glass strip chrome. Parent supplies the live `label` + `isActive` (grid path observes the spine
/// scroll bridge so fraction ticks don't invalidate the whole Stream).
struct StreamScrubBucketStrip: View {
    let label: String
    let isActive: Bool
    /// AF12 — the ACTIVE display filters as compact monochrome glyphs, shown after the bucket label so the cue
    /// reads "you're viewing [bucket], filtered by [these]". Empty ⇒ just the bucket, exactly as before.
    var filterGlyphs: [StreamScrubFilterGlyph] = []
    /// Glass-top → strip-top clearance (Island). Parent computes via `StreamScrubBucketStripLayout.topInset`.
    var topInset: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false
    @State private var lastAnnouncedLabel = ""
    /// AF16 — the pending post-scroll linger→fade. A scroll STOP arms it (hold ~`lingerDuration`, then fade);
    /// a fresh scroll START cancels it and re-shows. Cancelled on disappear so it can't fire into a dead view.
    @State private var lingerTask: Task<Void, Never>? = nil

    var body: some View {
        stripContent
            // AF16 — the caption is CENTRED horizontally on screen. Symmetric horizontal inset (== the
            // spine-clearance inset) keeps it clear of the left spine and mirror-margined on the right, so the
            // Spacer-flanked capsule in `stripContent` centres on the SCREEN, not within the post-spine band.
            .padding(.horizontal, StreamScrubBucketStripLayout.leadingInset)
            // Pin just below the Dynamic Island (provenance / laser-beam discipline). Unchanged; confirm the
            // vertical seat on device.
            .padding(.top, topInset)
            .opacity(presented && !label.isEmpty ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(!(presented && !label.isEmpty))
            .onChange(of: isActive) { _, active in
                // Any change cancels a pending linger→fade: a fresh scroll re-shows, a fresh stop re-arms it.
                lingerTask?.cancel()
                lingerTask = nil
                if active {
                    // Appear immediately while scrubbing / scrolling.
                    let appear = reduceMotion
                        ? StreamScrubBucketStripTiming.reduceMotionDuration
                        : StreamScrubBucketStripTiming.appearDuration
                    withAnimation(.easeOut(duration: appear)) { presented = true }
                } else {
                    // AF16 — LINGER ~3s after scroll STOPS, THEN a gentle fade (was: fade the moment scrolling
                    // stopped). Capture the motion preference now rather than reading the @Environment wrapper
                    // from inside the async task.
                    let motionReduced = reduceMotion
                    lingerTask = Task { @MainActor in
                        try? await Task.sleep(
                            nanoseconds: UInt64(StreamScrubBucketStripTiming.lingerDuration * 1_000_000_000))
                        guard !Task.isCancelled else { return }
                        let fade = motionReduced
                            ? StreamScrubBucketStripTiming.reduceMotionDuration
                            : StreamScrubBucketStripTiming.settleDuration
                        withAnimation(.easeOut(duration: fade)) { presented = false }
                        lastAnnouncedLabel = ""
                    }
                }
            }
            .onChange(of: label) { _, new in
                guard isActive, !new.isEmpty, new != lastAnnouncedLabel else { return }
                lastAnnouncedLabel = new
                UIAccessibility.post(notification: .announcement, argument: new)
            }
            .onAppear {
                if isActive { presented = true }
            }
            .onDisappear {
                lingerTask?.cancel()
                lingerTask = nil
            }
    }

    private var stripContent: some View {
        // AF16 — a compact capsule caption, now CENTRED horizontally on screen. The Spacers on BOTH sides centre
        // the capsule (paired with the symmetric horizontal inset in `body`), so it reads as a centred scroll cue
        // rather than a leading-hugged label; the capsule still sizes to its (short) label via `fixedSize`, and a
        // long label fits via `lineLimit(1)` + `minimumScaleFactor`. The cue font is DOUBLED (AF16) for legibility.
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Text(label)
                    // AF16 — 2× the prior 12.5pt cue font.
                    .font(.system(size: 25, weight: .semibold))
                    .tracking(0.2)
                    .foregroundStyle(StreamingTheme.Palette.lit)
                    .lineLimit(1)
                    // AF17 — the cue must NEVER truncate to an ellipsis. When a long label ("Mon 13 · Evening · N"
                    // plus filter glyphs) can't fit the centred capsule, it scales DOWN to fit instead of clipping.
                    // The 0.5 floor bottoms out at the ORIGINAL 12.5pt cue size — still fully legible, and low
                    // enough that no realistic label at any width shows a "…". (Was 0.85, which truncated.)
                    .minimumScaleFactor(0.5)
                // AF12 — the active display filters as compact MONOCHROME glyphs after a thin divider, so the cue
                // reads "you're viewing [bucket], filtered by [these]". No colour (house monochrome rule); the
                // symbols mirror the toolbar filter chips 1:1. Empty ⇒ nothing extra (just the bucket, as before).
                // Divider + glyphs scale with the AF16 2× cue font so the row stays proportioned.
                if !filterGlyphs.isEmpty {
                    Rectangle()
                        .fill(StreamingTheme.Palette.hairline2)
                        .frame(width: 1, height: 24)
                    ForEach(filterGlyphs) { g in
                        Image(systemName: g.symbol)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(StreamingTheme.Palette.lit)
                    }
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 12)
            .background {
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule(style: .continuous).fill(StreamingTheme.Palette.panel.opacity(0.55)))
                    .overlay(Capsule(style: .continuous)
                        .strokeBorder(StreamingTheme.Palette.hairline2, lineWidth: 1))
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("stream-scrub-bucket-strip")
    }

    /// The spoken cue: the bucket label plus, when filters are active, "filtered by [words]" (AF12), so a
    /// VoiceOver scrub reads the same context the glyphs convey.
    private var accessibilityText: String {
        guard !filterGlyphs.isEmpty else { return label }
        return "\(label), filtered by \(filterGlyphs.map { $0.label }.joined(separator: ", "))"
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
        StreamScrubBucketStrip(label: label, isActive: isActive,
                               filterGlyphs: model.scrubActiveFilterGlyphs, topInset: topInset)
    }
}
