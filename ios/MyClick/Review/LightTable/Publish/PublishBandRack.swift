import SwiftUI

// MARK: - PublishBandRack — ADR-0028 Light Table publish: unified streams panel
//
// ONE unified streams panel (Carl, build D3): matrix rain sits BEHIND the whole pad; up to three reusable
// stream lanes stack at the TOP (round-robin 1→2→3→1, each holding 1–2 in-flight photos); Click chips wrap
// BELOW and are pushed down while lanes are active — lanes never draw over chips. When a lane empties it
// collapses and chips rewrap to full width. Drag-to-publish does NOT reflow during the drag; on publish start
// the photo allocates a top lane and pushes the chip block down, same as a streaming flick.
//
// IT FITS ITS CONTENT (spec: docs/design/light-table-streams-panel-fit-to-content-spec.md). The panel no longer
// has one height. It is anchored at the glass bottom and sizes its TOP edge to what it actually has to say: a
// SMALL stop holding the live destinations plus this photo's candidates, and an EXPANDED stop holding the full
// roster at the old height. ONE handle rides the top edge — the moving edge — and both taps and drags reach the
// same two stops; the edge never rests between them. Expansion is NOT sticky: paging to the next photo returns
// the panel to the small stop, which is safe because arming is durable (`ArmedClicksStore`) and the arming is
// what the expansion was for. The whole height model — including the leak-boundary rule that no state may hide
// an armed destination — lives in `StreamsPanelHeight`, pure and tested; this type measures the two inputs the
// model cannot compute (the chip wrap's rendered height, and the height through the last armed row) and renders
// what it resolves.
//
// FUNCTIONAL COLOUR (INV-2, approved). The two sanctioned functional colours ride ONLY on the per-chip coverage
// count: GREEN when this photo has faces for that Click, RED when a chip is armed but this photo has zero faces
// (advisory — it still publishes). Everything else is the grey-on-frosted-Material standard. Instructive, never
// decorative.
//
// NO BULK PUBLISH (ADR-0028 §2.6, already enforced by #20). There is no "Develop all" / "Publish all" control.
// The per-photo South flick (down into the armed streams) is the only publish path — the deliberate per-photo
// review gate. This surface offers no batch affordance, by design.
//
// FEEL IS DEVICE-ONLY-TRUTH: line height, sweep stagger, chip width, scroll feel are first-cut constants — Carl
// tunes them on real glass.

// MARK: - GlazeTuning — the STREAMS glaze's two feel values, live-tunable on glass (AF69)

/// The glaze's two feel values — how FUZZY (`blur`) and how DARK (`dim`) — held in one shared observable so
/// on-screen sliders can move them while the REAL band renders. Feel values are never allowed the
/// build → iPhone → guess loop; they get a variant flipper.
///
/// TWO SURFACES MOVE THESE, and the second one is the one that gets used (AF80):
///   * Settings > Developer > Feel — on the REAL app, on the REAL Light Table, reachable on a signed-in device.
///     Persisted via `AppSettings.glazeBlur` / `.glazeDim`, which seed this object at launch and write through
///     on every slider move. THIS is the reachable one.
///   * The `-LightTableGlazeRepro` rig (AF69) — a sim rig. It renders the real band, but the sim cannot sign in
///     (AF75), so Carl never reached it and the value it exists to settle got two build-and-guess cycles
///     instead. Kept, but redundant; see AF80's report.
///
/// THE DEFAULTS ARE THE SHIPPED VALUES — `defaultBlur` / `defaultDim`, the single home for both numbers.
/// Production never mutates this object EXCEPT through `AppSettings`'s seed + write-through, and that seed is
/// the default itself until a slider actually moves, so the band renders bit-identically to the constants these
/// replaced on any install where Carl has not tuned it.
///
/// AN OBSERVABLE, DELIBERATELY — not init params, not `@Environment`:
///   * INIT PARAMS would thread `LightTableView` → `PublishBandRackMount` → `PublishBandRack`, because the
///     values are spent inside `body`. Adding the SINGLE `dimmed:` arg already blew that body's type-checker
///     budget and forced `LightTableView.streamsBandOverlayContent` to be extracted — two more args walk into a
///     known failure, and would touch `TeleportSimRig` too (it passes no `dimmed:` today).
///   * A CUSTOM `EnvironmentKey` has a device-confirmed propagation burn on this codebase (`MyClicksHubView`
///     F6-H1: custom keys don't survive `.navigationDestination`). It would probably work here — there is no
///     `NavigationStack` in `LightTableView` — but an observable cannot fail.
/// An observable needs ZERO call-site changes.
final class GlazeTuning: ObservableObject {
    static let shared = GlazeTuning()

    // THE DEFAULTS LIVE HERE, ONCE. Every other mention of these numbers — the `@Published` seeds below,
    // `AppSettings`'s persisted override, the Settings > Developer > Feel reset buttons and their labels, the
    // AF69 rig's header — READS these statics rather than restating the literal. A restated constant is how
    // "Reset to default (2.0)" ended up resetting to 4.0 (AF73): the label was typed, the constant moved, and
    // nothing connected them. Deriving costs one static and makes that drift structurally impossible.

    /// How FUZZY — the Gaussian radius the band content recedes behind. THE SHIPPED VALUE.
    ///
    /// 2.0, down from 5 (Carl, build 1907, dialled on Settings > Developer > Feel). Every drop — 8 → 5 → 2 — has
    /// been Carl buying back MOTION, the first thing a Gaussian destroys: the matrix rain is fine vertical
    /// streaks, and as the radius climbs they smear into a flat wash, losing the fact that the panel is ALIVE,
    /// which is a large part of recognising it as a panel at all. At 5 he still could not see the rain move
    /// (build 1897: "I definitely can't see any rain moving or movement on it, for sure").
    ///
    /// THIS IS AN EYE VERDICT — do not re-derive it from the arithmetic. The 8 → 5 note reasoned that a radius of
    /// "~4+" was needed to destroy 10-12pt glyph structure, which predicts 2 leaves the pills readable and misses
    /// the acceptance. Carl tuned the real band on device and accepted 2 against that same acceptance —
    /// "recognise the panel but not read the content" — so it is the ESTIMATE that was refuted, not the value.
    /// Blur now carries the glaze ALONE: `defaultDim` is 0.
    static let defaultBlur: CGFloat = 2
    /// How DARK — the black dim's opacity over the band. THE SHIPPED VALUE.
    ///
    /// 0 — THE DIM IS OFF BY DEFAULT (Carl, build 1907, dialled on Settings > Developer > Feel; 0.10 before that,
    /// 0.50 before that). Zero is where the two earlier drops were always heading, and it settles the argument
    /// this comment used to make in the abstract: the dim CANNOT darken the band's ground, because
    /// `StreamingTheme.Palette.bg` is already RGB(7,8,9) — so a black wash over it buys nothing and spends 100%
    /// of its effect on the only two things that are NOT already black: the pills (`ink`, near white) and the
    /// `hairline` (white@0.14). The hairline is the band's top edge — its silhouette, and the whole cue that a
    /// panel is there at all. So the dim only ever ate the cues that make the band READ as a panel while doing
    /// nothing to the ground it was meant to darken: near-pure downside, now measured at zero. `blur` carries
    /// the glaze alone.
    ///
    /// THE DIAL STAYS, DEFAULTED OFF. Settings > Developer > Feel still exposes it and the overlay in `body`
    /// still renders it — a 0 here is `Color.black.opacity(0)`, which draws nothing. Keeping a tunable parked at
    /// 0 is deliberate, not an oversight: removing it would be a design change, and it costs nothing to leave the
    /// question re-askable on glass.
    static let defaultDim: Double = 0

    /// The LIVE fuzziness — starts at `defaultBlur`, moved by Settings > Developer > Feel (persisted via
    /// `AppSettings.glazeBlur`) or the AF69 rig's slider.
    @Published var blur: CGFloat = GlazeTuning.defaultBlur
    /// The LIVE dim — starts at `defaultDim`, moved by Settings > Developer > Feel (persisted via
    /// `AppSettings.glazeDim`) or the AF69 rig's slider.
    @Published var dim: Double = GlazeTuning.defaultDim
    /// RIG ONLY — pin the glaze on regardless of the toolbar's state; never set in production. The tuner's
    /// sliders mount ABOVE the table precisely so the toolbar's dismiss scrim can't eat them, but any tap that
    /// does reach the table collapses the open branch and un-glazes the surface being tuned. This is the
    /// belt-and-braces second line: the glaze stays up whatever the toolbar does.
    @Published var forceOn: Bool = false

    private init() {}
}

// MARK: - StreamsPanelTuning — the fit-to-content panel's feel values, live-tunable on glass

/// The three numbers that decide how the STREAMS panel's top edge MOVES, held in one shared observable so
/// Settings > Developer > Feel can drive them on the real Light Table. Same shape and the same reasons as
/// `GlazeTuning` above — read that comment for why an observable rather than init params or an environment key.
///
/// WHY THESE ARE FEEL VALUES AND NOT DECISIONS. The panel resizing as the photographer pages between photos is
/// INTENDED — it is the surface saying *the options changed for this picture*. A reviewer meeting it cold reads
/// it as instability, and the correct response is not to damp it but to make the motion LEGIBLE: the edge eases
/// slowly and confidently (a fast snap reads as a glitch), and an arriving candidate chip fades in AFTER the
/// edge has opened the space for it (simultaneous, the read is "the layout moved"; sequenced, the read is
/// "a new option arrived"). Both are eye verdicts, and this surface has already burned two build-and-guess
/// cycles on the glaze — see `GlazeTuning`.
///
/// THE DEFAULTS BELOW ARE STARTING POINTS, EXPLICITLY. The spec records them as "a starting point for tuning,
/// not a settled number" and says neither should be quoted anywhere as decided. They are here so the first
/// build has something to render.
final class StreamsPanelTuning: ObservableObject {
    static let shared = StreamsPanelTuning()

    // THE DEFAULTS LIVE HERE, ONCE — `AppSettings`'s persisted seeds and the Feel screen's reset buttons all
    // read these statics rather than restating the literal (AF73: a restated constant is how "Reset to default
    // (2.0)" ended up resetting to 4.0).

    /// How long the top edge takes to ease to its new stop. Deliberately SLOWER than the lane block's 0.22s, so
    /// the edge reads as deliberate rather than reactive.
    static let defaultEdgeDuration: Double = 0.28
    /// How long an arriving chip takes to fade in.
    static let defaultChipFade: Double = 0.18
    /// How long the chip waits after the edge starts opening before it fades in — the space has to exist before
    /// the chip lands in it.
    static let defaultChipDelay: Double = 0.06

