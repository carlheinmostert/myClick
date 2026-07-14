import SwiftUI

// MARK: - StreamCellInfoBar — the one-line bottom info bar on every Stream grid cell
//
// Founder-approved (2026-07-12, revised 2026-07-14): every Stream grid cell carries a single bottom line that
// reads, left to right:
//   • the MEDIA-TYPE glyph — `ShutterModeIcon` (photo / video / Live), the SAME glyph family the shutter and
//     the Light Table media chip use, so the three surfaces can never drift into unrelated glyph sets. X67: the
//     glyph FADES once the grid packs 5+ columns (`model.streamCellBadgesVisible`) so the shrunken thumbs read
//     clean; at 4 columns and wider it stays.
//   • the STATE MNEMONIC (trailing) — the shared `StreamPhotoStateCorner` (unseen dot → seen heart → hidden
//     heart + crossed-eye), RELOCATED here from the cell's old top-right corner. At the Feed level it stays the
//     INTERACTIVE heart + unhide eye; on a zoomed-out thumb it is the compact non-interactive cue. NOT gated by
//     the X67 density fade — it is the review affordance, not a density badge.
//
// The per-cell BUCKET POSITION "# / total" that used to sit between the glyph and the mnemonic is RETIRED
// (2026-07-14): bucket boundaries are now shown by the CURRENT-GROUP SPOTLIGHT — the grid lights the bucket at
// the top of the viewport and recedes the rest (see `StreamGroupSpotlight` + `StreamViewModel.spotlightTreatment`),
// a continuous visual cue rather than a per-cell number.
//
// This REPLACES the per-cell top-left "YOURS" tag (redundant with the Outbound / Inbound (Yours) toggle) and
// the top-right state corner. `isFeed` scales the glyph size and picks the interactive vs compact state cue,
// exactly as the rest of the cell does.
//
// PRIVACY: pure on-device chrome. It reads only the model's in-memory decrypt supply (media kind) and local
// review state (the mnemonic) — no protocol, no server field, no EXIF/XMP.
struct StreamCellInfoBar: View {
    @ObservedObject var model: StreamViewModel
    let entry: StreamEntry
    /// Feed level (1-up big photo) vs a zoomed-out thumb — scales the glyph and picks the state cue.
    var isFeed: Bool

    /// The Feed-level bar's nominal vertical footprint. `StreamGridCellBody` lifts the metadata bean by this so
    /// the two bottom overlays STACK rather than collide (the interactive heart's slot dominates the height).
    static let feedHeight: CGFloat = 40

    private var glyphSize: CGFloat { isFeed ? 20 : 13 }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: isFeed ? 6 : 3) {
                // X67 — the media-type glyph FADES once the grid packs 5+ columns (`model.streamCellBadgesVisible`)
                // so the shrunken thumbs read clean; at 4 columns and wider it stays. The per-cell "# / total"
                // bucket badge that used to sit beside it is RETIRED (the current-group spotlight replaces it).
                ShutterModeIcon(mode: model.cellCaptureMode(entry.id), size: glyphSize)
                    .shadow(color: .black.opacity(0.55), radius: 2, x: 0, y: 1)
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
