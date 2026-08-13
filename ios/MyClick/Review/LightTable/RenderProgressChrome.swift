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
///
/// "IN BOTH THE STRIP AND THE LOUPE" IS FINALLY TRUE (A48). It was the spec from the start and only the strip
/// ever got it: `renderProgressOverlay` is private to `LightTableView` and mounted on the strip plate, so paging
/// onto a rendering clip in the loupe showed a plain grey block with nothing to press (A-T71). The loupe now
/// draws its own chrome — `LightTableInspectEditor.loupeRenderChrome` — from THESE values. Nothing here is
/// surface-specific: every function takes a PICTURE APERTURE and returns picture-relative geometry, which is
/// exactly what let a second surface adopt it without a second opinion about where anything goes.
enum RenderProgressChrome {

    /// Stroke width of the progress line, in points. Thin enough not to read as a border, thick enough to see
    /// at strip scale.
    static let lineWidth: CGFloat = 3

    /// Corner radius the line follows on the STRIP. Matches the plate's own rounding so the line looks like part
    /// of the tile rather than a rectangle laid on top of it.
    static let cornerRadius: CGFloat = 14

    /// …AND THE LOUPE'S, WHICH IS A DIFFERENT NUMBER BECAUSE THE PICTURE UNDER IT IS ROUNDED DIFFERENTLY.
    ///
    /// The loupe draws its photo through `NegativeTrimFrame`'s `trimHidden` branch, which clips at
    /// `RoundedRectangle(cornerRadius: 6)`. The chrome is supposed to TRACE that picture, so a 14 here cut the
    /// ring's corners noticeably tighter than the photo's own — the line curving away from the edge it is meant
    /// to be drawing. Same constant, one value per surface, so neither surface has to guess.
    static let loupeCornerRadius: CGFloat = 6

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
    /// AND THE SAME HOLDS ON THE LOUPE ITSELF, WHICH IS WHY IT CAN REUSE THIS (A48). Paging — not `openInspect`
    /// — is how a rendering clip is reached there, so the guard above does not apply; what does apply is that a
    /// clip mid-render has no face interaction on EITHER surface. Its still original does not decrypt, so the
    /// loupe is view-only, and its track timeline is not sealed until the render finishes, so there are no
    /// markers to tap. The centre is free on both.
    ///
    /// `picture` is the PICTURE APERTURE, never the plate (A55). The plate includes the film border, and
    /// centring in it puts the control low and off the photo.
    static func pauseCentre(in picture: CGSize) -> CGPoint {
        CGPoint(x: picture.width / 2, y: picture.height / 2)
    }

    /// Where the frame CAPTION sits — the TOP of the picture (Carl 2026-08-06).
    ///
    /// It cannot be centred: pause lives there. It cannot sit low either, which is where it went first — the
    /// Lens / Provenance band and the frame counter are drawn over the bottom of the picture, and the caption
    /// disappeared behind them on build 2347. The top of the picture is the only edge with nothing on it.
    static var captionTopInset: CGFloat { controlBottomInset }

