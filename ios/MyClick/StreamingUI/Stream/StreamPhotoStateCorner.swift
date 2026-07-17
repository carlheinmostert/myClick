import SwiftUI

// MARK: - StreamPhotoCornerState — the per-photo state mnemonic (PURE resolver)
//
// Founder-approved (2026-07-12; AF22 revision 2026-07-15): every Stream photo tells its state at a glance, and
// BOTH of its controls are ALWAYS present and tappable at EVERY zoom level (grid, feed/1-up, small thumb):
//   • the HEART (right) — ALWAYS shown, reflecting the love state (empty outline before loved, filling with
//     ViewTime, solid once loved); a tap loves / unloves in place.
//   • the EYE (left) — ALWAYS shown as a hide/unhide TOGGLE: a crossed eye (`eye.slash`) on a VISIBLE photo (tap
//     to hide), an open eye (`eye`) on a HIDDEN one (tap to unhide). Mirrors the feed-level `HideButton` exactly.
// The unseen "new" dot no longer REPLACES the heart (they used to share one slot); it rides along as a small
// supplementary pip in the heart's corner while a photo is still unseen, so "new" stays glanceable without ever
// hiding the heart or the eye.
//
//   - `.unseen` — a NEW photo ⇒ the heart PLUS the small supplementary pip. For an INBOUND photo that means not
//     yet grid-watched (dwelt-on) / loved / hidden; for your OWN just-published OUTBOUND photo it stays unseen
//     until you DELIBERATELY re-view it (a 1-up open) — passive top-of-feed dwell does not clear it (C13).
//   - `.seen`   — grid-watched (inbound), loved, or deliberately re-viewed via a 1-up open (and not hidden) ⇒ the
//     heart, no pip.
//   - `.hidden` — hidden from the timeline ⇒ the heart AND the open-eye unhide toggle.
//
// The resolution is a pure function of two orthogonal facts so it is unit-tested without a SwiftUI host.
enum StreamPhotoCornerState: Equatable {
    case unseen
    case seen
    case hidden

    /// Resolve the state from the two orthogonal photo facts (the heart + eye are ALWAYS drawn regardless; this
    /// only picks the supplementary cue and the eye's hide/unhide sense):
    ///   - `hidden` wins (heart + open-eye unhide toggle),
    ///   - then `unseen` (heart + the small supplementary "new" pip),
    ///   - else `seen` (heart, no pip).
    /// `isUnseen` already encodes new + zero-dwell + not-loved + not-hidden (see `StreamViewModel`), so testing
    /// `hidden` first is defensive belt-and-braces rather than strictly load-bearing.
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
/// one-up view). `.trailing` = the always-present heart (plus the supplementary unseen pip while new) on the
/// RIGHT edge; `.leading` = the always-present hide/unhide eye on the LEFT edge. Both vertically centred, at the
/// same 12pt inset the one-up `StreamHeartHUD` / `StreamHideHUD` use, so the grid cell and the one-up read alike.
enum StreamStateEdge { case leading, trailing }

// MARK: - StreamPhotoStateCorner — the shared state cue view (grid / feed / thumb)
//
// ONE component so the render sites read identically. Heart + eye are ALWAYS shown and tappable at every zoom
// level (AF22). `isFeed` picks the presentation:
//   - Feed sizes (feed/1-up + the grid's Feed-level cell): the INTERACTIVE `HeartButton` (tap toggles love, with
//     the 100% pump) and the INTERACTIVE `HideButton` eye (tap hides a visible photo / unhides a hidden one).
//     Both are their own `UIControl` so a tap never selects / opens the photo (the grid's tap arbitration yields
//     to any `UIControl`).
//   - Thumb sizes (zoomed-out grid cell + the cluster thumb): COMPACT glyphs that ALSO consume their own tap
//     (FIX 1). At >=2 columns the cell mounts no interactive `HeartButton`, so a tap on a BARE glyph fell THROUGH
//     the grid's single-tap arbitration (which yields only to a `UIControl`) and opened 1-up instead of loving /
//     hiding / unhiding in place. Each thumb glyph now carries a COMPACT `.streamTapZone` (a real `UIControl`)
//     sized to the glyph footprint — deliberately NOT the Feed-level `max(44, 2×glyph)` floor, whose two edge
//     zones would blanket a ~80-110pt thumb and starve the central body-tap that opens 1-up. So the arbitration
//     finds a control and the tap acts IN PLACE, while a centre body-tap still opens 1-up.
//
// PLACEMENT: `edge` pins ONE control to a vertically-centred screen edge, mirroring the one-up view (Task 2 —
// heart right-centre, eye left). `edge == nil` keeps the default top-trailing corner CLUSTER (the feed/1-up row
// + the cluster thumb still use that — eye + heart, with the unseen pip on the heart, stacked top-right).
struct StreamPhotoStateCorner: View {
    @ObservedObject var model: StreamViewModel
    let id: BlobID
    /// Feed sizes render the interactive controls; thumbs render the compact non-interactive cue.
    var isFeed: Bool = true

