import SwiftUI

// MARK: - StreamPhotoCornerState — the per-photo top-right state mnemonic (PURE resolver)
//
// Founder-approved (2026-07-12): every Stream photo tells its state at a glance from ONE top-right cue, rendered
// IDENTICALLY across the grid, the feed/1-up, and the small thumb. The dot and the heart SHARE the slot — the dot
// shows BEFORE a photo is seen, the heart AFTER — so a photo never wears both at once. A hidden photo wears the
// heart PLUS a crossed-out eye (tap the eye to unhide).
//
//   - `.unseen` — an INBOUND photo not yet dwelt-on / loved / hidden ⇒ the white "new" dot (inbound-only cue).
//   - `.seen`   — dwelt-on, loved, or OUTBOUND (and not hidden) ⇒ the filling heart (solid once loved).
//   - `.hidden` — hidden from the timeline ⇒ the heart AND a crossed-out eye (`eye.slash`), tappable to unhide.
//
// The resolution is a pure function of two orthogonal facts so it is unit-tested without a SwiftUI host.
enum StreamPhotoCornerState: Equatable {
    case unseen
    case seen
    case hidden

    /// Resolve the top-right cue from the two orthogonal photo facts.
    ///   - `hidden` wins (crossed-eye + heart),
    ///   - then the inbound-`unseen` dot,
    ///   - else the `seen` heart.
    /// `isUnseen` already encodes inbound-only + zero-dwell + not-loved + not-hidden (see `StreamViewModel`),
    /// so testing `hidden` first is defensive belt-and-braces rather than strictly load-bearing.
    static func resolve(isHidden: Bool, isUnseen: Bool) -> StreamPhotoCornerState {
        if isHidden { return .hidden }
        if isUnseen { return .unseen }
        return .seen
    }
}

// MARK: - HeartGlyph — the pure heart VISUAL (fill mask + white outline), no Button / no pump
//
// Factored out of `HeartButton` so the SAME heart drawing is the single source of truth for the interactive
// feed heart (a `HeartButton` — Button + 100% pump) AND the compact, non-interactive thumb heart used by the
// state-corner cue. `HeartButton` now wraps this glyph.
struct HeartGlyph: View {
    /// The EFFECTIVE hearted state — solid dark-red when true, otherwise filled to the ViewTime gauge.
    let filled: Bool
    /// The bottom-to-top ViewTime fill fraction (0...1) for the gauge sub-state (not-yet-kept photos).
    let fillFraction: Double
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            // The DARK-RED fill, clipped to the heart shape, rising bottom-to-top. Full solid when hearted.
            GeometryReader { g in
                let frac = filled ? 1.0 : max(0, min(1, fillFraction))
                StreamHeart.fillColour
                    .frame(height: g.size.height * frac)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .mask(Image(systemName: "heart.fill").resizable().scaledToFit().frame(width: size, height: size))
            .frame(width: size, height: size)

            // The light/white OUTLINE on top, with a subtle shadow for legibility on any photo.
            Image(systemName: "heart")
                .resizable().scaledToFit()
                .frame(width: size, height: size)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
        }
    }
}

/// Which EDGE of the grid cell a relocated state control is pinned to (Task 2 — the grid cell mirrors the
/// one-up view). `.trailing` = the heart (or the unseen dot that shares its slot) on the RIGHT edge; `.leading`
/// = the hide/unhide eye on the LEFT edge. Both vertically centred, at the same 12pt inset the one-up
/// `StreamHeartHUD` / `StreamHideHUD` use, so the grid cell and the one-up view read identically.
enum StreamStateEdge { case leading, trailing }

// MARK: - StreamPhotoStateCorner — the shared state cue view (grid / feed / thumb)
//
// ONE component so the render sites read identically. `isFeed` picks the presentation:
//   - Feed sizes (feed/1-up + the grid's Feed-level cell): the INTERACTIVE `HeartButton` (tap toggles love,
//     with the 100% pump) and, when hidden, an INTERACTIVE crossed-eye that unhides. Both are their own
//     `Button` so a tap on them never selects / opens the photo (and the grid's tap arbitration yields to any
//     `UIControl`).
//   - Thumb sizes (zoomed-out grid cell + the cluster thumb): COMPACT glyphs that ALSO consume their own tap
//     (FIX 1). At >=2 columns the cell mounts no interactive `HeartButton`, so a tap on a BARE glyph fell THROUGH
//     the grid's single-tap arbitration (which yields only to a `UIControl`) and opened 1-up instead of loving /
//     unhiding in place. Each thumb glyph now carries a COMPACT `.streamTapZone` (a real `UIControl`) sized to the
//     glyph footprint — deliberately NOT the Feed-level `max(44, 2×glyph)` floor, whose two edge zones would
//     blanket a ~80-110pt thumb and starve the central body-tap that opens 1-up. So the arbitration finds a
//     control and the tap acts IN PLACE, while a centre body-tap still opens 1-up.
//
// PLACEMENT: `edge` pins ONE control to a vertically-centred screen edge, mirroring the one-up view (Task 2 —
// heart right-centre, eye left). `edge == nil` keeps the default top-trailing corner CLUSTER (the feed/1-up row
// + the cluster thumb still use that — dot/heart/eye stacked top-right).
struct StreamPhotoStateCorner: View {
    @ObservedObject var model: StreamViewModel
    let id: BlobID
    /// Feed sizes render the interactive controls; thumbs render the compact non-interactive cue.
    var isFeed: Bool = true

