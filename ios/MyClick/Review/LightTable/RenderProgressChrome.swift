import SwiftUI

/// The chrome a clip wears while it renders: a progress line tracing the edge of the picture, and the two
/// controls that let the photographer do something about it.
///
/// WHY IT EXISTS. Carl was trapped on device by a 3758-frame clip: it occupied the render worker, every clip he
/// recorded afterwards queued behind it and would not render, and he had no way out — no pause, no cancel, no
/// discard, and force-quitting restarts the whole render because nothing was checkpointed. His words for the
/// fix: a progress bar line going around the video, with pause/continue and cancel surfaced as overlaid icons,
/// in both the Strip and the Loupe.
///
/// WHY A RING RATHER THAN A BAR ACROSS THE MIDDLE. A bar floating over the picture competes with the picture,
/// and this session has already spent a build on exactly that mistake — the loupe's centre play disc sits on top
/// of faces and made them untappable (A-T50). Tracing the edge leaves the whole frame clear.
///
/// The geometry here is pure and unit-tested. A ring drawn against the wrong rectangle is the kind of thing that
/// looks fine on one device and wrong on every other, and there is no simulator preview of the Light Table to
/// catch it.
enum RenderProgressChrome {

    /// Stroke width of the progress line, in points. Thin enough not to read as a border, thick enough to see
    /// at strip scale.
    static let lineWidth: CGFloat = 3

    /// Corner radius the line follows. Matches the plate's own rounding so the line looks like part of the tile
    /// rather than a rectangle laid on top of it.
    static let cornerRadius: CGFloat = 14

    /// Diameter of each control button's tap target. 44 is Apple's minimum and this is the floor, not a
    /// preference — these sit on a moving picture and get pressed in a hurry.
    static let controlDiameter: CGFloat = 44

    /// How far the control row sits above the bottom edge, in points.
    static let controlBottomInset: CGFloat = 12

    /// Clamp a raw progress fraction for drawing. A worker that has not reported yet gives 0, which draws
    /// nothing — honestly "no work done" rather than a fabricated sliver. Anything non-finite draws nothing too,
    /// because a NaN trim silently blanks the whole shape and would read as "finished".
    static func drawableFraction(_ raw: Double) -> CGFloat {
        guard raw.isFinite else { return 0 }
        return CGFloat(min(max(raw, 0), 1))
    }

    /// Where PAUSE sits — the centre of the picture, like any video player (A57, Carl 2026-08-06).
    ///
    /// THE OLD COMMENT HERE ARGUED THE OPPOSITE and it was wrong for this surface, so it is corrected rather
    /// than cited: it said the centre is where faces are and a control parked there is the A-T50 defect. That
    /// was earned in the LOUPE, where the user taps faces to reveal or re-blur them. A RENDERING tile has no
    /// face interaction at all — `openInspect` refuses to open one and `frameView` forces its `isCurrent`
    /// false — so a centred control here blocks nothing that exists.
    ///
    /// `picture` is the PICTURE APERTURE, never the plate (A55). The plate includes the film border, and
    /// centring in it puts the control low and off the photo.
    static func pauseCentre(in picture: CGSize) -> CGPoint {
        CGPoint(x: picture.width / 2, y: picture.height / 2)
    }

    /// Where DISCARD sits until the swipe replaces it (A56). Bottom-centre OF THE PICTURE — inside the photo,
    /// clear of the film border and of the Lens / Provenance band that the plate-space version collided with
    /// (A49). This position is interim: Carl's call is that a rendering clip is thrown away by swiping it up
    /// through the layers like any other capture, at which point this control and its constant both go.
    static func discardCentre(in picture: CGSize) -> CGPoint {
        CGPoint(x: picture.width / 2,
                y: max(controlDiameter / 2, picture.height - controlBottomInset - controlDiameter / 2))
    }

    /// True when the picture is too small to carry the controls without covering most of it. A strip thumbnail at
    /// the far end of the filmstrip is a few dozen points across; two 44pt buttons on it would be absurd, so the
    /// ring goes on alone and the controls appear only where there is room for them.
    ///
    /// Takes the PICTURE APERTURE now, not the plate (A55) — the plate is bigger by the border, so measuring it
    /// admitted controls onto tiles whose actual photo could not carry them.
    static func pictureCanCarryControls(_ picture: CGSize) -> Bool {
        picture.width >= controlDiameter * 3 && picture.height >= controlDiameter * 2.5
    }
}

/// The progress line itself, tracing the edge of the picture.
///
/// Starts at top-centre and runs clockwise, which is the direction a clock hand moves and therefore the one
/// people read as elapsing. `trim` on a rounded rectangle gives the whole path for free.
struct RenderProgressRing: View {
    let fraction: Double

    var body: some View {
        let drawn = RenderProgressChrome.drawableFraction(fraction)
        ZStack {
            // The unfilled track, so the line reads as a proportion rather than a stray mark. Faint: it is the
            // background of a background.
            RoundedRectangle(cornerRadius: RenderProgressChrome.cornerRadius, style: .continuous)
                .stroke(.white.opacity(0.18), lineWidth: RenderProgressChrome.lineWidth)
            RoundedRectangle(cornerRadius: RenderProgressChrome.cornerRadius, style: .continuous)
                .trim(from: 0, to: drawn)
                .stroke(.white, style: StrokeStyle(lineWidth: RenderProgressChrome.lineWidth,
                                                   lineCap: .round))
                // Rotate so the line begins at TOP-CENTRE. A rounded rectangle's path starts mid-right edge,
                // which reads as an arbitrary place for work to begin.
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.25), value: drawn)
        }
        .allowsHitTesting(false)   // the line is information; it must never eat a tap meant for the picture
        .accessibilityHidden(true) // the tile's own label already states the percentage
    }
}

/// One control, on its own dark disc so it is legible over whatever frame happens to be underneath.
///
/// THEY ARE NO LONGER A ROW (A57). Pause is centred on the picture like a player's; discard keeps the bottom
/// until the swipe replaces it. A shared `HStack` could not express two different homes, and pairing them also
/// implied they are peers — one sets work aside, the other destroys a capture.
struct RenderControlIcon: View {
    let system: String
    let label: String
    let action: () -> Void

    var body: some View { button(system: system, label: label, action: action) }

    private func button(system: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(.black.opacity(0.55))
                Image(systemName: system)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: RenderProgressChrome.controlDiameter,
                   height: RenderProgressChrome.controlDiameter)
        }
        .buttonStyle(.plain)
        // OWN THE TAP WHERE DRAWN, and only there. The house rule this session has already broken once: the
        // loupe's play control sat on a full-screen transparent layer that swallowed every tap on the glass.
        .contentShape(Circle())
        .accessibilityLabel(label)
    }
}
