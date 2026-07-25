import SwiftUI

/// The matched-geometry id space for the keep-and-hang fly (issue #153 item 1 — the fly-back-in artifact fix).
/// `lineNS` pairs a negative's strip plate (SOURCE) with its drying-line thumbnail (DESTINATION) so a keep
/// interpolates the plate down to its peg. The bug: EVERY mounted strip plate was an UNCONDITIONAL live source
/// keyed by the bare `frame.id`, so a neighbour/successor with no destination was an unpaired source — and
/// during a second cut's `commitPendingShred()` (with prints hung as live destinations) the matched-geometry
/// graph mis-resolved one of those unpaired sources and snapped a stray plate in from the upper-left anchor.
///
/// The fix gives the id TWO cases in ONE type, so the pairing is structural:
///   - `.flight(id)` — the SINGLE frame currently transacting with the line (the keep-fly source). A take-back
///     never uses this case — its returning print rises via the overlay path, not matched geometry — so the
///     only live source is a keep in flight. Drying-line destinations ALWAYS use this case, so ONLY the
///     in-flight frame can ever pair with a destination.
///   - `.parked(id)` — every OTHER strip plate. A stable, per-frame UNIQUE throwaway (carries the frame's id
///     so the modifier chain stays structurally identical and view identity never churns) that — being a
///     different enum case — can NEVER equal any destination's `.flight(id)`. An unpaired `.parked` source is
///     therefore impossible to mis-resolve: it has no partner by construction.
enum LineMatchID: Hashable {
    case flight(UUID)
    case parked(UUID)
}

