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
///     the finger, while the left+right neighbours slide toward each other to HEAL the gap (driven off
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

    /// Shared matched-geometry namespace for the keep-and-hang fly: the centred plate's render is the
    /// source, each drying-line thumbnail the destination. A keep moves the frame negatives -> kept in one
    /// transaction and SwiftUI interpolates the shrink + fly from plate to clothesline slot.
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
    @State private var shred: ShredState?            // the cut tear-in-the-air, in flight (release → fly off top)
    @State private var switchingOff = false          // beat 5: reverse-then-dismiss guard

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
    /// floats on top) and the neighbours sliding together to heal the gap it leaves.
    private var cutProgress: Double {
        guard dragAxis == .vertical, drag.height < 0 else { return 0 }
        return min(Double(-drag.height / verdictTravel), 1)
    }

    /// HEAL progress (0 → 1) — how far the neighbours have slid TOGETHER to close the gap behind the centred
    /// plate as it leaves. The film is physical: whether the negative is going DOWN to the drying line (keep)
    /// or UP off the top (cut), the strip CLOSES behind it the same way. So heal is the max of the two
    /// verdict progresses — at most one is ever non-zero (a vertical drag is one direction), and unifying
    /// them here is what makes keep and cut share the identical close (issue #153: one physical strip).
    private var healProgress: Double { max(keepProgress, cutProgress) }

    /// Cover-flow scale — DISABLED (Carl: the neighbours "shouldn't grow bigger"; a real strip doesn't do
    /// that, and the shrunk neighbours left open-air gaps between the pictures instead of the black film
    /// frame-line). Every plate now stays full size (1.0) so they butt FLUSH; the black gutter inside each
    /// `NegativeTrimFrame` is what separates the pictures. Kept as a stub so the call sites are a clean
    /// no-op rather than threading `nominalX` removal through the strip.
    private func coverFlowScale(nominalX: CGFloat) -> CGFloat { 1.0 }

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

    // MARK: the filmstrip (a continuous strip of negatives — prev / current / next peek at the edges)

    /// The strip reads as ONE continuous reel of 35mm film: the centred plate plus its neighbours butted
    /// FLUSH (no gap), so the black rebate bands and their full-width perforation rows run unbroken across
    /// the plate boundaries and the edge of the prev/next negative peeks in at the screen margins (issue
    /// #153). Three plates in an HStack offset by the horizontal paging drag; the centred plate alone
    /// carries the vertical keep/shred drag, the shred animation, and the inspect tap. Paging recentres
    /// quickly (`page(_:)`).
    @ViewBuilder
    private var filmstrip: some View {
        let idx = session.currentIndex
        // The slot offsets (relative to screen-centre) the three plates sit at: the centre plate's nominal
        // x is the live `stripOffsetX`; its neighbours are one page-step either side. These drive the
        // cover-flow scale (item 7) so the incoming neighbour grows as it nears centre.
        let centreX = stripOffsetX
        HStack(spacing: filmGap) {
            neighbourPlate(at: idx - 1, nominalX: centreX - pageStep)
            centeredPlate(centreNominalX: centreX)
            neighbourPlate(at: idx + 1, nominalX: centreX + pageStep)
        }
        // NO opaque background here. The plates supply their own black (the rebate bands), and the sprocket
        // holes are punched clear THROUGH those bands (NegativeTrimFrame's destinationOut compositing) so
        // the frosted viewfinder backdrop sitting behind the strip in the parent ZStack shows through them.
        // A `.background(Color.black)` would sit between the holes and the backdrop and turn the holes black.
        // Slide the whole reel by the committed page slide + the in-flight horizontal drag.
        .offset(x: stripOffsetX)
        // The strip is wider than the screen (neighbours hang off both edges); let them spill, don't clip.
        .shadow(color: .black.opacity(activated ? 0.55 : 0), radius: 22, y: activated ? 18 : 0)
    }

    /// The centred, fully-interactive plate — the one the hand drives. Only the vertical component of
    /// `drag` reaches it (the horizontal component moves the whole strip), so a sideways swipe pages without
    /// nudging it up/down. It carries every hand-driven transform, computed LIVE off the drag (nothing
    /// snaps on its own):
    ///   - PAGE: a gentle cover-flow scale (eases down a hair as it leaves centre toward a neighbour).
    ///   - KEEP (down): follows the finger AND shrinks/descends proportionally to `keepProgress`, so it
    ///     reads as one continuous motion toward the drying line; the matched-geometry source interpolates
    ///     the last leg on release.
    ///   - CUT (up): lifts with the finger and floats ON TOP (raised `zIndex`) out of its slot while the
    ///     neighbours heal the gap; on release the tear plays in the air (ShredStrips, no plate clip).
    @ViewBuilder
    private func centeredPlate(centreNominalX: CGFloat) -> some View {
        if let frame = current {
            // Continuous KEEP transform off the live down-drag: the plate eases smaller and sinks a little
            // FURTHER than the finger, so it reads as already heading for the line before release.
            let keep = keepProgress
            let keepScale = 1.0 - 0.30 * keep                       // 1.0 → 0.70
            let keepExtraDescent = CGFloat(keep) * 70               // extra sink on top of the finger follow
            // Cover-flow scale (page), folded with the keep shrink so they compose rather than fight.
            let pageScale = coverFlowScale(nominalX: centreNominalX)
            // While CUT-lifting, the plate floats out of its slot on top of everything.
            let lifting = cutProgress > 0
            plate(frame, at: session.currentIndex)
                .frame(width: plateSize.width, height: plateSize.height)
                // The tear-in-the-air overlay; it is NOT clipped to the plate so the strips fly off-screen.
                .overlay { shredOverlay(frame) }
                // Source of the keep-and-hang fly: on a committed keep this frame moves negatives -> kept
                // in one transaction and SwiftUI interpolates the last leg down to its drying-line slot.
                .matchedGeometryEffect(id: frame.id, in: lineNS, isSource: true)
                // Live hand-driven scale: page cover-flow × keep shrink. Anchored centre so the shrink
                // pulls toward the middle as it heads for the line.
                .scaleEffect(pageScale * keepScale, anchor: .center)
                // Vertical drag only — horizontal lives in the strip offset. The finger-follow plus the
                // extra keep descent; an up-drag carries the same `drag.height` (negative) as the lift.
                .offset(y: (dragAxis == .vertical ? drag.height : 0) + keepExtraDescent)
                // Float ON TOP while lifting so the cut reads as the negative coming OUT of the strip.
                .zIndex(lifting ? 2 : 1)
                .gesture(MagnificationGesture().onEnded { scale in
                    if scale > 1.1 { openInspect(frame) }
                })
                .onTapGesture(count: 2) { openInspect(frame) }
        } else {
            Color.clear.frame(width: plateSize.width, height: plateSize.height)
        }
    }

    /// A neighbour negative (prev/next) — a static plate, no gestures/overlays. It carries the live
    /// cover-flow scale (item 7: grows toward full size as it approaches centre during a page drag) and the
    /// verdict HEAL (slides toward centre to close the gap the leaving negative makes). The heal applies to
    /// BOTH keep (down) and cut (up) — the film closes behind the negative whichever way it leaves (issue
    /// #153). nil index (past an end) renders an empty slot so nothing peeks there (graceful end-handling,
    /// no phantom frame).
    @ViewBuilder
    private func neighbourPlate(at index: Int, nominalX: CGFloat) -> some View {
        if let frame = frame(at: index) {
            // HEAL the verdict gap: both neighbours slide toward screen-centre proportionally to
            // `healProgress` (keep OR cut), closing over the slot the leaving negative vacates. The side is
            // read from the slot's sign (left neighbour has negative nominalX → slides right/+, right
            // neighbour slides left/−).
            let healShift = -CGFloat(healProgress) * (pageStep / 2) * (nominalX < 0 ? -1 : 1)
            plate(frame, at: index)
                .frame(width: plateSize.width, height: plateSize.height)
                .scaleEffect(coverFlowScale(nominalX: nominalX), anchor: .center)
                .offset(x: healShift)
        } else {
            Color.clear.frame(width: plateSize.width, height: plateSize.height)
        }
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
    /// holes as they fly off. Runs on the main actor (already there in `startShred`); a nil result falls back
    /// to the bare photo render at the call site, which still tears — just without the frame, never blank.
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
                    // tears from its lifted height). Each path resets `drag`/`dragAxis` itself.
                    if dy < -commitTravel { startShred() }            // up past threshold → cut (tear in air)
                    else if dy > commitTravel { keepAndHang() }       // down past threshold → keep onto line
                    else { springBackVertical() }                    // short → spring the plate back to rest
                case .none:
                    drag = .zero; dragAxis = .none
                }
            }
    }

    /// Released a vertical drag short of the commit threshold: spring the centred plate (and, for a cut, the
    /// healing neighbours) back to rest. We animate `drag.height` → 0 while KEEPING `dragAxis == .vertical`
    /// so the plate offset/scale and the neighbour heal interpolate smoothly home (the un-keep / un-heal,
    /// hand-driven the whole way out); `dragAxis` only flips to `.none` after the spring settles, otherwise
    /// the transform would snap (the axis is an enum, not interpolatable). Reduce Motion is an instant reset.
    private func springBackVertical() {
        if reduceMotion { drag = .zero; dragAxis = .none; return }
        let duration = 0.26
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: duration)) {
            drag = .zero
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            // Only release the axis if the user hasn't started a new drag in the meantime.
            if drag == .zero { dragAxis = .none }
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

    /// Which way the NEXT negative arrives at centre after the current one leaves (keep or cut). When the
    /// leaving frame is NOT the last in the strip, its right neighbour shifts left into the centre slot, so
    /// the next slides in FROM THE RIGHT (+1). When it IS the last, `clampIndex` steps `currentIndex` back
    /// onto the former LEFT neighbour, so the next slides in FROM THE LEFT (−1). Read BEFORE the model move,
    /// off `negativeFrames`. Returns 0 when nothing follows (the strip empties → the empty state, no slide).
    private func nextEntryDirection() -> CGFloat {
        let n = session.negativeFrames.count
        guard n > 1 else { return 0 }                                  // the only negative left → no successor
        return session.currentIndex < n - 1 ? 1 : -1                   // right-neighbour shifts in, else left
    }

    /// Settle the freshly-centred negative INTO centre so it SLIDES rather than POPS after a keep/cut/take-
    /// back. The model move has already swapped membership (the centre frame changed; the new `current`
    /// renders dead-centre). We pre-displace the whole strip by one page-step in the entry direction so the
    /// new current starts visually at the neighbour slot it came from, then on the NEXT runloop tick spring
    /// `pageOffset` home — the frame glides into centre. Splitting the displacement (now) from the zeroing
    /// (next tick) is what makes SwiftUI animate the slide instead of coalescing both writes into a no-op —
    /// the same two-tick structure `page(_:)` relies on. Reduce Motion / no-direction is an instant recentre.
    private func settleNextIntoCentre(from direction: CGFloat) {
        guard !reduceMotion, direction != 0 else { pageOffset = 0; return }
        // Tick 1: displace the strip so the new current sits at the neighbour slot it came from (no animation
        // — this is the "from" of the slide).
        pageOffset = direction * pageStep
        // Tick 2: animate the displacement out — the frame slides one step into the centre.
        DispatchQueue.main.async {
            withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: nextSlideDuration)) {
                pageOffset = 0
            }
        }
    }

    /// KEEP-AND-HANG: the centred negative is always undecided (kept prints have left the strip), so a
    /// down-drag is always a KEEP — never an un-keep, so no toggle. The hand drove the descent live (the
    /// plate already shrank + sank under the finger via `keepProgress`); on release we FINISH the remaining
    /// travel into the line. We move the frame negatives -> kept AND reset `drag`/`dragAxis` to rest in ONE
    /// transaction: SwiftUI interpolates the matched-geometry source (the centred plate at its LAST dragged
    /// position/scale) down to the destination (the drying-line thumbnail), so the fly continues from where
    /// the hand left it — one motion, no snap-to-rest first. The strip CLOSES behind it (the heal resolves)
    /// and the NEXT negative SLIDES into centre (`settleNextIntoCentre`), never pops. A soft "thunk" lands it
    /// on the line. Reduce Motion is a quick cross-fade with no physics; either way the model move is identical.
    private func keepAndHang() {
        guard let f = current else { return }
        let id = f.id
        let duration: Double = reduceMotion ? 0.25 : keepFlyDuration
        let ease: Animation = reduceMotion ? .easeInOut(duration: duration)
                                           : .timingCurve(0.22, 0.61, 0.36, 1, duration: duration)
        // Capture the slide-in direction BEFORE the membership move (it reads the pre-keep strip).
        let entry = nextEntryDirection()
        // A keep that throws means the stamp didn't persist; the next load reconciles it, so a view-layer
        // try? is acceptable here as elsewhere on this surface. Resetting drag in the SAME transaction is
        // what makes the fly start from the released position instead of snapping home first.
        withAnimation(ease) {
            try? session.keep(id)
            drag = .zero
            dragAxis = .none
        }
        // The strip closes around the new centre: the successor slides in from the slot it occupied. Started
        // in the SAME runloop tick as the keep so the displacement is applied before the frame paints (no
        // pop), then it springs home.
        settleNextIntoCentre(from: entry)
        // Soft impact when the print lands on the line, timed to the end of the fly.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            Haptics.keepLanded()
        }
    }

    /// TAKE IT BACK — the INVERSE of the keep close (issue #153 item 3). A hung print is dragged up off the
    /// line; the strip OPENS a gap (the neighbours slide APART to make room) and the print RISES off the line
    /// and INSERTS into that gap, then the strip settles around it. The print's RISE is the matched-geometry
    /// fly (the drying-line thumbnail interpolating up to the centred-plate source once `currentIndex` makes
    /// the returned frame the centre). The strip OPEN is a lateral settle: we read which side the former
    /// centre is pushed to, pre-displace the strip so the OLD layout shows, then spring `pageOffset` home so
    /// the inserting frame glides into centre while its neighbour parts — no pop. An up-drag here NEVER shreds.
    private func takeBack(_ id: UUID) {
        // Where the centre sat before the return (index into the pre-unkeep negatives strip).
        let oldCentre = session.currentIndex
        let ease: Animation = reduceMotion ? .easeInOut(duration: 0.25)
                                           : .timingCurve(0.22, 0.61, 0.36, 1, duration: takeBackInsertDuration)
        // Move kept -> negatives and make the returned frame the new centre in ONE transaction (the
        // matched-geometry fly from the line to centre rides this). The model move must happen before we can
        // read the returned frame's slot.
        var insertedAt = oldCentre
        withAnimation(ease) {
            try? session.unkeep(id)
            if let i = session.negativeFrames.firstIndex(where: { $0.id == id }) {
                insertedAt = i
                session.currentIndex = i
            }
        }
        // OPEN the gap: pick the side the former centre is displaced to. If the returned frame slotted at or
        // left of the old centre, the old centre shifts RIGHT and the print enters from the LEFT (−1); else it
        // enters from the RIGHT (+1). Pre-displace so the pre-insert layout shows, then settle home — the
        // strip parts and the print inserts. Reduce Motion / a degenerate slot is the instant recentre.
        let entry: CGFloat = insertedAt <= oldCentre ? -1 : 1
        settleNextIntoCentre(from: entry)
    }

    /// CUT — tear-in-the-air. The hand drove the negative UP and out of its slot (the centred plate is
    /// floating on top, lifted by the live up-drag, while the neighbours healed the gap). On release we tear
    /// THAT lifted negative apart IN THE AIR above the strip and fly the strips up OFF the screen top
    /// (`ShredStrips` no longer clips to the plate), THEN run the existing undo-window flow exactly as
    /// before so the 4s window / `confirmShred` / `cancelShred` behaviour is unchanged.
    ///
    /// The key to the continuity: we DON'T zero `drag`/`dragAxis` up front. The plate stays lifted (and the
    /// neighbours stay healed) while the tear plays on top of it, so the cut reads as one motion — lift out,
    /// then tear. Only after the tear completes and the frame has left the strip do we reset the drag, by
    /// which point the torn frame has already flown away and the next negative is centred at rest. A sharper
    /// impact fires the instant the tear begins.
    private func startShred() {
        guard let f = current, shred == nil else { return }
        commitPendingShred()         // a previous deferred shred persists now (single undo slot)
        let id = f.id
        // Capture the slide-in direction BEFORE the tear — the model is untouched during the shred animation
        // (the frame only leaves on `requestShred` below), so the pre-shred strip is the right reference.
        let entry = nextEntryDirection()
        // Snapshot the WHOLE plate (film frame + perforations + image), not just the photo, so the shred
        // tears the ENTIRE negative — there must be NOTHING left behind, no blank frame. `wholePlateRender`
        // rasterises the centred plate exactly as it sits; the strips are cut from THAT, so each torn strip
        // carries its slice of the rebate + sprockets, not bare picture.
        let render = wholePlateRender(of: f)

        // Reduce Motion: skip the strip physics, do a quick cross-fade then hand off.
        let shredDuration = reduceMotion ? 0.25 : 0.62

        // Sharper haptic on the tear (distinct from the soft keep thunk).
        Haptics.cutTear()

        // Crop the 16 columns ONCE here; the in-flight ShredStrips reuses them every animation tick.
        let strips = ShredStrips.columns(of: render, count: 16)
        shred = ShredState(id: id, render: render, strips: strips, progress: 0)
        // NOTE: `drag`/`dragAxis` are intentionally left at the released (lifted) value so the plate — and
        // thus the tear overlay sitting on it, and the healed neighbours — hold their hand-driven positions
        // through the tear. They reset below, after the frame has left the strip.
        withAnimation(reduceMotion ? .easeInOut(duration: shredDuration)
                                   : .timingCurve(0.22, 0.61, 0.36, 1, duration: shredDuration)) {
            shred?.progress = 1
        }

        // After the tear plays, the frame leaves via the session + the existing undo window runs.
        DispatchQueue.main.asyncAfter(deadline: .now() + shredDuration) {
            shred = nil
            // The torn frame has flown off the top; now CLOSE the strip around the new centre the SAME way a
            // keep does. Resetting the drag (heal → 0) and removing the frame are wrapped in one animated
            // transaction, and `settleNextIntoCentre` slides the successor in from its neighbour slot — no
            // pop. Reduce Motion is the instant reset it always was.
            let entryEase: Animation = reduceMotion ? .easeInOut(duration: 0.2)
                                                    : .timingCurve(0.22, 0.61, 0.36, 1, duration: nextSlideDuration)
            withAnimation(entryEase) {
                drag = .zero
                dragAxis = .none
                session.requestShred(id)
            }
            settleNextIntoCentre(from: entry)
            pendingUndo = id
            undoTask?.cancel()
            undoTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, pendingUndo == id else { return }
                // The window elapsed: make the crypto-shred permanent. A throw here would mean the shred
                // didn't land — reloading the strip on the next interaction reconciles it.
                try? session.confirmShred(id)
                pendingUndo = nil
            }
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
