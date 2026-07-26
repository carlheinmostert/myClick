// MyClick/Review/LightTable/LightTableControlBand.swift
//
// THE LIGHT TABLE CONTROL BAND (feat/lt-overlay-band). Gathers the Light Table's system chrome out of the
// photo's corners into ONE static band on the picture's bottom edge, so the rest of the frame is a clean
// editing canvas carrying only the content-anchored face markers. The band is ONE row for EVERY media type:
// the Lens + Provenance tap-to-popup labels (left) and a merged Status chip (right). Since C3 (below) it lies
// ON the picture under a soft scrim and takes no space from it.
//
// C5 (Carl 2026-07-26, the standing set-vs-photo rule): THE BAND CARRIES NO PLAYBACK TRANSPORT. The FILMSTRIP
// owns the SET of photos (import, shred, publish); the LOUPE owns the PHOTO — every edit and every transport.
// The band used to GROW a second row (play/pause + a full-width scrubber, joined by an internal hairline seam)
// for a plain video; AN12 / AN-T6 had already taken that row away from Live Photos on 2026-07-22, and C5 takes
// it away from plain video too, so the whole two-row mechanism — the playback-kind resolver, the row height and
// the seam — is gone rather than left as one-case scaffolding.
//
// WHAT PLAYS A STRIP MOVIE NOW, none of it chrome:
//   - plain video: AUTOPLAYS when its plate is centred, and TAPPING THE CENTRED PLATE toggles play/pause
//     (AN35 / AN-T9 — `StripVideoFocusPlayback`, wired in `LightTableView`). The plate tap is the only way to
//     pause a strip video without opening the loupe.
//   - Live Photo: LONG-PRESS plays through once, then returns to the key still (`StripLivePressCatcher` /
//     `LivePhotoAperturePlayback`). Live-only — it is NOT a fallback transport for plain video.
// Scrubbing, seeking and Make Key Photo live in the loupe (`LoupeTransportRow` / `LightTableInspectEditor`).
//
// C3 (Carl 2026-07-26, filmed on device): THE BAND RESERVES NOTHING. IT NEVER RESIZES A PHOTO. Until C3 the
// CENTRED plate reserved the band's height at the bottom of its picture aperture "so the photo lifts to make
// room" — which meant every photo shrank by `bandHeight` the moment it became centred and grew back the moment
// it left, so scrolling the strip made the whole reel pulse. The founder's instruction was literal: "I want no
// photo resize." The band is now a PURE OVERLAY drawn on the picture's bottom edge, on the filmstrip and in the
// loupe alike, and no plate — centred or not — is a different size from any other.
//
// THAT IS WHY THE BAND IS A SCRIM AND NOT A PLATE. It used to be a solid ~72%-black rounded rectangle with a
// hairline stroke, which cost the photo nothing while it sat in reserved film black. Laid straight over the
// picture, that same plate would be a heavy black bar across the bottom of every frame. It is now a soft
// gradient scrim that fades up into the photo (`LightTableControlBandLayout.scrimStops`) — no plate, no outline
// — dark enough under the text to hold Lens / Provenance / the counter legible over a blown-out sky or sand.
//
// THE MOUNT. The band is drawn as a ROOT overlay (a sibling of the filmstrip, not a plate descendant) so the
// strip's `.highPriorityGesture(drag)` can never starve the taps that open its Lens and Provenance popovers —
// the rule that also put the in-aperture play/pause at the root when the band still had interactive transport
// controls to protect (EmbeddedVideoPlayPauseChrome / build 1594). Its frame comes from
// `LightTableControlBandLayout`, which seats it by its BOTTOM edge on the plate's picture-aperture bottom; the
// scrim reaches UP over the picture from there. The scrim itself is non-interactive, so a tap that lands on the
// photo behind it still reaches the picture (face taps, manual masks) — only the labels and the chip take hits.

import SwiftUI

// MARK: - Pure models (testable without SwiftUI)

/// The band's per-photo state dot. The Light Table (pocket review) has no Stream "seen / heart" read-state —
/// pocket photos are pre-publish — so the honest local per-photo signal is KEPT vs still PENDING: a filled dot
/// once the frame is stamped (developed / kept), a hollow ring while it is still rendering. (The Stream's
/// literal unseen→heart→hidden mnemonic does not apply to pocket items; re-point `resolve` if a richer per-photo
/// signal is ever plumbed into `LightTableFrame`.)
enum LightTableStatusDot: Equatable {
    case kept
    case pending

    static func resolve(isKept: Bool) -> LightTableStatusDot { isKept ? .kept : .pending }

    var accessibilityName: String { self == .kept ? "kept" : "pending" }
}