/// RETIRED UI (kept for reference). The darkroom drying line was the bottom clothesline of kept prints; the
/// Light Table no longer mounts it — publish is the per-print downward flick / Streams band rack. Do not treat
/// this file as live chrome.
///
/// (Historical) The darkroom DRYING LINE: a clothesline pinned along the bottom holding the KEPT prints as small,
/// pegged thumbnails. Replaced the grease-pencil "keep" scribble — a kept negative shrinks, flies down
/// off its plate, and hangs here.
///
/// FIT-TO-WIDTH SCRUBBER (issue #153 item 3 — Carl: ">5 keeps the run off-screen; they all need to fit in
/// and create the scrubber effect"). The line must hold EVERY kept print on screen at once. It is NOT a
/// horizontal `ScrollView` any more (that ran the tail off the edge): the prints are positioned by their
/// CENTRES across the measured width, and as the count grows past the comfortable pitch the centre-to-centre
/// STRIDE compresses so neighbouring prints OVERLAP progressively — a fanned, stacked contact-sheet read,
/// always bounded to the screen. The compression is MODELLED ON the repo's prior fit-to-width scrubber
/// (`ScrubberLayout.stride` in SwipeAction.swift) but REIMPLEMENTED INLINE here (`compressedPitch`/`centreX`/
/// `index`) for the fixed-thumb peg look — fixed `thumbSize.width` with no thumb-width subtraction from the
/// span, `edgeInset = 40`, capped at `restingPitch = 74` — so it is NOT the same code path and NOT covered by
/// `SwipeActionTests` (those exercise `ScrubberLayout`; permanent `DryingLine` layout tests land with #18).
/// The math is numerically sound at 1/5/6/20 prints (no div-by-zero, run centred, bounded to width). The Light
/// Table LOOK (pegs, film-neutral, the cached render) wins over the old review visual.
///
/// SCRUBBING. Because compression hides prints under their neighbours, a horizontal drag along the line
/// sweeps a FLOATING PREVIEW: the print under the finger lifts and enlarges (~2x) above the line, following
/// the finger, so any print can be found despite the overlap. Release DROPS the preview (no action — it is
/// pure find-by-scrub, never a verdict). The focused print is also raised in z-order so it reads clearly even
/// before the peek mounts. Under Reduce Motion the focus changes instantly with no lift physics.
///
/// TAKE-BACK. The existing take-back is an UP-drag on the FOCUSED print (never a tap: the targets are too
/// small, more so when compressed). One unified axis-locked drag on the line owns both gestures — horizontal
/// scrubs the peek, a vertical up-drag on the focused print lifts it and, released with enough travel, calls
/// `onTakeBack`. This mirrors the main strip's axis-lock discipline and avoids two competing gestures.
///
/// CONTINUOUS TAKE-BACK (issue #153 item 4 — Carl: "it must continuously work, not just when I release it";
/// the standing law: nothing moves except under the hand or settling from it). The vertical up-drag STREAMS:
///   - `onTakeBackBegan(id)` fires once on the FIRST upward tick, so the host can set up the live flight BEFORE
///     the gap starts opening. The reel does NOT reposition (issue #153 item 1, splice-where-you-are): the
///     returning print splices adjacent to the CURRENT centre, not its original capture slot.
///   - `onTakeBackProgress(id, liftFraction, driftX)` fires every vertical `onChanged` tick with the lift
///     normalised 0…1 toward the commit threshold AND the finger's horizontal drift, so the host OPENS the
///     strip's gap proportionally at the splice slot (steered left/right of centre by the drift) and flies the
///     rising print into it. Dropping back below threshold drives the fraction down and the gap closes with the
///     hand (reversible).
///   - `onTakeBack(id)` (release past threshold) COMPLETES the open + rise from wherever the hand left it; or,
///     released short, `onTakeBackCancelled(id)` closes the gap back down. The print's own `takeBackLift`
///     still springs back on a short release so the thumbnail settles onto the line.
/// Under Reduce Motion the host ignores the live stream and treats the release as the whole gesture (the
/// fallback): the gap doesn't track the finger, it lands on commit.
///
/// FURNITURE. The line is always present while the table is lit (issue #153 item 3). When EMPTY exactly one
/// DASHED PLACEHOLDER hangs at the first peg — a dashed-outline empty frame in the film-neutral vocabulary
/// (no colour, no fill, no text) quietly saying "prints develop here". The placeholder is the DROP TARGET:
/// a kept negative's keep-and-hang fly settles into the first slot it occupies. It RETIRES (fades out) the
/// instant a real print hangs and RETURNS when the line empties again. Never interactive.
struct DryingLine: View {
    /// The hung prints (`session.keptFrames`). The line itself is shown by the host whenever the table is
    /// lit; this array may be empty, in which case the dashed placeholder stands in.
    let frames: [LightTableFrame]
    /// The matched-geometry namespace shared with the centred plate, so a kept print interpolates from its
    /// plate position/size down to its slot here. Each thumbnail is the DESTINATION (`isSource: false`).
    let namespace: Namespace.ID
    /// Reduce Motion: the lift / spring-back / peek uses a quick ease (or no physics) instead of a spring.
    let reduceMotion: Bool
    /// SWITCH-OFF teardown (issue #153 item 6, beat 1). While true the real prints PLUCK off the line
    /// left-to-right (a short staggered upward lift + fade) as develop begins, and the dashed placeholder is
    /// suppressed so it can't flash in behind the leaving prints. False at rest and during a switch-on.
    var pluckingAway: Bool = false
    /// Per-print stagger for the switch-off pluck (issue #153 item 6 — named; Carl tunes on device). Each
    /// print lifts off `pluckStagger` after the one to its left, so the line empties as a left-to-right ripple.
    /// On a COMPRESSED line the stagger keys on the print's left-to-right ORDER (its array index, which the
    /// fit-to-width layout preserves), so the pluck still ripples across the visible positions in order.
    var pluckStagger: Double = 0.08
    /// Take the print back to the negatives strip as undecided (the host wires this to `session.unkeepSplice`
    /// + recentre — splice-where-you-are, item 1). Fired only on a sufficient upward drag release on the
    /// FOCUSED print — it COMPLETES the hand-driven open.
    let onTakeBack: (UUID) -> Void
    /// The upward take-back drag STARTED (issue #153 item 4). Fired once on the first upward tick so the host
    /// can set up the live flight before the gap opens (the reel does not move — splice-where-you-are, item 1).
    /// Default no-op for any caller that only wants the release behaviour.
    var onTakeBackBegan: (UUID) -> Void = { _ in }
    /// The live take-back lift, normalised 0…1 toward the commit threshold, AND the finger's horizontal CARRY
    /// (pt) during the lift (issue #153 items 4/1/27). Streamed every vertical `onChanged` tick so the host opens
    /// the strip's gap proportionally, CARRIES the rising print in x with the finger, and parts the centre on the
    /// HOVER side the carry implies (left/right of the current centre — the hand-carry, item 27). The carry is
    /// measured from the pivot baseline when a scrub pivoted into the take-back, else from the drag origin.
    var onTakeBackProgress: (UUID, CGFloat, CGFloat) -> Void = { _, _, _ in }
    /// The take-back was RELEASED SHORT of the threshold (issue #153 item 4): the host closes the opened gap
    /// back down (reversible). Distinct from `onTakeBack`, which completes it.
    var onTakeBackCancelled: (UUID) -> Void = { _ in }

