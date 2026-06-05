// MyClick/Review/ReviewView.swift
import SwiftUI
import CoreGraphics

/// How long a review action's exit/entry animation takes (FIX 3).
/// Save, Discard, Skip, and Undo each complete their full animation in EXACTLY one shared duration, so
/// the four actions feel like one family (Undo previously snapped in at ~0.3s and felt out of step).
/// Each action keeps its own FEEL (the save file beat, the discard pour, the undo spring) but is
/// scaled to fit that shared total.
enum ReviewActionTiming {
    /// Total duration of every review action's exit/entry animation.
    /// Build 45: doubled 0.42 -> 0.84 on device feedback (the triage exits read a touch fast).
    /// Build 46: raised 0.84 -> 1.3 on continued device feedback.
    /// Build 58: dropped to 0.45 — Carl reported 1.3 read ~3x too slow — and made the value
    /// runtime-tunable via a debug panel to dial it live.
    /// Build 59: dropped to 0.2 — Carl landed there after the on-device tuning.
    /// Build 62: locked at 0.2 and the debug panel removed (device-validated, build 61).
    static let total: Double = 0.2
}

/// Captures the on-screen centre of the folder ("Save") glyph so the save animation can fly the
/// card to the real control rather than a guessed offset. The folder control tags itself with an
/// .anchorPreference(bounds); the ZStack resolves it against its own coordinate space.
private struct FolderCenterKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Captures the on-screen centre of the trash ("Discard") glyph so the discard pour can terminate
/// exactly where the trash sits — top-centre, below the header (issue #38). The anchor rides the
/// control, so the pour follows wherever the control is laid out.
private struct TrashCenterKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Captures the on-screen centre of the Skip (clock) glyph so the skip animation can shrink the card
/// INTO the real Skip control rather than lifting it to the back (CHANGE 2). Mirrors the
/// folder/trash anchor pattern.
private struct SkipCenterKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Captures the on-screen centre of the Undo glyph so the restored card can grow OUT of the real
/// Undo control — the exact mirror of save folding INTO the folder (FIX 3). Mirrors the
/// folder/trash/skip anchor pattern.
private struct UndoCenterKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Identifies the inputs to the focus card's obscured render (FIX 4). The cache is rebuilt only when
/// this changes: the item's identity OR its blur set (the rects that feed the SegmentationObscurer).
/// `blurRects` already captures every face mutation that affects the render — toggle, manual add,
/// manual move/resize, remove — so a pan/zoom that touches NONE of these keeps the cached image.
private struct ObscuredCacheKey: Equatable {
    let id: UUID
    let blurRects: [CGRect]
}

struct ReviewView: View {
    @ObservedObject var queue: ReviewQueue
    @ObservedObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    // Issue #38 (corrected per device feedback on build 63): the Save/Discard tap targets are centred
    // horizontally and pinned to the TOP (Discard) and BOTTOM (Save) edges, clear of the central photo /
    // face-tap column and mirroring the up=discard / down=save swipe directions. Landscape (compact
    // height on iPhone) is even more crowded centrally and has a shorter header, so the vertical insets
    // tighten — this is the first size-class branch in the Review module (it previously had none).
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var drag: CGSize = .zero
    // The currently SELECTED manual ellipse (build 35). Only the selected manual face shows the three
    // off-circle handles (move / resize / delete); every other manual face renders as a plain dashed
    // ellipse. A tap on a manual ellipse selects it (routed from the annotation layer via onSelectFace);
    // a tap on empty space deselects; deleting clears it so no dangling id survives. Reset to nil
    // whenever the focus card changes.
    @State private var selectedManualFaceId: UUID?
    // Zoom (build 42, re-architected build 45): the zoom/pan surface is a native UIScrollView
    // (ZoomableImageView). The MARKERS now live INSIDE the scroll view's zooming CONTAINER (a UIKit
    // annotation layer that is a sibling of the photo image view), so they scale WITH the photo
    // natively — SwiftUI no longer renders a marker overlay that chased the published scroll transform.
    // The scroll view publishes only the live ZOOM SCALAR back here, which drives zoom-mode UI (fade the
    // triage controls, show the reset button). The drawn-image frame / `ScrollTransform` plumbing the
    // SwiftUI overlay needed is gone with it.
    @State private var liveZoomScale: CGFloat = 1
    // Bumped to COMMAND the scroll view back to fit (reset-zoom button; jump to another card). The
    // ZoomableImageView animates to fit when this changes.
    @State private var resetToken = 0
    @State private var commitTick = 0
    // Monotonic generation stamped at the START of every commit(_:) and in the undo branch (FIX 5).
    // Each deferred queue mutation (save/skip/discard completions, asyncAfter) captures the value at
    // staging time and bails if a newer action has since fired, so a stale completion can never
    // double-mutate the queue (e.g. Undo mid-skip would otherwise re-skip the restored card).
    @State private var commitGeneration = 0
    @State private var committedFeedback: SensoryFeedback = .success
    @State private var shatterImage: CGImage?     // non-nil while the discard animation plays
    // Non-nil while the FANCY SAVE beat plays (build 59). The save mirror of `shatterImage`: the live
    // card is hidden and the sharp photo flies into the folder (Settle bounce / Frame mat) on this
    // overlay. Reset to nil when the beat lands. Carried alongside its drag-end offset/scale so the
    // beat continues seamlessly from where the down-drag released (mirror of the discard pour).
    @State private var saveSettleImage: CGImage?
    @State private var saveInitialOffset: CGSize = .zero  // the card's drag at the save commit, handed to the beat
    @State private var saveInitialScale: CGFloat = 1       // the card's live scale at the save commit, handed to the beat so it continues the shrink
    @State private var saveInitialTreatment: CGFloat = 0   // the treatment progress the live down-drag already drew (build 61), handed to the beat so it continues rather than slapping on
    @State private var saveGeneration = 0                  // commitGeneration stamped when the save beat staged; the beat completion bails if superseded (FIX 5)
    // Non-nil while a SAVE / SKIP / UNDO exit (or undo entry) animation plays (build 42). The triage
    // exits transform a SwiftUI card; since they only ever fire at FIT — where the obscured render is
    // pixel-identical to what the ZoomableImageView shows — we HIDE the scroll view and play the
    // existing exit animation on a plain SwiftUI Image of this cached render. The swap is invisible.
    // Mirrors `shatterImage` (which already drives the discard pour this way). Reset to nil when the
    // exit completes / the next card settles at fit.
    @State private var triageExitImage: CGImage?
    @State private var pixLevels: [CGImage] = []   // pre-rendered fine->coarse pixelated copies of the current card (CHANGE 2)
    // Cached obscured render for the focus card (FIX 4). Computing the feathered SegmentationObscurer
    // blur is expensive; calling queue.obscured(item) in the card body re-ran it on EVERY pan/zoom
    // frame, which stuttered. We render it ONCE into `obscuredCache` and reuse it, recomputing only
    // when the cache key changes — i.e. on item.id change AND whenever the item's blur set changes
    // (toggle / manual add / manual move-resize / remove, all of which alter `blurRects`).
    @State private var obscuredCache: CGImage?
    @State private var obscuredCacheKey: ObscuredCacheKey?
    @State private var discardInitialOffset: CGSize = .zero  // the card's drag at the discard commit, handed to the pour (CHANGE 3)
    @State private var discardInitialScale: CGFloat = 1       // the card's live scale at the discard commit, handed to the pour so it continues the shrink (FIX 2)
    @State private var exitOffset: CGSize = .zero // the outgoing card flies here, then the queue mutates
    @State private var exitScale: CGFloat = 1
    @State private var exitOpacity: CGFloat = 1    // outgoing card fades slightly as it recedes (skip-to-back, CHANGE 4)
    @State private var entryOffset: CGSize = .zero // an INCOMING card flies in from here (undo grow-out, FIX 3)
    @State private var entryScale: CGFloat = 1      // an INCOMING card grows from here (undo: starts small at the Undo glyph, FIX 3)
    @State private var undoInFlight = false         // true between staging an undo entry and its spring settling; guards the id-reset from clobbering the entry transform (FIX 3)
    @State private var saveFold: CGFloat = 0       // 0 = open card, 1 = folded to a packet. Driven LIVE by a leftward drag and ANIMATED to 1 on commit (CHANGE 1)
    @State private var folderBump = false          // folder target gives a small acknowledging bump on landing
    @State private var trashBump = false           // trash target bumps as the discard pour lands
    @State private var skipBump = false            // Skip control bumps as the card tucks to the back (CHANGE 4)
    @State private var undoBump = false            // Undo control bumps as the restored card slides in (CHANGE 5)
    @State private var browseDrag: CGFloat = 0     // horizontal PAGING offset: the current card tracks the finger 1:1 (issue #6, Photos-style)
    @State private var toastMessage: String? = nil  // post-action toast ("Saved — Undo" / "Trashed — Undo")
    @State private var toastTask: Task<Void, Never>? = nil  // auto-dismiss timer
    @State private var showSaveError = false        // drives the save-failure alert (FIX 6)
    @State private var cardSize: CGSize = UIScreen.main.bounds.size  // captured from the card's GeometryReader
    @State private var reviewedCount = 0          // controls fade once the user is fluent
    @State private var rootSize: CGSize = UIScreen.main.bounds.size  // ZStack size, for screen-centre math
    @State private var folderCenter: CGPoint = .zero   // live on-screen centre of the folder glyph (CHANGE 1 target)
    @State private var trashCenter: CGPoint = .zero    // live on-screen centre of the trash glyph (CHANGE 2 pour endpoint)
    @State private var skipCenter: CGPoint = .zero     // live on-screen centre of the Skip glyph (CHANGE 2 absorb target)
    @State private var undoCenter: CGPoint = .zero     // live on-screen centre of the Undo glyph (FIX 3 grow-out origin)
    private let threshold: CGFloat = 90   // tune on device
    private let fluentAfter = 6           // controls quieten once this many cards reviewed