    /// WHICH RECT THE CHROME TRACES BEFORE THE FIRST REAL FRAME LANDS (A48, Carl's call).
    ///
    /// A `.rendering` item's only image is `ViewfinderModel.neutralVideoPlaceholder()` — a 256x256 SQUARE of flat
    /// grey, content-free by design. Aspect-fitting that square gives a rect that is neither the clip's shape nor
    /// the picture's, so a ring traced on it would sit visibly wrong and then jump when the real frame arrived.
    /// Carl's decision: trace the FULL APERTURE until there is something true to measure, then snap. The aperture
    /// is honest ("the work is happening in here") and costs exactly one jump, at the moment there is finally
    /// something to be right about.
    ///
    /// Pure and pinned rather than inline in the view, for the reason the rest of this file is: there is no
    /// simulator preview of the Light Table, and a rect chosen wrong looks fine on one shape and wrong on every
    /// other. `picture` is ignored — not merely unused — whenever no live frame exists; passing a degenerate
    /// picture is therefore safe and does not need a second guard at the call site.
    static func chromeRect(picture: CGRect, aperture: CGRect, hasLiveFrame: Bool) -> CGRect {
        guard hasLiveFrame, picture.width > 0, picture.height > 0 else { return aperture }
        return picture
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

    // MARK: - what the tile SAYS while a clip develops (A46 + A47)

    /// THE CAPTION, resolved in one place for both surfaces.
    ///
    /// WHAT IT REPLACED AND WHY. The caption used to be one unconditional string, `"Processing N / M frames"`,
    /// drawn only when a frame count existed. Three different states therefore looked identical, and two of them
    /// looked broken:
    ///
    ///   - A CLIP QUEUED BEHIND ANOTHER is `.rendering` too. Renders are single-flight, so everything recorded
    ///     during a long render sits there with no progress and no count — an empty ring, no caption, and a pause
    ///     button. Carl's own trap was a 3758-frame clip that occupied the worker; every clip behind it drew as a
    ///     render stuck at 0%. It says "Waiting" now (A46).
    ///   - A PAUSED CLIP said nothing either. Pause was expressed only by the glyph flipping to `play.fill` while
    ///     the ring froze and the live picture was cleared — which reads as stalled-and-blanked, not as set aside
    ///     on purpose. It says "Paused" (A46).
    ///   - THE TWO SWEEPS looked the same. Pass 1 shows the frames RAW (no verdict exists yet, so nobody is
    ///     blurred); Pass 2 shows the obscured result. Identical grey pictures under an identical caption meant a
    ///     photographer could not tell Pass 1 from the obscurer failing. The phase is named now (A47).
    ///
    /// PAUSE OUTRANKS EVERYTHING because it is the only one of these the user chose; a paused clip that still
    /// announced a sweep would be reporting work that has stopped. Then waiting, then the sweep itself.
    ///
    /// `nil` means SAY NOTHING, and it is a real state rather than a fallback: a clip whose frame count could not
    /// be estimated emits no progress tick at all (`VideoRenderWorker` fails loud and publishes nothing rather
    /// than fabricate a fraction), so there is no phase to name and no count to print. The ring carries it alone,
    /// exactly as it did before.
    ///
    /// - Parameters:
    ///   - isPaused: `LightTableSession.pausedRenders` contains this id.
    ///   - pausedForBackground: `LightTableSession.backgroundPausedRenders` contains this id — iOS parked it, the
    ///     photographer did not. Only consulted when `isPaused`, because it is a subset of it.
    ///   - isInFlight: this id is the worker's `renderInFlightID`.
    ///   - phase: the last reported sweep, or nil before the first tick.
    ///   - counts: the last reported frame counts, or nil before the first tick / with no estimate.
    static func caption(isPaused: Bool,
                        pausedForBackground: Bool,
                        isInFlight: Bool,
                        phase: VideoRenderPhase?,
                        counts: (current: Int, total: Int)?) -> String? {
        // A72 — WHOSE DECISION IT WAS IS THE WHOLE DIFFERENCE. A bare "Paused" on a clip nobody paused reads as
        // something the photographer did and forgot, which sends them looking for the mistake they made. This
        // says what actually happened and what happens next, and the second half is a fact rather than a
        // reassurance: `resumeRendersPausedForBackground()` restarts it on the next foreground.
        if isPaused { return pausedForBackground ? pausedForBackgroundCaption : pausedCaption }
        // WAITING NEEDS BOTH TERMS. "Not in flight" alone would flash on the sub-frame gap between the worker
        // clearing its id and the main actor applying the finished render, and on the gap between one clip
        // finishing and the pump starting the next. A clip that has already reported a count is demonstrably
        // being worked on, so the absence of a count is what makes "waiting" true rather than merely momentary.
        if counts == nil, !isInFlight { return waitingCaption }
        guard let phase else { return nil }
        guard let counts, counts.total > 0 else { return name(of: phase) }
        return "\(name(of: phase)) · \(counts.current) / \(counts.total)"
    }

    /// Carl's words for a clip that has not started. Present tense, no promise about when — the queue is
    /// single-flight and we do not estimate.
    static let waitingCaption = "Waiting"
    /// Set aside on purpose, which is the thing that must not read as broken.
    static let pausedCaption = "Paused"
    /// A72 — set aside by iOS rather than by the photographer, while they were in another app. It must not read
    /// as broken OR as their own doing, and it has to say what happens next, because it happens on its own.
    static let pausedForBackgroundCaption = "Paused, picks up when you come back"

    /// The sweep, in the photographer's terms rather than the pipeline's. "Pass 1 / Pass 2" is what the code
    /// calls them; these are what they are DOING, which is the only version worth putting on a picture.
    static func name(of phase: VideoRenderPhase) -> String {
        switch phase {
        case .findingFaces: return "Finding faces"
        case .obscuring:    return "Obscuring"
        }
    }

    /// The spoken label, shared by both surfaces. It carries the CAPTION as well as the percentage, because
    /// "Finishing video, 0 percent" is exactly as ambiguous to a VoiceOver user as an empty ring is to a sighted
    /// one — waiting, paused and working all read as nought.
    static func accessibilityLabel(fraction: CGFloat,
                                   counts: (current: Int, total: Int)?,
                                   caption: String?) -> String {
        var parts = ["Finishing video, \(Int(fraction * 100)) percent"]
        if let caption { parts.append(caption) }
        if let counts, counts.total > 0 { parts.append("frame \(counts.current) of \(counts.total)") }
        return parts.joined(separator: ", ")
    }
}

/// THE FAILED-RENDER COPY, resolved in one place (A13 + A-T91) so the drawn tile and its spoken label cannot
/// disagree — and because `LightTableView` is at the SwiftUI type-checker's ceiling, so the view reads ONE
/// resolved value instead of growing four inline ternaries.
///
/// TWO SHAPES OF FAILURE, TWO HONEST SENTENCE SETS. A FIRST render's failure means no watchable clip exists
/// yet: nothing reached Photos, and the ways out are Retry or the swipe-up cut (the A13 copy, unchanged
/// here). A RE-DEVELOPMENT's failure (A-T91 "Render again", a #669 correction re-render) is the opposite
/// situation: the clip already HAS a perfectly good render and kept it, so "Nothing was saved to Photos"
/// would read as the clip being lost when nothing of the kind happened. That shape says the clip is
/// unchanged, offers Retry unless the failure is terminal, and ALWAYS offers keeping the current version
/// (`showsKeepCurrent` → `LightTableSession.dismissReRenderFailure`) — without that, a terminal
/// re-development failure would cover a healthy clip forever with nothing to press.
struct RenderFailureCopy: Equatable {
    let title: String
    let body: String
    /// Retry re-enqueues the same work (`LightTableSession.retryRender`). Withheld once the failure is
    /// terminal — the same A69/A13 rule as the first-render tile: a button that cannot work is the app
    /// pretending it has an answer.
    let showsRetry: Bool
    /// The dismissal that keeps the current render. Never offered on a first render: there is no version to
    /// keep, and putting the notice down would leave a `.rendering` frame with no state at all.
    let showsKeepCurrent: Bool