    @Published var edgeDuration: Double = StreamsPanelTuning.defaultEdgeDuration
    @Published var chipFade: Double = StreamsPanelTuning.defaultChipFade
    @Published var chipDelay: Double = StreamsPanelTuning.defaultChipDelay

    private init() {}
}

struct PublishBandRack: View {
    @ObservedObject var model: LightTablePublishModel
    /// The frame the rack is armed for (the centred negative / loupe photo). nil → nothing on the table.
    let frame: LightTableFrame?
    /// Resolves a frame id when retrying a failed delivery (the photo may not be centred).
    let frameLookup: (UUID) -> LightTableFrame?
    /// THE CEILING — the EXPANDED stop's height, and the most the small stop is ever allowed to be. This is the
    /// band the rack used to fill unconditionally (spec: light-table-layout-spec.md — ~33% of the glass),
    /// computed by `PublishBandRackMount` from the filmstrip's RENDERED bottom down to the true glass bottom.
    ///
    /// RENAMED FROM `bandHeight` DELIBERATELY. It is no longer the height the rack renders at — the rack
    /// composes that itself in `resolvedHeight` and is usually much shorter — and a parameter still called
    /// `bandHeight` would have read as "this is how tall you are" at both call sites.
    let bandCeiling: CGFloat
    /// Resolves a frame id to a small thumbnail for the sweeping glyph (the real obscured pixels). The host
    /// passes the session's thumbnail for the frame; a nil return falls back to a neutral placeholder.
    let thumbnail: (UUID) -> CGImage?
    /// AF47/AF51 — GLAZE the STREAMS backdrop while the Light Table floating toolbar is EXPANDED at any menu
    /// level, to cut UI noise behind/below the open toolbar; restored to normal on collapse. The host
    /// (`LightTableView`) derives this from the toolbar's branch open/close and passes it in; `body` spends it
    /// on a blur over the band content plus a shape-matched dim above it.
    var dimmed: Bool = false
    /// THE RESIZE FREEZE'S FIRST TERM — true while the photographer is dragging the centred photo DOWN toward
    /// the streams (the flick-to-publish gesture). The panel must not resize under a live publish drag: the drag
    /// TARGET would move under the finger mid-gesture. The host owns the gesture, so the host owns this signal.
    ///
    /// ONE BOOL, NOT A STRUCT, on purpose. `LightTableView`'s body has twice blown the Swift type-checker's
    /// budget (the single `dimmed:` argument above is what forced `streamsBandOverlayContent` to be extracted),
    /// and a richer drag descriptor threaded through the same call site is a known way back into that failure.
    /// The freeze's SECOND term — active stream lanes — is read straight off the model and never travels.
    var publishDragging: Bool = false
    /// The bottom safe-area (home indicator) inset the panel's CONTENT must clear. The band's ground still draws
    /// through it to the glass edge — only the chips stop short. Zero is the correct value for any host that has
    /// already had the inset taken out of its own bounds (the teleport rig).
    ///
    /// NEW WITH FIT-TO-CONTENT, and not cosmetic. The old panel was ~290pt with its chips packed at the top, so
    /// the inset was absorbed by empty band. A content-sized panel pinned to the glass bottom drops the last chip
    /// row straight into the home indicator.
    var bottomInset: CGFloat = 0

    /// AF69 — the glaze's two feel values, read LIVE from the shared tuning object rather than held as
    /// constants here, so `-LightTableGlazeRepro` can move them on real glass. Defaults = the shipped values;
    /// production never mutates them, so this is inert outside the rig.
    @ObservedObject private var glaze = GlazeTuning.shared
    /// The fit-to-content panel's three feel values (edge curve + chip arrival), read LIVE from the shared
    /// tuning object so Settings > Developer > Feel moves them on the real Light Table.
    @ObservedObject private var feel = StreamsPanelTuning.shared

    @State private var failureDragOffset: CGFloat = 0
    @State private var gateDragOffset: CGFloat = 0

    /// WHICH STOP IS ACTIVE. `false` = the small, fit-to-content stop; `true` = the full roster at `bandCeiling`.
    /// NOT STICKY and deliberately un-persisted: it resets on every page (`onChange(of: frame?.id)`) and starts
    /// false on every mount. Persisting it would drift the surface back to permanently-full-height for anyone
    /// who expanded it once — undoing the change on the first use of the feature it introduces. What the user
    /// went looking for when they expanded — an arm — IS durable, in `ArmedClicksStore`.
    @State private var expanded = false
    /// The panel height while a handle drag is live, or nil at rest. The edge follows the finger between the two
    /// stops and SNAPS to the nearer one on release; it never rests here.
    @State private var handleDragHeight: CGFloat?
    /// MEASURED — the chip wrap's rendered geometry (its intrinsic height, and the height through the last ARMED
    /// row). Measured rather than re-derived from chip widths so this can never disagree with what
    /// `ExposurePillWrap` actually packed.
    ///
    /// BOTH TERMS ARE ZERO UNTIL THE FIRST LAYOUT PASS REPORTS, which resolves the panel to its bare chrome for
    /// one frame at mount. That is safe rather than a hidden-armed-chip hole, because the two numbers come from
    /// the SAME pass: on the frame where the chip area is zero, no chip has been laid out to hide.
    @State private var chipGeometry = StreamChipGeometry()
    /// The height the freeze is HOLDING, or nil when not frozen. Latched from `composedUnfrozenHeight` — which
    /// excludes the lane term precisely so a lane block animating in cannot corrupt the value being held — and
    /// cleared when the freeze lifts, at which point the model resolves once to the current content.
    @State private var heldPanelHeight: CGFloat?