    // Zoom feel constants (build 42). Native UIScrollView (ZoomableImageView) owns the zoom; these are
    // handed to it. Device-tunable.
    private let maxZoom: CGFloat = 5      // deepest pinch-in (spec §2 / §7)
    private let doubleTapZoom: CGFloat = 2.5  // the zoomed level a double-tap toggles to
    /// The scroll view's current zoom scale (1 == fit), read from the published scalar (build 45).
    private var liveZoom: CGFloat { liveZoomScale }
    /// True whenever the card is zoomed past fit (build 39/42). Zooming in is an INSPECT/FIX mode: the
    /// four triage controls fade out + go non-interactive, the trust chip hides, and a reset-zoom
    /// button appears top-right. A tiny epsilon avoids flicker at the exact fit boundary. Driven by the
    /// native scroll's published `zoomScale`.
    private var zoomed: Bool { liveZoom > 1.001 }
    /// How far above the bottom safe-area inset the Discard (trash) glyph sits in DECK mode (no
    /// carousel), and where the discard pour terminates there. The control's `.padding(.bottom,)`
    /// reads this so the pour endpoint (resolved from the TrashCenterKey anchor) coincides. Device-
    /// tunable.
    static let discardTrashBottomInset: CGFloat = 12

    /// The Exposé carousel band (CHANGE 1): the `UpcomingStrip` is `carouselHeight` tall and sits
    /// `carouselBottomPad` above the safe-area bottom. The Discard control's bottom padding in Exposé
    /// is raised to clear this band plus a gap, so Discard sits ABOVE the carousel (not embedded in
    /// it). The pour follows automatically via the resolved trash anchor. Device-tunable.
    static let carouselHeight: CGFloat = 64
    static let carouselBottomPad: CGFloat = 24
    static let discardGapAboveCarousel: CGFloat = 14

    /// Bottom padding for the Save control. In Exposé it clears the carousel band (so Save floats above
    /// it); in Deck mode it sits near the bottom edge. (Named `discardBottomInset` historically — it now
    /// insets the Save/folder control, which lives at the bottom in the down=save model.)
    private var discardBottomInset: CGFloat {
        settings.cardAdvanceStyle == .expose
            ? ReviewView.carouselBottomPad + ReviewView.carouselHeight + ReviewView.discardGapAboveCarousel
            : ReviewView.discardTrashBottomInset
    }

    /// Top padding for the Discard control (it lives at the top — swipe up = trash). Portrait clears the
    /// header counter (96); landscape (compact height) has a shorter header and far less vertical room,
    /// so it tightens. First size-class branch in the Review module.
    private var discardTopInset: CGFloat {
        verticalSizeClass == .compact ? 48 : 96
    }

    /// Index into `pixLevels` of the "standard" block size (w/24) — the drag-end / pour-start hinge
    /// (CHANGE 2). The drag ramps the block size UP across levels 0...this (w/48 -> w/24); the pour
    /// starts here and coarsens through the tail (w/24 -> w/13 -> w/7). One source of truth shared by
    /// the drag preview, the level-selection mapping, and the pour.
    static let discardStandardLevel = 2

    /// The action the current drag would commit to right now (drives the armed pulse).
    private var activeCue: SwipeAction { swipeAction(translation: drag, threshold: threshold) }

    /// The cards that sit BEHIND the focus card in Deck mode (CHANGE 2: index-based). Everything in
    /// the tray except the current item, in tray order starting just after it, so the deck shows the
    /// items the user will reach next rather than always the head of the queue.
    private var deckBehind: [ReviewItem] {
        guard queue.items.indices.contains(queue.currentIndex) else { return Array(queue.items.dropFirst()) }
        let after = queue.items[(queue.currentIndex + 1)...]
        let before = queue.items[..<queue.currentIndex]
        return Array(after) + Array(before)
    }