    private let thumbSize = CGSize(width: 64, height: 84)
    // CLOTHESLINE RULE STYLING (issue #153 item 31, Carl 2026-06-12 — "I wanted the line itself to be thicker
    // and also in black. In white, it kind of disappears a bit"). The cable goes BLACK to join the BLACK PEGS
    // (item 30) so the line + clips read as ONE consistent physical fixture, and another notch THICKER than the
    // wave-7 weight. SUPERSEDES the wave-7 white-rule values (was white / 0.35 opacity / 1.5pt). NOT a
    // colour-coding change — black is neutral, the lasers stay the one red on the surface; this matches the
    // pegs' own black-body + lit-edge vocabulary so the fixture reads as one piece. First-pass; Carl tunes.
    /// The clothesline hue — now BLACK (was `.white`), so the cable matches the black pegs as one fixture.
    private let lineStrokeColor: Color = .black
    /// The clothesline opacity — sits at the pegs' body opacity so cable + clips read as the same solid black
    /// fixture against the lit glass (was `0.35`, paired with white).
    private let lineStrokeOpacity: Double = 0.85
    /// The clothesline stroke weight — another notch up so the cable reads as the physical line the clips hang
    /// on (was `1.5`). Carl tunes the exact weight on device.
    private let lineStrokeWidth: CGFloat = 2.5
    // DE-GLOW LEGIBILITY. The room dims on switch-off by fading the WHOLE `roomLit` group together (the line's
    // own `.opacity(roomLit ? 1 : 0)` in the host), so the black cable never strands as black-on-black — it
    // dims with the backdrop. To keep it from going flat-dark at the edge of the de-glow it carries the same
    // faint white lit-edge the black pegs use (item 30) — a highlight on the black cable, not a second colour.
    /// The cable's top highlight edge — a faint white lit-edge (matches the pegs' `pegHighlight`) so the black
    /// cable still catches the room light and reads as a physical thread, lit room or darkening glass.
    private let lineHighlightColor: Color = .white
    private let lineHighlightOpacity: Double = 0.30
    private let lineHighlightWidth: CGFloat = 0.75
    /// How far up the print must travel before release counts as a take-back.
    private let takeBackThreshold: CGFloat = 50
    /// How far a print lifts off the top of the line as it plucks away on switch-off (issue #153 item 6).
    private let pluckLift: CGFloat = 72

    // FIT-TO-WIDTH layout (issue #153 item 3). The pegged print is a fixed visual size (`thumbSize`); the
    // COMPRESSION is in the centre-to-centre PITCH, which shrinks below the thumb width as the count grows so
    // the prints overlap into a fanned stack. The pitch is derived the same way the prior scrubber's `stride`
    // is: the first/last centres are inset from the edges and the gaps between them divide the span evenly, so
    // the whole run is always bounded to the measured width. First-pass; Carl tunes the feel on device.
    /// Horizontal inset of the first/last print CENTRE from the line's edges.
    private let edgeInset: CGFloat = 40
    /// The resting (uncompressed) pitch — used while there's plenty of room, before the run saturates and the
    /// pitch compresses past it toward overlap. Sized so a handful of prints sit comfortably apart.
    private let restingPitch: CGFloat = 74
    /// The PEEK lift: how high the focused print's floating preview rises above the line as the finger scrubs.
    private let peekLift: CGFloat = 96
    /// The peek's enlargement — the focused print grows to this multiple of its thumb size while scrubbing, so
    /// it reads clearly above the compressed run (~2x, per the spec).
    private let peekScale: CGFloat = 2.0

    // SCRUB-TO-FETCH (issue #153 item 3 — Carl: "when you want to select something from the scrub, there needs
    // to be an action… swipe up to put it back"). The hysteresis that lets a scrub PIVOT into a take-back of the
    // previewed print without wobbly scrubbing ever lifting. All three must hold (`TakeBackLift.shouldPivot…`):
    /// Sustained upward travel (pt) past the scrub's pivot anchor before a pivot is even considered.
    private let pivotTravelThreshold: CGFloat = 26
    /// Upward velocity (pt/s) the finger must exceed for the pivot — a deliberate flick up, not a slow drift.
    private let pivotUpVelocity: CGFloat = 240
    /// The horizontal velocity (pt/s) below which the finger counts as "calm" — so a still-sweeping scrub never
    /// pivots; only a finger that has STOPPED sliding sideways and lifts can fetch.
    private let pivotHorizontalCalm: CGFloat = 180
    /// How long the focused print LINGERS focused after a horizontal scrub release (issue #153 item 3), so a
    /// plain up-swipe landing on it within the window takes it back. Clears if no take-back drag starts.
    private let scrubLingerWindow: Double = 1.2

    // GESTURE FEEL (issue #153 items 3/4). Named first-pass springs so every feel value in the wave is tunable
    // by name on device, matching the LightTableView side (`growResponse`/`settleResponse`/…). Carl tunes.
    /// The scrub-focus spring — the focused print snapping to the finger as it sweeps the compressed run.
    private let scrubFocusResponse: Double = 0.22
    private let scrubFocusDamping: Double = 0.8
    /// The peek-drop spring — the floating preview settling back onto the line on a horizontal release.
    private let peekSettleResponse: Double = 0.3
    private let peekSettleDamping: Double = 0.78
    /// The take-back spring-back — the lifted print returning to the line on a short (sub-threshold) release.
    private let takeBackSpringResponse: Double = 0.3
    private let takeBackSpringDamping: Double = 0.7
    /// Reduce-Motion fallback for the take-back spring-back (no physics — a short ease instead).
    private let takeBackReduceMotionDuration: Double = 0.18