    /// The band's silhouette — ONLY the top corners are rounded (the threshold edge into the room). Shared by the
    /// content clip, the dark ground and the glaze dim so all three stay shape-matched.
    private static let bandShape = UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 0,
                                                          bottomTrailingRadius: 0, topTrailingRadius: 16,
                                                          style: .continuous)
    // AF51 / AF47 / AF69 — the glaze's two feel values (`blur` = the Gaussian radius the content recedes behind,
    // `dim` = a black overlay's opacity) USED to be two constants here. They now live on `GlazeTuning.shared`,
    // where Settings > Developer > Feel moves them on glass. They no longer hold what this pair held: the
    // constants were 8 / 0.5, and Carl has since tuned them down to 2 / 0 on device.
    //
    // SETTLED ON GLASS (Carl, build 1907) — no longer a pending question. The acceptance, verbatim: "go out of
    // the focus to the point where you can still RECOGNISE THE PANEL but not READ THE CONTENT." The original
    // 8 / 0.5 failed it in the aggressive direction — the glaze buried the band rather than setting it back —
    // and two rounds of device tuning landed on blur 2 with the dim OFF entirely. See `GlazeTuning` for why the
    // dim went to zero and why its dial is still there.

    /// The glaze is ON when the host reports the toolbar expanded — OR when the tuner pins it (rig only).
    private var glazed: Bool { dimmed || glaze.forceOn }

    init(model: LightTablePublishModel,
         frame: LightTableFrame?,
         bandCeiling: CGFloat,
         frameLookup: @escaping (UUID) -> LightTableFrame? = { _ in nil },
         thumbnail: @escaping (UUID) -> CGImage?,
         dimmed: Bool = false,
         publishDragging: Bool = false,
         bottomInset: CGFloat = 0) {
        self.model = model
        self.frame = frame
        self.bandCeiling = bandCeiling
        self.frameLookup = frameLookup
        self.thumbnail = thumbnail
        self.dimmed = dimmed
        self.publishDragging = publishDragging
        self.bottomInset = bottomInset
    }

    // MARK: the height model — the two stops, the freeze, and the leak-boundary floor
    //
    // Every number below is fed to `StreamsPanelHeight`, which owns the arithmetic and is unit-tested. Nothing
    // here decides anything; it measures, and it renders what the model resolves.

    /// The full roster — the expanded stop's contents, and the source the default set is filtered from.
    private var allBands: [LightTablePublishBand] { model.validBands(for: frame) }

    /// The publish lane block's height right now (0 when no publish is in flight).
    private var laneBlockHeight: CGFloat {
        StreamsPanelHeight.laneBlockHeight(laneCount: model.activeVisualLanes.count,
                                           laneHeight: PublishMetrics.laneHeight,
                                           laneSpacing: PublishMetrics.laneSpacing,
                                           padTop: PublishMetrics.lanePadTop,
                                           padBottom: PublishMetrics.lanePadBottom)
    }

    /// The empty-state note row's height — nothing-live or zero-Click, never both, 0 when neither.
    private var noteHeight: CGFloat { emptyStateNote == nil ? 0 : StreamsPanelMetrics.noteHeight }

    /// THE RESIZE FREEZE. Two independent reasons the composed height must stop moving, unioned into one flag:
    /// a live publish drag (the drag target would move under the finger) and active stream lanes (the lanes are
    /// the second thing moving this edge, for a different reason). While either holds, the panel keeps its last
    /// resolved height and does not replay the changes it missed.
    private var frozen: Bool { publishDragging || !model.activeVisualLanes.isEmpty }

    /// The panel height the freeze LATCHES when it begins. Deliberately excludes the lane term: a lane block
    /// animating in must not be able to corrupt the value being held, and lanes appearing is itself one of the
    /// two things that starts the freeze.
    private var composedUnfrozenHeight: CGFloat {
        StreamsPanelHeight.resolve(heightInput(lanes: 0, frozen: nil, expanded: false)).panel
    }

    private func heightInput(lanes: CGFloat, frozen: CGFloat?, expanded: Bool) -> StreamsPanelHeight.Input {
        StreamsPanelHeight.Input(ceiling: bandCeiling,
                                 note: noteHeight,
                                 lanes: lanes,
                                 chipContent: chipGeometry.contentHeight,
                                 armedChipExtent: chipGeometry.armedExtent,
                                 bottomInset: bottomInset,
                                 expanded: expanded,
                                 frozenPanelHeight: frozen)
    }

    /// What the panel actually renders at, and what its chip area gets. A live handle drag overrides the panel
    /// height (the finger owns the edge for the length of the gesture) but never the chrome, so the chip area
    /// still follows from the same subtraction.
    private var resolvedHeight: StreamsPanelHeight.Resolved {
        let resolved = StreamsPanelHeight.resolve(heightInput(lanes: laneBlockHeight,
                                                              frozen: heldPanelHeight,
                                                              expanded: expanded))
        guard let dragged = handleDragHeight else { return resolved }
        let chrome = StreamsPanelMetrics.handleHeight + StreamsPanelMetrics.headerHeight
            + noteHeight + laneBlockHeight + bottomInset
        return StreamsPanelHeight.Resolved(panel: dragged, chipArea: max(0, dragged - chrome))
    }

    /// The lower of the two stops — where a released drag snaps back to, and the floor the drag is clamped at.
    private var smallStopHeight: CGFloat {
        StreamsPanelHeight.smallStop(heightInput(lanes: laneBlockHeight, frozen: nil, expanded: false))
    }

    // The band is assembled from extracted pieces rather than one long chain: this body has twice blown the
    // Swift type-checker's budget (cee3a24f, 6e9cad1b), and each piece below type-checks as its own expression.
    var body: some View {
        let panelH = resolvedHeight.panel
        bandContent
            .frame(maxWidth: .infinity, minHeight: panelH, maxHeight: panelH, alignment: .top)
            // THE EDGE EASES. Every route to a new height — paging, arming, a candidate arriving, the handle,
            // the freeze lifting — lands on `panelH`, so one animation here carries all of them on the same
            // curve. Feel value: see `StreamsPanelTuning`. Suppressed while a handle drag is live, because the
            // edge is following a finger 1:1 there and an ease would make it lag.
            .animation(handleDragHeight == nil ? .easeInOut(duration: feel.edgeDuration) : nil, value: panelH)
            // AF51 — the glaze's BLUR. It rides the CONTENT, inside the band's own clip: the ground, the top
            // hairline and the threshold edge are all applied AFTER it, so the band's silhouette stays crisp
            // while the rain and the chips go genuinely fuzzy. AF47 shipped the dim alone, on the belief that a
            // sampling effect could not read this surface — that caveat is about the UIKit stream grid; the band
            // is SwiftUI all the way down, so a real Gaussian works here, and it is what makes the backdrop
            // RECEDE rather than merely darken. As of build 1907 it IS the whole glaze — `dim` defaults to 0, so
            // the tuning ended on the exact inverse of what AF47 shipped. RADIUS, not identity, carries the
            // state: the subtree never re-mounts, so the Matrix rain's `TimelineView` keeps its clock and the
            // collapse restores clean.
            .blur(radius: glazed ? glaze.blur : 0)
            .animation(.easeInOut(duration: 0.2), value: glazed)
            .clipShape(Self.bandShape)
            // F18: the streaming section is DARK FROST — a near-opaque near-black ground (`Palette.bg`) with only
            // the TOP corners rounded (the threshold edge into the room) and the top hairline kept as that edge —
            // so the WHITE streaming animation (Matrix rain + sweeping glyphs) pops off it instead of washing out
            // over the light `.ultraThinMaterial` it used to sit on. The dark ground FORCES the F8 grey-on-frost
            // treatment here: the header/helper/no-Click text and the chip labels are all pushed to palette INK so
            // nothing disappears in light mode. The functional green/red coverage colours already read fine on dark.
            .background(StreamingTheme.Palette.bg.opacity(0.92), in: Self.bandShape)
            .overlay(Rectangle().fill(StreamingTheme.Palette.hairline).frame(height: 1), alignment: .top)
            // AF47 — the glaze's DIM. INERT BY DEFAULT as of build 1907: `GlazeTuning.defaultDim` is 0, so this
            // fills `Color.black.opacity(0)` and draws nothing until the Feel slider moves. It is NOT dead code —
            // the dial stays and this is what it drives; see `GlazeTuning.defaultDim`.
            //
            // WHY IT LOST. It layers over the blurred content, the ground AND the top hairline, but THE GROUND
            // CANNOT DARKEN: `Palette.bg` is RGB(7,8,9) — already black, so black-over-black moves it ~3 of 255.
            // The earlier claim that the band "darkens as well as softens" was arithmetic that doesn't hold.
            // Every visible point of a dim lands on the CONTENT (`ink` RGB(243,243,241), the matrix rain, the
            // chip labels) and on the top `hairline` (white@0.14, which the old 0.5 halved to ~0.07) — and that
            // hairline is the band's SILHOUETTE cue, the thing saying the band is still THERE. Dimming trades
            // away the very "plainly there" the glaze exists to keep, and that is exactly what Carl's eye
            // returned, twice: 0.5 → 0.10 → 0. Purely visual (`allowsHitTesting(false)`) so the band's arm/flick
            // gestures and the toolbar's own dismiss scrim keep working beneath it; faded in/out on `glazed` on
            // the same curve as the blur so the two move as one — at dim 0 that is a fade of nothing, harmless.
            .overlay {
                Self.bandShape
                    .fill(Color.black.opacity(glazed ? glaze.dim : 0))
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.2), value: glazed)
            }
            // The whole rack renders as if in dark mode, so any residual system-styled text (`.secondary`,
            // `Color.primary` on the chips) resolves to its LIGHT-on-dark variant regardless of the device's
            // light/dark setting — belt-and-suspenders for F18 so nothing washes out in light mode.
            .environment(\.colorScheme, .dark)
            // Both sheets mount OUTSIDE the glaze: a delivery failure or the video gate has to stay sharp and
            // readable even while the toolbar that triggered the glaze is still open.
            .overlay { failureSheet }
            .onChange(of: model.presentedFailure?.glyphID) { _, _ in failureDragOffset = 0 }
            .overlay { videoCapGate }
            .onChange(of: model.presentedVideoCapGate?.frameID) { _, _ in gateDragOffset = 0 }
            // NOT STICKY — paging to the next photo returns the panel to the small stop. The outcome of having
            // expanded already survives (arming is durable), so the tall panel does not need to.
            .onChange(of: frame?.id) { _, _ in
                expanded = false
                handleDragHeight = nil
            }
            // THE FREEZE LATCH. Captured on the edge into a freeze and cleared on the way out, rather than
            // recomputed while frozen — the whole point is that the model holds a value the content has since
            // moved away from. `composedUnfrozenHeight` excludes the lane term, so the fact that lanes appearing
            // is itself a freeze trigger cannot race the capture.
            .onChange(of: frozen) { _, isFrozen in
                heldPanelHeight = isFrozen ? composedUnfrozenHeight : nil
            }
    }

    @ViewBuilder private var bandContent: some View {
        let resolved = resolvedHeight
        let bands = allBands
        let shown = model.defaultBands(from: bands, frame: frame)
        // The chip area's own row block — everything below the handle, the header and the note.
        let panelH = max(0, resolved.chipArea + laneBlockHeight)
        VStack(alignment: .leading, spacing: 0) {
            handle(hidden: model.hiddenBandCount(from: bands, frame: frame))
            HStack {
                Text("STREAMS").font(StreamingTheme.Fonts.label()).tracking(1)
                    .foregroundStyle(StreamingTheme.Palette.ink)
                Spacer()
                // The active lens no longer captions itself here — the corner lens label ON THE PHOTO
                // ("Lens: As Taken" / "Lens: <Click>") is the single naming surface (chip-polish package).
                Text("Live Clicks rise · flick photo down to publish")
                    .font(StreamingTheme.Fonts.caption(10))
                    .foregroundStyle(StreamingTheme.Palette.inkDim)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 12)
            // A FIXED POINT HEIGHT, not the old `headerShare` (16% of the band). A proportional header on a
            // variable-height panel shrinks the STREAMS label exactly when the panel is small — the one moment
            // the label is carrying the most weight, because there is almost nothing else on the panel to say
            // what it is. 46pt is what 16% rendered at on the old ~288pt band, so a full-height panel is
            // unchanged.
            .frame(height: StreamsPanelMetrics.headerHeight, alignment: .center)
            .accessibilityIdentifier("lt-publish-band-header")

            ZStack(alignment: .topLeading) {
                // Matrix rain behind the whole unified panel — always present, brighter when any stream is live.
                UnifiedMatrixBackdrop(anyArmed: !model.armedClicks.isEmpty)

                VStack(alignment: .leading, spacing: 0) {
                    emptyStateNoteRow

                    UnifiedStreamsPanel(model: model,
                                        frame: frame,
                                        bands: expanded ? bands : shown,
                                        frameLookup: frameLookup,
                                        thumbnail: thumbnail,
                                        laneBlockHeight: laneBlockHeight,
                                        chipAreaHeight: resolved.chipArea,
                                        onChipGeometry: { chipGeometry = $0 })
                        .frame(height: panelH, alignment: .top)
                    // HOME-INDICATOR CLEARANCE. Inside the ZStack, so the matrix rain and the dark ground still
                    // run all the way to the glass edge — it is the CHIPS that stop short, not the band.
                    Color.clear.frame(height: bottomInset)
                }
            }
            .frame(height: max(0, panelH + noteHeight + bottomInset), alignment: .top)
            .clipped()
            .accessibilityIdentifier("lt-publish-unified-panel")
        }
    }

    // MARK: - the empty states — two of them, and they say different things

    /// The note the panel shows when it has nothing live to show, or nowhere to publish at all. Nil when
    /// neither applies. Zero-Click wins when both would be true: it says nothing about choosing a Click because
    /// there is no Click to choose.
    private var emptyStateNote: (text: String, identifier: String)? {
        if model.isZeroClick(frame) {
            return ("No Click to publish into", "lt-publish-band-noclick")
        }
        if model.isNothingLive(frame) {
            // Founder-approved copy, not a placeholder: a nudge with the next action in it. Fit-to-content is
            // what makes this state common — it is the state of every first run — and the panel had no words
            // for it before.
            return ("Nothing live yet — choose a Click to stream into", "lt-publish-band-nothinglive")
        }
        return nil
    }

    @ViewBuilder private var emptyStateNoteRow: some View {
        if let note = emptyStateNote {
            HStack(spacing: 8) {
                Text(note.text)
                    .font(StreamingTheme.Fonts.caption(12)).italic()
                    .foregroundStyle(StreamingTheme.Palette.inkDim)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: StreamsPanelMetrics.noteHeight)
            .accessibilityIdentifier(note.identifier)
        }
    }

    // MARK: - the handle — ONE affordance on the moving edge, two inputs that mean the same thing

    /// The handle rides the panel's TOP edge because that is the edge that MOVES: the panel is anchored at the
    /// glass bottom, so a handle on a static edge would be describing motion happening somewhere else.
    ///
    /// TWO INPUTS, ONE MEANING. A tap toggles the stops; a drag moves the edge live and snaps to the nearer stop
    /// on release. There is no state the drag can reach that the tap cannot, and the edge never rests between
    /// stops — drag is a faster route to a stop, not a continuous resize.
    ///
    /// THE LABEL IS ASYMMETRIC ON PURPOSE and should not be "fixed" into a symmetric pair. Collapsed, the user's
    /// question is *what am I missing?* and a count answers it. Expanded, they can already see everything and
    /// their only remaining question is *how do I get out of this?* — where a count would be redundant.
    ///
    /// IT IS PRESENT IN EVERY STATE, including both empty states: a handle that disappears in one state and
    /// reappears in another is a worse affordance than one that is always there. It GREYS OUT and goes inert in
    /// the two states where it has nothing to do — nothing is hidden, or the resize is frozen — and looking
    /// switched off is the point in both cases. A handle that looks live but silently defers its stop change
    /// until a publish finishes is a control that lies about whether it heard you.
    @ViewBuilder private func handle(hidden: Int) -> some View {
        let inert = frozen || (!expanded && hidden == 0)
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            Image(systemName: expanded ? "chevron.down" : "chevron.up")
                .font(.system(size: 9, weight: .bold))
            Text(handleLabel(hidden: hidden))
                .font(StreamingTheme.Fonts.caption(11))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(inert ? StreamingTheme.Palette.inkFaint.opacity(0.45)
                               : StreamingTheme.Palette.inkDim)
        .frame(maxWidth: .infinity)
        .frame(height: StreamsPanelMetrics.handleHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !inert else { return }
            Haptics.selectionTick()
            expanded.toggle()
        }
        // A drag on the handle owns the edge for the length of the gesture — hence `.highPriorityGesture`: the
        // Light Table's own table-wide drag sits under this surface and would otherwise starve a short pull
        // (the same starvation the loupe's brush gestures hit).
        .highPriorityGesture(handleDrag(inert: inert))
        // Belt-and-braces on top of the `inert` guards inside both inputs, and the reason it is here rather than
        // instead of them: this is what makes the inert state legible to VoiceOver, which cannot see the grey.
        .disabled(inert)
        .accessibilityIdentifier("lt-streams-handle")
        .accessibilityLabel(handleLabel(hidden: hidden))
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(expanded ? "expanded" : "collapsed")
    }

    private func handleLabel(hidden: Int) -> String {
        if expanded { return "Show fewer" }
        // NOT "0 more" — an inert control that reports a quantity of nothing reads as a bug. When the small stop
        // already holds the whole roster the handle names that state instead, greyed (founder decision).
        return hidden > 0 ? "\(hidden) more" : "All streams shown"
    }

    private func handleDrag(inert: Bool) -> some Gesture {
        let small = smallStopHeight
        let ceiling = bandCeiling
        // The drag's ORIGIN is derived, not stashed in state at touch-down. The handle is inert during a freeze,
        // so at the moment a drag can start the panel is resting at exactly one of the two stops and `expanded`
        // says which — which removes a piece of gesture state whose staleness inside a re-created gesture
        // closure would show up as the edge jumping on the first tick.
        let base = expanded ? ceiling : small
        return DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard !inert else { return }
                handleDragHeight = StreamsPanelHeight.draggedHeight(base: base,
                                                                    translation: value.translation.height,
                                                                    smallStop: small, expandedStop: ceiling)
            }
            .onEnded { value in
                handleDragHeight = nil
                guard !inert else { return }
                let live = StreamsPanelHeight.draggedHeight(base: base, translation: value.translation.height,
                                                            smallStop: small, expandedStop: ceiling)
                let toExpanded = StreamsPanelHeight.snapsToExpanded(liveHeight: live,
                                                                    smallStop: small, expandedStop: ceiling)
                if toExpanded != expanded { Haptics.selectionTick() }
                expanded = toExpanded
            }
    }

    @ViewBuilder private var failureSheet: some View {
        if let failure = model.presentedFailure {
            PublishFailureSheet(detail: failure,
                                dragOffset: $failureDragOffset,
                                onRetry: {
                                    if let frame = frameLookup(failure.frameID) {
                                        model.retryPresentedFailure(frame: frame)
                                    } else {
                                        model.dismissFailure()
                                        model.flash("That photo isn't on the Light Table anymore.")
                                    }
                                },
                                onDismiss: { model.dismissFailure() })
            .zIndex(1000)
        }
    }

    /// The honest video-length gate (spec: "Publish gate") — presented BEFORE publishing an over-length clip.
    @ViewBuilder private var videoCapGate: some View {
        if let gate = model.presentedVideoCapGate {
            VideoCapGateSheet(gate: gate,
                              dragOffset: $gateDragOffset,
                              onPublishFirst: {
                                  if let frame = frameLookup(gate.frameID) {
                                      model.publishFirstSecondsFromGate(frame: frame)
                                  } else {
                                      model.dismissVideoCapGate()
                                      model.flash("That video isn't on the Light Table anymore.")
                                  }
                              },
                              onUpgrade: { model.requestVideoCapUpgrade() },
                              onDismiss: { model.dismissVideoCapGate() })
            .zIndex(1001)
        }
    }
}