    /// The next/previous photo in tray order (issue #6 — Photos-style horizontal paging). Left swipe
    /// reveals `nextItem` (entering from the right); right swipe reveals `previousItem` (entering from
    /// the left). Nil at the respective end of the tray, so a swipe past an end has no neighbour to
    /// slide in and snaps back instead of paging into nothing.
    private var nextItem: ReviewItem? {
        let i = queue.currentIndex + 1
        return queue.items.indices.contains(i) ? queue.items[i] : nil
    }
    private var previousItem: ReviewItem? {
        let i = queue.currentIndex - 1
        return queue.items.indices.contains(i) ? queue.items[i] : nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if queue.count > 0 {
                CardStackBackground(
                    style: settings.cardAdvanceStyle,
                    upcoming: deckBehind,
                    render: { item in queue.obscured(item).map { Image(decorative: $0, scale: 1, orientation: .up) } }
                )
            }
            if let item = queue.current {
                switch item.status {
                case .ready:
                    // Hide the live card while the DISCARD shatter OR the FANCY SAVE beat plays, so we
                    // don't see it sitting under the flying overlay. Skip/undo exits (and the Simple
                    // save/discard slides) keep the card mounted but swap the scroll view for a SwiftUI
                    // exit image (handled inside `card`).
                    if shatterImage == nil && saveSettleImage == nil { card(for: item) }
                case .processing:
                    // Async pipeline (issue #40): a placeholder card while the obscure pass runs. NO
                    // photo is shown (we have not decided which faces to hide — showing the raw frame
                    // would leak strangers), just a calm spinner so the photographer sees the shot is
                    // "in the oven". It resolves into the real obscured card a beat later.
                    processingCard
                case .failed:
                    // The obscure pass could not make this photo safe. A LOUD, in-your-face card
                    // (Carl's call): never auto-saved, never leaked — Discard it (or it can be retaken).
                    failedCard
                }
                // Exposé carousel (CHANGE 2): the bottom SCRUBBER. Pinned at the very bottom, it shows
                // every item still in the tray with the current one ringed; dragging along it jumps the
                // big review card to whichever photo you land on (no reorder). Deck mode adds nothing
                // here.
                if settings.cardAdvanceStyle == .expose, queue.count > 1 {
                    VStack {
                        Spacer()
                        // GeometryReader hands the strip its usable width so the fit-to-width thumb
                        // sizing (ScrubberLayout) lays the WHOLE tray within the screen — never wider,
                        // so the side controls stay on screen at any count (CHANGE 1).
                        GeometryReader { proxy in
                            UpcomingStrip(
                                items: queue.items,
                                currentIndex: queue.currentIndex,
                                availableWidth: proxy.size.width,
                                // Supply the full-res obscured CGImage; the strip caches a downscaled
                                // thumbnail per item so a scrub does no per-frame blur (FIX 1).
                                obscured: { item in queue.obscured(item) },
                                onScrub: { queue.jumpTo($0) }
                            )
                        }
                        .frame(height: ReviewView.carouselHeight)
                        .padding(.bottom, ReviewView.carouselBottomPad)
                    }
                }
                // Zoom is an inspect/fix mode (build 39): the four triage controls fade out and stop
                // taking taps while zoomed, so the only things live are pan / pinch / tap-to-add-face /
                // the ellipse handles / the scrubber / the reset-zoom + close buttons.
                //
                // Async pipeline (issue #40): only a `.ready` card offers the full triage. A
                // `.processing`/`.failed` card has nothing to keep — Save and Skip make no sense (you
                // cannot file or defer a photo that isn't safe yet / couldn't be made safe), so only
                // Discard is shown so the user can always clear it. Save is also hard-refused by
                // `ReviewQueue.save()` for a non-ready card, so this is belt-and-braces UX, not the
                // fail-closed guarantee itself.
                directionalControls(readyForFullTriage: item.status == .ready)
                    .opacity(zoomed ? 0 : 1)
                    .allowsHitTesting(!zoomed)
                    .animation(.easeInOut(duration: 0.2), value: zoomed)
            } else {
                emptyState
            }
            header
            if let img = shatterImage {
                DiscardShatter(image: img, displaySize: cardSize, trashCenter: trashCenter,
                               initialOffset: discardInitialOffset, pixLevels: pixLevels,
                               standardLevel: ReviewView.discardStandardLevel,
                               initialScale: discardInitialScale,
                               duration: ReviewActionTiming.total) {
                    // The shatter IS the discard exit: mutate the queue only when the pour lands.
                    queue.discard()
                    shatterImage = nil
                    drag = .zero
                    entryOffset = .zero; entryScale = 1   // ensure the next card is un-offset/un-scaled after a discard (FIX 3)
                    discardInitialOffset = .zero
                    discardInitialScale = 1               // reset so the next card starts the pour from full size (FIX 2)
                    reviewedCount += 1
                    // Trash target bumps as the blocks land in it.
                    trashBump = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { trashBump = false }
                    showToast("Trashed — Undo")
                }
                .ignoresSafeArea()
            }
            if let img = saveSettleImage {
                // The SAVE beat (build 59) — the save mirror of DiscardShatter. The sharp photo flies
                // from its drag-end offset/scale into the real folder centre, matting into a small card
                // (Frame), then tucks in. Its completion writes the save to the queue and bumps the
                // folder. The duration is the locked `ReviewActionTiming.total` (0.2s) so Save paces with
                // the other actions.
                SaveSettle(image: img, displaySize: cardSize, folderCenter: folderCenter,
                           initialOffset: saveInitialOffset, initialScale: saveInitialScale,
                           duration: ReviewActionTiming.total,
                           initialTreatment: saveInitialTreatment) {
                    let generation = saveGeneration
                    saveSettleImage = nil
                    var reset = Transaction(); reset.disablesAnimations = true
                    withTransaction(reset) {
                        saveFold = 0; exitOffset = .zero; drag = .zero
                        saveInitialOffset = .zero; saveInitialScale = 1; saveInitialTreatment = 0
                    }
                    finishSave(generation: generation)
                }
                .ignoresSafeArea()
            }
            // Post-action toast ("Saved — Undo" / "Trashed — Undo").
            if let msg = toastMessage {
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Text(msg).font(.subheadline).foregroundStyle(.white)
                        Button("Undo") {
                            dismissToast()
                            commit(.undo)
                        }
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(.black.opacity(0.75), in: Capsule())
                    .padding(.bottom, 48)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .allowsHitTesting(true)
            }
        }
        // Resolve the folder + trash glyph anchors into this ZStack's coordinate space, and track
        // the ZStack size, so the save animation targets the real folder centre (CHANGE 1) and the
        // discard pour terminates at the real trash centre (CHANGE 2). DiscardShatter ignores the
        // safe area, so the resolved centre (which already includes any safe-area inset) is the
        // authoritative endpoint shared by both.
        .backgroundPreferenceValue(FolderCenterKey.self) { folderAnchor in
            GeometryReader { proxy in
                let size = proxy.size
                let folder = folderAnchor.map { proxy[$0].center } ?? .zero
                Color.clear
                    .backgroundPreferenceValue(TrashCenterKey.self) { trashAnchor in
                        let trash = trashAnchor.map { proxy[$0].center } ?? .zero
                        Color.clear
                            .backgroundPreferenceValue(SkipCenterKey.self) { skipAnchor in
                                let skip = skipAnchor.map { proxy[$0].center } ?? .zero
                                Color.clear
                                    .backgroundPreferenceValue(UndoCenterKey.self) { undoAnchor in
                                        let undo = undoAnchor.map { proxy[$0].center } ?? .zero
                                        Color.clear
                                            .onAppear { undoCenter = undo }
                                            .onChange(of: undo) { _, newValue in undoCenter = newValue }
                                    }
                                    .onAppear { skipCenter = skip }
                                    .onChange(of: skip) { _, newValue in skipCenter = newValue }
                            }
                            .onAppear { trashCenter = trash }
                            .onChange(of: trash) { _, newValue in trashCenter = newValue }
                    }
                    .onAppear { rootSize = size; folderCenter = folder }
                    .onChange(of: size) { _, newValue in rootSize = newValue }
                    .onChange(of: folder) { _, newValue in folderCenter = newValue }
            }
        }
        // Armed pulse: a soft tap the instant a drag crosses into an actionable zone, so you
        // know you can let go. Fires on any change into a non-.none cue.
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: activeCue) { _, newValue in
            newValue != .none
        }
        // Commit pulse: a distinct feedback flavour per accepted action.
        .sensoryFeedback(trigger: commitTick) { _, _ in committedFeedback }
        // Surface save failures with no silent fallback (FIX 6). Mirrors the viewfinder's lastError
        // alert: the failed item is still in the tray (sharp), so the user can simply retry.
        .onChange(of: queue.lastError) { _, newValue in showSaveError = (newValue != nil) }
        .alert("Couldn't save", isPresented: $showSaveError) {
            Button("OK") { queue.lastError = nil }
        } message: {
            Text(queue.lastError ?? "")
        }
    }

    // MARK: header (counter + exit + trust chip + reset-zoom)
    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                // Close X — ALWAYS visible (build 39).
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.title3.bold()).foregroundStyle(.white)
                        .padding(10).background(.black.opacity(0.4), in: Circle())
                }
                Spacer()
                if queue.count > 0 {
                    Text("\(queue.count) to review").font(.subheadline).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.black.opacity(0.4), in: Capsule())
                }
                // Reset-zoom — TOP-RIGHT, opposite the close X (build 39). Visible ONLY while zoomed;
                // tapping animates back to fit. Double-tap-to-toggle-fit stays the shortcut.
                if zoomed {
                    Button { resetZoom() } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.title3.bold()).foregroundStyle(.white)
                            .padding(10).background(.black.opacity(0.4), in: Circle())
                    }
                    .transition(.opacity)
                }
            }
            // Trust chip — hidden while zoomed (clutter in inspect mode, build 39).
            if let item = queue.current, !zoomed { trustChip(item) }
            Spacer()
        }
        .padding(.horizontal, 16).padding(.top, 8)
        .animation(.easeInOut(duration: 0.2), value: zoomed)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.largeTitle).foregroundStyle(.green)
            Text("All reviewed").foregroundStyle(.white)
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
        }
    }

    // MARK: the card
    private func card(for item: ReviewItem) -> some View {
        GeometryReader { geo in
            let display = geo.size
            // `card(for:)` is only ever called for a `.ready` card (see the body switch), so `original`
            // is non-nil here; the `?? .zero` is a defensive fallback that never fires in practice.
            let imageSize = item.original.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
            // FIX 4: read the CACHED obscured render, NOT queue.obscured(item). The cache is rebuilt
            // by refreshObscuredCache() only on item.id / blurRects change. The cached image looks
            // identical to the live render and to what the scroll view shows at fit.
            let obscured = obscuredCache
            // True while a triage exit (save/skip/undo) is mid-flight: the native scroll view is
            // hidden and the exit is played on a plain SwiftUI Image, which the triage transforms
            // below animate. At fit the two are pixel-identical, so the swap is invisible.
            let exiting = triageExitImage != nil

            // The card GROUP: the zoom/pan SURFACE — either the native scroll view (which now carries the
            // markers INSIDE its zooming container, build 45) OR, during a triage exit, the SwiftUI exit
            // image + discard pixelation preview. The triage offset/fold/exit transforms wrap the WHOLE
            // group; they only ever have visible effect at FIT (where the exit image is shown), so they
            // animate the SwiftUI image, not the scroll view. There is no separate SwiftUI marker overlay
            // any more — the markers ride the photo natively inside the scroll view.
            ZStack {
                // (0) PAGING NEIGHBOURS (issue #6 — Photos-style horizontal paging). While a horizontal
                // browse is in flight, the next/previous photo sits exactly one card-width to the side
                // and rides the SAME `browseDrag` as the current card (applied to the whole group below).
                // So as the current photo slides off one edge, its neighbour slides in from the other —
                // "as if you're dragging the paper across the viewport" — instead of a parallax that
                // springs back. They are plain static obscured images (no scroll view, no gestures): the
                // real interactive card swaps in once `jumpTo` lands (see browseRelease). Shown only
                // during a browse so they never intercept anything at rest. The horizontal browse is
                // axis-locked against triage, so `drag`/`saveFold`/exit transforms are all identity here.
                if browseDrag != 0 {
                    // Left swipe (browseDrag < 0): the NEXT photo enters from the right (+width).
                    if browseDrag < 0, let next = nextItem, let img = queue.obscured(next) {
                        Image(decorative: img, scale: 1, orientation: .up)
                            .resizable().scaledToFit()
                            .frame(width: display.width, height: display.height)
                            .offset(x: display.width)
                            .allowsHitTesting(false)
                    }
                    // Right swipe (browseDrag > 0): the PREVIOUS photo enters from the left (-width).
                    if browseDrag > 0, let prev = previousItem, let img = queue.obscured(prev) {
                        Image(decorative: img, scale: 1, orientation: .up)
                            .resizable().scaledToFit()
                            .frame(width: display.width, height: display.height)
                            .offset(x: -display.width)
                            .allowsHitTesting(false)
                    }
                }
                // (1) ZOOM/PAN SURFACE.
                ZStack {
                    if exiting, let exitImg = triageExitImage {
                        // Triage exit (save/skip/undo): a plain SwiftUI image of the obscured render
                        // the transforms below animate into the folder / clock / out of Undo.
                        Image(decorative: exitImg, scale: 1, orientation: .up)
                            .resizable().scaledToFit()
                            .frame(width: display.width, height: display.height)
                    } else if let obscured {
                        // Normal: the native UIScrollView-backed zoom/pan surface (build 42, gestures
                        // re-architected build 43, MARKERS moved into the zooming container build 45).
                        // Apple-Photos pinch/pan/momentum/rubber-band, double-tap to toggle fit <-> 2.5x —
                        // all the scroll view's OWN recognisers, always enabled, never blocked. The
                        // single tap and the single-finger triage swipe are coexisting UIKit recognisers
                        // INSIDE the scroll view, and the markers are a UIKit annotation layer INSIDE the
                        // zooming container, so they scale with the photo natively. Reported back through
                        // these closures: the marker taps/handles drive ReviewQueue; the triage drag drives
                        // the live preview and commits seeded with the release offset so a swipe exit is
                        // continuous with the button exit.
                        ZoomableImageView(image: obscured,
                                          imageSize: imageSize,
                                          maxZoom: maxZoom,
                                          doubleTapZoom: doubleTapZoom,
                                          resetToken: resetToken,
                                          markers: markerSpecs(for: item),
                                          selectedFaceId: selectedManualFaceId,
                                          // Selection + handles are a FIT-mode action: while zoomed the
                                          // marker layer stops hit-testing so a manual ellipse can't
                                          // swallow a pan (a touch falls through to the scroll view).
                                          markersInteractive: !zoomed,
                                          zoomScale: $liveZoomScale,
                                          onAddFace: { imagePoint in
                                              // Reverse-detect + add; born SELECTED (issue D) so the
                                              // 3-handle toolbar shows immediately. addManualFace returns
                                              // the new id (build 44); the select is written without
                                              // animation so the handles appear the same frame.
                                              if let newId = queue.addManualFace(atImagePoint: imagePoint) {
                                                  var t = Transaction(); t.disablesAnimations = true
                                                  withTransaction(t) { selectedManualFaceId = newId }
                                              }
                                          },
                                          onSelectFace: { id in
                                              var t = Transaction(); t.disablesAnimations = true
                                              withTransaction(t) { selectedManualFaceId = id }
                                          },
                                          onToggleDetected: { id in
                                              if let idx = item.faces.firstIndex(where: { $0.id == id }) {
                                                  queue.toggleFace(idx)
                                              }
                                          },
                                          onUpdateFace: { id, rect in
                                              queue.updateManualFace(id: id, rect: rect)
                                          },
                                          onRemoveFace: { id in
                                              queue.removeFace(id: id)
                                              if selectedManualFaceId == id { selectedManualFaceId = nil }
                                          },
                                          onDeselect: {
                                              var t = Transaction(); t.disablesAnimations = true
                                              withTransaction(t) { selectedManualFaceId = nil }
                                          },
                                          onTriageChanged: { translation in
                                              // Build 59: the live down-drag (save) now drives a photo
                                              // SHRINK, the exact mirror of the up-drag (discard) shrink —
                                              // applied via the drag-shrink `.scaleEffect` below, which
                                              // reads `drag.height` directly. The old fold preview is
                                              // retired (Settle/Frame keep the photo sharp, no fold), so
                                              // `saveFold` stays 0; setting `drag` is all that's needed.
                                              drag = translation
                                              saveFold = 0
                                          },
                                          onTriageEnded: { translation in
                                              let action = swipeAction(translation: translation, threshold: threshold)
                                              commit(action, seedOffset: translation)
                                          },
                                          onTriageCancelled: {
                                              withAnimation(.spring()) { drag = .zero; saveFold = 0; browseDrag = 0 }
                                          },
                                          onBrowseChanged: { dx in
                                              browsePan(dx, cardWidth: display.width)
                                          },
                                          onBrowseEnded: { dx in
                                              browseRelease(dx, cardWidth: display.width)
                                          })
                            .frame(width: display.width, height: display.height)
                    }
                    // Discard pre-pixelation (CHANGE 2). Plays at FIT only (triage drag is
                    // gated to fit), where this overlay sits exactly over the scroll view's fit image, so
                    // the hand-off into the pour is seamless. As the card is dragged UP (toward the trash)
                    // the BLOCK SIZE ramps up across the fine -> standard window; on release with .discard
                    // the pour continues from the same standard level at the same offset.
                    if drag.height < 0, !pixLevels.isEmpty {
                        let amount = discardPixelateAmount(dragHeight: drag.height, threshold: threshold)
                        let sel = discardDragLevel(progress: amount, stop: ReviewView.discardStandardLevel)
                        if pixLevels.indices.contains(sel.lower) {
                            Image(decorative: pixLevels[sel.lower], scale: 1, orientation: .up)
                                .resizable().scaledToFit()
                                .frame(width: display.width, height: display.height)
                                .opacity(amount * (1 - sel.blend))
                                .allowsHitTesting(false)
                        }
                        if pixLevels.indices.contains(sel.lower + 1) {
                            Image(decorative: pixLevels[sel.lower + 1], scale: 1, orientation: .up)
                                .resizable().scaledToFit()
                                .frame(width: display.width, height: display.height)
                                .opacity(amount * sel.blend)
                                .allowsHitTesting(false)
                        }
                    }
                    // Save pre-treatment (build 61) — the exact MIRROR of the discard pre-pixelation
                    // above. As the card is dragged DOWN (toward Save) the save TREATMENT builds LIVE on
                    // the actual card, proportional to drag distance (`saveDragProgress`), so the photo no
                    // longer sits flat until release: a SHARP copy of the obscured render sits exactly over
                    // the scroll view's fit image (so the swap is invisible) and the Frame treatment draws
                    // in progressively — the white mat draws in around a sharp photo that rounds into a
                    // card with a soft shadow. The photo stays sharp (NOT pixelated — that's the discard
                    // verb). On release with .save, SaveSettle is seeded with this same drag-end progress
                    // and CONTINUES the treatment to full (no "slap on the frame" — it's already on-screen
                    // from the drag). Below threshold it springs back.
                    if drag.height > 0, let sharp = obscured {
                        let p = saveDragProgress(dragHeight: drag.height, threshold: threshold)
                        let corner = SaveSettle.liveCornerRadius * p
                        Image(decorative: sharp, scale: 1, orientation: .up)
                            .resizable().scaledToFit()
                            .frame(width: display.width, height: display.height)
                            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                            .overlay(
                                // Frame beat: a clearly-visible white mat draws in with the drag (legible
                                // width, not a hairline). Neutral white — no colour-coding.
                                RoundedRectangle(cornerRadius: corner, style: .continuous)
                                    .stroke(.white.opacity(0.98), lineWidth: SaveSettle.liveMatWidth * p)
                            )
                            // A soft shadow fades in with the drag so the matted card reads as a solid kept
                            // card. The Frame beat carries its read via the mat, so the shadow is light.
                            .shadow(color: .black.opacity(0.22 * p),
                                    radius: 8 * p,
                                    y: 3 * p)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: display.width, height: display.height)

                // (2) MARKERS now live INSIDE the scroll view's zooming CONTAINER (build 45) — a UIKit
                // `MarkerAnnotationView` that is a sibling of the photo image view, so it scales WITH the
                // photo natively. There is NO SwiftUI marker overlay here any more: the old overlay had to
                // chase the published scroll transform every frame, and on device it lost the race (markers
                // lagged the zoom, a created blur landed offset up-and-right, you couldn't add while
                // zoomed, a marker blocked the pinch). Rendering + gesture handling for the markers moved
                // into `ZoomableImageView`/`MarkerAnnotationView`; the model still lives here (the
                // `onAddFace`/`onSelectFace`/`onToggleDetected`/`onUpdateFace`/`onRemoveFace`/`onDeselect`
                // closures drive `ReviewQueue`, and `markerSpecs(for:)` + `selectedManualFaceId` flow back
                // IN so the layer re-renders). During a triage exit the scroll view is hidden (a plain
                // SwiftUI image carries the transforms), so its markers are hidden with it — nothing to do
                // here.
            }
            // The TRIAGE transforms wrap the whole group. They are identity at rest and during a pan
            // (zoomed); they only animate during a triage drag/exit, all of which happen at fit on the
            // shown SwiftUI image. Drag-shrink (both directions), drag offset, exit/entry scale +
            // offset, fade. `saveFold` is retired from the live drag (build 59 — the Settle/Frame save
            // beats keep the photo sharp, no fold), so this stays identity; it is kept only so any
            // residual fold springs cleanly back to 0.
            .scaleEffect(x: 1 - saveFold * 0.9,
                         y: 1 - min(1, saveFold * 1.35) * 0.9,
                         anchor: .center)
            // Live drag-shrink. Build 59: the DOWN-drag (save) now shrinks too, the exact mirror of the
            // UP-drag (discard) shrink, so save has the same visible "pull the photo in" phase.
            // `discardDragShrink` returns 1 on a down-drag and `saveDragShrink` returns 1 on an up-drag,
            // so multiplying them gives one combined shrink that follows whichever direction the finger
            // is going.
            .scaleEffect(discardDragShrink(dragHeight: drag.height, threshold: threshold)
                         * saveDragShrink(dragHeight: drag.height, threshold: threshold),
                         anchor: .center)
            // Build 61: the TRIAGE drag is locked to PURE VERTICAL for BOTH directions — `drag.width`
            // (the finger's small horizontal drift on a vertical triage) is dropped from the card
            // offset, so a save (down) drag tracks straight down exactly as a discard (up) drag tracks
            // straight up. Horizontal PAGING is a separate axis-locked gesture and rides `browseDrag`,
            // which is unaffected. Previously the down-drag carried the drift AND a rightward tilt, so
            // it "fell through" to a free tilting card; the discard up-drag never did. Now neither does.
            .offset(x: exitOffset.width + entryOffset.width + browseDrag,
                    y: drag.height + exitOffset.height + entryOffset.height)
            .scaleEffect(exitScale)
            .scaleEffect(entryScale, anchor: .center)
            .opacity(exitOpacity)
            // Build 61: NO rotation on a triage drag, in EITHER direction. The save down-drag used to
            // rotate rightward (`drag.height > 0`) which read as the card tilting/falling; the discard
            // up-drag never rotated. Removing it entirely makes save a true mirror of discard — pure
            // vertical, no tilt, no bounce.
            .onAppear {
                cardSize = display
                renderPixPreview(for: item)
                refreshObscuredCache(for: item)
            }
            .onChange(of: display) { _, newValue in cardSize = newValue }
            .onChange(of: item.blurRects) { _, _ in refreshObscuredCache(for: item) }
            // A new front item (commit completion OR scrubber jump): re-render the pixel preview, rebuild
            // the obscured cache, RESET THE SCROLL TO FIT (resetToken bump), and clear any leftover
            // triage transform so a mid-animation drag/fold/exit can't bleed onto the next card.
            //
            // CRITICAL (FIX 3): `queue.undo()` ALSO changes `item.id`. It MUST NOT clobber the undo's
            // entry transform — so while an undo entry is in flight we reset everything EXCEPT the entry
            // transform; the undo branch animates entryOffset/entryScale to identity itself.
            .onChange(of: item.id) { _, _ in
                renderPixPreview(for: item)
                refreshObscuredCache(for: item)
                resetToken += 1   // tell the scroll view to return to fit for the new card (build 42)
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) {
                    drag = .zero; saveFold = 0; browseDrag = 0
                    exitOffset = .zero; exitScale = 1; exitOpacity = 1
                    if !undoInFlight { entryOffset = .zero; entryScale = 1 }
                    selectedManualFaceId = nil
                }
            }
        }
    }

    /// Pre-render an ordered fine->coarse set of pixelated copies of the current obscured card ONCE
    /// per item, OFF the hot path (not at release), using DiscardShatter.pixelated. FIVE levels at
    /// increasing block scales: w/48 (finest), w/34, w/24 (the "standard" = `discardStandardLevel`,
    /// the drag-end / pour-start hinge), w/13, w/7 (coarsest, the in-bin look). The drag-down preview
    /// ramps the block size UP across levels 0...standard (sharp -> w/48 -> ... -> w/24); on release
    /// the pour starts at the standard level (seamless, no density pop) and cross-fades through the
    /// coarser tail (w/24 -> w/13 -> w/7) as it nears the trash, so blockiness keeps increasing into
    /// the bin. No Core Image work at release (CHANGE 2).
    /// Rebuild the cached obscured render for the focus card (FIX 4), but ONLY when its inputs have
    /// actually changed — the item identity or its blur set. The card body reads `obscuredCache`
    /// every frame (including every pan/zoom frame); without this cache that body re-ran the expensive
    /// feathered SegmentationObscurer blur per frame and the pan stuttered. Guarding on the key keeps
    /// the heavy render off the hot path: a redundant call (same id + same blurRects) is a no-op.
    private func refreshObscuredCache(for item: ReviewItem) {
        let key = ObscuredCacheKey(id: item.id, blurRects: item.blurRects)
        guard key != obscuredCacheKey else { return }   // inputs unchanged: keep the cached image
        obscuredCache = queue.obscured(item)
        obscuredCacheKey = key
    }

    private func renderPixPreview(for item: ReviewItem) {
        guard let obscured = queue.obscured(item) else { pixLevels = []; return }
        let w = CGFloat(obscured.width)
        let scales: [CGFloat] = [w / 48, w / 34, w / 24, w / 13, w / 7]   // fine -> coarse; index 2 = standard
        pixLevels = scales.compactMap { DiscardShatter.pixelated(obscured, scale: $0) }
    }

    private func trustChip(_ item: ReviewItem) -> some View {
        Text("\(item.keptYoursCount) members kept · \(item.hiddenCount) blurred")
            .font(.caption.bold()).foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.black.opacity(0.5), in: Capsule())
    }

    // MARK: directional gesture controls (discoverability + tap targets)
    // New gesture model: horizontal = browse carousel, down = save, up = discard.
    // Controls keep their swipe-direction vertical position so the layout teaches the gesture map
    // (Discard high = swipe up; Save low = swipe down). Issue #38 (corrected per device feedback on
    // build 63's right-edge placement) CENTRES them horizontally and pins them to the very TOP / BOTTOM
    // edges, tucked into the chrome margins via the top / bottom insets so they sit clear of the central
    // tap-to-fix-a-face zone — Discard below the header/✕, Save below the photo body / above the carousel:
    //              [ Discard (trash) ] -> top-centre, below the header/✕
    //    photo (left=skip, right=undo via horizontal browse)
    //                 [ Save (folder) ] -> bottom-centre
    // No permanent side buttons — horizontal browse is gesture-only. Undo is toast-only.
    // All one accent colour; they start prominent and quieten once the user is fluent.
    private var controlsOpacity: Double { reviewedCount >= fluentAfter ? 0.25 : 0.7 }

    private let controlAccent: Color = .brandAccent

    /// The triage controls. `readyForFullTriage` is false for a `.processing`/`.failed` card (issue
    /// #40): Save and Skip are withheld (you cannot file or defer a photo that isn't safe yet), leaving
    /// only Discard so the card can always be cleared. The Skip/Undo anchors stay mounted (hidden) so
    /// any in-flight absorb/grow-in animation still resolves to a real target.
    private func directionalControls(readyForFullTriage: Bool) -> some View {
        ZStack {
            // up: Discard (trash) — swipe up = trash. Pinned TOP-CENTRE (issue #38, corrected per device
            // feedback on build 63's right-edge placement): the VStack is horizontally CENTRED so it
            // mirrors the swipe-UP gesture (Discard sits at the top), and stays HIGH so the swipe-up
            // mapping still reads. `discardTopInset` tucks it BELOW the top chrome (96 portrait / 48
            // landscape) so it never overlaps the close (✕) button or the "N to review" /
            // "members kept · blurred" header text in either orientation. The TrashCenterKey anchor rides
            // the control, so the discard pour terminates at the relocated centred position automatically.
            // ALWAYS shown — a card can always be discarded, ready or not.
            VStack {
                trashControl
                    .scaleEffect(trashBump ? 1.18 : 1)
                    .animation(.spring(response: 0.25, dampingFraction: 0.5), value: trashBump)
                    .anchorPreference(key: TrashCenterKey.self, value: .bounds) { $0 }
                    .padding(.top, discardTopInset)
                Spacer()
            }
            .frame(maxWidth: .infinity)
            // down: Save -> the folder. Swipe down = keep. Pinned BOTTOM-CENTRE (issue #38, corrected per
            // device feedback): horizontally CENTRED so it mirrors the swipe-DOWN gesture (Save sits at
            // the bottom), stays LOW so the swipe-down mapping still reads. Keeps the Exposé bottom-inset
            // (discardBottomInset) so Save still floats above the carousel scrubber and never embeds in it.
            // The FolderCenterKey anchor rides the control, so the save settle flies into the relocated
            // centred position automatically. WITHHELD for a non-ready card (#40).
            if readyForFullTriage {
                VStack {
                    Spacer()
                    directionControl("folder.fill", "Save", controlAccent, .save)
                        .scaleEffect(folderBump ? 1.18 : 1)
                        .animation(.spring(response: 0.25, dampingFraction: 0.5), value: folderBump)
                        .anchorPreference(key: FolderCenterKey.self, value: .bounds) { $0 }
                        .padding(.bottom, discardBottomInset)
                }
                .frame(maxWidth: .infinity)
            }
            // Horizontal browse: left=skip, right=undo (gesture-only, no permanent buttons).
            // Hidden anchor controls so the skip absorb and undo grow-in animations still have targets.
            // The Skip glyph is hidden (opacity 0) regardless; for a non-ready card it is additionally
            // non-committable, but the anchor must stay mounted so a queued skip animation still lands.
            HStack {
                directionControl("clock.arrow.circlepath", "Skip", controlAccent, .skip)
                    .scaleEffect(skipBump ? 1.18 : 1)
                    .animation(.spring(response: 0.25, dampingFraction: 0.5), value: skipBump)
                    .anchorPreference(key: SkipCenterKey.self, value: .bounds) { $0 }
                    .opacity(0).allowsHitTesting(false)
                    .padding(.leading, 12)
                Spacer()
                // Undo is toast-only ("Saved — Undo" / "Trashed — Undo"); permanent button removed.
                Color.clear.frame(width: 1, height: 1)
                    .anchorPreference(key: UndoCenterKey.self, value: .bounds) { $0 }
                    .padding(.trailing, 12)
            }
        }
        .opacity(controlsOpacity)
        .animation(.easeInOut(duration: 0.4), value: controlsOpacity)
        .allowsHitTesting(true)
    }

    // MARK: placeholder + failed cards (async pipeline, issue #40)

    /// The `.processing` placeholder: a calm centred spinner over a neutral tile. NO photo is shown —
    /// we have not yet decided which faces to hide, so rendering the raw frame would leak strangers.
    /// The card resolves into the real obscured photo the moment the background obscure pass lands.
    private var processingCard: some View {
        VStack(spacing: 16) {
            ProgressView().tint(.white).scaleEffect(1.4)
            Text("Making this photo safe…")
                .font(.subheadline).foregroundStyle(.white.opacity(0.9))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.04))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Processing photo")
    }

    /// The `.failed` card: LOUD and in-your-face (Carl's call) so a photo that could not be made safe
    /// is unmissable. It is never auto-saved and never leaked — the only action is Discard (and the
    /// shot can be retaken). No photo is shown (the unobscurable frame was released).
    private var failedCard: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 44, weight: .bold))
                .foregroundStyle(.white)
            Text("Couldn't make this photo safe")
                .font(.headline).foregroundStyle(.white)
            Text("Nothing was saved. Discard this card and take the shot again.")
                .font(.subheadline).foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.brandAccent.opacity(0.18))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Couldn't make this photo safe. Nothing was saved. Discard and retake.")
    }

    private func directionControl(_ symbol: String, _ label: String, _ color: Color, _ action: SwipeAction) -> some View {
        Button { commit(action) } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.title3.bold())
                Text(label).font(.caption2.bold())
            }
            .foregroundStyle(color)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.black.opacity(0.35), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    /// The Discard target (now at the TOP — swipe up = trash).
    private var trashControl: some View {
        directionControl("trash.fill", "Discard", controlAccent, .discard)
    }

    // MARK: gestures

    // The triage swipe is no longer a SwiftUI gesture on an overlay (build 42's overlay swallowed the
    // pinch). It is a single-finger `UIPanGestureRecognizer` ON the scroll view (ZoomableImageView),
    // reported back through the `onTriageChanged` / `onTriageEnded` / `onTriageCancelled` closures at the
    // ZoomableImageView call site: changed -> drive `drag` + `saveFold` live; ended -> `commit(action,
    // seedOffset:)`; cancelled (pinch began mid-drag) -> spring `drag`/`saveFold` back. Nothing
    // full-area sits over the scroll view, so the native pinch/pan/double-tap are untouched.

    /// Reset-zoom (build 42): command the native scroll view back to fit (it animates with
    /// `setZoomScale(1, animated: true)`). A `resetToken` bump is the SwiftUI -> scroll-view channel.
    /// Once the scroll publishes `zoomScale == 1`, the triage controls fade back in and the trust chip
    /// returns. Driven by the top-right reset button.
    private func resetZoom() {
        resetToken += 1
    }

    // MARK: horizontal paging (issue #6)
    // Left/right swipe pages the carousel like Photos: the current photo tracks the finger 1:1 and,
    // past a commit threshold, slides the rest of the way off-screen as its neighbour slides in (via
    // `queue.jumpTo(currentIndex ± 1)`); below threshold it snaps back. This REPLACES the old parallax-
    // spring-back that committed `.skip`/`.undo` (which only animated and never advanced the index).
    // Vertical triage (down = save, up = trash) is untouched — the two axes are locked independently in
    // ZoomableImageView, so a browse and a triage can never both be live.

    /// Live finger tracking during a horizontal browse. The current card translates 1:1 with the
    /// finger (`browseDrag = dx`) so it feels like dragging the photo across the viewport. At an end of
    /// the tray there is no neighbour to reveal, so the pull RUBBER-BANDS (heavily damped) instead of
    /// tracking into empty space — matching Photos' resistance at the first/last photo.
    private func browsePan(_ dx: CGFloat, cardWidth: CGFloat) {
        // Is there a neighbour in the drag direction? Left (dx < 0) reveals next; right (dx > 0) reveals previous.
        let hasNeighbour = dx < 0 ? (nextItem != nil) : (previousItem != nil)
        browseDrag = hasNeighbour ? dx : dx * 0.2   // 1:1 when a neighbour can slide in; rubber-band at the ends
    }

    /// Commit or cancel a horizontal browse on finger-up. Past the threshold (and with a neighbour to
    /// page to), slide the current card the rest of the way off-screen while its neighbour slides in,
    /// THEN move the queue's current index — the real interactive card for the new photo seats at fit
    /// via the card's `.onChange(of: item.id)` reset, which also zeroes `browseDrag`. Below threshold
    /// (or at an end with nothing to page to), spring back to centre. `jumpTo` clamps, so this is always
    /// a safe no-op past the ends even if a neighbour check were ever skipped.
    private func browseRelease(_ dx: CGFloat, cardWidth: CGFloat) {
        let pageThreshold = threshold
        if dx <= -pageThreshold, nextItem != nil {
            // Left swipe -> next photo. Slide the current card off the LEFT edge as the next enters.
            withAnimation(.easeOut(duration: 0.22)) { browseDrag = -cardWidth } completion: {
                queue.jumpTo(queue.currentIndex + 1)   // .onChange(of: item.id) reseats at fit + zeroes browseDrag
            }
        } else if dx >= pageThreshold, previousItem != nil {
            // Right swipe -> previous photo. Slide the current card off the RIGHT edge as the previous enters.
            withAnimation(.easeOut(duration: 0.22)) { browseDrag = cardWidth } completion: {
                queue.jumpTo(queue.currentIndex - 1)
            }
        } else {
            // Below threshold, or no neighbour in that direction: snap the current photo back to centre.
            withAnimation(.spring()) { browseDrag = 0 }
        }
    }

    /// Commit a triage action. THE SINGLE COMMIT PATH (build 58): both the on-screen control taps
    /// (`directionControl { commit(action) }`) and the finger swipes (`onTriageEnded -> commit(action,
    /// seedOffset:)`) route through here, so the down-drag save and up-drag trash commit through the
    /// SAME animation + timing as their button counterparts — one commit path, one animation, per
    /// action, regardless of how it was triggered.
    ///
    /// `seedOffset` is the LIVE release offset when the action came from a SWIPE (so the exit animation
    /// continues from where the finger let go, fix #2); it is `.zero` for the BUTTON path (the exit
    /// starts from centre). The swipe path always passes its release translation, which already equals
    /// the live `drag` (the pan reported it through `onTriageChanged`), so save / discard each START
    /// their exit at `seedOffset` and travel to their target — matching the button animation otherwise.
    /// (On a button tap `drag`/`saveFold` are 0 so the beat/pour plays its full span; on a drag they
    /// hold the live drag-end values and the exit CONTINUES them — same target, same duration.)
    /// Undo has no live card to continue, so its drag is simply sprung away before the restored card
    /// grows out of the Undo glyph.
    private func commit(_ action: SwipeAction, seedOffset: CGSize = .zero) {
        // Empty-undo guard (CHANGE 2): if there is nothing to restore (e.g. right after a save, which
        // is not undoable), an Undo does NOTHING — no entry animation, no bump, no haptic. Both the
        // Undo button tap and the right-swipe route through here, so this one guard covers both.
        if action == .undo, !queue.canUndo {
            // A right-swipe with nothing to undo must still spring the lingering drag back to rest.
            if seedOffset != .zero { withAnimation(.spring()) { drag = .zero; saveFold = 0 } }
            return
        }
        // Stamp a new generation at the START of every commit (FIX 5). Deferred queue mutations
        // capture this and bail if a newer action has since fired, so a stale completion can't
        // double-mutate the queue.
        commitGeneration += 1
        let generation = commitGeneration

        // Exits must start from fit (build 42): the triage swipe is gated to fit and the directional
        // buttons are disabled while zoomed, so a commit already originates at fit — but command the
        // scroll view back to fit anyway (belt-and-braces) before staging any exit, so the exit image
        // always renders at fit where it is pixel-identical to the scroll view.
        switch action {
        case .save, .discard, .skip:
            if zoomed { resetToken += 1 }
        case .undo, .none:
            break
        }

        switch action {
        case .save:
            fireCommit(.impact(flexibility: .rigid))   // crisp single tap
            // The SAVE beat (build 59), the save mirror of the discard pour. The live card has already
            // shrunk as it was dragged DOWN (`saveDragShrink`), sitting at `drag`. Hand that exact
            // offset + drag-end scale to SaveSettle so it starts at the same position and size (no jump
            // back to full-size centre), then flies SHARP into the folder, matting into a small card
            // (Frame). Its completion (in the body) writes the save + bumps the folder. The live card is
            // hidden while it plays.
            if let item = queue.current, let img = obscuredCache ?? queue.obscured(item) {
                saveInitialOffset = drag
                // Continue the shrink from the live card's CURRENT scale (FIX 2 mirror): on a TAP
                // drag.height == 0 so this is 1 (full-from-centre); on a DRAG it is the pre-shrunk
                // drag-end scale, and the beat continues from it — so both paths read the same shrink.
                saveInitialScale = saveDragShrink(dragHeight: drag.height, threshold: threshold)
                // Continue the TREATMENT from what the live down-drag already drew (build 61): the
                // beat picks up the corner-round / mat at this exact progress and finishes it, so
                // there's no "slap on the frame" on release. 0 on a TAP (full treatment from scratch).
                saveInitialTreatment = saveDragProgress(dragHeight: drag.height, threshold: threshold)
                saveGeneration = generation
                saveSettleImage = img
                var snap = Transaction(); snap.disablesAnimations = true
                withTransaction(snap) { drag = .zero; saveFold = 0 }   // beat owns the offset now; zero drag so the hidden card carries nothing
            } else {
                // Fail-safe if rendering failed: save straight away with no beat.
                finishSave(generation: generation)
            }
        case .discard:
            fireCommit(.warning)
            // Seamless pour (CHANGE 3): the live card has already pixelated as it was dragged up, and is
            // sitting at `drag`. Hand that exact offset to DiscardShatter so it starts at the same
            // position with the same pixels (no reset to full-size centre, no pixelation restart), then
            // pours into the trash. Its completion (in the body) mutates the queue. The live card is
            // hidden while it plays. DiscardShatter is handed the locked `ReviewActionTiming.total` so
            // the pour paces with Save.
            if let item = queue.current, let img = queue.obscured(item) {
                discardInitialOffset = drag
                // Hand the live card's CURRENT scale to the pour so it continues the shrink from
                // there with no jump (FIX 2). On a TAP drag.height == 0, so this is 1 (full-from-
                // centre); on a DRAG it is the pre-shrunk drag-end scale, and the pour continues
                // from it — so both paths read the same deep shrink.
                discardInitialScale = discardDragShrink(dragHeight: drag.height, threshold: threshold)
                shatterImage = img
            } else {
                // Fail-safe if rendering failed. Reset drag/discardInitialOffset/scale (FIX 2) so
                // the next card doesn't inherit an offset (pre-pixelated) or a shrunk scale.
                queue.discard(); reviewedCount += 1
                var reset = Transaction(); reset.disablesAnimations = true
                withTransaction(reset) { drag = .zero; discardInitialOffset = .zero; discardInitialScale = 1 }
            }
            // Spring any partial fold back to 0 (a drag that resolved to discard) (CHANGE 1).
            withAnimation(.spring()) { saveFold = 0 }
        case .skip:
            fireCommit(.impact(weight: .light))
            // Absorb INTO the Skip (clock) icon (CHANGE 2): the card travels to the real Skip control
            // while shrinking to nearly nothing and fading, the same primitive as save filing into
            // the folder and discard pouring into the trash — not "lift to the back". queue.skip()
            // sends it to the back of the queue, and the Skip control bumps on arrival. Deferred
            // mutation: the queue changes only at completion.
            // Hide the scroll view and play the absorb on a SwiftUI image of the obscured render
            // (build 42); the swap is invisible at fit.
            triageExitImage = obscuredCache ?? queue.current.flatMap { queue.obscured($0) }
            // Swipe-exit continuity (fix #2): hand the live release offset to `exitOffset` and zero
            // `drag` WITHOUT animation, exactly as save does. The card's total offset is unchanged by the
            // swap (drag + 0 == 0 + drag), so there is no jump; the absorb then animates `exitOffset`
            // from the release position to the Skip glyph and ENDS exactly there. On the button path
            // `seedOffset`/`drag` are .zero, so it starts from centre — matching the old button feel.
            var seed = Transaction(); seed.disablesAnimations = true
            withTransaction(seed) { exitOffset = drag; drag = .zero }
            let target = skipTravel()
            // Runs for the shared exit duration so Skip paces with the other actions (FIX 3 / build 58).
            withAnimation(.easeIn(duration: ReviewActionTiming.total)) {
                exitOffset = target
                exitScale = 0.06           // shrink into the icon
                exitOpacity = 0
            } completion: {
                guard generation == commitGeneration else { return }   // undo/another action raced in (FIX 5)
                queue.skip()
                reviewedCount += 1
                var reset = Transaction(); reset.disablesAnimations = true
                // Clear the exit image so the scroll view returns showing the new front card at fit.
                withTransaction(reset) { exitOffset = .zero; exitScale = 1; exitOpacity = 1; entryOffset = .zero; entryScale = 1; drag = .zero; saveFold = 0; triageExitImage = nil }
                skipBump = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { skipBump = false }
            }
        case .undo:
            fireCommit(.selection)
            // Rewind (FIX 3): the previously-acted card grows OUT of the Undo glyph and settles as the
            // current card — the exact MIRROR of save folding INTO the folder (save shrinks toward the
            // folder; undo grows out of the Undo glyph). The Undo control bumps.
            //
            // ROOT CAUSE of the old "card just appears, no animation": `queue.undo()` changes
            // `current`, so `item.id` changes, which fires `card`'s `.onChange(of: item.id)` reset.
            // That reset (animations disabled) set `entryOffset = .zero`, clobbering the entry start
            // state before the spring could play. FIX: (1) flag `undoInFlight` so the id-reset leaves
            // the entry transform alone, and (2) stage the start state then animate to identity on the
            // NEXT runloop tick (DispatchQueue.main.async), so the spring runs AFTER the id-change
            // reset has settled rather than racing it. queue.undo() is async on a @MainActor type, so
            // keep all state mutations on the main actor.
            undoInFlight = true
            Task { @MainActor in
                await queue.undo()                       // restores the previous item as current (changes item.id)
                // Play the grow-in on a SwiftUI image of the RESTORED card's obscured render (build 42):
                // the restored card grows OUT of the Undo glyph, so the scroll view is hidden and the
                // exit image carries the entry transform. Rendered AFTER queue.undo() so it is the
                // restored item, not the one that was current before. Cleared when the grow-in settles.
                let restored = queue.current.flatMap { queue.obscured($0) }
                // Start the restored card SMALL and offset AT the Undo glyph (mirror of the save fold
                // origin), no animation. The id-change reset that this undo just triggered skips the
                // entry transform because undoInFlight is set.
                let origin = undoTravel()
                var snap = Transaction(); snap.disablesAnimations = true
                withTransaction(snap) {
                    triageExitImage = restored
                    entryOffset = origin
                    entryScale = 0.1                     // grows from a small packet at the glyph
                    drag = .zero
                    exitOffset = .zero; exitScale = 1; exitOpacity = 1
                }
                // Animate to identity on the NEXT tick, after the id-reset has settled (FIX 3).
                // The grow-in keeps its spring FEEL but its response is the shared action total so Undo
                // paces with Save/Discard/Skip — it previously snapped in at ~0.3s and felt out of step
                // (FIX 3, this change). `response` sets the spring's settling period, so it is the
                // spring's analogue of the eases' `duration`.
                DispatchQueue.main.async {
                    withAnimation(.spring(response: ReviewActionTiming.total, dampingFraction: 0.8)) {
                        entryOffset = .zero; entryScale = 1; saveFold = 0   // grow to full scale + centre; clear any partial fold
                    } completion: {
                        undoInFlight = false
                        triageExitImage = nil   // restore the scroll view now the grow-in has settled
                    }
                }
                undoBump = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { undoBump = false }
            }
        case .none:
            withAnimation(.spring()) { drag = .zero; saveFold = 0 }
        }
    }

    /// Shared SAVE completion (build 58): identical for both the Fancy fold and the Simple slide+fade,
    /// so the one commit path resolves to one finish. Writes the obscured image, then on success advances
    /// the counter + bumps the folder + toasts; on failure leaves the (still-current) item sharp and ready
    /// to retry (FIX 6, no silent fallback). Resets all card transforms so the scroll view returns at fit.
    private func finishSave(generation: Int) {
        guard generation == commitGeneration else { return }   // a newer action superseded this (FIX 5)
        Task { @MainActor in
            let ok = await queue.save()
            guard generation == commitGeneration else { return }
            var reset = Transaction(); reset.disablesAnimations = true
            // Clear every exit transform (incl. the Simple fade's opacity) so the scroll view returns
            // showing the NEXT card on success or the SAME sharp card on failure — both at fit.
            withTransaction(reset) {
                saveFold = 0; exitOffset = .zero; exitOpacity = 1
                entryOffset = .zero; entryScale = 1; drag = .zero; triageExitImage = nil
            }
            if ok {
                reviewedCount += 1
                folderBump = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { folderBump = false }
                showToast("Saved — Undo")
            }
        }
    }

    /// The offset that carries the card's centre from screen-centre onto the real folder glyph.
    /// Kept for the folderBump anchor; the save EXIT now files into the folder via SaveSettle.
    private func folderTravel() -> CGSize {
        guard folderCenter != .zero else {
            return CGSize(width: -rootSize.width * 0.42, height: 0)
        }
        let rootCenter = CGPoint(x: rootSize.width / 2, y: rootSize.height / 2)
        return CGSize(width: folderCenter.x - rootCenter.x,
                      height: folderCenter.y - rootCenter.y)
    }

    /// The offset that carries the card's centre from screen-centre onto the real Skip (clock) glyph
    /// (CHANGE 2), so the shrinking card is absorbed into the icon. Mirrors `folderTravel()`. Falls
    /// back to an upward slide if the anchor hasn't resolved yet, so the skip never absorbs to (0,0).
    private func skipTravel() -> CGSize {
        guard skipCenter != .zero else {
            return CGSize(width: 0, height: -rootSize.height * 0.42)
        }
        let rootCenter = CGPoint(x: rootSize.width / 2, y: rootSize.height / 2)
        return CGSize(width: skipCenter.x - rootCenter.x,
                      height: skipCenter.y - rootCenter.y)
    }

    /// The offset that places a RESTORED card's centre at the real Undo glyph, so it grows OUT of the
    /// control — the mirror of `folderTravel()` (FIX 3). Falls back to a rightward slide if the anchor
    /// hasn't resolved yet, so the undo never grows from (0,0).
    private func undoTravel() -> CGSize {
        guard undoCenter != .zero else {
            return CGSize(width: rootSize.width * 0.42, height: 0)
        }
        let rootCenter = CGPoint(x: rootSize.width / 2, y: rootSize.height / 2)
        return CGSize(width: undoCenter.x - rootCenter.x,
                      height: undoCenter.y - rootCenter.y)
    }

    /// Show a toast at the bottom of the screen, auto-dismissed after 2.5 s.
    private func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { toastMessage = message }
        toastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            dismissToast()
        }
    }

    private func dismissToast() {
        toastTask?.cancel()
        toastTask = nil
        withAnimation(.easeInOut(duration: 0.2)) { toastMessage = nil }
    }

    /// Set the flavour then bump the tick so the commit `.sensoryFeedback` fires once.
    private func fireCommit(_ feedback: SensoryFeedback) {
        committedFeedback = feedback
        commitTick += 1
    }

    /// Project the current item's faces into the flat `[MarkerSpec]` the UIKit annotation layer draws
    /// (build 45). Detected faces become display-only outlines (green kept / white obscured); manual
    /// faces become interactive dashed ellipses. The layer renders these in CONTAINER coords and
    /// counter-scales the stroke + handles — no SwiftUI transform-sync. Tap/handle routing is handled in
    /// `ZoomableImageView`'s coordinator and reported back through the `onAddFace`/`onSelectFace`/
    /// `onToggleDetected`/`onUpdateFace`/`onRemoveFace`/`onDeselect` closures (which drive `ReviewQueue`).
    private func markerSpecs(for item: ReviewItem) -> [MarkerSpec] {
        item.faces.map { face in
            // Caption RECOGNISED people only (issue #3, Carl's call): a detected face the machine matched
            // and that is being kept (sharp), with a name. Strangers, fail-closed obscures, manual blurs,
            // and head fallbacks pass "" -> the annotation layer draws no caption for them. This mirrors
            // the live viewfinder caption (RecognisedFaceOverlay), so the two surfaces read as one.
            let recognised = face.source == .detected && face.isMatch && !face.isHidden
            let caption = recognised ? face.name : ""
            return MarkerSpec(id: face.id,
                              imageRect: face.rect,
                              isManual: face.source == .manual,
                              isHidden: face.isHidden,
                              caption: caption)
        }
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