    // SCRUB state — the index of the print currently under the finger (the peek target), and whether the
    // finger is down on a HORIZONTAL scrub. Both clear on release so the peek drops with no action.
    @State private var scrubFocus: Int? = nil
    @State private var scrubbing = false
    /// The axis the current line drag is locked to (mirrors the main strip's axis lock): horizontal scrubs the
    /// peek; a vertical up-drag on the focused print is a take-back. `.none` until the finger disambiguates.
    @State private var lineAxis: LineAxis = .none
    /// The live upward lift of the focused print during a vertical take-back drag (<= 0). Springs back on a
    /// short release; on a sufficient release `onTakeBack` fires.
    @State private var takeBackLift: CGFloat = 0
    /// Which print the vertical take-back drag latched onto (the focused one at axis-lock time), so the lift
    /// rides that print even as the focus would otherwise track the finger.
    @State private var takeBackIndex: Int? = nil
    /// True once the live take-back stream has BEGUN for this vertical drag (so `onTakeBackBegan` fires exactly
    /// once, on the first genuine UPWARD tick — not merely on the vertical axis lock, since a downward vertical
    /// drag must not pre-roll the host's reel). Reset on release.
    @State private var takeBackStreaming = false

    /// SCRUB-TO-FETCH (issue #153 item 3). When a scrub PIVOTS into a take-back mid-gesture, the vertical lift
    /// must be measured from the PIVOT point, not the drag's origin (the scrub already moved the finger). This
    /// holds the drag's `translation.height` captured at the pivot, subtracted from later ticks so the lift
    /// starts at zero where the finger pivoted. nil unless a pivot has happened this drag.
    @State private var pivotLiftBaseline: CGFloat? = nil
    /// THE HORIZONTAL companion of `pivotLiftBaseline` (issue #153 item 27 — the hand-carry). When a scrub pivots
    /// into a take-back the finger has ALREADY swept sideways, so the carry's `driftX` must be measured from the
    /// pivot point, not the drag origin — else the print would jump to one edge the instant the lift begins. This
    /// holds the drag's `translation.width` at the pivot, subtracted from later ticks so the carry starts at zero
    /// where the finger pivoted. nil for a normal vertical drag (the carry is then measured from the origin,
    /// which for a vertically-locked drag is already near the lift start).
    @State private var pivotDriftBaseline: CGFloat? = nil
    /// The SCREEN-LOWEST point (largest y) the finger reached while scrubbing — the anchor the pivot's upward
    /// travel is measured against, so only a genuine lift off the scrub fires the fetch. Reset per drag.
    @State private var scrubAnchorY: CGFloat? = nil
    /// SCRUB LINGER (issue #153 item 3): a monotonic token so a stale linger-clear (scheduled on a horizontal
    /// release) doesn't wipe a focus a NEWER scrub set. Bumped each time the linger window opens; the deferred
    /// clear only fires if the token still matches. The lingering focus itself rides `scrubFocus` (kept set past
    /// release so a fresh up-swipe latches onto it, and the z-raise keeps the print readable).
    @State private var lingerToken = 0

