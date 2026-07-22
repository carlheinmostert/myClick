// MyClick/Review/LightTable/LightTableControlBand.swift
//
// THE LIGHT TABLE CONTROL BAND (feat/lt-overlay-band). Moves the Light Table's system chrome OFF the centred
// photo and into ONE static band directly BELOW it, so the picture is a clean editing canvas carrying only the
// content-anchored face markers. The band ALWAYS shows the Lens + Provenance tap-to-popup labels (left) and a
// merged Status chip (right); for VIDEO / LIVE items it GROWS a playback row on top (play/pause + a full-width
// scrubber) — one continuous band with an internal seam.
//
// TWO COORDINATED PIECES, ONE GEOMETRY. The band is drawn as a ROOT overlay (a sibling of the filmstrip, not a
// plate descendant) so the strip's `.highPriorityGesture(drag)` can never starve its buttons/scrubber — the
// same reason the in-aperture play/pause is a root overlay (EmbeddedVideoPlayPauseChrome / build 1594). The
// centred plate meanwhile RESERVES the band's height at the bottom of its picture aperture so the photo lifts
// to make room. Both the reserved space and the overlay frame come from `LightTableControlBandLayout`, from the
// SAME numbers, so they cannot drift.

import AVFoundation
import SwiftUI

// MARK: - Pure models (testable without SwiftUI)

/// Which playback controls the band grows for the centred item. Resolved purely from the frame's media flags
/// (never from surface readiness), so the band's height is stable per frame and never jumps as a movie loads.
enum ControlBandPlaybackKind: Equatable {
    case none      // still photo — no playback row
    case video     // plain video — play/pause + a seek scrubber
    case live      // Live Photo — play/pause + a look-only scrubber (key-photo commits live in the loupe prompt)

    static func resolve(isVideo: Bool, isLivePhoto: Bool, isRendering: Bool) -> ControlBandPlaybackKind {
        guard !isRendering else { return .none }   // mid-render: not yet playable, no transport
        if isLivePhoto { return .live }            // Live wins — a Live frame also carries isVideo == true
        if isVideo { return .video }
        return .none
    }

    var showsPlaybackRow: Bool { self != .none }
}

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

/// Band vertical layout — heights + the root-overlay frame over the reserved bottom strip of the centred plate.
/// PURE so the reserved space (inside the plate) and the interactive overlay (outside the filmstrip's pan) are
/// computed from the SAME numbers and can never separate.
enum LightTableControlBandLayout {
    /// The always-present row (Lens · Provenance … Status). Device-tunable.
    static let baseRowHeight: CGFloat = 34
    /// The playback row (play/pause + scrubber) that video / live grow on top. Device-tunable.
    static let playbackRowHeight: CGFloat = 44
    /// The internal hairline between the two rows ("one continuous band with an internal seam").
    static let seam: CGFloat = 1

    static func bandHeight(playback: ControlBandPlaybackKind) -> CGFloat {
        playback.showsPlaybackRow ? playbackRowHeight + seam + baseRowHeight : baseRowHeight
    }

    /// The band spans the plate's picture APERTURE width (plate width minus the two black gutters), so it lines
    /// up exactly under the photo, not under the film sprocket margins.
    static func bandWidth(plateSize: CGSize, gutter: CGFloat) -> CGFloat {
        max(0, plateSize.width - 2 * gutter)
    }

    /// The band's centre Y as an offset from SCREEN CENTRE, matching the reserved strip at the aperture bottom of
    /// the centred plate. `plateCentreOffsetY` is the strip's `centreOffset` (the plate is centred then lifted by
    /// it — the same value the in-aperture play/pause offsets by). aperture bottom (from the plate centre) =
    /// plateHeight/2 − rebate; the band's centre sits half a band above that edge.
    static func bandCentreOffsetY(plateCentreOffsetY: CGFloat, plateSize: CGSize,
                                  rebate: CGFloat, bandHeight: CGFloat) -> CGFloat {
        let apertureBottomFromPlateCentre = plateSize.height / 2 - rebate
        return plateCentreOffsetY + apertureBottomFromPlateCentre - bandHeight / 2
    }
}

// MARK: - Status chip (merged counter + media glyph + state dot)

/// The RIGHT-hand chip: the media-type shutter glyph, the `index / total` counter, and the per-photo state dot,
/// merged into ONE chip — the on-photo `NegativeTrimFrame.numberChip` (glyph + counter) plus the state dot,
/// relocated off the picture. Subtle chip background so it reads as one control on the band's dark surface.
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

// MARK: - Compact play/pause (band-sized)

/// A band-sized play/pause. The in-aperture `EmbeddedVideoPlayPauseControl` is a 56pt centre-of-photo control;
/// the band needs a compact one, so this is its small sibling — same accessibility identifiers
/// (`EmbeddedVideoPlayPauseChrome.accessibilityIdentifier`) so automation still finds it.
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

// MARK: - Playback rows

/// Plain-video playback row: play/pause + a full-width seek scrubber over the strip's `EmbeddedRenderMovieController`.
/// Disabled until the obscured render movie is loaded (honest — never a fake transport).
struct BandVideoPlaybackRow: View {
    @ObservedObject var controller: EmbeddedRenderMovieController

    @State private var scrub: Double = 0
    @State private var isScrubbing = false

    var body: some View {
        HStack(spacing: 10) {
            BandPlayPauseButton(isPlaying: controller.isPlaying, surface: .strip,
                                onToggle: { controller.togglePlayPause() })
            ExclusiveScrubSlider(
                value: $scrub,
                range: 0...max(controller.durationSeconds, 0.01),
                onEditingChanged: { editing in
                    isScrubbing = editing
                    controller.setScrubbing(editing)
                },
                onValueChanged: { controller.seek(to: $0) })
                .frame(height: 30)
                .accessibilityIdentifier("lt-band-video-scrub")
        }
        .disabled(!controller.isReady)
        .opacity(controller.isReady ? 1 : 0.5)
        .onAppear { scrub = controller.currentSeconds }
        .onChange(of: controller.currentSeconds) { _, s in if !isScrubbing { scrub = s } }
    }
}

