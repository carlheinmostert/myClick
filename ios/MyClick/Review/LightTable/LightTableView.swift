import SwiftUI

/// The Light Table surface — the darkroom "clothesline". A film-frame plate of UNDECIDED negatives floats
/// over a frosted live viewfinder; 2-axis gestures cut (up), keep (down), or page (sideways). A KEPT
/// negative shrinks and flies down to hang on a DRYING LINE pinned along the bottom (the kept prints,
/// pegged). The light-switch is now the ONLY commit: switching off dries the hung prints into Apple Photos
/// and powers down; undecided negatives persist. A hung print is dragged back UP to return to the strip.
///
/// SLICE 2 — motion choreography. The surface warms up in place (the outer cross-dissolve in
/// ViewfinderView dissolves the live feed into this surface like a bulb coming up to temperature; the
/// backlit glass warms in and the plate forms — fade + scale, no bottom-up slide), then the switch-off
/// warm-down. All physics gate behind Reduce Motion (cross-fade fallbacks). The model
/// (`LightTableSession`) is still the source of truth; this view owns only the ephemeral animation /
/// gesture / undo-timer state.
///
/// HAND-DRIVEN GESTURES (issue #153 wave, items 7/8/10/11). The earlier pass offset the finger but then
/// fired CANNED release animations (a discrete keep fly, a self-playing 16-strip shred), which read
/// disjointed — "the picture snapped on its own". Now EVERY gesture tracks the hand and completes only on
/// release. The drag's live translation drives the transform continuously:
///   - PAGE (horizontal): the strip tracks the finger ~1:1 the instant the axis locks, and a cover-flow
///     scale (driven off the live `stripOffsetX`, not an animation) grows the incoming neighbour toward
///     full size while the centre plate eases down a hair. Release "throws" to the nearest frame with a
///     short settling spring.
///   - KEEP (down): the centred negative follows the finger AND progressively shrinks/descends toward a
///     print bound for the drying line, proportional to `keepProgress` (drag.height over ~220pt). Release
///     past the threshold finishes the travel and clips it onto the line (`session.keep` + the
///     matched-geometry destination interpolates the last leg); a soft thunk haptic lands it. Released
///     short, it springs back.
///   - CUT (up): the centred negative LIFTS up and floats ON TOP of the strip (out of its slot) tracking
///     the finger, while the successor's tail slides in beneath it to HEAL the gap (driven off
///     `cutProgress`). Release past the threshold tears it apart IN THE AIR above the strip and flies the
///     strips up OFF the screen top (ShredStrips no longer clips to the plate), then runs the unchanged
///     `requestShred` + 4s undo flow; a sharper haptic fires on the tear. Released short, it springs back
///     and the strip un-heals.
///   - HINT (item 8): while a vertical drag is live, a floating word ("Keep" low / "Cut" high) grows in as
///     |drag.height| approaches the commit threshold (`DragHint`). Text-driven, no colour-coding.
///
/// PLATE vs INSPECT. At rest the plate renders a STATIC `Image`, so the SwiftUI 2-axis drag (page /
/// keep / cut) owns the gesture cleanly — a full-screen `ZoomableImageView` (a `UIScrollView` with an
/// always-on triage pan) would otherwise swallow those drags. A pinch or double-tap on the plate enters
/// a full-screen INSPECT + manual face-fix overlay (`LightTableInspectEditor`) backed by the real
/// `ZoomableImageView` — native pinch/pan/double-tap, the trim drop, AND interactive marker editing
/// (add / select / move / resize / delete + reverse-detect-on-tap) re-obscured against the frame's
/// decrypted original and persisted via `session.applyFaceFix` on close. A Done control returns to the
/// table. This keeps both surfaces correct without the two gesture systems fighting.
struct LightTableView: View {
    @ObservedObject var session: LightTableSession
    let liveFrame: CGImage?                 // ViewfinderModel.displayImage, for the frosted backdrop
    let saver: PhotoSaving
    var onPowerOff: () -> Void              // the light switch: dismiss; the table persists

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    /// Shared matched-geometry namespace for the keep-and-hang fly AND the take-back rise: each negative's
    /// view is the source, each drying-line thumbnail the destination. A keep moves the frame negatives ->
    /// kept in one transaction and SwiftUI interpolates the shrink + fly from plate to clothesline slot; a
    /// take-back runs it in reverse (line -> centre). The source modifier rides each frame's PERSISTENT view
    /// identity (`frameView`) at the same chain position as the shipped build-356 keep, so the approved keep
    /// fly is byte-unchanged — only the slot-content swap that used to sit under it is gone.
    @Namespace private var lineNS

    /// The frame currently open in the full-screen inspect overlay; nil at rest (on the table).
    @State private var inspecting: LightTableFrame?
    @State private var drag: CGSize = .zero
    /// The axis the current table drag is locked to. Once the dominant direction is clear (past a small
    /// threshold) the gesture commits to ONE straight axis for the rest of the drag — pure vertical
    /// (keep/shred) OR pure horizontal (page), never diagonal. Reset to `.none` on gesture end.
    @State private var dragAxis: DragAxis = .none
    @State private var pendingUndo: UUID?
    @State private var undoTask: Task<Void, Never>?

    private enum DragAxis { case none, horizontal, vertical }

    // Choreography state.
    @State private var activated = false            // beat 1: backlight + plate lift
    @State private var pageOffset: CGFloat = 0       // beat 4: paging slide
    @State private var shred: ShredState?            // the cut tear, in flight (hand-driven; release → fly off top)
    @State private var switchingOff = false          // beat 5: reverse-then-dismiss guard

    /// HAND-DRIVEN TEAR snapshot (issue #153 item 1, build-356 feedback). Pre-rasterised ONCE per up-drag —
    /// the whole-plate render + the 16 column crops — before the finger reaches the commit boundary, so
    /// crossing the boundary mounts the shred with no mid-drag render hitch. Captured lazily on the first
    /// up-drag tick past a small threshold (well short of `commitTravel`); cleared whenever a vertical drag
    /// ends without a committed cut (spring-back) or once the cut hands off to the undo flow. The plate is
    /// rigid during the lift, so the snapshot taken early is identical to one taken at the boundary.
    private struct TearSnapshot: Equatable {
        let id: UUID
        let render: CGImage
        let strips: [CGImage?]
    }
    @State private var tearSnapshot: TearSnapshot?
    /// True once `Haptics.cutTear()` has fired for the CURRENT up-drag (one shot at the boundary crossing),
    /// so a finger that hovers across the boundary doesn't re-buzz every tick. Reset on gesture end / when
    /// the finger fully retreats below the boundary (the tear un-mounts and can re-fire on the next crossing).
    @State private var tearHapticFired = false

    /// The plate's resting size. The plate stays ~320pt wide so the neighbours peek at the screen edges.
    private let plateSize = CGSize(width: 320, height: 444)

    /// Vertical travel (pt) over which a keep/cut drag reaches full progress (0 → 1). The plate is fully
    /// transformed-toward-verdict by this distance; the commit THRESHOLD (`commitTravel`) is shorter, so a
    /// committed release usually fires before progress saturates. Tunable on device.
    private let verdictTravel: CGFloat = 220
    /// How far a vertical drag must travel to COMMIT on release (keep or cut). Matches the old 60pt feel.
    private let commitTravel: CGFloat = 60
    /// How far a horizontal drag must travel to page on release. The old 60pt commit, kept tunable.
    private let pageCommit: CGFloat = 60