// MARK: - PublishMetrics — the ADR-0028 line + selection layout

private enum PublishMetrics {
    /// One reusable stream lane row height (1–2 photos ride horizontally inside).
    static let laneHeight: CGFloat = 38
    static let laneSpacing: CGFloat = 4
    /// The lane block's own padding above and below the stack of lanes. NAMED rather than typed inline at the
    /// `.padding` calls because the height model has to add exactly these two numbers: the old code subtracted
    /// the lanes plus a bare `- 6` from the chip area while the block actually rendered 6 above and 4 below, so
    /// the chip scroll view overflowed its parent by 4pt and was rescued only by the panel's `.clipped()`.
    static let lanePadTop: CGFloat = 6
    static let lanePadBottom: CGFloat = 4
    /// The sweeping glyph side (matches the teleport reconstitution glyph, 28).
    static let glyph: CGFloat = 28
    /// A selection chip's height + corner (two-section chip — mockup chip-two-section-2).
    static let chipHeight: CGFloat = 44
    static let chipCorner: CGFloat = 12
    /// Horizontal inset for lane content + the wrap grid.
    static let padH: CGFloat = 12
    /// The chip wrap's vertical inset, top and bottom.
    static let chipPadV: CGFloat = 6
    /// The gap between wrapped chip rows.
    static let chipRowSpacing: CGFloat = 6
}

// MARK: - StreamChipGeometry — the two measured terms in the panel's height model

/// What the rendered chip wrap tells the height model. MEASURED rather than re-derived from chip widths,
/// because the chips hug their content (`ExposurePillWrap` places every chip at its own
/// `sizeThatFits(.unspecified)` width) and a second implementation of that packing would be a second thing to
/// keep in step with the first.
struct StreamChipGeometry: Equatable {
    /// The wrap's full intrinsic height including its own vertical padding — the `chipContent` term.
    var contentHeight: CGFloat = 0
    /// The height through the LAST ARMED chip's row, including the wrap's top padding — the leak-boundary floor
    /// the chip area may compress to but never below. 0 when nothing is armed.
    var armedExtent: CGFloat = 0
}

private struct StreamChipGeometryKey: PreferenceKey {
    static var defaultValue = StreamChipGeometry()
    static func reduce(value: inout StreamChipGeometry, nextValue: () -> StreamChipGeometry) {
        let next = nextValue()
        value.contentHeight = max(value.contentHeight, next.contentHeight)
        value.armedExtent = max(value.armedExtent, next.armedExtent)
    }
}

// MARK: - UnifiedMatrixBackdrop — ambient rain behind the whole unified panel

private struct UnifiedMatrixBackdrop: View {
    let anyArmed: Bool
    private static let idleRainOpacity: Double = 0.28

    /// This backdrop drives `MatrixFlowView` with an EXTERNAL clock (`now:`), which takes the branch that
    /// has no `paused:` of its own — so `MatrixFlowView`'s internal `\.surfaceIsCovered` gate cannot reach
    /// it. The clock lives here, so the gate has to live here too.
    @Environment(\.surfaceIsCovered) private var surfaceIsCovered