/// Live-Photo playback row (X34): backed by a REAL `EmbeddedRenderMovieController` (an `AVPlayer` over the
/// decrypted obscured render movie), EXACTLY like `BandVideoPlaybackRow`. The bar range is the movie's TRUE
/// duration and the play/pause button drives the same controller, so pressing play SWEEPS the bar across the real
/// ~1.5s timeline (no more `@State duration = 1` placeholder with a silent `try?` fallback).
///
/// SCRUBBING IS LOOKING, NEVER COMMITTING (OCD55, founder ruling). The scrubber only moves the displayed frame
/// on the obscured render movie — never the sealed original — and lifting the finger PARKS the display on that
/// frame and writes NOTHING. The stored key photo is allowed to diverge from the parked frame; that divergence
/// is the documented model, not drift to "fix". The ONLY key-photo commit path is the loupe's explicit prompt
/// (`LoupeKeyPhotoPrompt`: Make Key Photo / Reset). This row used to call `session.setKeyPhoto` on scrub-END,
/// which silently swapped the developed key still out from under a face blurred on the old still — the
/// zero-intent arm of the OCD55 leak. Whether the band grows its own prompt is a question deliberately parked
/// with the founder; until answered the band stays look-only. `scrubEditingChanged` is the seam
/// `BandLiveScrubLookOnlyTests` drives to pin the absence.
///
/// The X5 press-and-hold `PHLivePhotoView` motion preview stays a SEPARATE Apple-style tactile preview on
/// `stripLiveAperture`; only this scrubber + its play button ride the AVPlayer controller.
/// Disabled until the render movie is loaded (honest — never a fake transport).
struct BandLivePlaybackRow: View {
    /// Frame identity + session stay on the row for two reasons: the guard test drives `scrubEditingChanged`
    /// against a real store-backed session to prove scrub-end commits nothing, and a future founder-approved
    /// band prompt (the parked question above) would commit through exactly these. They must NOT be wired back
    /// into the scrub path itself.
    let frameID: UUID
    let session: LightTableSession
    @ObservedObject var controller: EmbeddedRenderMovieController
    let currentTimeSeconds: Double?
    let isFullResShutter: Bool

    @State private var scrub: Double = 0
    @State private var isScrubbing = false

    var body: some View {
        HStack(spacing: 10) {
            BandPlayPauseButton(isPlaying: controller.isPlaying, surface: .strip,
                                onToggle: { controller.togglePlayPause() })
                .disabled(!controller.isReady)
                .opacity(controller.isReady ? 1 : 0.5)
            ExclusiveScrubSlider(
                value: $scrub,
                range: 0...max(controller.durationSeconds, 0.01),
                onEditingChanged: { scrubEditingChanged($0) },
                onValueChanged: { controller.seek(to: $0) })
                .frame(height: 30)
                .accessibilityIdentifier("lt-band-live-scrub")
        }
        .onAppear { scrub = currentTimeSeconds ?? controller.currentSeconds }
        // Follow the real play-head (and the settled restored key position) unless the finger owns the scrub.
        .onChange(of: controller.currentSeconds) { _, s in if !isScrubbing { scrub = s } }
        // A fresh render movie loaded (paged to a new Live frame): snap the bar to that frame's key.
        .onChange(of: controller.loadedFrameID) { _, _ in scrub = currentTimeSeconds ?? 0 }
        // Reflect an external key-photo pick, made through the loupe's explicit prompt (the only commit path),
        // while idle; never mid-scrub / mid-play.
        .onChange(of: currentTimeSeconds) { _, new in
            if !isScrubbing, !controller.isPlaying { scrub = new ?? 0 }
        }
    }

    /// The scrub lifecycle, extracted as the testable seam for the look-only law (OCD55). Scrub-END
    /// (`editing == false`) parks the display on the frame under the finger and deliberately performs NO
    /// session call — restoring the old scrub-end `session.setKeyPhoto(id:timeSeconds:)` auto-commit here is
    /// the leak trigger, and `BandLiveScrubLookOnlyTests` fails by name if it comes back.
    @MainActor
    func scrubEditingChanged(_ editing: Bool) {
        isScrubbing = editing
        controller.setScrubbing(editing)
    }
}

// MARK: - The assembled band

/// The static control band under the centred photo. `playbackRow` is supplied by the host (video / live) so this
/// view stays free of the surface controllers; when nil, only the base row shows.
struct LightTableControlBand<Playback: View>: View {
    let lens: (label: LensCornerLabel, context: ContributingClicksContext)?
    let provenance: ProvenanceOverlaySummary?
    let statusCounter: String
    let statusMode: CaptureMode
    let statusDot: LightTableStatusDot
    let playbackKind: ControlBandPlaybackKind
    @ViewBuilder var playbackRow: () -> Playback

    var body: some View {
        VStack(spacing: 0) {
            if playbackKind.showsPlaybackRow {
                playbackRow()
                    .frame(height: LightTableControlBandLayout.playbackRowHeight)
                    .padding(.horizontal, 10)
                Rectangle()                              // the internal seam
                    .fill(.white.opacity(0.12))
                    .frame(height: LightTableControlBandLayout.seam)
            }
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
            .padding(.horizontal, 10)
        }
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(.white.opacity(0.08), lineWidth: 1))
        .accessibilityIdentifier("lt-control-band")
    }
}