    static func resolve(isFirstRender: Bool, terminal: Bool) -> RenderFailureCopy {
        if isFirstRender {
            return RenderFailureCopy(
                title: terminal ? "This video can't be finished" : "Couldn't finish this video",
                body: terminal
                    ? "It failed the same way twice. Nothing was saved to Photos. Swipe up to cut it."
                    : "Nothing was saved to Photos. Your clip is still here.",
                showsRetry: !terminal,
                showsKeepCurrent: false)
        }
        return RenderFailureCopy(
            title: terminal ? "This clip can't be developed again" : "Couldn't develop this clip again",
            body: terminal
                ? "It failed the same way twice. Your clip is unchanged — the version you have is still here."
                : "Your clip is unchanged — the version you have is still here.",
            showsRetry: !terminal,
            showsKeepCurrent: true)
    }

    /// The spoken label: the drawn sentences plus the worker's raw reason, so a device tester can name the
    /// failure they saw without the tile shouting AVFoundation at a parent.
    func accessibilityLabel(reason: String) -> String {
        "\(title). \(body) Reason: \(reason)"
    }
}

/// THE CAPTION, DRAWN — one view for both surfaces (A47).
///
/// It exists as a type rather than eight modifiers repeated in two view bodies because `LightTableView` and
/// `LightTableInspectEditor` are both at the SwiftUI type-checker's ceiling, and because the whole point of the
/// legibility treatment below is that the two surfaces cannot disagree about it.
///
/// THE COLOUR IS BLACK, AND IT REVERSES A RULE SET THE SAME MORNING. On 2026-08-07 the caption was put in the key
/// blue to complete the desaturated-preview rule: "while a clip develops, everything the APP says is in colour
/// and the CONTENT is grey". Carl then watched it on a bright clip and the blue disappeared — his words: "change
/// the copy font to black as the blue is disappearing." The rule he actually meant survives and is restated here:
/// THE APP'S COPY STAYS LEGIBLE; THE CONTENT GOES GREY. Colour was one way to do the first half and it turned out
/// not to work on a light picture.
///
/// THE HALO IS NOT POLISH, IT IS THE OTHER HALF OF THE INSTRUCTION. Black fails on a dark clip exactly as blue
/// failed on a light one, and this caption sits over BOTH: a raw Pass-1 frame is whatever the photographer shot,
/// under a further 22–38% black dim. The band's own labels solve their version of this with a black drop shadow
/// (`.black.opacity(0.65)`), which is useless behind black text — so this takes the same idea in the other
/// direction, a WHITE halo. Two passes rather than one: a tight opaque ring that separates the glyphs from the
/// picture at any size, and a wider soft one that carries the whole word over a busy frame. No y-offset — an
/// offset light shadow reads as an emboss; a halo has to be centred.
struct RenderPhaseCaptionLabel: View {
    let text: String
    /// The picture's width. The caption is held to 90% of it so a long "Finding faces · 1250 / 3758" tightens
    /// rather than running to the photo's edges.
    let pictureWidth: CGFloat

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.black)
            .shadow(color: .white.opacity(0.9), radius: 1.5)
            .shadow(color: .white.opacity(0.55), radius: 3.5)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .allowsTightening(true)
            .frame(maxWidth: max(0, pictureWidth) * 0.9)
            // TOP of the picture. It cannot be centred — pause lives there — and it cannot sit low, which is
            // where it went first: the Lens / Provenance band and the frame counter are drawn over the bottom of
            // the picture and the caption vanished behind them on build 2347.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, RenderProgressChrome.captionTopInset)
    }
}

