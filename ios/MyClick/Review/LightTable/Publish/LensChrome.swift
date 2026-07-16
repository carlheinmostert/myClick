import SwiftUI

// MARK: - LensChrome — the chip-polish package's pure presentation + the corner lens label (2026-07-08)
//
// Three small pieces, extracted so the label text logic, the contributing-Clicks resolution, and the
// two-section chip's state->fill mapping are testable without standing up SwiftUI:
//
//   - `LensCornerLabel`         — the "Lens: As Taken" / "Lens: <Click>" label on the photo's bottom-right.
//   - `ContributingClicksContext` — the As Taken popover's list of the photo's contributing Clicks (the
//     recognition context at capture, ADR-0014's provenance set), names resolved locally.
//   - `DestinationChipState`    — the two-section destination chip's state, expressed as SECTION FILLS.
//     ALL chip state lives in section backgrounds (founder-approved chip-two-section mockup): the lens
//     section BRIGHTENS subtly (plus the eye glyph) when active, the LIVE section goes RED when armed,
//     everything else is neutral dark. The chip perimeter never changes with state.
//     (2026-07-08, build 1526: the active lens section is LIQUID GLASS again — but this time reading by its
//     HIGHLIGHTS, not refraction. An earlier flat glass chip failed because the chip sits on the flat dark
//     STREAMS panel with no content to refract, so it read as plain white-on-black. The fix: the SAME slow
//     animated specular sheen as the photo plate (`LensSheen`) + a bright glassy edge + a subtle tint carry
//     the glass read, so the trigger chip and the photo effect feel like one glass object.)
//
// `LensCornerLabelView` at the bottom is the SwiftUI rendering of the label + its anchored popover.

/// The liquid-glass SPECULAR SHEEN math, shared by the active-lens PHOTO plate (`LensSheenOverlay` in
/// LightTableView) and the active-lens CHIP section (`StreamChip`'s glass in PublishBandRack) — a single soft
/// white band sweeping diagonally on a slow loop, so the photo effect and its trigger chip read as the SAME
/// glass object. Pure math + a `Gradient` factory (no view state), so both call sites drive it from a
/// `TimelineView(.animation)` tick.
enum LensSheen {
    /// Seconds for one full diagonal sweep — a calm shimmer, not a strobe.
    static let period: TimeInterval = 3.4
    /// Half-width of the bright band as a fraction of the sweep axis — a soft, feathered streak.
    static let band: CGFloat = 0.16

    /// The sweep phase in 0...1 from the wall clock — deterministic per tick.
    static func phase(at date: Date) -> CGFloat {
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
        return CGFloat(t / period)
    }

    /// A diagonal gradient with a single soft white band whose centre travels from just off the top-left
    /// (-band) to just off the bottom-right (1+band) as `phase` goes 0→1, so the streak fully enters and
    /// exits. `peak` is the white opacity at the band centre. Stops are clamped to 0...1 and kept ascending.
    static func gradient(phase: CGFloat, peak: Double) -> Gradient {
        let centre = phase * (1 + 2 * band) - band
        let lo = min(max(centre - band, 0), 1)
        let mid = min(max(centre, 0.0002), 0.9998)
        let hi = min(max(centre + band, 0), 1)
        var stops: [Gradient.Stop] = [.init(color: .clear, location: 0)]
        if lo > 0.0001 { stops.append(.init(color: .clear, location: lo)) }
        stops.append(.init(color: .white.opacity(peak), location: mid))
        if hi < 0.9999 { stops.append(.init(color: .clear, location: hi)) }
        stops.append(.init(color: .clear, location: 1))
        return Gradient(stops: stops)
    }
}

/// The corner lens label on the centred photo (bottom-right, always present while the publish surface is
/// mounted). Default reads "Lens: As Taken" with the value underlined (the tap affordance for the
/// contributing-Clicks popover); an active lens reads "Lens: <Click name>" with no underline and no popover.
struct LensCornerLabel: Equatable {
    /// The active lens's display name; nil = no lens (your copy, exactly as taken).
    let activeLensName: String?

    static let prefix = "Lens:"
    static let asTakenValue = "As Taken"