/// Band vertical layout — the row height, the scrim's ramp, and the root-overlay frame seated on the picture's
/// bottom edge. PURE so the seating law and the scrim are regression-checkable without a device.
enum LightTableControlBandLayout {
    /// The base row (Lens · Provenance … Status) — since C5 the band's ONLY row. Device-tunable.
    static let baseRowHeight: CGFloat = 34

    /// The band's TOTAL height — what the root overlay draws. C5: exactly the base row, for stills, Live Photos
    /// and plain video alike, because no media type grows a playback row on the strip any more. It takes no
    /// media argument on purpose: a band height that could vary by media type is precisely the mechanism C5
    /// removed. C3: it is no longer a RESERVE either — nothing subtracts it from a picture aperture; it is the
    /// height of an overlay laid on top of the photo.
    static var bandHeight: CGFloat { baseRowHeight }

    /// The soft scrim's total height, measured UP from the band's bottom edge: the text row plus the fade above
    /// it. Chosen as a little over two rows so the darkening under the labels arrives gradually — a fade shorter
    /// than the row it protects reads as an edge, which is the bar C3 set out to remove.
    static let scrimHeight: CGFloat = 72

    /// The scrim's gradient ramp, top (0) to bottom (1), as black opacities. Values, not a formula, because the
    /// shape is a judgement about legibility and is meant to be read and tuned on device:
    ///   - it must reach ~0.5 by the time it is behind the 11pt labels (locations ~0.6–0.75) so white text holds
    ///     against the worst case, a blown-out sky or sand;
    ///   - it must still be near zero for the top third, or the fade reads as an edge;
    ///   - it never reaches full black — the bottom of the photo must stay visible THROUGH it.
    /// Monotonic non-decreasing, starting at 0 — pinned by test, because a non-monotonic ramp draws a visible
    /// band edge in exactly the place this exists to avoid one.
    static let scrimStops: [(location: CGFloat, opacity: CGFloat)] = [
        (0.00, 0.00),
        (0.18, 0.05),
        (0.34, 0.15),
        (0.48, 0.32),
        (0.62, 0.50),
        (0.80, 0.65),
        (1.00, 0.74),
    ]

    /// The band spans the plate's picture APERTURE width (plate width minus the two black gutters), so it lines
    /// up exactly with the photo, not with the film sprocket margins.
    static func bandWidth(plateSize: CGSize, gutter: CGFloat) -> CGFloat {
        max(0, plateSize.width - 2 * gutter)
    }

    /// THE PLATE'S PICTURE APERTURE — the container `NegativeTrimFrame` hands the photo, and the basis every
    /// projection off the strip reads (the tap un-projection, the marker layer, the score-caption band, the
    /// teleport photo rect). Plate size inset by the film gutter left/right and the rebate top/bottom.
    ///
    /// `isCentrePlate` and `bandVisible` ARE DELIBERATELY IGNORED. They are on the signature so C3's contract is
    /// stated in the type and provable in a test: the centred plate's picture is exactly the same size as every
    /// neighbour's, band up or band down. Before C3 the centred plate subtracted `bandHeight` here — which is
    /// both the pulse the founder filmed AND the reason the drawn picture (aperture minus the reserve) stopped
    /// matching the un-projection basis (the full aperture), so a tap on a face near the bottom of a centred
    /// plate mapped to the wrong image point. One reserve, two defects; deleting it fixes both.
    static func pictureAperture(plateSize: CGSize, gutter: CGFloat, rebate: CGFloat,
                                isCentrePlate: Bool, bandVisible: Bool) -> CGSize {
        CGSize(width: max(0, plateSize.width - 2 * gutter),
               height: max(0, plateSize.height - 2 * rebate))
    }

    /// The band's centre Y as an offset from SCREEN CENTRE, seating the band's BOTTOM edge on the picture
    /// aperture's bottom edge — the bottom of the photo itself. `plateCentreOffsetY` is the strip's
    /// `centreOffset` (the plate is centred then lifted by it — the same value the in-aperture play/pause
    /// offsets by). aperture bottom (from the plate centre) = plateHeight/2 − rebate; the band's centre sits
    /// half a band above that edge, so the band (and the scrim above it) lies ON the picture. Nothing is
    /// reserved for it, and the seating is bottom-pinned, so a taller band reaches further up the photo rather
    /// than pushing anything.
    static func bandCentreOffsetY(plateCentreOffsetY: CGFloat, plateSize: CGSize,
                                  rebate: CGFloat, bandHeight: CGFloat) -> CGFloat {
        let apertureBottomFromPlateCentre = plateSize.height / 2 - rebate
        return plateCentreOffsetY + apertureBottomFromPlateCentre - bandHeight / 2
    }
}

// MARK: - Status chip (merged counter + media glyph + state dot)