/// The progress line itself, tracing the edge of the picture.
///
/// Starts at top-centre and runs clockwise, which is the direction a clock hand moves and therefore the one
/// people read as elapsing. `trim` on a rounded rectangle gives the whole path for free.
/// A rounded rectangle whose path BEGINS at top-centre and runs clockwise.
///
/// THIS EXISTS BECAUSE THE OBVIOUS VERSION IS WRONG AND LOOKED IT (Carl, build 2346: "the progress bar around
/// the video is completely broken"). SwiftUI's `RoundedRectangle` starts its path mid-right edge, which reads as
/// an arbitrary place for work to begin, and the previous fix was to draw it normally and apply
/// `.rotationEffect(.degrees(-90))`. That is correct only on a SQUARE. The picture aperture is not square, so
/// rotating a 320x480 ring by a quarter turn produced a 480x320 ring lying ACROSS the picture — the white line
/// ran perpendicular to the edges it was meant to trace and hung out past the sides. Before the chrome was
/// clipped to the photo that escaped as a line running off the screen; after clipping it appeared as fragments.
/// One bug, both sightings.
///
/// Rotating a shape cannot move where its path starts. So the path is built starting where it should start.
/// `addArc(tangent1End:tangent2End:radius:)` is used for the corners deliberately: it takes the two lines the
/// arc must be tangent to and needs no winding argument, which sidesteps the flipped-coordinate confusion over
/// what `clockwise:` means in a y-down space.
struct RenderProgressRingShape: Shape {
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = max(0, min(cornerRadius, min(rect.width, rect.height) / 2))
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                 tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: r)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                 tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: r)
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                 tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: r)
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                 tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: r)
        p.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
        return p
    }
}

struct RenderProgressRing: View {
    let fraction: Double
    /// The rounding the line follows. Defaults to the strip's, so every existing mount is unchanged; the loupe
    /// passes `RenderProgressChrome.loupeCornerRadius` because its picture is clipped at a different radius.
    var cornerRadius: CGFloat = RenderProgressChrome.cornerRadius

    var body: some View {
        let drawn = RenderProgressChrome.drawableFraction(fraction)
        ZStack {
            // THE UNFILLED FRAME IS WHITE, and the work fills it with the app's key blue (Carl 2026-08-06). It
            // reads as a frame around the picture that fills up, rather than a faint hint plus a bright mark.
            // Drawn from the SAME shape as the fill so the two cannot drift.
            //
            // WHY THE COLOUR CHANGE IS ALSO A LEGIBILITY FIX: at 25% on build 2347 the line appeared to exist
            // only on the vertical edges. The top edge WAS being drawn — it was white against a white ceiling.
            // Blue survives a bright frame where white cannot, so the part that carries the information is the
            // part that is now legible. The empty white frame will still fade into a bright picture; that is the
            // state with nothing to say.
            RenderProgressRingShape(cornerRadius: cornerRadius)
                .stroke(.white, lineWidth: RenderProgressChrome.lineWidth)
            RenderProgressRingShape(cornerRadius: cornerRadius)
                .trim(from: 0, to: drawn)
                // `Color.accentColor` rather than a fresh literal: this is the same blue every action fill in the
                // app already resolves, so the progress cannot drift away from the key colour when it is chosen.
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: RenderProgressChrome.lineWidth,
                                                              lineCap: .round))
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
