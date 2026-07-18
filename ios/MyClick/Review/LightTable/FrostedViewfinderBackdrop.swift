import SwiftUI

/// The frosted live-viewfinder backdrop the Light Table plate floats over. It draws the current live
/// frame (`ViewfinderModel.livePreview.displayImage`) blurred, with a soft top/bottom edge glow, so the table reads
/// as resting on the camera the photographer just shot from. Opaque (`blur(opaque:)` + a black base) so
/// the plate's shadow lands on something solid; when there is no live frame it is plain black.
///
/// TWO TREATMENTS (issue #216):
///   - `.glassCard` (DEFAULT) — the original look tuned to sit BEHIND a glass plate / card: a light
///     blur, a slight BRIGHTEN, a white sheen overlay, and top/bottom white edge glows. Used by the Light
///     Table and the card screens. This is the default so every existing call site stays byte-identical.
///   - `.viewfinder` — the look for the LIVE CAMERA letterbox bars: a HEAVIER blur, NO brighten, NO white
///     sheen, NO edge glow, and a meaningful DARKEN, so the bars clearly recede and the centred sharp
///     picture is the subject (the Apple Camera look). Fed the SAME obscured `displayImage`.
///
/// PRIVACY: the `frame` is always the already-OBSCURED display frame — never a raw camera buffer. A face
/// blurred in the centre stays blurred wherever this backdrop paints it.
///
/// LEGIBILITY: the `.glassCard` backdrop is a light-blurred, slightly BRIGHTENED continuation of the camera
/// frame, so text laid straight onto it (section headers, the footer paragraphs floating between the dark
/// card panels) reads as "white-on-light-blur" — hard to read. Such on-backdrop text uses the shared
/// `View.onFrostedBackdrop(_:)` treatment (Theme.swift). That treatment is a plain dark-grey foreground
/// (`CardSurfacePalette.panel`) — NOT the OS `.ultraThinMaterial` chip + vibrancy this comment used to
/// claim, which was tried and replaced because `.secondary` vibrancy washed out to illegible on the bright
/// frosted feed. Still monochrome, still no per-frame cost. Text INSIDE the dark `CardPlate` panels stays
/// white as-is — it's already legible on the solid grey.
///
/// LIVENESS: this backdrop is fed the last frame the camera published, and the camera deliberately STOPS
/// publishing while a card screen covers it (see `SurfaceCoverage.swift`), so behind an open card screen
/// this is a frozen frame rather than a 1 Hz drift. That is the approved trade for a smooth scroll.
struct FrostedViewfinderBackdrop: View {
    enum Treatment {
        /// Behind a glass plate / card: light blur, slight brighten, white sheen + edge glow.
        case glassCard
        /// Live-camera letterbox bars: heavier blur, no brighten, no sheen, a meaningful darken.
        case viewfinder
    }

    let frame: CGImage?
    var treatment: Treatment = .glassCard

    private var blurRadius: CGFloat { treatment == .viewfinder ? 34 : 16 }
    /// Apple-style heavy darken for the viewfinder bars so the centred sharp picture pops; none for cards.
    private var dim: Double { treatment == .viewfinder ? 0.45 : 0 }
    private var brighten: Double { treatment == .viewfinder ? 0 : 0.06 }
    private var showsSheen: Bool { treatment == .glassCard }

    var body: some View {
        ZStack {
            Color.black
            if let frame {
                Image(decorative: frame, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: blurRadius, opaque: true)
                    .brightness(brighten)
                    .saturation(0.85)
                    .overlay(showsSheen ? Color(white: 0.92).opacity(0.18) : Color.clear)
                    // Apple-style darken: a black scrim over the blurred continuation so the bars recede.
                    // Non-hit-testing so it never blocks anything layered above. Zero for the glass-card case.
                    .overlay(Color.black.opacity(dim).allowsHitTesting(false))
            }
            if showsSheen {
                VStack {
                    LinearGradient(colors: [Color.white.opacity(0.30), .clear],
                                   startPoint: .top, endPoint: .bottom).frame(height: 150)
                    Spacer()
                    LinearGradient(colors: [.clear, Color.white.opacity(0.30)],
                                   startPoint: .top, endPoint: .bottom).frame(height: 150)
                }
            }
        }
        .ignoresSafeArea()
    }
}