    var body: some View {
        // Was an UNCAPPED, UNGATED `TimelineView(.animation)` — the only Matrix instance running at full
        // display rate (120 Hz on ProMotion) with no pause reason at all, while the band's subtree
        // deliberately never re-mounts. Capped to the same 20 Hz the hub rows use, and paused when
        // covered. Render work only; nothing here touches the camera queue.
        TimelineView(.animation(minimumInterval: MatrixFlowView.scrollSurfaceAnimationInterval,
                                paused: surfaceIsCovered)) { timeline in
            MatrixFlowView(now: timeline.date.timeIntervalSinceReferenceDate)
                .opacity(anyArmed ? 1 : Self.idleRainOpacity)
                .animation(.easeInOut(duration: 0.3), value: anyArmed)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

// MARK: - UnifiedStreamsPanel — lanes stack at top, wrap chips below (pushed down)

private struct UnifiedStreamsPanel: View {
    @ObservedObject var model: LightTablePublishModel
    let frame: LightTableFrame?
    /// The destinations to render: the DEFAULT SET at the small stop, the full roster at the expanded stop.
    /// Passed in rather than derived here so both stops read one `validBands` call per render pass.
    let bands: [LightTablePublishBand]
    let frameLookup: (UUID) -> LightTableFrame?
    let thumbnail: (UUID) -> CGImage?
    /// The lane block's height, resolved by the ONE height model in `PublishBandRack` and handed down — the
    /// lanes and the chips are two terms in one sum, so neither may size itself independently.
    let laneBlockHeight: CGFloat
    /// What the height model left for the chips after the chrome and the lanes took their rows.
    let chipAreaHeight: CGFloat
    let onChipGeometry: (StreamChipGeometry) -> Void

    private var sortedActiveLanes: [Int] {
        model.activeVisualLanes.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !sortedActiveLanes.isEmpty {
                VStack(spacing: PublishMetrics.laneSpacing) {
                    ForEach(sortedActiveLanes, id: \.self) { laneIndex in
                        StreamLaneRow(model: model,
                                      laneIndex: laneIndex,
                                      thumbnail: thumbnail)
                            .frame(height: PublishMetrics.laneHeight)
                    }
                }
                .padding(.horizontal, PublishMetrics.padH)
                .padding(.top, PublishMetrics.lanePadTop)
                .padding(.bottom, PublishMetrics.lanePadBottom)
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(.easeInOut(duration: 0.22), value: sortedActiveLanes)
            }

            StreamSelection(model: model, frame: frame, bands: bands,
                            availableHeight: chipAreaHeight,
                            onGeometry: onChipGeometry)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .animation(.easeInOut(duration: 0.22), value: laneBlockHeight)
        // Teleport landing geometry: each armed/in-flight band maps to a point in its visual lane row.
        .background {
            GeometryReader { g in
                let f = g.frame(in: .named(LightTableView.teleportSpace))
                var middles: [UUID: CGPoint] = [:]
                var targetBands = Set(model.teleport?.targetBandIDs ?? [])
                for (band, glyphs) in model.flowing where !glyphs.isEmpty {
                    targetBands.insert(band)
                }
                for band in targetBands {
                    let lane = model.visualLane(for: band)
                    guard sortedActiveLanes.contains(lane) else { continue }
                    let slot = sortedActiveLanes.firstIndex(of: lane) ?? 0
                    let p = landingPoint(for: band, laneSlot: slot, laneCount: sortedActiveLanes.count,
                                         size: f.size)
                    middles[band] = CGPoint(x: f.minX + p.x, y: f.minY + p.y)
                }
                return Color.clear.preference(key: TeleportGeometryKey.self,
                                              value: TeleportGeometry(laneMiddles: middles))
            }
        }
    }

    private func landingPoint(for band: UUID, laneSlot: Int, laneCount: Int,
                              size: CGSize) -> CGPoint {
        let laneTop = CGFloat(laneSlot) * (PublishMetrics.laneHeight + PublishMetrics.laneSpacing)
            + PublishMetrics.lanePadTop
        let y = laneTop + PublishMetrics.laneHeight / 2
        let targets = model.flowing.keys.filter { model.visualLane(for: $0) == model.visualLane(for: band) }
            .sorted { $0.uuidString < $1.uuidString }
        let slot = targets.firstIndex(of: band) ?? 0
        let count = max(1, targets.count)
        let frac = count > 1 ? CGFloat(slot) / CGFloat(count - 1) : 0.5
        let usable = max(0, size.width - PublishMetrics.padH * 2 - PublishMetrics.glyph)
        let x = PublishMetrics.padH + PublishMetrics.glyph / 2 + frac * usable * 0.6
        return CGPoint(x: x, y: y)
    }
}

// MARK: - StreamLaneRow — one of up to three reusable lanes at the top of the unified panel

private struct StreamLaneRow: View {
    @ObservedObject var model: LightTablePublishModel
    let laneIndex: Int
    let thumbnail: (UUID) -> CGImage?

    private var laneGlyphs: [(band: UUID, glyph: LightTableFlowingGlyph)] {
        model.flowing.flatMap { band, glyphs -> [(UUID, LightTableFlowingGlyph)] in
            guard model.visualLane(for: band) == laneIndex else { return [] }
            return glyphs.map { (band, $0) }
        }
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.025))
                GeometryReader { ch in
                    ForEach(laneGlyphs, id: \.glyph.id) { item in
                        let land = laneLanding(for: item.band, size: ch.size)
                        if item.glyph.teleporting, let teleport = model.teleport {
                            let p = min(max((now - teleport.startedAt) / teleport.duration, 0), 1)
                            ReconstitutingGlyph(image: thumbnail(item.glyph.frameID), reveal: CGFloat(p),
                                                side: PublishMetrics.glyph, now: now)
                                .position(x: land.x, y: land.y)
                        } else {
                            let laneName = item.glyph.failureDetail?.destinationName
                                ?? model.name(for: item.band)
                            RidingGlyph(image: thumbnail(item.glyph.frameID),
                                        glyphID: item.glyph.id,
                                        phase: item.glyph.phase,
                                        progress: item.glyph.progress,
                                        isMyPhotos: item.band == model.myPhotosID,
                                        laneName: laneName,
                                        failureDetail: item.glyph.failureDetail,
                                        startX: land.x,
                                        laneWidth: ch.size.width,
                                        laneY: land.y,
                                        lineHeight: ch.size.height,
                                        side: PublishMetrics.glyph,
                                        now: now,
                                        onCatch: { withAnimation { model.retractFlowing(item.glyph, from: item.band) } },
                                        onFailureTap: { model.presentFailure(glyphID: item.glyph.id, in: item.band) })
                        }
                    }
                }
            }
        }
        .overlay(Rectangle().fill(StreamingTheme.Palette.hairline2).frame(height: 1), alignment: .bottom)
        .accessibilityIdentifier("lt-stream-lane-\(laneIndex + 1)")
    }

    private func laneLanding(for band: UUID, size: CGSize) -> CGPoint {
        let bandsInLane = model.flowing.keys.filter { model.visualLane(for: $0) == laneIndex }
            .sorted { $0.uuidString < $1.uuidString }
        let slot = bandsInLane.firstIndex(of: band) ?? 0
        let count = max(1, bandsInLane.count)
        let frac = count > 1 ? CGFloat(slot) / CGFloat(count - 1) : 0.15
        let usable = max(0, size.width - PublishMetrics.glyph)
        let x = PublishMetrics.glyph / 2 + frac * usable * 0.7
        return CGPoint(x: x, y: size.height / 2)
    }
}

// MARK: - StreamSelection — the compact, row-major-wrapping Live chip grid (ADR-0028 §2.3)
//
// One chip per destination, in `validBands` order: Live destinations sit first, non-live Click streams reorder by
// faces-in-this-photo, and non-live My Photos stays available after the Click rows. Each chip has a leading Live
// switch; the separate manual Pin affordance is gone.
//
// WHICH DESTINATIONS is no longer decided here. The host passes `bands` — the DEFAULT SET (live + this photo's
// candidates + My Photos) at the panel's small stop, the full roster at the expanded stop. The ordering is the
// same at both stops; only the membership differs.
//
// LAYOUT (LT-2b): chips wrap ROW-MAJOR — left-to-right across the row, then onto a new row when the next chip
// won't fit. The grid lives inside a VERTICAL ScrollView, so a set too large for `availableHeight` scrolls within
// it — which is also the panel's OVERFLOW behaviour when the fit-to-content height hits its ceiling. Nothing new
// was invented for overflow; this is it. This replaces the earlier column-major packing (three rows per column,
// horizontal scroll for more columns).
//
// IT ALSO MEASURES ITSELF. The panel's height model needs two numbers this layout owns — the wrap's intrinsic
// height, and the height through the last ARMED row — and reports them up through `onGeometry`. The measurement
// cannot oscillate: the wrap's packing depends only on the available WIDTH, which the panel's height never
// changes.
private struct StreamSelection: View {
    @ObservedObject var model: LightTablePublishModel
    let frame: LightTableFrame?
    /// The destinations to show at the current stop — see the type comment.
    let bands: [LightTablePublishBand]
    /// The chip area the height model resolved — chips wrap row-major and scroll vertically within it.
    let availableHeight: CGFloat
    /// Reports the measured wrap geometry up to the height model.
    let onGeometry: (StreamChipGeometry) -> Void

    /// The chip wrap's own coordinate space, so a chip's measured `maxY` is relative to the TOP OF THE PADDED
    /// WRAP rather than to the scroll view's moving content offset — a scrolled chip block would otherwise
    /// report a height that changes as the user scrolls it.
    private static let wrapSpace = "lt-stream-chip-wrap"

    @ObservedObject private var feel = StreamsPanelTuning.shared

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            // Intrinsic-width flow wrap (LT-2b) — NOT a column grid. Each chip sizes to its full Click name;
            // chips pack left-to-right and wrap onto new rows; overflow scrolls vertically within `availableHeight`.
            ExposurePillWrap(spacing: PublishMetrics.chipRowSpacing) {
                ForEach(bands) { band in
                    StreamChip(
                        band: band,
                        coverage: coverageCount(band),
                        chipHeight: PublishMetrics.chipHeight,
                        armDisabled: false,
                        pulseTick: model.rejectionPulse,
                        isViewing: model.isViewing(band.id),
                        onArmToggle: {
                            withAnimation(.easeInOut(duration: 0.12)) { model.toggleArm(band.id, for: frame) }
                        },
                        onViewToggle: {
                            withAnimation(.easeInOut(duration: 0.12)) { model.toggleViewing(band.id, for: frame) }
                        }
                    )
                    .background { chipProbe(armed: band.armed) }
                    // The arriving candidate FADES IN — it does not slide, and it does not arrive with the edge.
                    // The edge opens the space first (see the delay below) and the chip settles into it, so the
                    // read is "a new option arrived" rather than "the layout moved".
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PublishMetrics.padH)
            .padding(.vertical, PublishMetrics.chipPadV)
            .coordinateSpace(name: Self.wrapSpace)
            .animation(.easeInOut(duration: feel.chipFade).delay(feel.chipDelay), value: bands.map(\.id))
        }
        .frame(height: availableHeight, alignment: .top)
        .onPreferenceChange(StreamChipGeometryKey.self) { onGeometry($0) }
        .accessibilityIdentifier("lt-stream-selection")
    }

    /// One chip's contribution to the measured wrap geometry. Reports its own bottom edge in the wrap's space
    /// (plus the wrap's bottom padding, which no chip covers) as the content height, and the same number as the
    /// armed extent when this chip is armed. `StreamChipGeometryKey` reduces both with `max`, so the content
    /// height is the last row's bottom and the armed extent is the last ARMED row's bottom.
    private func chipProbe(armed: Bool) -> some View {
        GeometryReader { g in
            let bottom = g.frame(in: .named(Self.wrapSpace)).maxY + PublishMetrics.chipPadV
            Color.clear.preference(key: StreamChipGeometryKey.self,
                                   value: StreamChipGeometry(contentHeight: bottom,
                                                             armedExtent: armed ? bottom : 0))
        }
    }

    /// The chip's per-photo recognised-face count (shown beside the name). 0 for Apple Photos.
    private func coverageCount(_ band: LightTablePublishBand) -> Int {
        if band.isMyPhotos { return 0 }
        guard let frame else { return 0 }
        return model.coverage(of: frame, in: band.id)
    }
}