    private enum LineAxis { case none, horizontal, vertical }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let count = frames.count
            // The compressed centre-to-centre pitch: the prior scrubber's even-span division, capped at the
            // resting pitch so a few prints don't fan out to the edges. Below `thumbSize.width` it overlaps.
            let pitch = compressedPitch(count: count, width: width)
            ZStack {
                if frames.isEmpty {
                    // EMPTY LINE: the dashed placeholder occupies the first peg as the keep-and-hang drop
                    // target. Suppressed during the switch-off teardown so it never flashes in behind the
                    // prints plucking away. Positioned at the first slot's centre so the fly lands on it.
                    if !pluckingAway {
                        EmptyPrintPlaceholder(size: thumbSize)
                            .position(x: centreX(0, count: 1, pitch: restingPitch, width: width),
                                      y: lineMidY)
                    }
                } else {
                    ForEach(Array(frames.enumerated()), id: \.element.id) { index, frame in
                        let isPeek = scrubbing && scrubFocus == index
                        HungPrint(frame: frame,
                                  size: thumbSize,
                                  namespace: namespace,
                                  reduceMotion: reduceMotion,
                                  // The peek: lift + enlarge the focused print above the compressed run.
                                  peeking: isPeek,
                                  peekLift: peekLift,
                                  peekScale: peekScale,
                                  // The take-back lift rides only the latched print.
                                  takeBackLift: takeBackIndex == index ? takeBackLift : 0,
                                  // Switch-off pluck: lift this print up off the line and fade it, staggered
                                  // by its left-to-right order so the line clears as a ripple.
                                  plucking: pluckingAway,
                                  pluckLift: pluckLift,
                                  pluckDelay: Double(index) * pluckStagger)
                            // Absolute centre placement so compressed prints can OVERLAP (an HStack can't). The
                            // peek / focused / dragged print is raised in z so it reads above its neighbours.
                            .position(x: centreX(index, count: count, pitch: pitch, width: width), y: lineMidY)
                            .zIndex(zIndex(for: index, isPeek: isPeek))
                    }
                }
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            // ONE unified axis-locked drag owns both the scrub-peek and the take-back, so they never compete.
            .gesture(lineDrag(count: count, pitch: pitch, width: width))
            // The clothesline rule, set just below the pegs at the print row. BLACK + THICKER (issue #153
            // item 31, Carl 2026-06-12 — "thicker and also in black; in white it kind of disappears"): the
            // cable joins the black pegs as ONE physical fixture and reads firm on the bright frosted glass.
            // It carries the same faint white lit-edge the pegs use (a highlight on the black cable, NOT a
            // second colour) so it doesn't go flat-dark at the edge of the switch-off de-glow. Holds across
            // both states (line empty vs holding prints); the de-glow dims it WITH the room (the host's
            // `roomLit` opacity), so the black cable never strands as black-on-black.
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(lineStrokeColor.opacity(lineStrokeOpacity))
                    .frame(height: lineStrokeWidth)
                    // A faint white lit-edge along the cable's TOP, matching the pegs' highlight — keeps the
                    // black thread reading as a physical object on the lit glass and through the de-glow.
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(lineHighlightColor.opacity(lineHighlightOpacity))
                            .frame(height: lineHighlightWidth)
                    }
                    .padding(.top, lineRuleTop)
            }
        }
        // The line occupies a fixed-height band at the bottom of its host overlay; tall enough for the peek to
        // rise without clipping. The host pins it into the safe area.
        .frame(height: lineBandHeight)
    }

    // MARK: layout

    /// The vertical centre of the print row within the line band (the prints hang from the pegs near the top
    /// of the band, leaving headroom above for the peek/lift). Half the thumb height below the peg row.
    private var lineMidY: CGFloat { peekLift + thumbSize.height / 2 }
    /// Where the clothesline rule sits — just below the peg row, above the print images.
    private var lineRuleTop: CGFloat { peekLift }
    /// The band is tall enough for the print row PLUS the peek headroom above it.
    private var lineBandHeight: CGFloat { peekLift + thumbSize.height + 12 }

    /// The compressed centre-to-centre pitch (issue #153 item 3) — the prior scrubber's `stride`, capped at
    /// the resting pitch. With few prints it sits at `restingPitch` (comfortable spacing); as the count grows
    /// the even-span division shrinks it below `thumbSize.width`, so prints OVERLAP into a fanned stack — and
    /// because the span itself is bounded by `width`, the whole run is always on screen.
    private func compressedPitch(count: Int, width: CGFloat) -> CGFloat {
        DryingLineLayout.compressedPitch(count: count, width: width,
                                         edgeInset: edgeInset, restingPitch: restingPitch)
    }

    /// The x of the CENTRE of print `i`. The run is CENTRED in the line: total run width is `(count-1)*pitch`,
    /// so the first centre sits at `(width - run)/2` and each subsequent centre steps by `pitch`. Centring (vs
    /// left-anchoring) keeps a short line balanced and a long compressed line symmetric on the glass.
    private func centreX(_ i: Int, count: Int, pitch: CGFloat, width: CGFloat) -> CGFloat {
        DryingLineLayout.centreX(i, count: count, pitch: pitch, width: width)
    }

    /// Map a horizontal touch x to the nearest print index by rounding to the nearest centre with the same
    /// pitch the layout uses, so the focused print is exactly the one the finger is over, edge to edge.
    private func index(forX x: CGFloat, count: Int, pitch: CGFloat, width: CGFloat) -> Int {
        DryingLineLayout.index(forX: x, count: count, pitch: pitch, width: width)
    }

    /// z-order: the peek/take-back-dragged print floats highest; otherwise later prints stack ABOVE earlier
    /// ones (a right-overlapping-left fan, the natural contact-sheet read). The focused (non-peek) print is
    /// nudged up so it reads above its neighbours even before the peek mounts.
    private func zIndex(for index: Int, isPeek: Bool) -> Double {
        if isPeek || takeBackIndex == index { return 1000 }
        if scrubFocus == index { return 500 }
        return Double(index)
    }

    // MARK: the unified line drag (horizontal = scrub-peek; vertical-up on focus = take-back)

    /// One axis-locked drag for the whole line. Horizontal scrubs the floating peek across the compressed run;
    /// a vertical up-drag (on the focused print) is a take-back. Mirrors the main strip's axis lock so the two
    /// never fight. On release: horizontal DROPS the peek (no action, but the focus LINGERS — item 3); vertical
    /// fires `onTakeBack` past the threshold, else springs the lifted print back. Reduce Motion swaps the spring
    /// for a quick ease and the focus change is instant (no peek lift physics — the focus index still tracks so
    /// the right print reads).
    ///
    /// The vertical path STREAMS the take-back to the host (issue #153 item 4): the first genuine upward tick
    /// fires `onTakeBackBegan`, every tick streams `onTakeBackProgress` (lift fraction + splice drift so the
    /// strip's gap opens with the hand at the splice side), release past threshold fires `onTakeBack` (complete
    /// the open) and a short release fires `onTakeBackCancelled` (close the gap back down). Under Reduce Motion
    /// the host ignores the live stream and treats the release as the whole gesture.
    ///
    /// SCRUB-TO-FETCH (issue #153 item 3): a horizontal scrub can PIVOT mid-gesture into a take-back of the
    /// PREVIEWED print — a deliberate upward flick while the finger has stopped sliding sideways re-locks the
    /// axis to vertical and hands the floating preview off into the lift. And the focus LINGERS past a scrub
    /// release, so a plain up-swipe landing on it within the window latches the take-back onto it.
    private func lineDrag(count: Int, pitch: CGFloat, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard count > 0 else { return }
                // Lock the axis the first time the finger has moved enough to disambiguate.
                if lineAxis == .none {
                    let t = value.translation
                    if abs(t.width) > 6 || abs(t.height) > 6 {
                        lineAxis = abs(t.width) > abs(t.height) ? .horizontal : .vertical
                        if lineAxis == .vertical {
                            // Latch onto the LINGERING focus from a just-released scrub if there is one (item 3:
                            // an up-swipe on the focused print takes it back), else the print under the finger.
                            takeBackIndex = scrubFocus
                                ?? index(forX: value.location.x, count: count, pitch: pitch, width: width)
                            scrubbing = false
                        }
                    }
                }
                switch lineAxis {
                case .horizontal:
                    // SCRUB: focus the print under the finger; the focused print lifts/enlarges as the peek.
                    scrubbing = true
                    let i = index(forX: value.location.x, count: count, pitch: pitch, width: width)
                    if reduceMotion {
                        scrubFocus = i                     // instant focus change, no lift physics
                    } else {
                        withAnimation(.spring(response: scrubFocusResponse, dampingFraction: scrubFocusDamping)) { scrubFocus = i }
                    }
                    // SCRUB-TO-FETCH PIVOT (item 3). Anchor on the SCREEN-LOWEST point the finger reached (the
                    // largest y, since y grows downward); upward travel is how far ABOVE that anchor the finger
                    // now sits (negative when risen). Once it lifts off that anchor deliberately (sustained
                    // up-travel + upward velocity, with the horizontal velocity calm), re-lock to vertical and
                    // hand the preview into a take-back of THIS print.
                    let y = value.location.y
                    let anchorY = max(scrubAnchorY ?? y, y)   // the lowest-on-screen point reached so far
                    scrubAnchorY = anchorY
                    let upTravel = y - anchorY                // <= 0; negative once the finger rises off the anchor
                    if TakeBackLift.shouldPivotToTakeBack(
                            upTravel: upTravel,
                            upVelocity: value.velocity.height,
                            horizontalVelocity: value.velocity.width,
                            travelThreshold: pivotTravelThreshold,
                            upVelocityThreshold: pivotUpVelocity,
                            horizontalCalm: pivotHorizontalCalm) {
                        // PIVOT: the previewed print becomes the take-back target. Measure the lift from HERE so
                        // it starts at zero where the finger pivoted (the scrub already moved the finger).
                        lineAxis = .vertical
                        takeBackIndex = i
                        scrubbing = false
                        pivotLiftBaseline = value.translation.height
                        pivotDriftBaseline = value.translation.width   // the carry starts at zero where it pivots (item 27)
                        // Stream the baseline-relative lift (zero at the pivot instant); `began` fires on the
                        // next genuine upward tick, the same discipline as a fresh vertical drag. The carry x is
                        // likewise zero at the pivot (driftX measured from the pivot baseline).
                        takeBackLift = 0
                        streamTakeBack(translationHeight: 0, driftX: 0)
                    }
                case .vertical:
                    // TAKE-BACK lift, measured from the pivot baseline if a scrub pivoted into this (item 3),
                    // else from the drag origin. Clamp downward drag to 0 so the focused print rises, never sags.
                    let lift = value.translation.height - (pivotLiftBaseline ?? 0)
                    takeBackLift = min(0, lift)
                    // THE HAND-CARRY (item 27): the horizontal drift the print is carried by — from the pivot
                    // baseline if a scrub pivoted in, else the drag origin — so the print follows the finger in x.
                    let carryX = value.translation.width - (pivotDriftBaseline ?? 0)
                    streamTakeBack(translationHeight: lift, driftX: carryX)
                case .none:
                    break
                }
            }
            .onEnded { value in
                defer { resetDragLocals() }
                switch lineAxis {
                case .horizontal:
                    // Drop the peek — pure find-by-scrub, no action — but the focus LINGERS (item 3) so a plain
                    // up-swipe on it within the window takes it back. Only the LIFT physics settle here;
                    // `scrubFocus` is left set and cleared by a deferred, token-guarded clear.
                    if reduceMotion {
                        scrubbing = false
                    } else {
                        withAnimation(.spring(response: peekSettleResponse, dampingFraction: peekSettleDamping)) {
                            scrubbing = false
                        }
                    }
                    openLingerWindow()
                case .vertical:
                    let latched = takeBackIndex
                    let wasStreaming = takeBackStreaming
                    takeBackStreaming = false
                    // Commit on the lift measured from the pivot baseline (item 3) so a scrub-pivot take-back
                    // commits on its OWN upward travel, not the scrub's prior horizontal distance.
                    let lift = value.translation.height - (pivotLiftBaseline ?? 0)
                    if TakeBackLift.shouldCommit(translationHeight: lift, threshold: takeBackThreshold),
                       let i = latched, i >= 0, i < frames.count {
                        let id = frames[i].id
                        takeBackIndex = nil
                        takeBackLift = 0
                        scrubFocus = nil                   // the print is leaving the line; drop any linger
                        onTakeBack(id)                     // enough upward travel: host COMPLETES the open + rise
                    } else {
                        // Not far enough — the host closes the opened gap back down (only if a live stream had
                        // begun), and the lifted print springs back onto the line.
                        if wasStreaming, let i = latched, i >= 0, i < frames.count {
                            onTakeBackCancelled(frames[i].id)
                        }
                        withAnimation(reduceMotion ? .easeOut(duration: takeBackReduceMotionDuration)
                                                   : .spring(response: takeBackSpringResponse, dampingFraction: takeBackSpringDamping)) {
                            takeBackLift = 0
                        }
                        takeBackIndex = nil
                        scrubFocus = nil
                    }
                case .none:
                    break
                }
            }
    }

    /// Stream one live take-back tick to the host (issue #153 items 1/4). The first GENUINE upward tick
    /// (`translationHeight < 0`) fires `onTakeBackBegan`; every tick thereafter streams the lift fraction
    /// (0…1 toward the threshold) and the horizontal `driftX` so the host opens the strip's gap with the hand
    /// AND steers the splice side. Factored out so the normal vertical drag and the scrub-pivot share it.
    private func streamTakeBack(translationHeight: CGFloat, driftX: CGFloat) {
        guard let idx = takeBackIndex, idx >= 0, idx < frames.count else { return }
        let id = frames[idx].id
        if translationHeight < 0, !takeBackStreaming {
            takeBackStreaming = true
            onTakeBackBegan(id)
        }
        if takeBackStreaming {
            let fraction = TakeBackLift.liftFraction(lift: min(0, translationHeight), threshold: takeBackThreshold)
            onTakeBackProgress(id, fraction, driftX)
        }
    }

    /// Open the scrub-LINGER window (issue #153 item 3): leave `scrubFocus` set and schedule a token-guarded
    /// clear after `scrubLingerWindow`, so a plain up-swipe landing on the focused print within the window takes
    /// it back. A newer scrub bumps the token, so a stale clear can't wipe a focus the newer scrub set.
    private func openLingerWindow() {
        lingerToken &+= 1
        let token = lingerToken
        DispatchQueue.main.asyncAfter(deadline: .now() + scrubLingerWindow) {
            // Only clear if no newer scrub opened a window AND no take-back drag is using the focus right now.
            if lingerToken == token, lineAxis == .none, !scrubbing {
                if reduceMotion { scrubFocus = nil }
                else { withAnimation(.easeOut(duration: 0.2)) { scrubFocus = nil } }
            }
        }
    }

    /// Reset the per-drag locals at the end of every line drag (the axis, the pivot lift + drift baselines, the
    /// scrub anchor). `scrubFocus` is deliberately NOT reset here — the linger window owns it.
    private func resetDragLocals() {
        lineAxis = .none
        pivotLiftBaseline = nil
        pivotDriftBaseline = nil
        scrubAnchorY = nil
    }
}