    // COMMIT-SPEED TUNING (issue #153 — Carl: "the picture moving in is so fast you can't see it"). Now that
    // the DRAG tracks the finger live, the commit SETTLES were the only canned motion and they were too
    // quick to read. These slow the keep fly, the next-slides-in, and the take-back insert into the
    // ~0.4–0.55s band so the open/close reads clearly. First-pass values; Carl tunes the feel on device.
    /// The kept negative's fly from its released position down onto the drying line (matched-geometry).
    private let keepFlyDuration: Double = 0.46
    /// The successor sliding from the neighbour slot into dead-centre after a keep or cut (the strip CLOSING
    /// around the new centre). Paired with the keep fly / shred so the close reads as one settle.
    private let nextSlideDuration: Double = 0.48
    /// The take-back insert: the print rising off the line into the OPENED gap and the strip settling around
    /// it. The inverse of the keep close; slowed to match.
    private let takeBackInsertDuration: Double = 0.52

    // HAND-DRIVEN TEAR tuning (issue #153 item 1 — Carl, build 356: "it's only doing it once it gets
    // released, not while it's swiping up… it does it very quickly… it can be slowed down").
    /// How far the FINGER can drive the tear before release. The hand separates the strips up to this
    /// fraction of full progress as it travels from `commitTravel` to `verdictTravel`; the final fly-off is
    /// reserved for the release animation. 0.6 keeps a clearly-visible "release completes it" beat. Tunable.
    private let handTearCap: Double = 0.6
    /// The release leg: after the finger lets go past the boundary, the tear completes from its hand value
    /// to 1 over this duration. SLOWER than the old 0.62 self-playing shred (Carl: too fast) so the fly-off
    /// reads. Tunable on device.
    private let tearReleaseDuration: Double = 0.75
    private let reduceMotionCrossfade: Double = 0.25

    /// An in-flight shred: the frame being torn, its render, the 16 precomputed column crops, and the
    /// animated progress (0 → 1). `strips` is cropped once when the shred starts, not per animation tick.
    private struct ShredState: Equatable {
        let id: UUID
        let render: CGImage
        let strips: [CGImage?]
        var progress: Double
    }

    private var current: LightTableFrame? { frame(at: session.currentIndex) }

    /// A frame at an absolute index in the NEGATIVES strip, or nil when out of range (so the filmstrip can
    /// ask for prev/next and get nothing past the ends — no neighbour peeks there). The strip pages
    /// undecided negatives only; kept prints have left for the drying line.
    private func frame(at index: Int) -> LightTableFrame? {
        let f = session.negativeFrames
        guard index >= 0, index < f.count else { return nil }
        return f[index]
    }

    /// How many frames either side of centre actually render. Only `|i - currentIndex| <= 2` are mounted —
    /// the centred plate, its immediate neighbours (peeking at the screen edges), and one more either side
    /// as the off-screen reservoir a page/heal slides in from. Everything beyond is off-screen and unmounted.
    private let windowRadius = 2

    /// The window of (absolute index, frame) pairs the strip renders this layout pass. Position-driven: each
    /// negative is ONE persistent view identity (keyed by `frame.id`) placed along the film by its index
    /// relative to `currentIndex` — NOT a fixed slot whose CONTENT swaps on commit. This is the whole fix for
    /// items 2/3/4: when a frame leaves the model its VIEW leaves (carrying its in-flight transform), so the
    /// successor — a different identity at its own computed x — can inherit NOTHING from the dead negative.
    private var windowedFrames: [(index: Int, frame: LightTableFrame)] {
        let centre = session.currentIndex
        let frames = session.negativeFrames
        let lo = max(0, centre - windowRadius)
        let hi = min(frames.count - 1, centre + windowRadius)
        guard lo <= hi else { return [] }
        return (lo...hi).map { (index: $0, frame: frames[$0]) }
    }

    /// The resting (no-drag) x-offset of the frame at absolute `index`: its slot distance from centre times
    /// the page step, plus the live horizontal strip translation. A keep/cut shrinks `negativeFrames` under
    /// `currentIndex` (the successor's index drops toward centre) and a take-back grows it (indices beyond the
    /// insertion push out) — so this single expression, recomputed in the commit's `withAnimation`, IS the
    /// strip closing or opening. No slot-content swap, no bridge.
    private func restX(index: Int) -> CGFloat {
        CGFloat(index - session.currentIndex) * pageStep + stripOffsetX
    }

    /// The DRAG-TIME HEAL shift for the frame at absolute `index` — DIRECTION-AWARE (the build-358 video
    /// fix). A symmetric heal (both sides converging half a step) closed the gap with the JOINT off-centre,
    /// geometrically FORCING a whole-strip recentre roll after the tear — Carl's "extra motion": the film
    /// visibly healed shut, then the reel slid sideways anyway, and the non-successor neighbour that had
    /// healed in slid back out. So the heal is now one-sided: ONLY the successor's side closes the gap — the
    /// whole connected tail advances a FULL page step at full `healProgress` — and the other side NEVER
    /// moves. At full heal the successor sits dead-centre under the lifted negative and the far neighbour is
    /// already at its final rest, so the commit has nothing left to do but finish the successor's remaining
    /// same-direction travel (the model re-index swaps `restX` for the collapsing heal inside one
    /// `withAnimation`). The extra motion is geometrically impossible. The successor side mirrors the commit
    /// rule: the right tail steps in unless the leaving frame is the LAST negative (then the left tail does —
    /// the same edge `clampIndex` handles on commit).
    private func healShift(index: Int) -> CGFloat {
        guard dragAxis == .vertical, healProgress > 0 else { return 0 }
        let delta = index - session.currentIndex
        guard delta != 0 else { return 0 }
        let successorIsRight = session.currentIndex < session.negativeFrames.count - 1
        if successorIsRight {
            guard delta > 0 else { return 0 }            // the left side holds still — it is already at rest
            return -CGFloat(healProgress) * pageStep      // the right tail advances together, a full step
        } else {
            guard delta < 0 else { return 0 }            // last negative leaving: the LEFT tail steps in
            return CGFloat(healProgress) * pageStep
        }
    }

    /// The plates butt FLUSH — no inter-plate gap — so the three plates read as one continuous strip of
    /// real 35mm film: the black rebate bands (and their full-width perforation rows) of adjacent plates
    /// meet edge-to-edge with no break, and the negative image areas touch with only the implicit film
    /// frame-line between them. The plate stays ~320pt wide so the neighbours peek at the screen edges
    /// (issue #153). The centre-to-centre paging step is therefore exactly the plate width.
    private let filmGap: CGFloat = 0
    private var pageStep: CGFloat { plateSize.width + filmGap }

    /// The live horizontal offset of the whole strip: the committed inter-page slide (`pageOffset`) plus
    /// the in-flight horizontal drag. Vertical drag never moves the strip — only the centred frame.
    private var stripOffsetX: CGFloat {
        pageOffset + (dragAxis == .horizontal ? drag.width : 0)
    }