// MARK: - StreamChip — the TWO-SECTION destination chip (chip-polish package, 2026-07-08)
//
// ONE rounded rect per destination, split by a hairline into two sections (founder-approved mockup:
// chip-two-section-2):
//
//   - LENS section (left, the variable one): Click name + recognised-count + a small eye glyph while this
//     lens is active. Tap toggles the ACTIVE LENS (radio — same semantics as before).
//   - LIVE section (right, a standard fixed width, FULL chip height — not a pill): the arm toggle. Tap
//     arms/disarms (unchanged semantics; arming stays sticky, INV-1).
//
// ALL STATE LIVES IN THE SECTION BACKGROUNDS (`DestinationChipState`): armed LIVE = RED fill (the single
// deliberate colour exception alongside blue = action — red = live); active lens = the eye glyph + a
// SUBTLY BRIGHTENED fill and white text — plain, quiet, because the loud lens signal now lives ON THE
// PHOTO (`LensLookTreatment` distortion + vignette + rim + the corner label); inert sections = neutral
// dark. The chip PERIMETER is a static hairline that never changes with state — no rings, no
// borders-as-state, no glass, no blue anywhere on the chip. (The active section was briefly LIQUID GLASS —
// superseded 2026-07-08 on device feedback: no refractive content on the flat dark panel.)
//
// WIDTH (AF50). The chip is VARIABLE, hugging its content: `ExposurePillWrap` measures every chip at
// `sizeThatFits(.unspecified)` and places it at exactly that width, so the natural width of the two sections IS
// the pill's width — every point of slack inside is a point of pill. The LENS hugs `name · count · face` with the
// name capped at `nameMaxWidth`, past which it truncates rather than growing the pill toward the row width; the
// LIVE section is a fixed `liveSectionWidth` and never derives from the lens. Deliberately NOT
// `.fixedSize(horizontal:)`: that proposes nil width down the whole subtree, which would hand the name its
// untruncated ideal and defeat the cap — the wrap's measure-then-place-at-that-size pass is what makes it hug.
private struct StreamChip: View {
    let band: LightTablePublishBand
    let coverage: Int
    /// Fixed chip height — row-major wrap uses the standard `PublishMetrics.chipHeight`; extra rows scroll
    /// vertically inside the panel's chip area rather than each chip stretching to fill it. Fixed is also what
    /// makes the fit-to-content panel quantise to whole rows for free, so no text rewrap can produce a
    /// half-row shimmy in the panel's height (`StreamsPanelHeight`, "No floor").
    var chipHeight: CGFloat = PublishMetrics.chipHeight
    /// True when streaming is off for this Click — the chip stays visible but the arm toggle is inert.
    let armDisabled: Bool
    let pulseTick: Int
    /// True when the table is currently showing THIS destination's outgoing render (the active lens).
    let isViewing: Bool
    let onArmToggle: () -> Void
    /// The lens-section tap: toggle THIS destination as the active lens (radio). Independent of arming.
    let onViewToggle: () -> Void

    @State private var pulse: CGFloat = 1

    private static let neutralFill = Color(white: 0.11)
    /// The active lens section's SUBTLE brightened fill — quiet on purpose; the loud signal is on the photo.
    private static let lensBrightFill = Color(white: 0.24)
    /// Red = live (mockup #d3453b) — the deliberate colour exception.
    private static let liveRed = Color(red: 0.827, green: 0.271, blue: 0.231)
    /// The LIVE section's STANDARD width — a constant, never derived from the lens (AF50). See `liveSection`.
    private static let liveSectionWidth: CGFloat = 50
    /// The lens name's ceiling — past it the name truncates rather than growing the pill (AF50). ~23 characters
    /// at 12pt semibold, so ordinary Click names still read in full and only a rambling one is cut.
    ///
    /// 140 IS A DECISION, NOT AN UNTUNED DEFAULT — do not "optimise" it down for density. ~78pt was the
    /// REJECTED alternative: it fits two pills per row at a standard width, but it truncates MID-LENGTH names,
    /// and reading the full Click name beats packing the row (Carl, 2026-07-17). A future density pass has to
    /// buy its room somewhere else.
    private static let nameMaxWidth: CGFloat = 140

    private var laneName: String { band.isMyPhotos ? "Apple Photos" : band.name }
    private var state: DestinationChipState { DestinationChipState(lensActive: isViewing, armed: band.armed) }

    /// The ONE functional-colour surface on the chip (INV-2): the per-photo coverage count + face glyph.
    /// GREEN when this photo has recognised faces for the Click (fires even if the chip is unarmed), RED when
    /// the chip is armed but this photo has zero faces (advisory — it still publishes), else neutral grey.
    /// Restores the `chipColour` logic the f3be5f20 two-section rewrite deleted.
    private var coverageColour: Color {
        if coverage > 0 { return StreamingTheme.Palette.go }      // GREEN — faces present (fires even if unarmed)
        if band.armed  { return StreamingTheme.Palette.alert }    // RED — armed but zero faces
        return StreamingTheme.Palette.inkFaint                    // neutral grey
    }

    var body: some View {
        HStack(spacing: 0) {
            lensSection
            Rectangle()
                .fill(StreamingTheme.Palette.hairline)
                .frame(width: 1)
            liveSection
        }
        .frame(height: chipHeight)
        .clipShape(RoundedRectangle(cornerRadius: PublishMetrics.chipCorner, style: .continuous))
        // STATIC perimeter hairline — shape only, NEVER state.
        .overlay(
            RoundedRectangle(cornerRadius: PublishMetrics.chipCorner, style: .continuous)
                .stroke(StreamingTheme.Palette.hairline, lineWidth: 1)
        )
        .opacity(armDisabled ? 0.55 : 1)
        .scaleEffect(pulse)
        // The nothing-armed rejection pulses the chips once. Device-only feel — first pass.
        .onChange(of: pulseTick) { _, _ in
            withAnimation(.interpolatingSpring(stiffness: 600, damping: 10)) { pulse = 1.04 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                withAnimation(.interpolatingSpring(stiffness: 600, damping: 10)) { pulse = 1 }
            }
        }
        .animation(.easeInOut(duration: 0.16), value: state)
        .accessibilityIdentifier("lt-stream-chip-\(laneName)")
    }

    // MARK: lens section (B) — name + count + eye; glass when this lens is active

    private var lensSection: some View {
        // AF46 — spacing tightened (6 → 5) so the name · count · face group packs closer, shaving width off
        // every pill after AF28 widened it with the face glyph + count.
        HStack(spacing: 5) {
            // The ONE elastic child: capped so a rambling Click name truncates (tail ellipsis) instead of
            // growing the pill, while a normal name still reports its natural width and the section hugs it.
            // No `.fixedSize` here — that would force the ideal width and the cap could never bite.
            Text(laneName)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: Self.nameMaxWidth, alignment: .leading)
            if !band.isMyPhotos {
                // Coverage count + face glyph — the restored functional-colour surface (INV-2). The inner
                // `.foregroundStyle(coverageColour)` overrides the parent HStack's lens grey/white for JUST
                // these two views: GREEN faces-present, RED armed-but-empty (advisory), else neutral grey. The
                // face glyph draws in the current foreground colour, so it inherits the same tint automatically.
                // (f3be5f20's two-section rewrite stripped this to a plain grey Text; this puts the number +
                // face mark back — the prior-art layout, glyph BESIDE the number.)
                HStack(spacing: 2) {   // AF46 — glyph hugs the count (3 → 2) to trim pill width
                    Text("· \(coverage)")
                        .font(.system(size: 12, weight: .semibold))
                    IconFaceGlyph()
                        .frame(width: 12, height: 12)
                }
                // Rigid, so the row's only give is the name — the count + face never squeeze to buy it width.
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(coverageColour)
            }
            // The eye marks the active lens. AF46 kept its slot reserved while hidden so activation could never
            // re-wrap the row; AF50 drops the reserve — an always-empty ~19pt after the face was the bulk of the
            // "large gap" Carl reads on every inactive pill, and the reflow it guarded against is both rare (the
            // lens is a radio: one chip gains the slot exactly as another gives it back) and already animated,
            // since `onViewToggle` fires inside `withAnimation`.
            if state.showsEyeGlyph {
                Image(systemName: "eye")
                    .font(.system(size: 10, weight: .semibold))
            }
        }
        .foregroundStyle(state.lensActive ? Color.white : StreamingTheme.Palette.inkFaint)
        // AF46 — asymmetric inset (was `.horizontal, 12`): the TRAILING gap after the face glyph / eye was the
        // main slack that stopped pills pairing, so it drops to 8 while the leading name breathing stays ~10.
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(maxHeight: .infinity)
        .background { lensSectionBackground }
        .contentShape(Rectangle())
        .onTapGesture {
            Haptics.lensFlip()
            onViewToggle()
        }
        .accessibilityLabel("\(laneName) lens")
        .accessibilityValue(state.lensActive ? "active" : "off")
        .accessibilityAddTraits(state.lensActive ? .isSelected : [])
    }

    /// LIQUID GLASS when this lens is active — the SAME glass object as the photo plate, reading by its
    /// highlights (animated specular sheen + glassy edge + subtle tint), because the chip sits on the flat
    /// dark panel with nothing to refract. Neutral dark otherwise.
    @ViewBuilder private var lensSectionBackground: some View {
        switch state.lensSectionFill {
        case .lensBright:
            LensChipGlass()
        case .neutral, .liveRed:
            Self.neutralFill
        }
    }

    // MARK: - LensChipGlass — the active-lens chip section as liquid glass

    /// The active-lens chip section rendered as LIQUID GLASS — the same glass object as the photo plate, but
    /// reading by its HIGHLIGHTS rather than refraction. The chip sits on the flat dark STREAMS panel with
    /// almost nothing behind it to refract (the exact reason an earlier flat-glass chip read as plain
    /// white-on-black and was rejected), so three highlight cues carry the glass read: (1) the SAME slow
    /// animated specular sheen as the photo (`LensSheen`, `.plusLighter`); (2) a fixed bright glassy top-edge
    /// lip; (3) a subtle cool tint so it never reads as flat white. Over the real iOS 26 `glassEffect`
    /// (a brightened translucent material below 26). The eye glyph + white text ride on top (added by the
    /// caller). Purely decorative; the section's tap is owned by `lensSection`.
    private struct LensChipGlass: View {
        /// A subtle cool tint over the glass so it never reads as flat white on the dark panel — a "sampled
        /// toward the content" stand-in (the plate's content is warm/neutral; a cool lip is the classic glass
        /// tell).
        private static let tint = Color(red: 0.60, green: 0.71, blue: 0.86)

        var body: some View {
            TimelineView(.animation) { timeline in
                let phase = LensSheen.phase(at: timeline.date)
                ZStack {
                    base
                    // (1) Living-glass cue — the slow specular streak carries the read on the dark panel.
                    Rectangle()
                        .fill(LinearGradient(gradient: LensSheen.gradient(phase: phase, peak: 0.6),
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .blendMode(.plusLighter)
                    // (2) The glassy top-edge lip — a fixed bright specular hairline.
                    LinearGradient(colors: [.white.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom)
                        .mask(VStack(spacing: 0) { Rectangle().frame(height: 2); Spacer(minLength: 0) })
                        .blendMode(.plusLighter)
                }
                .compositingGroup()
            }
        }

        @ViewBuilder private var base: some View {
            if #available(iOS 26.0, *) {
                Rectangle().fill(Self.tint.opacity(0.20))
                    .glassEffect(.regular, in: Rectangle())
            } else {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    Rectangle().fill(Self.tint.opacity(0.16))
                    Rectangle().fill(Color(white: 0.30).opacity(0.35))
                }
            }
        }
    }

    // MARK: live section (A) — full-height arm toggle; red when armed

    private var liveSection: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(state.armed ? Color.white : Color(white: 0.34))
                .frame(width: 6, height: 6)
            Text("LIVE")
                .font(.system(size: 10, weight: .bold))
                .tracking(1.0)
        }
        .foregroundStyle(state.armed ? Color.white : StreamingTheme.Palette.inkFaint)
        // STANDARDISED — the same control is the same size on every pill, so it never resizes. It used to be
        // measured off the lens (AF46: `max(50, lensSectionWidth * 0.44)`), which coupled a fixed piece of
        // content ("● LIVE") to a variable one: a long Click name inflated the lens, the lens inflated LIVE, and
        // the LIVE areas came out visibly bigger on some pills than others. 50pt is the width the short-named
        // pills already settled at under AF46's floor — i.e. the size the standard pills read as — and it stays
        // a comfortable tap target at the chip's full height.
        .frame(width: Self.liveSectionWidth)
        .frame(maxHeight: .infinity)
        .background(state.liveSectionFill == .liveRed ? Self.liveRed : Self.neutralFill)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !armDisabled else { return }
            Haptics.armLive()
            onArmToggle()
        }
        .accessibilityIdentifier("lt-publish-live-\(laneName)")
        .accessibilityLabel("Live")
        .accessibilityValue(state.armed ? "on" : "off")
        .accessibilityAddTraits(state.armed ? .isSelected : [])
    }
}