/// The DASHED PLACEHOLDER that hangs at the first peg when the line is empty (issue #153 item 3). A
/// dashed-outline empty frame in the film-neutral vocabulary — no peg, no fill, no text, no colour — sized to
/// a hung thumbnail so the keep-and-hang fly settles into exactly its slot. It carries a soft cross-fade so it
/// retires gracefully as the first real print arrives and returns when the line empties. Non-interactive.
private struct EmptyPrintPlaceholder: View {
    let size: CGSize

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .strokeBorder(
                .white.opacity(0.28),
                style: StrokeStyle(lineWidth: 1, dash: [4, 4])
            )
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

/// One pegged print on the line: the cached render clipped to a small rounded rect, a peg at the top-centre,
/// and the lift transforms (scrub peek + take-back drag + switch-off pluck). The print is positioned by the
/// parent (`.position`) so it can overlap its neighbours on a compressed line; this view only carries the
/// per-print lift/scale/fade — the unified `lineDrag` on the parent owns all touch.
private struct HungPrint: View {
    let frame: LightTableFrame
    let size: CGSize
    let namespace: Namespace.ID
    let reduceMotion: Bool
    /// SCRUB PEEK (issue #153 item 3): when true this print is the one under the finger — it lifts off the
    /// line and enlarges so it reads above the compressed run. No physics under Reduce Motion.
    var peeking: Bool = false
    var peekLift: CGFloat = 96
    var peekScale: CGFloat = 2.0
    /// The live upward lift while a take-back drag rides this print (<= 0). Springs back / fires in the parent.
    var takeBackLift: CGFloat = 0
    /// SWITCH-OFF pluck (issue #153 item 6, beat 1): when true this print lifts off the line and fades,
    /// after `pluckDelay`, so the develop reads as the prints leaving the clothesline left-to-right.
    var plucking: Bool = false
    var pluckLift: CGFloat = 72
    var pluckDelay: Double = 0