/// The RIGHT-hand chip: the media-type shutter glyph, the `index / total` counter, and the per-photo state dot,
/// merged into ONE chip — the on-photo `NegativeTrimFrame.numberChip` (glyph + counter) plus the state dot,
/// relocated out of the picture's corner. Subtle chip background so it reads as one control; it sits on the
/// darkest part of the band's scrim, which is what carries it over a bright photo.
struct LightTableStatusChip: View {
    let counter: String
    let mode: CaptureMode
    let dot: LightTableStatusDot

    var body: some View {
        HStack(spacing: 5) {
            ShutterModeIcon(mode: mode, size: 13, isRecording: false)
                .accessibilityHidden(true)
            Text(counter)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                // X66 — the `index / total` counter must never fold onto two lines. Pin it to one line at its
                // ideal width; the Lens / Provenance labels (already `lineLimit(1)`) truncate instead when the
                // band is tight (the chip carries `.layoutPriority(1)` in the assembled band).
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityHidden(true)
            stateDot
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("lt-band-status-chip")
        .accessibilityLabel(
            "\(CaptureMode.lightTableChipAccessibilityLabel(mode: mode, frameNumber: counter)), \(dot.accessibilityName)")
    }

    /// A small filled dot (kept / stamped) or a hollow ring (pending / rendering). Monochrome — the band is
    /// single-accent chrome; this is a state read, not a colour code.
    private var stateDot: some View {
        Group {
            switch dot {
            case .kept:
                Circle().fill(.white.opacity(0.9))
            case .pending:
                Circle().strokeBorder(.white.opacity(0.55), lineWidth: 1.2)
            }
        }
        .frame(width: 6, height: 6)
    }
}

// MARK: - Lens band label (relocated "Lens: As Taken", tap-to-popup)

/// The LEFT-most label: "Lens: As Taken" (underlined, tappable — opens the contributing-Clicks popover) or
/// "Lens: <Click>" while a lens is active (plain, no popover). Reuses the pure `LensCornerLabel` /
/// `ContributingClicksContext` state; rendered plain-on-band (no chip box — it is a label, not a chip). The
/// popover appears transiently over the image on tap, which is the intended behaviour.
struct LensBandLabel: View {
    let label: LensCornerLabel
    let context: ContributingClicksContext

    @State private var showingContext = false

    var body: some View {
        HStack(spacing: 4) {
            Text(LensCornerLabel.prefix)
                .foregroundStyle(.white.opacity(0.5))
            Text(label.value)
                .foregroundStyle(.white)
                .underline(label.underlinesValue, color: .white.opacity(0.6))
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
        .contentShape(Rectangle())
        .onTapGesture {
            guard label.opensContextPopover else { return }
            showingContext = true
        }
        .popover(isPresented: $showingContext, arrowEdge: .bottom) {
            ContributingClicksPopover(context: context)
                .presentationCompactAdaptation(.popover)
        }
        .accessibilityIdentifier("lt-band-lens-label")
        .accessibilityLabel("Lens: \(label.value)")
    }
}

/// The Lens popover body — contributing Click names one per row, or the plain no-context line (founder voice).
private struct ContributingClicksPopover: View {
    let context: ContributingClicksContext

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if context.isEmpty {
                Text(ContributingClicksContext.emptyLine)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else {
                Text(ContributingClicksContext.header)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.4)
                ForEach(context.names, id: \.self) { name in
                    Text(name).font(.system(size: 14, weight: .medium))
                }
            }
        }
        .padding(14)
        .frame(minWidth: 180, alignment: .leading)
        .accessibilityIdentifier("lt-band-lens-popover")
    }
}

// MARK: - Provenance band label (relocated provenance pill/toggle, tap-to-popup)

/// The Provenance label: always present on the band, tap-to-popup (transient, local state). This retires the old
/// persistent on-photo provenance pill. The floating-toolbar Provenance toggle stays UNCHANGED and still drives
/// `session.showProvenance` for the loupe's provenance overlay; on the strip the band label is the always-on
/// affordance. Shown only when the frame actually carries a provenance stamp.
struct ProvenanceBandLabel: View {
    let summary: ProvenanceOverlaySummary

    @State private var showing = false

    private var content: ProvenancePillContent { ProvenancePillContent(summary: summary) }

    var body: some View {
        Text("Provenance")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white)
            .underline(true, color: .white.opacity(0.6))
            .lineLimit(1)
            .contentShape(Rectangle())
            .onTapGesture { showing.toggle() }
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                ProvenanceBandPopover(content: content)
                    .presentationCompactAdaptation(.popover)
            }
            .accessibilityIdentifier("lt-band-provenance-label")
            .accessibilityLabel(content.accessibilityLabel)
    }
}