    var value: String { activeLensName ?? Self.asTakenValue }
    var isAsTaken: Bool { activeLensName == nil }
    /// The subtle SOLID underline rides ONLY the tappable default value — an active lens name is plain.
    var underlinesValue: Bool { isAsTaken }
    /// The contributing-Clicks popover opens ONLY from the As Taken label, never from an active lens name.
    var opensContextPopover: Bool { isAsTaken }
}

/// The As Taken popover's content: the photo's contributing Clicks BY NAME — the recognition context at
/// capture (Mode A: the photographer's premises-filtered union; Mode B: the single import Click), resolved
/// locally from the frame's opaque Click ids. A photo with no recorded context says so plainly.
struct ContributingClicksContext: Equatable {
    let names: [String]

    /// Founder voice — honest about the gap, never alarming.
    static let emptyLine = "No Click context recorded for this photo."
    static let header = "Recognising at capture"

    var isEmpty: Bool { names.isEmpty }

    init(contributingClickIDs: [UUID], resolveName: (UUID) -> String) {
        names = contributingClickIDs.map(resolveName)
    }
}

/// The two-section destination chip's state -> section-fill mapping. ONE rounded rect per Click, split by a
/// hairline: the LENS section (left, 2/3 — name + recognised-count + eye glyph) and the LIVE section (right,
/// 1/3, full height). ALL STATE IN SECTION BACKGROUNDS: the active lens section is LIQUID GLASS (`LensChipGlass`
/// — the same glass object as the photo, reading by its animated specular sheen + glassy edge) plus the eye
/// glyph + white text; red = armed live (the single deliberate colour exception alongside blue = action);
/// neutral dark = off. The perimeter is a static hairline that NEVER changes with state — no rings.
struct DestinationChipState: Equatable {
    let lensActive: Bool
    let armed: Bool

    enum Fill: Equatable {
        case neutral      // dark, inert
        case lensBright   // the active lens: liquid glass (animated sheen + glassy edge) + white text + eye
        case liveRed      // armed for publish — red = live
    }

    var lensSectionFill: Fill { lensActive ? .lensBright : .neutral }
    var liveSectionFill: Fill { armed ? .liveRed : .neutral }
    /// The small eye glyph beside the name, visible only while this lens is active. AF50 — the chip no longer
    /// reserves the glyph's slot while inactive (that reserved space read as a dead gap after the face on every
    /// inactive pill), so activation CAN reflow the chip row. Rare in practice — the lens is radio, so one chip
    /// takes the slot as another returns it — and it rides the existing toggle animation.
    var showsEyeGlyph: Bool { lensActive }
}

// MARK: - LensCornerLabelView — the rendered label + anchored contributing-Clicks popover

/// White text on a subtle scrim, bottom-right of the photo. Tapping the underlined "As Taken" opens a small
/// anchored popover listing the contributing Clicks; tap-away dismisses. An active lens name is not tappable.
struct LensCornerLabelView: View {
    let label: LensCornerLabel
    let context: ContributingClicksContext

    @State private var showingContext = false

    var body: some View {
        HStack(spacing: 4) {
            Text(LensCornerLabel.prefix)
                .foregroundStyle(.white.opacity(0.55))
            Text(label.value)
                .foregroundStyle(.white)
                .underline(label.underlinesValue, color: .white.opacity(0.7))
        }
        .font(.system(size: 11.5, weight: .medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Color.black.opacity(0.55),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard label.opensContextPopover else { return }
            showingContext = true
        }
        .popover(isPresented: $showingContext, arrowEdge: .bottom) {
            ContributingClicksPopoverContent(context: context)
                .presentationCompactAdaptation(.popover)
        }
        .accessibilityIdentifier("lt-lens-corner-label")
        .accessibilityLabel("Lens: \(label.value)")
    }
}

/// The popover body: contributing Click names one per row, or the plain no-context line.
private struct ContributingClicksPopoverContent: View {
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
                    Text(name)
                        .font(.system(size: 14, weight: .medium))
                }
            }
        }
        .padding(14)
        .frame(minWidth: 180, alignment: .leading)
        .accessibilityIdentifier("lt-lens-context-popover")
    }
}