    // PEG/CLIP STYLING (issue #153 item 30, Carl 2026-06-11). The clip is now BLACK, superseding the prior
    // `.white.opacity(0.9)` body. Named so the feel is tunable by name on device.
    /// The clip body — black, near-opaque so it sits solid on the line (was `.white.opacity(0.9)`).
    private let pegBody: Color = .black.opacity(0.85)
    /// The clip's top highlight edge — a faint white lit-edge so the black body still catches the room light
    /// and reads as a physical object (not a second colour: a highlight on the black clip).
    private let pegHighlight: Color = .white.opacity(0.35)
    private let pegHighlightWidth: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            // The peg/clip — a small rounded bar, now BLACK (issue #153 item 30, Carl 2026-06-11). This
            // SUPERSEDES the prior white-peg colour law: the clips that hold the prints on the line read
            // black against both the lit room and the prints. NOT a colour-coding change — black is neutral,
            // the lasers stay the one red on the surface. The clip's shape/size/offset are unchanged so it
            // still reads as the same physical clip; a faint white highlight edge along the top keeps the
            // black body from going flat-dark against the de-glow (a lit-edge on a black clip, not a colour).
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(pegBody)
                .overlay(alignment: .top) {
                    // A 1pt highlight edge along the clip's top, so the black body still catches the room
                    // light and reads as a physical object rather than a hole punched in the line.
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .strokeBorder(pegHighlight, lineWidth: pegHighlightWidth)
                }
                .frame(width: 16, height: 8)
                .offset(y: 4)
                .zIndex(1)

