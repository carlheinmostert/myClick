import SwiftUI

// MARK: - StreamCellInfoBar — the one-line bottom info bar on every Stream grid cell
//
// Founder-approved (2026-07-12): every Stream grid cell carries a single bottom line that reads, left to right:
//   • the MEDIA-TYPE glyph — `ShutterModeIcon` (photo / video / Live), the SAME glyph family the shutter and
//     the Light Table media chip use, so the three surfaces can never drift into unrelated glyph sets;
//   • the BUCKET POSITION "# / total" — the item's 1-based index within its day-period bucket (Morning /
//     Afternoon / Evening), so bucket boundaries stay legible in the otherwise seamless continuous grid;
//   • the STATE MNEMONIC (trailing) — the shared `StreamPhotoStateCorner` (unseen dot → seen heart → hidden
//     heart + crossed-eye), RELOCATED here from the cell's old top-right corner. At the Feed level it stays the
//     INTERACTIVE heart + unhide eye; on a zoomed-out thumb it is the compact non-interactive cue.
//
// This REPLACES the per-cell top-left "YOURS" tag (redundant with the Outbound / Inbound (Yours) toggle) and
// the top-right state corner. `isFeed` scales the glyph + type sizes and picks the interactive vs compact
// state cue, exactly as the rest of the cell does.
//
// PRIVACY: pure on-device chrome. It reads only the model's in-memory decrypt supply (media kind), the
// already-listed feed order (bucket position), and local review state (the mnemonic) — no protocol, no server
// field, no EXIF/XMP.
struct StreamCellInfoBar: View {
    @ObservedObject var model: StreamViewModel
    let entry: StreamEntry
    /// Feed level (1-up big photo) vs a zoomed-out thumb — scales the glyph + type and the state cue.
    var isFeed: Bool

    /// The Feed-level bar's nominal vertical footprint. `StreamGridCellBody` lifts the metadata bean by this so
    /// the two bottom overlays STACK rather than collide (the interactive heart's slot dominates the height).
    static let feedHeight: CGFloat = 40

    private var glyphSize: CGFloat { isFeed ? 20 : 13 }
    private var typeFont: Font { .system(size: isFeed ? 12 : 9, weight: .semibold) }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: isFeed ? 6 : 3) {
                // X67 — the media-type glyph + "# / total" bucket badge DROP once the grid packs 5+ columns
                // (`model.streamCellBadgesVisible`), so the shrunken thumbs read clean; at 4 columns and wider
                // they stay. Driven by opacity + a short fade (the info bar re-renders on the `@Published`
                // `zoomScale` publish, so the crossing fades at zoom-settle). The trailing state mnemonic is NOT
                // gated — it is the review affordance, not a density badge — and the floating toolbar is untouched
                // (it is not a per-cell overlay and never fades).
                HStack(spacing: isFeed ? 6 : 3) {
                    ShutterModeIcon(mode: model.cellCaptureMode(entry.id), size: glyphSize)
                        .shadow(color: .black.opacity(0.55), radius: 2, x: 0, y: 1)
                    if let pos = model.bucketPosition(of: entry.id) {
                        Text("\(pos.index) / \(pos.total)")
                            .font(typeFont).monospacedDigit()
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.6), radius: 2, x: 0, y: 1)
                            .accessibilityIdentifier("stream-bucketpos-\(entry.id.uuidString.prefix(4))")
                    }
                }
                .opacity(model.streamCellBadgesVisible ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: model.streamCellBadgesVisible)
                Spacer(minLength: 0)
                // The relocated state mnemonic — inline (no top-right corner framing), right-aligned in the bar.
                StreamPhotoStateCorner(model: model, id: entry.id, isFeed: isFeed, inline: true)
            }
            .padding(.horizontal, isFeed ? 8 : 4)
            .padding(.bottom, isFeed ? 6 : 3)
        }
        .accessibilityIdentifier("stream-infobar-\(entry.id.uuidString.prefix(4))")
    }
}