/// The Provenance popover body — the same lines the retired pill showed, from the pure `ProvenancePillContent`.
private struct ProvenanceBandPopover: View {
    let content: ProvenancePillContent

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(content.lines.enumerated()), id: \.offset) { _, line in
                Text(line).lineLimit(2).minimumScaleFactor(0.85)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .monospacedDigit()
        .padding(14)
        .frame(minWidth: 200, alignment: .leading)
        .accessibilityIdentifier("lt-band-provenance-popover")
    }
}

// MARK: - Compact play/pause

/// A compact play/pause. The in-aperture `EmbeddedVideoPlayPauseControl` is a 56pt centre-of-photo control; this
/// is its small sibling — same accessibility identifiers (`EmbeddedVideoPlayPauseChrome.accessibilityIdentifier`)
/// so automation still finds it. It was named for the band, which is where it started; since C5 the band grows no
/// playback row and the ONLY caller is the loupe's Live key-photo scrub row (`LivePhotoKeyPhotoScrub`, which
/// passes `surface: .loupe`). It stays here because it is the band file's compact-chrome vocabulary, not because
/// the band still mounts it.
struct BandPlayPauseButton: View {
    let isPlaying: Bool
    let surface: EmbeddedVideoPlayPauseChrome.Surface
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(
            EmbeddedVideoPlayPauseChrome.accessibilityIdentifier(surface: surface, isPlaying: isPlaying))
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}

// MARK: - The scrim (C3 — the soft gradient that replaced the solid plate)

/// The band's backing: black fading UP into the photo, drawn from `LightTableControlBandLayout.scrimStops`.
///
/// NON-INTERACTIVE BY CONTRACT. The band lies on the picture now, so anything in it that takes a hit takes it
/// away from the photo — a face tap, a manual mask placement. Only the Lens and Provenance labels (and the
/// Status chip, which is a read) have shapes; the scrim behind them must not, or the bottom of every photo
/// becomes untappable. The caller applies `allowsHitTesting(false)`; this view adds no shape of its own.
struct LightTableBandScrim: View {
    var body: some View {
        LinearGradient(
            stops: LightTableControlBandLayout.scrimStops.map {
                Gradient.Stop(color: .black.opacity($0.opacity), location: $0.location)
            },
            startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - The assembled band

/// The static control band on the bottom edge of the photo: ONE row, identical for every media type. C5 removed
/// the host-supplied `playbackRow` slot (and with it the `playbackKind` selector and the internal seam) — the
/// band is chrome for the SET's context labels, never a transport, so it stays free of the surface controllers
/// by construction rather than by the host politely passing `EmptyView`.
///
/// C3: it OVERLAYS the picture and reserves nothing (see the file header). The soft scrim is bottom-aligned and
/// TALLER than the row, so it reaches up over the photo and fades out; the row's own text stays inside
/// `baseRowHeight`. The text carries a tight shadow as well as the scrim: over sand or a blown-out sky the
/// gradient alone is a thin margin, and the shadow is what makes the labels read without darkening the whole
/// bottom of the frame.
struct LightTableControlBand: View {
    let lens: (label: LensCornerLabel, context: ContributingClicksContext)?
    let provenance: ProvenanceOverlaySummary?
    let statusCounter: String
    let statusMode: CaptureMode
    let statusDot: LightTableStatusDot
    /// Inset from the band's own left/right edges to its content. The band's WIDTH is the picture's width on
    /// both surfaces (so the scrim's vertical edges land on the photo's edges and are invisible); the text is
    /// inset by this instead. The strip's plate is narrow (10); the loupe is full-glass and breathes wider (22).
    var contentInset: CGFloat = 10

    var body: some View {
        HStack(spacing: 12) {
            if let lens {
                LensBandLabel(label: lens.label, context: lens.context)
            }
            if let provenance {
                ProvenanceBandLabel(summary: provenance)
            }
            Spacer(minLength: 8)
            // X66 — give the Status chip layout priority so it holds its one-line `index / total` and the
            // Lens / Provenance labels give way (truncate) when the aperture is narrow.
            LightTableStatusChip(counter: statusCounter, mode: statusMode, dot: statusDot)
                .layoutPriority(1)
        }
        .frame(height: LightTableControlBandLayout.baseRowHeight)
        .padding(.horizontal, contentInset)
        // Legibility over the worst case (a blown-out sky). Applied BEFORE the scrim so it shadows the text and
        // the chip, not the gradient.
        .shadow(color: .black.opacity(0.65), radius: 2.5, y: 0.5)
        .background(alignment: .bottom) {
            LightTableBandScrim()
                .frame(height: LightTableControlBandLayout.scrimHeight)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("lt-control-band")
    }
}