            Image(decorative: frame.displayRender, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .clipped()
                .cornerRadius(4)
                // Destination of the keep-and-hang fly: SwiftUI interpolates the centred plate's render
                // down to this slot when the frame moves negatives -> kept in one transaction. The id is the
                // `.flight` case (issue #153 item 1), so it only ever pairs with the ONE in-flight strip
                // plate — never with a parked neighbour source.
                .matchedGeometryEffect(id: LineMatchID.flight(frame.id), in: namespace, isSource: false)
                .shadow(color: .black.opacity(0.4), radius: 4, y: 3)
        }
        // The print grows when it is the scrub peek; the take-back drag lifts it; switch-off plucks it clear.
        .scaleEffect(peeking ? peekScale : 1, anchor: .bottom)
        .offset(y: plucking ? -pluckLift : (peeking ? -peekLift : takeBackLift))
        .opacity(plucking ? 0 : 1)
        // The pluck and the peek both animate; the peek is driven by the parent's withAnimation so it tracks
        // the finger, and the pluck uses the staggered ease (instant-ish under Reduce Motion).
        .animation(reduceMotion ? .easeInOut(duration: 0.18)
                                : .easeIn(duration: 0.22).delay(pluckDelay),
                   value: plucking)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.8), value: peeking)
    }
}