    /// EDGE placement (the grid cell, mirroring the one-up view): pins ONE control to a vertically-centred
    /// screen edge — `.trailing` the heart on the RIGHT, `.leading` the hide/unhide eye on the LEFT. `nil`
    /// keeps the default top-trailing corner cluster (the feed/1-up row + cluster thumb still use that).
    var edge: StreamStateEdge? = nil

    /// The heart's footprint at this size — the interactive `HeartButton` is a 22 glyph + 12 tap padding;
    /// the compact thumb heart is a 14 glyph in a 20 box. The supplementary unseen pip rides in the heart's
    /// corner within this footprint (AF22 — it no longer replaces the heart the way the old slot-sharing dot did).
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
    ///   • `.trailing` — the ALWAYS-present heart (plus the small supplementary unseen pip while the photo is new).
    ///   • `.leading` — the ALWAYS-present hide/unhide toggle at EVERY zoom level (AF22). At FEED level the full
    ///     `HideButton` the one-up mounts; on a zoomed-out THUMB the compact eye toggle — both HIDE a visible photo
    ///     and UNHIDE a hidden one straight from the grid, so hide is never gated behind opening the photo first.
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
                eye
                .padding(.leading, edgeInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                // Zoomed-out thumb: the compact hide/unhide eye, now ALWAYS present (AF22 — no longer gated on
                // `state == .hidden`). Its glyph reflects the live hidden state (crossed = visible ⇒ tap to hide,
                // open = hidden ⇒ tap to unhide) and it carries a real tap-consuming `.streamTapZone`, so a tap
                // toggles IN PLACE instead of falling through the grid's single-tap arbitration and opening 1-up.
                eye
                    .padding(.leading, edgeInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    /// The RIGHT-edge control (AF22): the heart is ALWAYS shown so the love state is legible in every state and at
    /// every zoom level. While the photo is still unseen the small supplementary "new" pip rides in the heart's
    /// top-trailing corner — it no longer REPLACES the heart the way the old slot-sharing dot did.
    @ViewBuilder private var heartSide: some View {
        heart
            .overlay(alignment: .topTrailing) {
                if state == .unseen { unseenPip }
            }
    }

    @ViewBuilder private var cluster: some View {
        // AF22 — the eye AND the heart are ALWAYS shown together (no longer heart-only when seen / eye-only when
        // hidden). The eye is a live hide/unhide toggle; the heart shows the love state. While the photo is still
        // unseen the small supplementary "new" pip rides in the heart's corner. (The built-in tap padding on the
        // feed controls spaces them; the compact thumb glyphs get a hair of spacing.)
        HStack(spacing: isFeed ? 0 : 2) {
            eye
            heart
                .overlay(alignment: .topTrailing) {
                    if state == .unseen { unseenPip }
                }
        }
    }

    /// The small supplementary "new" pip that rides in the heart's corner while a photo is still unseen (AF22 — it
    /// no longer replaces the heart). Non-interactive, so it never steals the heart's own tap.
    private var unseenPip: some View {
        let d: CGFloat = isFeed ? 7 : 5
        return Circle().fill(Color.white)
            .frame(width: d, height: d)
            .shadow(color: .white.opacity(0.7), radius: isFeed ? 3 : 2)
            .allowsHitTesting(false)
            .accessibilityIdentifier("stream-unseen-\(id.uuidString.prefix(4))")
    }

    /// PROTOCOL.md §8.22 — when the durable user-state store cannot open, love / hide cannot persist, so the
    /// controls render INERT: visibly dead and NON-accepting of taps (the absence IS the signal; no error flash,
    /// no toast). This is the INERT-AFFORDANCE reading — NOT a tappable control that silently does nothing.
    private var controlsInert: Bool { !model.userStateAvailable }

    @ViewBuilder private var heart: some View {
        if controlsInert {
            HeartGlyph(filled: false, fillFraction: 0, size: isFeed ? 22 : 14)
                .frame(width: slot, height: slot)
                .opacity(0.3)
                .allowsHitTesting(false)
                .accessibilityIdentifier("stream-heart-\(id.uuidString.prefix(4))")
        } else if isFeed {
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
        if controlsInert {
            // INERT (§8.22): the durable store is dead, so the eye is visibly dead and does not accept taps.
            eyeGlyph(size: isFeed ? 20 : 13, hidden: model.isPhotoHidden(id))
                .frame(width: slot, height: slot)
                .opacity(0.3)
                .allowsHitTesting(false)
                .accessibilityIdentifier("stream-hide-\(id.uuidString.prefix(4))")
        } else if isFeed {
            // Feed-level: the SAME always-present hide/unhide toggle the one-up view mounts (`HideButton`) — a real
            // `UIControl` so the grid's single-tap arbitration yields (a SwiftUI Button never surfaces as one). AF22
            // — no longer unhide-only: a tap HIDES a visible photo and UNHIDES a hidden one, with the glyph flipping
            // between the crossed (visible) and open (hidden) eye.
            HideButton(hidden: model.isPhotoHidden(id)) {
                if model.isPhotoHidden(id) { model.unhidePhoto(id) } else { model.hidePhoto(id) }
            }
            .accessibilityIdentifier("stream-hide-\(id.uuidString.prefix(4))")
        } else {
            // Thumb: the compact hide/unhide toggle. FIX 1 — a real tap-consuming `.streamTapZone` (glyph footprint,
            // NOT the Feed 44pt floor which would blanket the thumb) so the tap toggles IN PLACE instead of falling
            // through the grid arbitration and opening 1-up. AF22 — glyph + action reflect the live hidden state:
            // crossed = visible ⇒ hide, open = hidden ⇒ unhide (no longer unhide-only).
            eyeGlyph(size: 13, hidden: model.isPhotoHidden(id))
                .frame(width: slot, height: slot)
                .streamTapZone(diameter: thumbTapDiameter,
                               accessibilityLabel: model.isPhotoHidden(id) ? "Hidden — tap to unhide"
                                                                           : "Tap to hide") {
                    if model.isPhotoHidden(id) { model.unhidePhoto(id) } else { model.hidePhoto(id) }
                }
                .accessibilityIdentifier("stream-hide-\(id.uuidString.prefix(4))")
        }
    }

    /// The eye glyph, styled to match the heart (white + subtle shadow). `hidden` selects the sense, mirroring the
    /// feed-level `HideButton`: an OPEN eye (`eye`) on a hidden photo (tap to reveal), a CROSSED eye (`eye.slash`)
    /// on a visible one (tap to hide).
    private func eyeGlyph(size: CGFloat, hidden: Bool) -> some View {
        Image(systemName: hidden ? "eye" : "eye.slash")
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
    }
}