// MARK: - IconFaceGlyph — the fingerprint-face-in-shutter mark, lifted from the app icon
//
// A small reusable SwiftUI shape recreating the app-icon's face (ios/scripts/generate-app-icon.py): a round
// opening with two eyes, a straight vertical nose, and a gentle smile arc, drawn in the current foreground
// colour so it inherits the coverage colour.
struct IconFaceGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            let r = s / 2
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            ZStack {
                Circle().stroke(lineWidth: max(0.8, s * 0.07))
                Circle().frame(width: s * 0.14, height: s * 0.14)
                    .position(x: c.x - 0.30 * r, y: c.y - 0.20 * r)
                Circle().frame(width: s * 0.14, height: s * 0.14)
                    .position(x: c.x + 0.30 * r, y: c.y - 0.20 * r)
                Capsule()
                    .frame(width: max(0.8, s * 0.06), height: s * 0.22)
                    .position(x: c.x, y: c.y + 0.04 * r)
                SmileArc()
                    .stroke(lineWidth: max(0.8, s * 0.06))
                    .frame(width: s * 0.40, height: s * 0.22)
                    .position(x: c.x, y: c.y + 0.34 * r)
            }
        }
    }

    private struct SmileArc: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                           control: CGPoint(x: rect.midX, y: rect.maxY * 1.4))
            return p
        }
    }
}

// MARK: - ReconstitutingGlyph — the bottom-up teleport reveal of a sweeping glyph (lands on the ONE line)
//
// The in-line render of a glyph WHILE it is teleporting in: the destination thumbnail revealed from its BOTTOM
// up to fraction `reveal` (lock-synced to the photo's drain via the shared teleport `p`), with a bright scan
// line at the fill front + faint forming-glyphs above it. Sits at the glyph's spread landing point on the ONE
// streaming line, exactly where the same glyph then sweeps normally (RidingGlyph) once the teleport completes.
private struct ReconstitutingGlyph: View {
    let image: CGImage?
    /// 0 = nothing rebuilt yet; 1 = fully formed. Drives the bottom-up clip.
    let reveal: CGFloat
    let side: CGFloat
    /// The SHARED animation clock from `StreamingLine`'s single `TimelineView` (MED-2) — no per-glyph timeline.
    let now: TimeInterval
    private static let corner: CGFloat = 6
    private static let cell: CGFloat = 12
    private static let alphabet = Array("01ｱｲｳｴｵｶｷｸﾊﾋﾌ7F3A")

    var body: some View {
        Canvas { ctx, size in
            let r = max(0, min(1, reveal))
            let rect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
            let fillH = size.height * r
            let frontY = size.height - fillH
            if let image, fillH > 0.5 {
                let revealed = CGRect(x: 0, y: frontY, width: size.width, height: fillH)
                ctx.drawLayer { layer in
                    layer.clip(to: Path(roundedRect: revealed, cornerRadius: Self.corner * min(1, r)))
                    layer.draw(Image(decorative: image, scale: 1, orientation: .up), in: rect)
                }
                var scan = Path()
                scan.move(to: CGPoint(x: 0, y: frontY))
                scan.addLine(to: CGPoint(x: size.width, y: frontY))
                ctx.stroke(scan, with: .color(.white.opacity(0.95)), lineWidth: 1.5)
            }
            let resolved: [GraphicsContext.ResolvedText] = Self.alphabet.map {
                ctx.resolve(Text(String($0)).font(.system(size: 10, design: .monospaced)).foregroundColor(.white))
            }
            var yy = frontY - Self.cell / 2
            var k = 0
            while yy > 0 {
                let mut = Int(now * 9) + k * 7
                ctx.opacity = 0.3
                ctx.draw(resolved[abs(mut) % resolved.count], at: CGPoint(x: size.width / 2, y: yy), anchor: .center)
                yy -= Self.cell; k += 1
            }
            ctx.opacity = 1
        }
        .frame(width: side, height: side)
    }
}

// MARK: - PublishFailureSheet — ToolCard-style popup for a frozen failed delivery glyph

private struct PublishFailureSheet: View {
    let detail: LightTablePublishFailureDetail
    @Binding var dragOffset: CGFloat
    let onRetry: () -> Void
    let onDismiss: () -> Void

    private var scrimFade: Double { Double(max(0, 1 - max(0, dragOffset) / 280)) }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.42 * scrimFade)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }

            card
                .offset(y: dragOffset)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .accessibilityIdentifier("lt-publish-failure-sheet")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 16) {
            Capsule()
                .fill(Color.white.opacity(0.35))
                .frame(width: 40, height: 5)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { value in dragOffset = max(0, value.translation.height) }
                        .onEnded { value in
                            if value.translation.height > 80 || value.predictedEndTranslation.height > 180 {
                                onDismiss()
                            } else {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { dragOffset = 0 }
                            }
                        }
                )

            Text(detail.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)

            Text("To \(detail.destinationName)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .textCase(.uppercase)
                .tracking(0.4)

            Text(detail.message)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)

            if let technical = detail.technicalDetail, !technical.isEmpty {
                Text(technical)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.35))
                    .lineLimit(2)
            }

            HStack(spacing: 12) {
                Button(action: onDismiss) {
                    Text("Not now")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lt-publish-failure-dismiss")

                Button(action: onRetry) {
                    Text("Retry")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(Color.black.opacity(0.88))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lt-publish-failure-retry")
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            StreamingTheme.Palette.bg.opacity(0.96),
            in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 0,
                                       bottomTrailingRadius: 0, topTrailingRadius: 18, style: .continuous)
        )
        .ignoresSafeArea(edges: .bottom)
    }
}

// MARK: - VideoCapGateSheet — the honest "publish the first N seconds" gate for an over-length clip
//
// Spec ("Publish gate"): reassuring, not a scold. The full video is never touched — this only trims the copy
// that goes to a Stream. Three ways out: publish the first N seconds (trim + send), unlock full-length sharing
// (the future bolt-on stub), or back out. Never the old fake "the upload didn't finish / Retry".
private struct VideoCapGateSheet: View {
    let gate: VideoCapGate
    @Binding var dragOffset: CGFloat
    let onPublishFirst: () -> Void
    let onUpgrade: () -> Void
    let onDismiss: () -> Void

    private var scrimFade: Double { Double(max(0, 1 - max(0, dragOffset) / 280)) }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.42 * scrimFade)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }

            card
                .offset(y: dragOffset)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .accessibilityIdentifier("lt-video-cap-gate-sheet")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 16) {
            Capsule()
                .fill(Color.white.opacity(0.35))
                .frame(width: 40, height: 5)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { value in dragOffset = max(0, value.translation.height) }
                        .onEnded { value in
                            if value.translation.height > 80 || value.predictedEndTranslation.height > 180 {
                                onDismiss()
                            } else {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { dragOffset = 0 }
                            }
                        }
                )

            Text("Streams keep the first \(gate.capSeconds) seconds")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)

            Text("To \(gate.destinationName)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .textCase(.uppercase)
                .tracking(0.4)

            Text("Your full video stays with you — this only trims the copy that goes to a Stream. Publish the first \(gate.capSeconds) seconds, or unlock full-length sharing.")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 10) {
                Button(action: onPublishFirst) {
                    Text("Publish the first \(gate.capSeconds) seconds")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(Color.black.opacity(0.88))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lt-video-cap-publish-first")

                Button(action: onUpgrade) {
                    Text("Unlock full-length sharing")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lt-video-cap-upgrade")

                Button(action: onDismiss) {
                    Text("Not now")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lt-video-cap-dismiss")
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            StreamingTheme.Palette.bg.opacity(0.96),
            in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 0,
                                       bottomTrailingRadius: 0, topTrailingRadius: 18, style: .continuous)
        )
        .ignoresSafeArea(edges: .bottom)
    }
}