    /// EDGE placement (the grid cell, mirroring the one-up view): pins ONE control to a vertically-centred
    /// screen edge — `.trailing` the heart/dot on the RIGHT, `.leading` the hide/unhide eye on the LEFT. `nil`
    /// keeps the default top-trailing corner cluster (the feed/1-up row + cluster thumb still use that).
    var edge: StreamStateEdge? = nil

    /// The heart's footprint at this size — the interactive `HeartButton` is a 22 glyph + 12 tap padding;
    /// the compact thumb heart is a 14 glyph in a 20 box. The unseen dot occupies the SAME footprint so the
    /// dot and the heart share the slot exactly (dot before seen, heart after).
    private var slot: CGFloat { isFeed ? 34 : 20 }

    /// The one-up view insets its centred heart / eye by 12pt; match that at Feed level so the grid cell and the
    /// one-up read identically. A tighter inset on the compact thumb.
    private var edgeInset: CGFloat { isFeed ? 12 : 4 }

    /// FIX 1 — the COMPACT tap-zone side (points) for a THUMB control. Deliberately NOT the Feed-level
    /// `max(44, 2×glyph)` floor: at >=2 columns the cell is only ~80-110pt, so two 44pt edge zones (heart on the
    /// right, unhide eye on the left) would blanket the thumb and starve the central body-tap that opens 1-up.
    /// Sized to the compact glyph footprint (`slot` + a little), so a real `UIControl` exists for the grid's tap
    /// arbitration to yield to while the cell centre stays open for tap-to-open. Used only on the `!isFeed` branches.
    private var thumbTapDiameter: CGFloat { slot + 6 }

    private var state: StreamPhotoCornerState {
        // Gate `hidden` on `showHiddenPhotos` so the cue mirrors the retired top-leading hide HUD exactly: hidden
        // photos are only ever on-screen while "show hidden" is on (otherwise they're filtered out of the feed).
        StreamPhotoCornerState.resolve(
            isHidden: model.showHiddenPhotos && model.isPhotoHidden(id),
            isUnseen: model.isUnseen(id))
    }

    var body: some View {
        if let edge {
            edgeContent(edge)
        } else {
            cluster
                .padding(isFeed ? 8 : 4)
                // Pin the cue top-trailing within the cell's `.topLeading` ZStack — exactly where the heart sat.
                .frame(maxWidth: .infinity, alignment: .topTrailing)
        }
    }