    /// KEEP progress (0 → 1) from the live DOWN-drag — the hand pulling the negative toward the line. 0 at
    /// rest, 1 once the finger has travelled `verdictTravel` down. Only non-zero on a vertical down-drag;
    /// drives the centred plate's continuous shrink + descend so the keep reads as ONE motion into release.
    private var keepProgress: Double {
        guard dragAxis == .vertical, drag.height > 0 else { return 0 }
        return min(Double(drag.height / verdictTravel), 1)
    }

    /// CUT progress (0 → 1) from the live UP-drag — the hand lifting the negative out of its slot. 0 at
    /// rest, 1 once the finger has travelled `verdictTravel` up. Drives BOTH the centred plate's lift (it
    /// floats on top) and the successor tail sliding in to heal the gap it leaves.
    private var cutProgress: Double {
        guard dragAxis == .vertical, drag.height < 0 else { return 0 }
        return min(Double(-drag.height / verdictTravel), 1)
    }

    /// HEAL progress (0 → 1) — how far the successor's tail has slid IN to close the gap behind the centred
    /// plate as it leaves (one-sided; see `healShift`). The film is physical: whether the negative is going
    /// DOWN to the drying line (keep) or UP off the top (cut), the strip CLOSES behind it the same way. So
    /// heal is the max of the two verdict progresses — at most one is ever non-zero (a vertical drag is one
    /// direction), and unifying them is what makes keep and cut share the identical close (issue #153).
    private var healProgress: Double { max(keepProgress, cutProgress) }

    /// Cover-flow scale — DISABLED (Carl: the neighbours "shouldn't grow bigger"; a real strip doesn't do
    /// that, and the shrunk neighbours left open-air gaps between the pictures instead of the black film
    /// frame-line). Every plate stays full size (1.0) so they butt FLUSH; the black gutter inside each
    /// `NegativeTrimFrame` is what separates the pictures. Kept as a stub — and still derived from the
    /// frame's effective screen-x (`effectiveX`) so re-enabling the curve is a one-line change at the call
    /// site rather than re-threading geometry through the position-driven strip.
    private func coverFlowScale(effectiveX: CGFloat) -> CGFloat { 1.0 }