// MARK: - RidingGlyph — the UNIFIED 3-beat publish glyph that SWEEPS the ONE line: PREP → TRAVEL → ACK
//
// ADR-0028: the published copy RIDES ALONG the one streaming line — its x-POSITION sweeps from its spread start
// (`startX`, where it reconstituted) toward the right edge, bracketed by a prep ring (entering) and an ack ring
// (confirming). Every in-flight upload draws one of these on the SAME line, each on its own clock.
//
// THE BEATS (mapped onto the model's existing phases):
//   1. PREP   (`.sealing`)  — the glyph SITS at `startX` with a prep ring.
//   2. TRAVEL (`.uploading`) — the glyph SWEEPS from `startX` → the line's right edge, x interpolated by
//      `progress` (0 = start, 1 = edge). The border is FULL the whole ride; POSITION is the progress indicator.
//   3. ACK    (`.chasing`)  — the glyph RESTS at the right edge with an ack ring, then DEPARTS (`.delivered`
//      glide-off) or FREEZES + error badge on failure.
//
// WHAT DIFFERS PER STREAM — only the PROGRESS SOURCE + the PREP/ACK INDICATOR (`isMyPhotos`):
//   - CLICK STREAMS: travel `progress` is the REAL relay byte % (the ride takes exactly as long as the upload).
//     PREP + ACK are INDETERMINATE — a lapping chase comet (beat length unknown).
//   - APPLE PHOTOS: travel `progress` is the SIMULATED 1/3/1 ramp; PREP + ACK are DETERMINATE rings that fill
//     0→1. Depart still gates on the REAL save (fail-loud).
//
// An upward grab cancels the in-flight publish/save (the model decides cancel vs durable Retract).
private struct RidingGlyph: View {
    let image: CGImage?
    let glyphID: UUID
    let phase: LightTableFlowingGlyph.Phase
    /// 0→1 along the line. Source: the REAL relay byte % for streams, the SIMULATED ramp for Apple Photos.
    let progress: Double
    let isMyPhotos: Bool
    let laneName: String
    let failureDetail: LightTablePublishFailureDetail?
    /// The glyph's x at TRAVEL START — its spread landing point on the one line (where it reconstituted).
    let startX: CGFloat
    let laneWidth: CGFloat
    /// The glyph's y track on the line (a small per-glyph spread so simultaneous sweeps don't stack).
    let laneY: CGFloat
    /// The ACTUAL streaming-line height (the animation half of the Streams band). The glyph frames itself to this
    /// so its `.position(y: laneY)` lands correctly now that the line fills its half rather than a fixed 46pt.
    let lineHeight: CGFloat
    let side: CGFloat
    /// The SHARED animation clock from `StreamingLine`'s single `TimelineView` (MED-2). All N glyphs read this
    /// ONE clock instead of each hosting its own `TimelineView(.animation)`, so the line redraws once per frame
    /// no matter how many uploads are in flight. `timeIntervalSinceReferenceDate`, matching the old per-glyph
    /// `timeline.date.timeIntervalSinceReferenceDate`.
    let now: TimeInterval
    let onCatch: () -> Void
    let onFailureTap: () -> Void

    @State private var grab: CGSize = .zero
    @State private var phaseEnteredAt: TimeInterval = CFAbsoluteTimeGetCurrent()

    /// The glyph's x at TRAVEL END — the RIGHT end of the line (sweep rightward, off the right edge — the "sent"
    /// direction, matching the WhatsApp two-ticks-off-the-right metaphor).
    private var travelEndX: CGFloat { laneWidth - Self.travelEdgeInset - side / 2 }
    private static let travelEdgeInset: CGFloat = 6
    private static let departGlide: CGFloat = 64
    /// Matches `RingNavShell.edgeStripWidth` (F14) — failed glyphs inset left of the trailing cross-drag strip so
    /// the red badge tap target isn't swallowed by the ring's full-height edge hit zone.
    private static let ringEdgeStripWidth: CGFloat = 32
    private static let failedEdgeClearance: CGFloat = 8

    private static let prepRingDuration: Double = 1.0 * LightTablePublishModel.publishSlowmo
    private static let ackRingDuration: Double = 1.0 * LightTablePublishModel.publishSlowmo

    private static let corner: CGFloat = 6
    private static let cometLength: Double = 0.22
    private static let cometLapsPerSecond: Double = 0.85 / LightTablePublishModel.publishSlowmo

    private var failed: Bool { phase == .failed }
    private var chasing: Bool { !isMyPhotos && (phase == .sealing || phase == .chasing) }

    var body: some View {
        // Reads the SHARED `now` (MED-2) — no own `TimelineView`. The piece is a pure function of `now`, the
        // model phase/progress, and `phaseEnteredAt`, so the visuals are identical to the per-glyph clock.
        let elapsed = max(0, now - phaseEnteredAt)
        let x = glyphX()
        let ring = ringFraction(elapsed: elapsed)
        glyphCore(ring: ring)
            .overlay(alignment: .topTrailing) { glyphBadge }
            .position(x: x, y: laneY)
            .animation(failed ? nil : .easeInOut(duration: 0.18), value: x)
            .onChange(of: phase) { _, _ in phaseEnteredAt = CFAbsoluteTimeGetCurrent() }
            .onAppear { phaseEnteredAt = CFAbsoluteTimeGetCurrent() }
    }

    /// The glyph's x for the current beat: PREP sits at `startX`, TRAVEL sweeps start→end by `progress`, ACK
    /// rests at the end, DELIVERED glides past the end (off the line), FAILED freezes inset from the right edge
    /// so the red badge clears F14's trailing cross-drag strip.
    private func glyphX() -> CGFloat {
        let endX = max(startX, travelEndX)
        switch phase {
        case .sealing:
            return startX
        case .uploading:
            return startX + (endX - startX) * CGFloat(min(max(progress, 0), 1))
        case .chasing:
            return endX
        case .failed:
            let safeEnd = laneWidth - Self.ringEdgeStripWidth - Self.failedEdgeClearance - side / 2
            return min(endX, max(startX, safeEnd))
        case .delivered:
            return endX + Self.departGlide
        }
    }

    private func ringFraction(elapsed: Double) -> Double {
        switch phase {
        case .uploading, .delivered, .failed:
            return 1
        case .sealing:
            return isMyPhotos ? min(max(elapsed / Self.prepRingDuration, 0.001), 1) : 1
        case .chasing:
            return isMyPhotos ? min(max(elapsed / Self.ackRingDuration, 0.001), 1) : 1
        }
    }

    @ViewBuilder private func glyphCore(ring: Double) -> some View {
        glyphImage
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                .strokeBorder(StreamingTheme.Palette.hairline, lineWidth: 1))
            .overlay(
                RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                    .trim(from: 0, to: max(0.001, ring))
                    .stroke(failed ? StreamingTheme.Palette.alert : StreamingTheme.Palette.lit,
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            )
            .overlay { if chasing { chaseComet } }
            .offset(grab)
            .gesture(catchDragGesture)
            .accessibilityIdentifier("lt-publish-glyph")
    }

    /// The top-trailing badge — mounted OUTSIDE `glyphCore`'s drag gesture so a failed-state tap isn't starved.
    @ViewBuilder private var glyphBadge: some View {
        if failed {
            Button(action: onFailureTap) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(StreamingTheme.Palette.alert)
                    .padding(3)
                    .background(Circle().fill(Color.black.opacity(0.6)))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delivery to \(laneName) failed — tap for details")
            .accessibilityIdentifier("lt-publish-failure-badge")
        } else {
            Image(systemName: "arrow.uturn.up")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(Color.white)
                .padding(2).background(Circle().fill(Color.black.opacity(0.5)))
                .padding(1)
        }
    }

    /// Upward grab to catch/retract. Lives on `glyphCore` only — the failure badge overlay sits above it.
    private var catchDragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in grab = v.translation }
            .onEnded { v in
                if v.translation.height < -22 { onCatch() }
                grab = .zero
            }
    }

    @ViewBuilder private var glyphImage: some View {
        if let image {
            Image(decorative: image, scale: 1, orientation: .up)
                .resizable().scaledToFill()
        } else {
            StreamingTheme.Palette.panel2
        }
    }

    @ViewBuilder private var chaseComet: some View {
        // Driven by the SHARED `now` (MED-2) — no nested per-glyph `TimelineView` (the comet was the second
        // per-frame clock each chasing glyph used to host).
        let head = (now * Self.cometLapsPerSecond).truncatingRemainder(dividingBy: 1)
        let tailEnd = head + Self.cometLength
        ZStack {
            cometArc(from: head, to: min(tailEnd, 1))
            if tailEnd > 1 { cometArc(from: 0, to: tailEnd - 1) }
        }
    }

    private func cometArc(from: Double, to: Double) -> some View {
        RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
            .trim(from: from, to: to)
            .stroke(StreamingTheme.Palette.litBright,
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
    }
}

#if DEBUG
// MARK: - Previews — exercise the failed-glyph popup in isolation (build 1115)
//
// A real publish failure needs a live relay error; these previews stand up the `RidingGlyph` in its `.failed`
// phase directly so the tap-on-red-icon → alert popup can be verified in the canvas without driving a real
// upload. The two variants cover a Click-stream failure (a relay error reason) and a My Photos save failure.
private struct RidingGlyphPreviewHarness: View {
    let isMyPhotos: Bool
    let laneName: String
    let failureDetail: LightTablePublishFailureDetail

    @State private var dragOffset: CGFloat = 0
    @State private var presented: LightTablePublishFailureDetail?

    var body: some View {
        ZStack {
            StreamingTheme.Palette.bg.opacity(0.92).ignoresSafeArea()
            RidingGlyph(image: nil,
                        glyphID: failureDetail.glyphID,
                        phase: .failed,
                        progress: 0.62,
                        isMyPhotos: isMyPhotos,
                        laneName: laneName,
                        failureDetail: failureDetail,
                        startX: 40,
                        laneWidth: 360,
                        laneY: 60,
                        lineHeight: 120,
                        side: PublishMetrics.glyph,
                        now: 0,
                        onCatch: {},
                        onFailureTap: { presented = failureDetail })
        }
        .frame(width: 360, height: 120)
        .environment(\.colorScheme, .dark)
        .overlay {
            if let detail = presented {
                PublishFailureSheet(detail: detail,
                                    dragOffset: $dragOffset,
                                    onRetry: { presented = nil },
                                    onDismiss: { presented = nil })
            }
        }
    }
}

#Preview("Failed glyph — Click stream") {
    RidingGlyphPreviewHarness(isMyPhotos: false,
                              laneName: "New school Click",
                              failureDetail: LightTablePublishFailureDetail(
                                glyphID: UUID(), frameID: UUID(), bandID: UUID(),
                                destinationName: "New school Click", isMyPhotos: false,
                                title: "Click key out of date",
                                message: "This Click's encryption key changed while you were publishing.",
                                technicalDetail: nil, shortSummary: "group key out of date"))
}

#Preview("Failed glyph — My Photos") {
    RidingGlyphPreviewHarness(isMyPhotos: true,
                              laneName: "My Photos",
                              failureDetail: LightTablePublishFailureDetail(
                                glyphID: UUID(), frameID: UUID(), bandID: UUID(),
                                destinationName: "My Photos", isMyPhotos: true,
                                title: "Couldn't save to My Photos",
                                message: "myClick couldn't write this photo to Apple Photos.",
                                technicalDetail: nil, shortSummary: "nothing was written"))
}
#endif