    /// EDGE placement — ONE control pinned to a vertically-centred screen edge (the grid cell mirrors the one-up
    /// view). The control fills the cell and aligns to its edge so it sits mid-height, exactly like the one-up
    /// `StreamHeartHUD` / `StreamHideHUD`.
    ///   • `.trailing` — the heart (or the unseen dot that shares its slot).
    ///   • `.leading` — at FEED level, the ALWAYS-present full hide/unhide toggle (the SAME `HideButton` the one-up
    ///     mounts): a tap HIDES a visible photo, UNHIDES a hidden one, so a photo can be hidden straight from the
    ///     grid. On a zoomed-out THUMB it stays the compact non-interactive cue, shown only while the photo is hidden.
    @ViewBuilder private func edgeContent(_ edge: StreamStateEdge) -> some View {
        switch edge {
        case .trailing:
            heartSide
                .padding(.trailing, edgeInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        case .leading:
            if isFeed {
                // ALWAYS-present full hide/unhide toggle — the SAME `HideButton` the one-up view mounts (via
                // `StreamHideHUD` at `.screenLeadingCenter`), so a visible photo can be HIDDEN (or a hidden one
                // UNHIDDEN) straight from the grid. Its own `Button`/`UIControl`, so the grid's single-tap
                // arbitration yields (the tap toggles hide, it does NOT open one-up). Left edge, vertically centred.
                HideButton(hidden: model.isPhotoHidden(id)) {
                    if model.isPhotoHidden(id) { model.unhidePhoto(id) } else { model.hidePhoto(id) }
                }
                .padding(.leading, edgeInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .accessibilityIdentifier("stream-hide-\(id.uuidString.prefix(4))")
            } else if state == .hidden {
                // Zoomed-out thumb: the compact unhide eye, shown only while hidden. FIX 1 — `eye`'s thumb branch
                // now carries a real tap-consuming `.streamTapZone`, so a tap here UNHIDES in place instead of
                // falling through the grid's single-tap arbitration and opening 1-up.
                eye
                    .padding(.leading, edgeInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    /// The RIGHT-edge control: the unseen "new" dot before a photo is seen, else the heart — the dot shares the
    /// heart's slot exactly, so it lands where the heart will replace it (dot before seen, heart after).
    @ViewBuilder private var heartSide: some View {
        switch state {
        case .unseen:
            dot
        case .seen, .hidden:
            heart
        }
    }

    @ViewBuilder private var cluster: some View {
        switch state {
        case .unseen:
            dot
        case .seen:
            heart
        case .hidden:
            // heart + crossed-eye as a small top-right cluster (the built-in tap padding on the feed controls
            // already spaces them; the compact glyphs get a hair of spacing).
            HStack(spacing: isFeed ? 0 : 2) {
                eye
                heart
            }
        }
    }

    /// The inbound-"new" dot, centered in the heart's slot so it lands exactly where the heart will replace it.
    private var dot: some View {
        let d: CGFloat = isFeed ? 8 : 5
        return Circle().fill(Color.white).frame(width: d, height: d)
            .shadow(color: .white.opacity(0.7), radius: isFeed ? 4 : 3)
            .frame(width: slot, height: slot)
            .accessibilityIdentifier("stream-unseen-\(id.uuidString.prefix(4))")
    }

    @ViewBuilder private var heart: some View {
        if isFeed {
            HeartButton(filled: model.effectiveHearted(id),
                        fillFraction: model.heartFillFraction(id)) {
                model.toggleFavourite(id)
            }
            .accessibilityIdentifier("stream-heart-\(id.uuidString.prefix(4))")
        } else {
            // FIX 1 — the compact thumb heart is now a real tap CONSUMER, not a bare glyph. A compact
            // `.streamTapZone` (a real `UIControl` sized to the glyph footprint — NOT the Feed 44pt floor, which
            // would blanket the thumb) makes the grid's single-tap arbitration YIELD, so a tap toggles love IN
            // PLACE instead of falling through and opening 1-up. A centre body-tap still opens 1-up.
            HeartGlyph(filled: model.effectiveHearted(id),
                       fillFraction: model.heartFillFraction(id), size: 14)
                .frame(width: slot, height: slot)
                .streamTapZone(diameter: thumbTapDiameter,
                               accessibilityLabel: model.effectiveHearted(id) ? "Loved — tap to unlove"
                                                                              : "Tap to love") {
                    model.toggleFavourite(id)
                }
                .accessibilityIdentifier("stream-heart-\(id.uuidString.prefix(4))")
        }
    }

    @ViewBuilder private var eye: some View {
        if isFeed {
            // INTERACTIVE crossed-eye — tap to unhide. FIX 1: its tap area is a real `UIControl` (`streamTapZone`)
            // so the grid's single-tap arbitration yields to it (a SwiftUI Button never surfaces as a `UIControl`),
            // and a tap unhides WITHOUT selecting / opening the photo.
            eyeGlyph(size: 22)
                .frame(width: 34, height: 34)
                // FIX 3 — tap zone ~2× the glyph, never below 44pt.
                .streamTapZone(diameter: max(44, 22 * 2), accessibilityLabel: "Hidden — tap to unhide") {
                    model.unhidePhoto(id)
                }
                .accessibilityIdentifier("stream-unhide-\(id.uuidString.prefix(4))")
        } else {
            // FIX 1 — the compact thumb hidden-cue eye is now a real tap CONSUMER (unhide), not a bare glyph. As
            // with the heart, a bare glyph let the tap fall through the grid arbitration and open 1-up. The thumb
            // eye only ever appears in the `.hidden` state, so its action is always UNHIDE. Compact tap zone (glyph
            // footprint), never the Feed 44pt floor.
            eyeGlyph(size: 13)
                .frame(width: slot, height: slot)
                .streamTapZone(diameter: thumbTapDiameter, accessibilityLabel: "Hidden — tap to unhide") {
                    model.unhidePhoto(id)
                }
                .accessibilityIdentifier("stream-hidden-\(id.uuidString.prefix(4))")
        }
    }

    /// The crossed-out eye glyph, styled to match the heart (white + subtle shadow) — the HIDDEN-state cue.
    private func eyeGlyph(size: CGFloat) -> some View {
        Image(systemName: "eye.slash")
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
    }
}