    var body: some View {
        // PIN the surface to the MEASURED screen size. The filmstrip is intentionally wider than the
        // screen (neighbours spill past both edges); on a real device that spill was expanding the surface
        // past the screen width, so every LEFT-anchored element (the power switch, the drying line) slid
        // off the left edge while the centred plate still looked fine — exactly Carl's report. A hard
        // `.frame(width:)` from the GeometryReader can't be overridden by oversized content, so the surface
        // is EXACTLY the screen and the left-anchored chrome stays on-screen. (The simulator computed the
        // width differently and hid this; the device exposed it. `maxWidth: .infinity` was not enough.)
        GeometryReader { geo in
            ZStack {
                FrostedViewfinderBackdrop(frame: liveFrame)
                    // Beat 1 + 5: the backlit glass ramps in first / dims on switch-off. A subtle warm bloom
                    // (extra brightness as it forms, settling back) reads as the bulb coming up to temperature.
                    .opacity(activated ? 1 : 0)
                    .brightness(activated ? 0 : 0.12)

                if current != nil {
                    // The filmstrip spills past both edges on purpose. Host it inside a `Color.clear` so the
                    // spill is VISUAL ONLY and does not expand the pinned surface.
                    Color.clear
                        .overlay {
                            filmstrip
                                // The outer cross-dissolve (ViewfinderView) IS the warm-up now; the strip just
                                // FORMS in place — a gentle fade + scale settle, with NO bottom-up slide.
                                .scaleEffect(activated ? 1 : 0.92)
                                .opacity(activated ? 1 : 0)
                                // FULL-WIDTH HIT BAND: the pan must register anywhere along the strip's lane —
                                // on a peeking neighbour AND on the empty backdrop past the reel's ends (the
                                // plates' own hit areas follow their offsets, but the gaps between/beyond them
                                // are dead without this). The band is the strip's height only, so the power
                                // switch (above) and the drying line (below) keep their own touch real estate.
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                                // HIGH PRIORITY (not `.gesture`): the centred plate's pinch + double-tap
                                // (inspect) are DESCENDANT gestures and were winning the touch, starving this
                                // pan of its `onChanged` — so the strip stayed frozen and only animated on the
                                // commit (Carl: "it doesn't follow my finger; it moves on its own"). Taking
                                // priority makes the pan fire continuously so the strip tracks the finger 1:1.
                                // A stationary double-tap still inspects (the pan's minimumDistance isn't met).
                                .highPriorityGesture(dragGesture)
                        }
                        // Dead-centre on the FULL SCREEN, not the safe content area. The surface is pinned to
                        // `geo.size` (safe-area-reduced), so a plain centre sits low because the Dynamic
                        // Island makes the top inset larger than the bottom. Nudge up by half that asymmetry
                        // so the film roll is balanced on the actual glass (Carl: "a hair low").
                        .offset(y: (geo.safeAreaInsets.bottom - geo.safeAreaInsets.top) / 2)
                } else {
                    emptyState
                }

                // Item 8 — the hand-driven verdict HINT. Only while a vertical drag is live: the word grows
                // in as |drag.height| nears the commit threshold and vanishes when the gesture ends (no
                // self-animation — its `progress` is the live drag). Placed below the filmstrip so it sits
                // over the surface, above the plate.
                if dragAxis == .vertical, drag.height != 0 {
                    dragHint
                        .offset(y: (geo.safeAreaInsets.bottom - geo.safeAreaInsets.top) / 2)
                }

                if let id = pendingUndo { undoBar(id) }
                if let message = session.lastError { errorBanner(message) }

                if let frame = inspecting { inspectOverlay(frame) }
            }
            // The hard pin: exactly the screen, never wider (the fix for the off-screen left-anchored chrome).
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                try? session.load()
                playActivation()
            }
            // Persist a deferred (undo-window) shred before the app backgrounds — otherwise a quick kill
            // loses the crypto-shred and the photo reappears on relaunch.
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { commitPendingShred() }
            }
            // The light switch — icon only, pinned in the safe area at top-left. Anchored to the PINNED
            // (screen-width) surface above, so the over-wide filmstrip can no longer drag it off-screen.
            .safeAreaInset(edge: .top, alignment: .leading, spacing: 0) {
                Button(action: switchOff) {
                    Image(systemName: "power")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(.black.opacity(0.5), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1))
                }
                .padding(.leading, 18)
                .padding(.top, 6)
                .opacity(activated ? 1 : 0)
            }
            // The drying line floats along the bottom, anchored to the pinned surface so its prints stay
            // on-screen. Only present once a print has been kept; switch-off develops it and clears it. The
            // kept thumbnails are the matched-geometry destinations for the keep-and-hang fly.
            .overlay(alignment: .bottom) {
                if !session.keptFrames.isEmpty {
                    DryingLine(frames: session.keptFrames,
                               namespace: lineNS,
                               reduceMotion: reduceMotion,
                               onTakeBack: takeBack)
                        .opacity(activated ? 1 : 0)
                        .padding(.bottom, 24)   // lift the pegged prints clear of the home indicator
                }
            }
        }
    }

    // MARK: the filmstrip (position-driven: every negative is ONE persistent view identity along the reel)

    /// The strip reads as ONE continuous reel of 35mm film, but it is NO LONGER a fixed 3-slot HStack whose
    /// slot CONTENTS swap on commit (the disease behind items 2/3/4 — the successor inherited the dead
    /// negative's in-flight drag offset). It is now a ZStack `ForEach` over a WINDOW of negatives keyed by
    /// `frame.id`: each negative is a PERSISTENT view placed along the film by its index relative to
    /// `currentIndex` (`restX`), nudged by the drag-time heal (`healShift`). When a frame leaves the model its
    /// VIEW leaves carrying its own transform; the successor is a different identity at its own computed x and
    /// can inherit nothing. The vertical keep/cut transform attaches ONLY to the current frame's view; the
    /// heal/close is every other frame's `restX` recomputing inside the commit's one `withAnimation`.
    @ViewBuilder
    private var filmstrip: some View {
        ZStack {
            ForEach(windowedFrames, id: \.frame.id) { entry in
                frameView(entry.frame, at: entry.index)
            }
        }
        // The strip occupies one plate's footprint at screen-centre; each frame's own x-offset fans the reel
        // out from there. NO opaque background — the plates supply their own black (the rebate bands) and the
        // sprocket holes are punched clear THROUGH those bands so the frosted backdrop behind the strip shows
        // through them. A `.background(Color.black)` would sit between the holes and the backdrop, blackening
        // them. The reel is wider than the screen (neighbours hang off both edges); the parent `Color.clear`
        // host lets them spill without expanding the pinned surface.
        .frame(width: plateSize.width, height: plateSize.height)
        .shadow(color: .black.opacity(activated ? 0.55 : 0), radius: 22, y: activated ? 18 : 0)
    }

    /// ONE negative in the reel — a single persistent view identity (keyed by `frame.id` in the `ForEach`).
    /// It positions itself along the film (`restX` + `healShift`) and, ONLY when it is the current frame under
    /// a vertical drag, carries the hand-driven keep/cut transform. Because the identity is the FRAME (not a
    /// slot), the centred frame's lift/descent/shrink ride THIS view; when it leaves the model the view leaves
    /// with them, so the successor — a different identity at its own `restX` — inherits nothing (the items
    /// 2/3/4 fix). The `lineNS` matched-geometry source rides this view at the same chain position as the
    /// shipped keep, so the keep-and-hang fly is byte-unchanged; the take-back runs it in reverse.
    @ViewBuilder
    private func frameView(_ frame: LightTableFrame, at index: Int) -> some View {
        let isCurrent = (index == session.currentIndex)
        // The vertical keep/cut transform reaches the CURRENT frame only, and only while the drag is vertical.
        let verticalActive = isCurrent && dragAxis == .vertical
        let keep = verticalActive ? keepProgress : 0
        let keepScale = 1.0 - 0.30 * keep                       // 1.0 → 0.70 as the keep develops
        let keepExtraDescent = CGFloat(keep) * 70               // extra sink on top of the finger follow
        let lifting = verticalActive && cutProgress > 0         // CUT: float out of the slot, on top
        // The finger-follow: only the current frame under a vertical drag moves up/down with the hand.
        let dragY = verticalActive ? drag.height : 0
        // Effective screen-x of this frame's centre — its rest position plus the drag-time heal. Drives the
        // (currently no-op) cover-flow scale; recomputed live so re-enabling the curve needs no plumbing.
        let effectiveX = restX(index: index) + healShift(index: index)
        let pageScale = coverFlowScale(effectiveX: effectiveX)

        plate(frame, at: index)
            .frame(width: plateSize.width, height: plateSize.height)
            // The tear overlay (CUT) — NOT clipped to the plate, so the strips fly off the screen top.
            .overlay { shredOverlay(frame) }
            // Source of BOTH the keep-and-hang fly (negatives -> kept) and the take-back rise (kept ->
            // negatives), riding the frame's PERSISTENT identity (the items 2/3/4 fix — the discarded
            // negative carries its own view OUT; the successor is a different identity and inherits nothing).
            // Placed at the SAME point in the chain as the shipped build-356 keep (before the scale/offset
            // transforms), so the keep fly Carl already approved is byte-unchanged — only the slot-content
            // swap underneath it is gone. The drag reset rides the commit transaction, so on release the fly
            // and the neighbours' slide-close start together from their released/healed positions.
            .matchedGeometryEffect(id: frame.id, in: lineNS, isSource: true)
            // Live hand-driven scale: page cover-flow × keep shrink, anchored centre so the keep shrink pulls
            // toward the middle as it heads for the line.
            .scaleEffect(pageScale * keepScale, anchor: .center)
            // Vertical finger-follow + extra keep descent (current frame only); a cut carries the same
            // negative `drag.height` as the lift.
            .offset(y: dragY + keepExtraDescent)
            // Horizontal position along the reel: rest slot + drag-time heal. THIS is the open/close — on a
            // keep/cut/take-back the model re-indexes and `restX` slides each persistent frame to its new rest
            // inside the commit's `withAnimation`; the heal is the drag-time half of that same motion.
            .offset(x: restX(index: index) + healShift(index: index))
            // Lift the dragged/current frame above its neighbours (a CUT floats it out of the strip; a keep
            // keeps it above the closing neighbours as it heads down).
            .zIndex(lifting ? 3 : (isCurrent ? 2 : 1))
            // Inspect gestures live on the CURRENT frame only (the neighbours are non-interactive). A pinch
            // or double-tap enters the full-screen inspect + face-fix overlay. Guard the handlers on
            // `isCurrent` rather than attach an optional gesture (SwiftUI's `.gesture` takes no nil), so the
            // modifier set is structurally identical across frames and never churns view identity.
            .gesture(MagnificationGesture().onEnded { scale in
                if isCurrent, scale > 1.1 { openInspect(frame) }
            })
            .onTapGesture(count: 2) { if isCurrent { openInspect(frame) } }
            // INSTANT EXIT (the build-359 video fix — the "ghost"). A frame removed from the model must
            // vanish THE SAME FRAME it leaves: SwiftUI's default exit is a ~half-second opacity fade during
            // which the dying view keeps animating (finishCut un-hides the torn plate when it clears the
            // shred state, the lift animates home, and restX recomputes against the post-commit
            // currentIndex) — so the just-shredded negative reappeared as a ghost sliding to rest while
            // fading, overlapping the arriving successor. Identity kills the exit fade for keep AND cut;
            // the intended carriers of the motion remain the shred strips and the drying-line fly. The old
            // slot model swapped contents instantly (views never exited), so this restores the approved
            // behaviour. Entrances are instant too — take-back/new arrivals rely on matched geometry and
            // off-screen mounting, not on a fade.
            .transition(.identity)
    }

    // MARK: drag hint (item 8 — the verdict word that grows in as a vertical drag nears the threshold)

    /// The floating hand-driven hint: "Keep" (down) sits low, "Cut" (up) sits high — in the direction of
    /// travel. Its grow-in `progress` is the live |drag.height| normalised toward the commit threshold, so
    /// it tracks the finger and vanishes the instant the gesture ends. Text-only; no colour verdict.
    @ViewBuilder
    private var dragHint: some View {
        let down = drag.height > 0
        // Normalise toward the COMMIT point (not full verdictTravel) so the word is ~full strength right as
        // the drag becomes committable.
        let progress = min(Double(abs(drag.height) / commitTravel), 1)
        DragHint(text: down ? "Keep" : "Cut",
                 edge: down ? .bottom : .top,
                 progress: progress)
    }

    // MARK: error banner (a quiet, on-theme surface for a failed action — currently Develop only)

    /// A frosted capsule at the top that names what went wrong in plain language. Auto-dismisses after a
    /// few seconds, or on tap — both just clear `session.lastError`.
    private func errorBanner(_ message: String) -> some View {
        VStack {
            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 24)
                .padding(.top, 60)
                .onTapGesture { session.lastError = nil }
                .task {
                    try? await Task.sleep(for: .seconds(4))
                    session.lastError = nil
                }
            Spacer()
        }
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: the plate (static at rest; render hidden while its own strips shred)

    @ViewBuilder
    private func plate(_ frame: LightTableFrame, at index: Int) -> some View {
        NegativeTrimFrame(frameNumber: positionTop(at: index),
                          positionLabel: positionBottom(at: index)) {
            Image(decorative: frame.render, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
        }
        // While THIS frame is shredding, hide the WHOLE plate — the rebate bands, the perforations, AND the
        // photo — because the shred snapshot (`wholePlateRender`) tears the entire negative and its strips
        // stand in for ALL of it. Hiding only the inner image (the old behaviour) left the empty film frame
        // behind — exactly the "blank frame" bug (issue #153 item 2). Now nothing intact remains.
        .opacity(shred?.id == frame.id ? 0 : 1)
    }

    /// Rasterise the WHOLE centred plate — the `NegativeTrimFrame` (black rebate bands + punched sprocket
    /// perforations + the gutter frame-line) AND the negative image inside it — to a single CGImage at the
    /// plate's resting size. The cut shred is cut from THIS so the torn strips carry the film frame, not just
    /// the bare photo: the ENTIRE negative disintegrates (issue #153 item 2 — "no intact fly-off, no leftover
    /// frame"). `isOpaque = false` preserves the transparent perforations so the strips keep their punched
    /// holes as they fly off. Runs on the main actor (already there in the gesture handlers); a nil result
    /// falls back to the bare photo render at the call site, which still tears — without the frame, never blank.
    @MainActor
    private func wholePlateRender(of frame: LightTableFrame) -> CGImage {
        let index = session.negativeFrames.firstIndex(where: { $0.id == frame.id }) ?? session.currentIndex
        // The plate exactly as it sits on the table — same NegativeTrimFrame as `plate(_:at:)`, but the
        // image is ALWAYS intact here (no shred opacity gate): the snapshot is the source the strips replace.
        let plateView = NegativeTrimFrame(frameNumber: positionTop(at: index),
                                          positionLabel: positionBottom(at: index)) {
            Image(decorative: frame.render, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
        }
        .frame(width: plateSize.width, height: plateSize.height)
        let renderer = ImageRenderer(content: plateView)
        renderer.isOpaque = false                         // keep the punched perforations transparent
        renderer.scale = UIScreen.main.scale
        if let cg = renderer.cgImage { return cg }
        // Snapshot failed (rare): tear the bare photo instead. The visual loses the frame for this one cut,
        // but the negative still disintegrates and nothing intact is left behind — never a blank frame.
        return frame.render
    }

    /// Beat 2: the cut + shred layer, sized and clipped to the plate. Only present while this frame is
    /// the one being torn.
    @ViewBuilder
    private func shredOverlay(_ frame: LightTableFrame) -> some View {
        if let shred, shred.id == frame.id {
            ShredStrips(strips: shred.strips,
                        image: shred.render,
                        plateSize: plateSize,
                        progress: shred.progress,
                        reduceMotion: reduceMotion)
        }
    }

    /// The full-screen INSPECT + manual face-fix overlay. Presents `LightTableInspectEditor`, which owns
    /// the mutable working faces, the on-demand decrypt of the original, the per-edit re-obscure, the
    /// interactive markers, and the persist-on-close via `session.applyFaceFix`. The Light Table view
    /// stays the host for the gesture-system separation (plate drag vs scroll-view pan); the editor is a
    /// self-contained subview so this file stays about the table.
    @ViewBuilder
    private func inspectOverlay(_ frame: LightTableFrame) -> some View {
        // The editor can page between photos in focus mode (issue #153). It resolves the live frame from
        // the session index itself; `frame` here is just the one it opens on. The label builders read
        // `session.currentIndex` (which paging advances), so "3B · NN" / "NN / total" stay correct.
        LightTableInspectEditor(session: session,
                                initialFrame: frame,
                                frameNumberFor: { positionTop($0) },
                                positionLabelFor: { positionBottom($0) },
                                onClose: { closeInspect() })
    }

    private func openInspect(_ frame: LightTableFrame) {
        inspecting = frame
    }

    private func closeInspect() {
        inspecting = nil
    }

    // MARK: beat 1 — activation (and beat 5 — switch-off reverse)

    /// Play the light-table setup: the backlit glass warms in and the plate forms in place (fade + scale
    /// settle, no vertical slide — the outer cross-dissolve owns the warm-up). With Reduce Motion, a
    /// single quick cross-fade stands in for the staggered form.
    private func playActivation() {
        // Belt-and-suspenders for the reopen-blank regression (the fresh `.id` in ViewfinderView is the
        // primary fix): if this surface ever IS reused with stale state, clearing `switchingOff` here keeps
        // the warm-up un-gated. Done before the `activated` guard so it runs on every entry to activation.
        switchingOff = false
        guard !activated else { return }
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.25)) { activated = true }
            return
        }
        // Warm in over ~0.5s, eased like the mockup's cubic-bezier(.22,.61,.36,1).
        let ease = Animation.timingCurve(0.22, 0.61, 0.36, 1, duration: 0.48)
        withAnimation(ease) { activated = true }
    }

    /// Commit a deferred (undo-window) shred now — called before a new shred, switch-off, develop, or the
    /// app backgrounding — so the crypto-shred actually persists instead of being lost when the 4s window
    /// never fires (a quick app-kill, or a second shred overwriting the single undo slot).
    private func commitPendingShred() {
        undoTask?.cancel()
        guard let id = pendingUndo else { return }
        pendingUndo = nil
        try? session.confirmShred(id)
    }

    /// Beat 5: switch off the light. This is now the ONLY commit — switching off FIRST dries the hung
    /// prints into Apple Photos (`session.develop` === the store's commit), clears the line, THEN powers
    /// down. Undecided negatives persist on the table. On a develop error we surface it and stay on the
    /// table (do NOT power off) so the user can hit the switch again — the prints are still on the line.
    /// The warm-down (activated = false) + the delay before `onPowerOff()` keep their original timing.
    private func switchOff() {
        guard !switchingOff else { return }
        switchingOff = true
        commitPendingShred()         // persist a deferred shred before leaving the table
        Task { @MainActor in
            do {
                try await session.develop(using: saver)
            } catch {
                session.lastError = "Couldn't dry your prints into Photos. They're still on the line — try the switch again."
                switchingOff = false
                return
            }
            // Prints filed, line cleared: now play the warm-down and dismiss (timings unchanged).
            if reduceMotion {
                withAnimation(.easeInOut(duration: 0.2)) { activated = false }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { onPowerOff() }
                return
            }
            withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: 0.34)) { activated = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { onPowerOff() }
        }
    }

    // MARK: 2-axis gesture (vertical: up = cut/shred, down = keep-toggle; horizontal: page)

    /// Axis-locked so the drag follows ONE straight line — never a diagonal. Once movement passes a small
    /// threshold the dominant direction wins and the off-axis component is zeroed for the rest of the drag,
    /// cleanly separating vertical (keep/shred) from horizontal (page).
    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                let t = value.translation
                // Lock the axis the first time the finger has moved enough to disambiguate.
                if dragAxis == .none, abs(t.width) > 6 || abs(t.height) > 6 {
                    dragAxis = abs(t.width) > abs(t.height) ? .horizontal : .vertical
                }
                switch dragAxis {
                case .horizontal: drag = CGSize(width: t.width, height: 0)
                case .vertical:   drag = CGSize(width: 0, height: t.height)
                case .none:       drag = .zero
                }
                // HAND-DRIVEN TEAR (item 1): an UP drag drives the shred DIRECTLY with the finger, so the
                // strips visibly separate WHILE swiping (not only on release). No-op under Reduce Motion (the
                // RM path is a release-time cross-fade) and for down/horizontal drags.
                if dragAxis == .vertical, !reduceMotion { updateHandTear(dy: drag.height) }
            }
            .onEnded { value in
                let dx = value.translation.width, dy = value.translation.height
                // Commit along the LOCKED axis only, so a near-diagonal release can't trip the wrong action.
                switch dragAxis {
                case .horizontal:
                    // Hand the live drag offset to `pageOffset` so the throw continues from where the finger
                    // let go (no jump), then reset `drag`. `page` settles from there with a short spring.
                    pageOffset = drag.width
                    drag = .zero
                    dragAxis = .none
                    if abs(dx) > pageCommit { page(dx < 0 ? 1 : -1) }
                    else { snapBack() }     // not far enough — rubber-band back to centre
                case .vertical:
                    // Hand the verdict off WITHOUT first zeroing the drag, so the committed motion continues
                    // from the released position (the keep flies on from where the hand left it; the cut
                    // completes the tear from its hand-driven progress). Each path resets `drag`/`dragAxis`.
                    if dy < -commitTravel { completeHandTear() }      // up past threshold → finish the tear
                    else if dy > commitTravel { keepAndHang() }       // down past threshold → keep onto line
                    else { springBackVertical() }                    // short → spring the plate back to rest
                case .none:
                    drag = .zero; dragAxis = .none
                }
            }
    }

    /// HAND-DRIVEN TEAR — the live half (item 1, build-356 feedback: the tear must BEGIN at the boundary and
    /// progress WITH the finger, not fire all at once on release). Called every up-drag tick. Stages:
    ///   1. Pre-warm: on the first up tick past a small threshold (well short of `commitTravel`) rasterise the
    ///      whole-plate snapshot + column crops ONCE, so crossing the boundary has no render hitch.
    ///   2. Cross the boundary (|dy| > commitTravel): MOUNT the shred (plate hides via its shred gate) and
    ///      fire `Haptics.cutTear()` ONCE, then drive `shred.progress` DIRECTLY from the finger up to
    ///      `handTearCap` (~0.6) — the strips separate/lift with the hand; the final fly-off waits for release.
    ///   3. Retreat below the boundary: the tear REVERSES with the finger — progress is driven back down to 0
    ///      (the film KNITS together under the hand) and the shred STAYS MOUNTED at 0 (pixel-identical to the
    ///      intact plate) until the gesture ends. NEVER unmount mid-gesture: the unmount used to cross-fade
    ///      half-faded strips with the reappearing plate, and two half-transparent copies of the same image
    ///      over the bright backdrop dip to ~25% — the ghost flash Carl filmed on build 360. The swap happens
    ///      at gesture end only (spring-back), after the knit has reached 0, where it is invisible.
    /// Reversible until release; the boundary haptic re-arms below the boundary so a re-cross clicks again.
    private func updateHandTear(dy: CGFloat) {
        guard let f = current else { return }
        let up = -dy                                  // positive while dragging up
        // Pre-warm the snapshot before the boundary so the mount is hitch-free. Cheap-guarded to once per drag.
        if up > 20, tearSnapshot?.id != f.id {
            let render = wholePlateRender(of: f)
            tearSnapshot = TearSnapshot(id: f.id, render: render, strips: ShredStrips.columns(of: render, count: 16))
        }
        guard let snap = tearSnapshot, snap.id == f.id else { return }
        // Hand progress, clamped to 0 below the boundary — the SAME expression drives the tear apart above
        // the boundary and knits it back together on retreat. 1:1 with the finger, no animation, both ways.
        let span = max(verdictTravel - commitTravel, 1)
        let handProgress = min(max(Double((up - commitTravel) / span), 0), 1) * handTearCap
        if up > commitTravel, shred == nil {
            // First crossing of THIS tear. Persist any prior deferred shred now (single undo slot — the old
            // `startShred` did this before mounting; the hand-driven flow keeps the discipline at mount time).
            commitPendingShred()
            shred = ShredState(id: f.id, render: snap.render, strips: snap.strips, progress: handProgress)
            if !tearHapticFired { Haptics.cutTear(); tearHapticFired = true }
        } else if shred != nil {
            shred?.progress = handProgress
            if up <= commitTravel { tearHapticFired = false }   // re-arm for a re-cross
        }
    }

    /// Released a vertical drag short of the commit threshold: spring the centred plate (and, via every other
    /// frame's `healShift`, the neighbours) back to rest. We animate `drag.height` → 0 while KEEPING
    /// `dragAxis == .vertical` so the plate offset/scale and the heal interpolate smoothly home (the un-keep /
    /// un-heal, hand-driven the whole way out); `dragAxis` only flips to `.none` after the spring settles,
    /// otherwise the transform would snap (the axis is an enum, not interpolatable). If the hand-tear had
    /// mounted (an up-drag that crossed then retreated below the boundary, or just short of it) drop it so the
    /// plate is intact again. Reduce Motion is an instant reset.
    private func springBackVertical() {
        tearHapticFired = false
        if reduceMotion { shred = nil; tearSnapshot = nil; drag = .zero; dragAxis = .none; return }
        let duration = 0.26
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: duration)) {
            drag = .zero
            // A non-committed tear preview KNITS shut alongside the spring (released mid-retreat its progress
            // can still be > 0). NEVER unmount here — strips-at-some-progress cross-fading with the
            // reappearing plate is the build-360 ghost flash. The swap waits below, at progress 0, where the
            // strips are pixel-identical to the plate and the unmount is invisible.
            shred?.progress = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            // Only release if the user hasn't started a new drag in the meantime (a fresh vertical drag
            // re-drives the still-mounted shred; a fresh tear re-snapshots on its own pre-warm tick).
            if drag == .zero {
                dragAxis = .none
                shred = nil
                tearSnapshot = nil
            } else if dragAxis != .vertical {
                // A horizontal pan took over mid-spring: the knitted (progress-0) strips are pixel-identical
                // to the plate and ride the same frame transforms, so the swap is invisible even in motion —
                // and leaving them mounted would hide the plate from a later keep-fly.
                shred = nil
                tearSnapshot = nil
            }
        }
    }

    /// Spring the strip back to centre when a horizontal drag didn't travel far enough to page (or hit an
    /// end). A short settling spring from the released `pageOffset` — reads as the film settling back, not a
    /// snap.
    private func snapBack() {
        if reduceMotion { pageOffset = 0; return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { pageOffset = 0 }
    }

    /// Page the filmstrip on a THROW: settle the reel one step in the swipe direction with a short spring
    /// (so the release feels like the film carrying its momentum into the next frame, not a canned snap),
    /// then swap the centred index and reset `pageOffset` to 0 — because the strip re-renders centred on the
    /// new frame, the reset is invisible (the new centre frame is exactly where the neighbour just settled).
    private func page(_ d: Int) {
        let n = session.negativeFrames.count
        guard n > 0 else { return }
        let next = min(max(0, session.currentIndex + d), n - 1)
        guard next != session.currentIndex else { snapBack(); return }   // at an end: rubber-band back
        if reduceMotion {
            pageOffset = 0
            session.currentIndex = next
            return
        }
        // Settle the reel one full step toward the new frame with a momentum spring (~0.25s perceived).
        let settle = 0.32   // upper bound on the spring's perceptual duration, before the index swap
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            pageOffset = -CGFloat(d) * pageStep
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
            session.currentIndex = next
            // The new centre frame now sits where the slid-to neighbour settled; zeroing the offset
            // recentres with no visible jump.
            pageOffset = 0
        }
    }

    /// KEEP-AND-HANG: the centred negative is always undecided (kept prints have left the strip), so a
    /// down-drag is always a KEEP — never an un-keep, so no toggle. The hand drove the descent live (the
    /// plate already shrank + sank under the finger via `keepProgress`); on release we FINISH the remaining
    /// travel into the line. We move the frame negatives -> kept AND reset `drag`/`dragAxis` to rest in ONE
    /// animated transaction, and that single transaction drives BOTH halves of the motion at once — with NO
    /// bridge (issue #153 items 2/3, now structural via persistent identity, not a matched-geometry patch):
    ///   - the KEPT negative's VIEW leaves the `ForEach` (it is no longer in `negativeFrames`), so its
    ///     `lineNS` source — riding its persistent identity at its LAST dragged position/scale — interpolates
    ///     down to its drying-line thumbnail. The dead negative carries its own offset OUT with it.
    ///   - every REMAINING frame's `restX` recomputes: the successor (its array index just dropped toward
    ///     centre) slides from its healed position to dead-centre, its tail following rigidly behind; the
    ///     far side is already at rest and never moves. The successor is a DIFFERENT identity at its own
    ///     computed x — it can inherit nothing from the dead negative (the whole point). The close IS the
    ///     heal finishing its travel.
    /// Reduce Motion is a quick cross-fade with no physics; either way the model move is identical.
    private func keepAndHang() {
        guard let f = current else { return }
        let id = f.id
        let duration: Double = reduceMotion ? reduceMotionCrossfade : keepFlyDuration
        let ease: Animation = reduceMotion ? .easeInOut(duration: duration)
                                           : .timingCurve(0.22, 0.61, 0.36, 1, duration: duration)
        // A keep that throws means the stamp didn't persist; the next load reconciles it, so a view-layer
        // try? is acceptable here as elsewhere on this surface. Resetting the drag in the SAME transaction is
        // what makes the fly start from the released position and the remaining frames slide from their healed
        // positions, all in one continuous settle — instead of snapping home first.
        withAnimation(ease) {
            try? session.keep(id)
            drag = .zero
            dragAxis = .none
        }
        // Soft impact when the print lands on the line, timed to the end of the fly.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            Haptics.keepLanded()
        }
    }

    /// TAKE IT BACK — the INVERSE of the keep close (issue #153 item 4: "the up swipe does not work at all…
    /// it's not making space, opening a gap"). A hung print is dragged up off the line; the strip OPENS a gap
    /// to receive it and the print RISES off the line into that gap. With the position-driven layout this
    /// FALLS OUT of one animated transaction — no open machinery, no bridge:
    ///   - `session.unkeep` re-inserts the frame into `negativeFrames` and `currentIndex` moves to its slot,
    ///     so the returned frame becomes a NEW persistent view in the `ForEach` whose `lineNS` source flies it
    ///     from its drying-line thumbnail (the destination, now leaving `keptFrames`) UP to dead-centre.
    ///   - every frame at/after the insertion point now has a larger array index → its `restX` recomputes
    ///     OUTWARD by one page step. That outward slide of persistent identities IS the gap opening — the true
    ///     inverse of the keep/cut heal — happening in the SAME transaction as the rise. An up-drag on a hung
    ///     print NEVER shreds (this is the drying line's own gesture, not the strip's vertical verdict).
    /// Reduce Motion: the same model move, a quick cross-fade, no physics. (If a single transaction is ever
    /// seen to SNAP the opening instead of sliding — the matched-geometry insert coalescing with the restX
    /// shift — split into the two-tick pattern `page(_:)` uses: pre-displace via `pageOffset`, then settle.)
    private func takeBack(_ id: UUID) {
        let ease: Animation = reduceMotion ? .easeInOut(duration: reduceMotionCrossfade)
                                           : .timingCurve(0.22, 0.61, 0.36, 1, duration: takeBackInsertDuration)
        // FAR-JUMP PRE-ROLL. The open only ANIMATES if the frames that must part are already MOUNTED (inside
        // the ±windowRadius render window). A print can be taken back while the strip is centred far from its
        // home slot — its parting neighbours would then mount fresh at their new rest and POP instead of
        // sliding apart. So when the insertion lands outside the window: first ROLL the reel to the insertion
        // neighbourhood UNANIMATED (a hard cut that reads as "the film rolled to the print's home"), then run
        // the open+rise on the NEXT runloop tick once those neighbours are mounted at their closed rest — the
        // two-tick pattern `page(_:)` documents. The prospective slot derives from `createdAt` (both strip
        // projections preserve the master capture order); the pre-roll target clamps into the PRE-insert strip.
        if let kept = session.keptFrames.first(where: { $0.id == id }), !session.negativeFrames.isEmpty {
            let prospective = session.negativeFrames.firstIndex { $0.createdAt > kept.createdAt }
                ?? session.negativeFrames.count
            if abs(prospective - session.currentIndex) > windowRadius {
                session.currentIndex = min(prospective, session.negativeFrames.count - 1)
                DispatchQueue.main.async { performTakeBack(id, ease: ease) }
                return
            }
        }
        performTakeBack(id, ease: ease)
    }

    /// The take-back transaction proper: move kept -> negatives and make the returned frame the new centre in
    /// ONE animation. The rising print (matched-geometry, line -> centre) and the outward slide of the frames
    /// beyond the insertion (their `restX` recomputing) both ride it — the gap opening and the rise together.
    private func performTakeBack(_ id: UUID, ease: Animation) {
        withAnimation(ease) {
            try? session.unkeep(id)
            if let i = session.negativeFrames.firstIndex(where: { $0.id == id }) {
                session.currentIndex = i
            }
        }
    }

    /// CUT — COMPLETE the hand-driven tear on release (item 1). The hand already drove the negative UP out of
    /// its slot AND tore the strips part-way apart (`updateHandTear` mounted the shred and pushed `progress`
    /// up to `handTearCap` ~0.6, tracking the finger). On release past the boundary we COMPLETE the remaining
    /// progress to 1 over `tearReleaseDuration` (SLOWER than the old self-playing shred — Carl: too fast) so
    /// the fly-off off the screen top reads, THEN run the existing undo-window flow byte-for-byte: the
    /// deferred `requestShred` → 4s → `confirmShred`, the `pendingUndo`/`undoTask` wiring, `cancelShred` on
    /// undo. The plate stays hidden behind the in-flight strips the whole time (the shred gate in `plate`).
    ///
    /// Continuity: we DON'T zero `drag`/`dragAxis` up front — the plate (and thus the strips sitting on it)
    /// hold their hand-driven lift while the tear finishes. Only AFTER the tear completes do we run the model
    /// move + slide-close: `requestShred` removes the torn frame from `negativeFrames` so its VIEW leaves, and
    /// every remaining frame's `restX` slides it closed — the SAME structural close a keep uses (no bridge,
    /// no float-in; the successor is its own identity at its own x and inherits nothing).
    ///
    /// REDUCE MOTION: `updateHandTear` is a no-op under RM, so no shred is mounted during the drag. On commit
    /// we run the original RM path here — mount the snapshot at progress 0 (the two-tick mount discipline so
    /// `ShredStrips`' progress-driven cross-fade interpolates from a painted baseline), cross-fade to 1, then
    /// the identical teardown.
    private func completeHandTear() {
        guard let f = current else { return }
        let id = f.id

        if reduceMotion {
            // RM: no hand-driven strips. Mount the snapshot now and cross-fade it out, then tear down. Mirrors
            // the long-standing RM release path; two-tick mount so the progress-0 frame paints before 0 -> 1.
            commitPendingShred()
            let render = tearSnapshot?.render ?? wholePlateRender(of: f)
            let strips = tearSnapshot?.strips ?? ShredStrips.columns(of: render, count: 16)
            Haptics.cutTear()
            shred = ShredState(id: id, render: render, strips: strips, progress: 0)
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: reduceMotionCrossfade)) { shred?.progress = 1 }
                DispatchQueue.main.asyncAfter(deadline: .now() + reduceMotionCrossfade) {
                    finishCut(id: id, slideClose: false)
                }
            }
            return
        }

        // The tear is already mounted and hand-progressed. If the finger somehow released past the boundary
        // without a mount (e.g. an extremely fast flick whose few onChanged ticks skipped the pre-warm/
        // crossing), mount it now at 0 — and CRITICALLY complete it on the NEXT runloop tick, never this one:
        // mounting and animating in the same tick coalesces into a single body evaluation at progress 1, so
        // the strips first paint already off-screen and the flick shows NO tear at all (the build-355 lesson;
        // the RM branch above already two-ticks for the same reason).
        if shred?.id != id {
            commitPendingShred()
            let render = tearSnapshot?.render ?? wholePlateRender(of: f)
            let strips = tearSnapshot?.strips ?? ShredStrips.columns(of: render, count: 16)
            if !tearHapticFired { Haptics.cutTear(); tearHapticFired = true }
            shred = ShredState(id: id, render: render, strips: strips, progress: 0)
            DispatchQueue.main.async { driveTearCompletion(id: id) }
            return
        }
        driveTearCompletion(id: id)
    }

    /// The release leg of the cut: animate the mounted tear from its hand value -> 1 over the (slower)
    /// `tearReleaseDuration`, then tear down. Factored out so the flick fallback can defer it one runloop
    /// tick after a fresh mount (see `completeHandTear`).
    private func driveTearCompletion(id: UUID) {
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: tearReleaseDuration)) {
            shred?.progress = 1
        }
        // Teardown scheduled relative to the completion animation's START, so it can't fire a tick early.
        DispatchQueue.main.asyncAfter(deadline: .now() + tearReleaseDuration) {
            finishCut(id: id, slideClose: true)
        }
    }

    /// Shared CUT teardown — runs once the tear has flown off the top (hand-driven release OR Reduce Motion
    /// cross-fade). Drops the shred overlay, then in ONE animated transaction removes the torn frame from the
    /// strip (`requestShred`) and resets the drag so the remaining frames' `restX` slides the strip CLOSED
    /// around the new centre (the same structural close a keep uses; instant under RM). Finally arms the
    /// unchanged 4s undo window (`pendingUndo`/`undoTask` → `confirmShred`).
    private func finishCut(id: UUID, slideClose: Bool) {
        shred = nil
        tearSnapshot = nil
        tearHapticFired = false
        let entryEase: Animation = slideClose
            ? .timingCurve(0.22, 0.61, 0.36, 1, duration: nextSlideDuration)
            : .easeInOut(duration: 0.2)
        withAnimation(entryEase) {
            drag = .zero
            dragAxis = .none
            session.requestShred(id)
        }
        pendingUndo = id
        undoTask?.cancel()
        undoTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, pendingUndo == id else { return }
            // The window elapsed: make the crypto-shred permanent. A throw here would mean the shred didn't
            // land — reloading the strip on the next interaction reconciles it.
            try? session.confirmShred(id)
            pendingUndo = nil
        }
    }

    private func undoBar(_ id: UUID) -> some View {
        VStack {
            Spacer()
            Button {
                undoTask?.cancel()
                session.cancelShred(id)
                pendingUndo = nil
            } label: {
                Label("shredded — undo", systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(.bottom, 90)
        }
        .foregroundStyle(.white)
    }

    // MARK: empty state (nothing left to decide)

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.8))
            Text("Nothing left on the table").foregroundStyle(.white.opacity(0.8))
        }
        .opacity(activated ? 1 : 0)
    }

    // MARK: frame labels (mockup-style "3B · NN" / "NN / total")

    // Index-based so each plate in the filmstrip (prev / current / next) carries its OWN label, not the
    // centred frame's. The frame-based wrappers resolve the frame's index in the visible strip.
    private func positionTop(at index: Int) -> String {
        "3B · \(String(format: "%02d", index + 5))"
    }
    private func positionBottom(at index: Int) -> String {
        "\(String(format: "%02d", index + 1)) / \(session.negativeFrames.count)"
    }
    private func positionTop(_ f: LightTableFrame) -> String {
        positionTop(at: session.negativeFrames.firstIndex(where: { $0.id == f.id }) ?? session.currentIndex)
    }
    private func positionBottom(_ f: LightTableFrame) -> String {
        positionBottom(at: session.negativeFrames.firstIndex(where: { $0.id == f.id }) ?? session.currentIndex)
    }
}
