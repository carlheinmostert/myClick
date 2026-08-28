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

/// Captures the on-screen bounds of one triage control's glyph so its animation can resolve the
/// real control rather than a guessed offset. The control tags itself with `.anchorPreference(bounds)`
/// and the ZStack resolves the anchor against its own coordinate space.
///
/// All four triage controls (Save/folder, Discard/trash, Skip/clock, Undo) share the SAME anchor
/// behaviour — keep the last non-nil anchor reported — and differed only by type. A single generic
/// `PreferenceKey` parameterised by a phantom marker keeps each control's anchor on its own distinct
/// preference channel (so `AnchorCenterKey<Folder>` and `AnchorCenterKey<Trash>` never collide)
/// while sharing one implementation.
///
/// The markers below carry no payload; they exist only to make the generic specialisations distinct
/// types. Mnemonics: Folder = Save, Trash = Discard, Skip = clock, Undo = restore.
private enum FolderAnchor {}
private enum TrashAnchor {}
private enum SkipAnchor {}
private enum UndoAnchor {}

private struct AnchorCenterKey<Marker>: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private typealias FolderCenterKey = AnchorCenterKey<FolderAnchor>
private typealias TrashCenterKey = AnchorCenterKey<TrashAnchor>
private typealias SkipCenterKey = AnchorCenterKey<SkipAnchor>
private typealias UndoCenterKey = AnchorCenterKey<UndoAnchor>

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
    @State private var saveGeneration = 0                  // commitGeneration stamped when the save beat staged; the beat completion bails if superseded (FIX 5)
    // Non-nil while a SAVE / SKIP / UNDO exit (or undo entry) animation plays (build 42). The triage
    // exits transform a SwiftUI card; since they only ever fire at FIT — where the obscured render is
    // pixel-identical to what the ZoomableImageView shows — we HIDE the scroll view and play the
    // existing exit animation on a plain SwiftUI Image of this cached render. The swap is invisible.
    // Mirrors `shatterImage` (which already drives the discard pour this way). Reset to nil when the
    // exit completes / the next card settles at fit.
    @State private var triageExitImage: CGImage?
    // Cached obscured render for the focus card (FIX 4). Computing the feathered SegmentationObscurer
    // blur is expensive; calling queue.obscured(item) in the card body re-ran it on EVERY pan/zoom
    // frame, which stuttered. We render it ONCE into `obscuredCache` and reuse it, recomputing only
    // when the cache key changes — i.e. on item.id change AND whenever the item's blur set changes
    // (toggle / manual add / manual move-resize / remove, all of which alter `blurRects`).
    @State private var obscuredCache: CGImage?
    @State private var obscuredCacheKey: ObscuredCacheKey?
    @State private var exitOffset: CGSize = .zero // the outgoing card flies here, then the queue mutates
    @State private var exitScale: CGFloat = 1
    @State private var exitOpacity: CGFloat = 1    // outgoing card fades slightly as it recedes (skip-to-back, CHANGE 4)
    @State private var entryOffset: CGSize = .zero // an INCOMING card flies in from here (undo grow-out, FIX 3)
    @State private var entryScale: CGFloat = 1      // an INCOMING card grows from here (undo: starts small at the Undo glyph, FIX 3)
    @State private var undoInFlight = false         // true between staging an undo entry and its spring settling; guards the id-reset from clobbering the entry transform (FIX 3)
    @State private var folderBump = false          // folder target gives a small acknowledging bump on landing
    @State private var trashBump = false           // trash target bumps as the discard pour lands
    @State private var skipBump = false            // Skip control bumps as the card tucks to the back (CHANGE 4)
    @State private var undoBump = false            // Undo control bumps as the restored card slides in (CHANGE 5)
    @State private var browseDrag: CGFloat = 0     // horizontal PAGING offset: the current card tracks the finger 1:1 (issue #6, Photos-style)
    @State private var toastMessage: String? = nil  // post-action toast ("Saved — Undo" / "Trashed — Undo")
    @State private var toastTask: Task<Void, Never>? = nil  // auto-dismiss timer
    @State private var showSaveError = false        // drives the save-failure alert (FIX 6)
    // "Who is this?" correction (slice d2). The obscured face the user tapped to identify (nil = no sheet),
    // and a quiet, honest note (title + line) shown when a correction did not fully land: the crop was too
    // poor to teach, the tapped face could not be confirmed (proximity guard, spec §14 — then the face also
    // stays blurred), or the profile write failed (storage, named as such — never dressed up as a quality
    // refusal). PROTOCOL §4.7 — refusals are surfaced, never silently swallowed.
    @State private var whoIsThisFaceId: UUID?
    @State private var correctionNote: (title: String, message: String)?
    @State private var cardSize: CGSize = .zero   // seeded empty; populated by the card's GeometryReader (onAppear / onChange of display) — no deprecated UIScreen.main (#185)
    @State private var reviewedCount = 0          // controls fade once the user is fluent
    @State private var rootSize: CGSize = .zero   // seeded empty; populated by the ZStack's backgroundPreferenceValue GeometryReader (onAppear / onChange of size) — no deprecated UIScreen.main (#185)
    @State private var folderCenter: CGPoint = .zero   // live on-screen centre of the Save dock (folder bump anchor)
    @State private var trashCenter: CGPoint = .zero    // live on-screen centre of the Discard dock (trash bump anchor)
    @State private var skipCenter: CGPoint = .zero     // live on-screen centre of the Skip glyph (CHANGE 2 absorb target)
    @State private var undoCenter: CGPoint = .zero     // live on-screen centre of the Undo glyph (FIX 3 grow-out origin)
    // Sorting-table edges (issue #38). The Discard dock's INNER (bottom) edge is the shredder slot the
    // discard rise stops at and the strips clip through; the Save dock's INNER (top) edge is the filing
    // lip the save slides past on its way off the bottom. Resolved from the full-width dock anchors.
    @State private var discardDockBottomY: CGFloat = 0
    @State private var saveDockTopY: CGFloat = 0
    // The lips DEEPEN their cast shadow (armed) the moment the photo goes over the edge — the shred
    // starts (discardArmed) / the glaze starts (saveArmed) — then relax back on reset (issue #38).
    @State private var discardArmed = false
    @State private var saveArmed = false
    // Progressive drag-driven shred/glaze (build-65 feedback, build-68; #38). The triage effect is now bound to the
    // LIVE drag rather than fired on commit. While the finger is dragging up/down the matching overlay is
    // mounted and its `*Engage` (0...1) tracks the drag (`clamp(|dy| / threshold)`), so the shred tears /
    // the fold begins continuously under the finger. On release past threshold the `*Commit` driver
    // animates 0 -> 1 to complete the effect straight along the axis; below threshold `*Engage` animates
    // back to 0 (the effect reverses out) and the overlay unmounts. `*LiveDrag` is the vertical-only
    // finger translation handed to the overlay so it rides the finger 1:1.
    @State private var discardEngage: CGFloat = 0
    @State private var discardCommit: CGFloat = 0
    @State private var saveEngage: CGFloat = 0
    @State private var saveCommit: CGFloat = 0
    @State private var triageLiveDrag: CGSize = .zero   // vertical-only live drag handed to the mounted effect overlay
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

    /// The Exposé carousel band (CHANGE 1): the `UpcomingStrip` is `carouselHeight` tall and sits
    /// `carouselBottomPad` above the safe-area bottom. The bottom Save dock is full-width and flush to
    /// the bottom edge; the carousel scrubber sits above it. Device-tunable.
    static let carouselHeight: CGFloat = 64
    static let carouselBottomPad: CGFloat = 24

    /// Sorting-table COMMIT-completion durations (issue #38, build-65 feedback). The shred/glaze is now
    /// DRAG-PROGRESSIVE: the effect engages live with the finger, and these durations are how long the
    /// COMMIT phase takes to animate the effect the rest of the way to 1 on release past threshold (or
    /// on a dock button tap, where the whole effect animates from rest). They are RICHER than the shared
    /// `ReviewActionTiming.total` (0.2s) used by Skip/Undo because the shred and the glaze are the
    /// signature beats of the model and carry the metaphor — Carl tuned their feel in the prototype.
    /// Device-tunable.
    static let discardDuration: Double = 0.45   // strips finish rising up through the dock + fade
    static let saveDuration: Double = 0.40      // glaze holds full + slide fully off the bottom

    /// The action the current drag would commit to right now (drives the armed pulse).
    private var activeCue: SwipeAction { swipeAction(translation: drag, threshold: threshold) }

    /// True while a triage effect is COMMITTING (release past threshold, or a dock-button tap) — i.e. one
    /// of the `*Commit` drivers is animating 0 -> 1. ONLY then is the live card unmounted (the overlay
    /// finishes the effect on its own). While merely ENGAGED by a live drag (`*Commit == 0`) the card
    /// stays mounted so its scroll-view pan recogniser keeps delivering events — the dead-drag fix (#38).
    private var committing: Bool { discardCommit > 0 || saveCommit > 0 }

    /// True while a triage effect overlay is mounted at all (engaged by a live drag OR committing). While
    /// engaged-only, the live card is kept mounted but HIDDEN (opacity 0) so the overlay alone is visible
    /// over the still-alive scroll view; on commit the card is unmounted entirely (see `committing`).
    private var triageEffectMounted: Bool { shatterImage != nil || saveSettleImage != nil }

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
                    // ROOT-CAUSE FIX (#38, build 66): the live triage DRAG is a UIPanGestureRecognizer that
                    // lives ON the scroll view INSIDE `card(for:)`. Previously this switch unmounted the
                    // card the instant the effect overlay mounted (`shatterImage`/`saveSettleImage` set on
                    // the first `.changed` event of the drag). Unmounting the card tore down the scroll view
                    // and its in-flight pan recogniser, so the drag died after one frame — no further
                    // `.changed`, no `.ended`, the strips/fold never progressed, and nothing committed. The
                    // BUTTONS worked because they call `commit()` directly and animate the overlay's `commit`
                    // driver, needing no live recogniser.
                    //
                    // FIX: keep the card MOUNTED while the overlay is only ENGAGED by the live drag (so the
                    // recogniser keeps delivering events); unmount it only once a COMMIT is actually running
                    // (`*Commit > 0`, i.e. release past threshold or a dock-button tap). During the live drag
                    // the card is hidden via `.opacity(0)` (see `card`), so the overlay is the only thing the
                    // user sees while the scroll view stays alive underneath. `committing` therefore gates the
                    // UNMOUNT; the drag gates only the HIDE.
                    if !committing { card(for: item) }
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
                // The DISCARD effect in the sorting-table model (issue #38), now DRAG-PROGRESSIVE
                // (build-65 feedback): the overlay is mounted the moment a vertical UP drag begins and
                // its strips TEAR + lift live with `discardEngage` (the drag), riding the finger via
                // `triageLiveDrag`. On release past threshold `discardCommit` animates 0 -> 1 to carry the
                // strips up through the dock; below threshold `discardEngage` reverses to 0 and the
                // overlay unmounts. The top lip's cast shadow deepens (`discardArmed`) while engaged.
                DiscardShatter(image: img, displaySize: cardSize,
                               dragOffset: triageLiveDrag,
                               engage: discardEngage,
                               commit: discardCommit,
                               dockBottomY: discardDockBottomY)
                .ignoresSafeArea()
            }
            if let img = saveSettleImage {
                // The SAVE effect in the sorting-table model (issue #38), now DRAG-PROGRESSIVE (build-65
                // feedback) and GLAZED (build-68): the overlay is mounted the moment a vertical DOWN drag
                // begins; a frosted "glaze" sheen sweeps over the whole photo, ramping in live with
                // `saveEngage` (the drag) while the photo rides the finger 1:1 via `triageLiveDrag`. On
                // release past threshold `saveCommit` animates 0 -> 1 to hold the glaze full and slide the
                // photo fully off the bottom of the screen; below threshold `saveEngage` reverses to 0 and
                // the overlay unmounts. No frame, no fold. The bottom lip's cast shadow deepens
                // (`saveArmed`) while engaged.
                SaveSettle(image: img, displaySize: cardSize,
                           dragOffset: triageLiveDrag,
                           engage: saveEngage,
                           commit: saveCommit,
                           dockTopY: saveDockTopY)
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
                let folderRect = folderAnchor.map { proxy[$0] }
                let folder = folderRect?.center ?? .zero
                // The save dock is full-width and pinned to the BOTTOM edge; its INNER (top) edge is the
                // filing lip the save slides past on its way off the bottom (issue #38). Resolve it from
                // the dock's bounds.
                let saveLip = folderRect?.minY ?? 0
                Color.clear
                    .backgroundPreferenceValue(TrashCenterKey.self) { trashAnchor in
                        let trashRect = trashAnchor.map { proxy[$0] }
                        let trash = trashRect?.center ?? .zero
                        // The discard dock is full-width and pinned to the TOP edge; its INNER (bottom)
                        // edge is the shredder slot the photo rises to and the strips clip at (#38).
                        let discardSlot = trashRect?.maxY ?? 0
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
                            .onAppear { trashCenter = trash; discardDockBottomY = discardSlot }
                            .onChange(of: trash) { _, newValue in trashCenter = newValue }
                            .onChange(of: discardSlot) { _, newValue in discardDockBottomY = newValue }
                    }
                    .onAppear { rootSize = size; folderCenter = folder; saveDockTopY = saveLip }
                    .onChange(of: size) { _, newValue in rootSize = newValue }
                    .onChange(of: folder) { _, newValue in folderCenter = newValue }
                    .onChange(of: saveLip) { _, newValue in saveDockTopY = newValue }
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
        // "Who is this?" correction (slice d2). Tapping an obscured face opens this sheet of EXISTING roster
        // members (never an "add new person" entry — the never-mint guarantee, §4.7). Picking a member
        // un-blurs the face here and teaches their profile (quality-gated); "Show anyway" reveals it without
        // identifying (the old toggle). A plain list of names matches the review screen's minimal style.
        .confirmationDialog("Who is this?",
                            isPresented: Binding(get: { whoIsThisFaceId != nil },
                                                 set: { if !$0 { whoIsThisFaceId = nil } }),
                            titleVisibility: .visible) {
            // G10 — roster names are WITHHELD for a face under the identification floor (ruling R4): a
            // face the pipeline refused to score cannot be identified from this menu, and the service
            // refuses independently (`.tooSmallToLearn`, defence in depth). "Show anyway" stays — the
            // editorial reveal is not gated by the floor.
            if !whoIsThisFaceBelowSizeFloor {
                ForEach(queue.rosterMembers(), id: \.id) { member in
                    Button(member.name) { identify(faceId: whoIsThisFaceId, asPersonID: member.id) }
                }
            }
            Button("Show anyway") {
                if let id = whoIsThisFaceId, let item = queue.current,
                   let idx = item.faces.firstIndex(where: { $0.id == id }) {
                    queue.toggleFace(idx)
                }
                whoIsThisFaceId = nil
            }
            Button("Cancel", role: .cancel) { whoIsThisFaceId = nil }
        } message: {
            // This screen's copy is its own (it predates the `StripFaceMenuOffer` seam and words the
            // dialog differently), so the G10 stills rule is MIRRORED here rather than read off the seam:
            // the "Too far away to recognise." line comes first, and the tail matches the narrowed offer
            // (no identify clause when the names above are withheld — a message must never describe an
            // action the menu does not offer).
            Text(whoIsThisFaceBelowSizeFloor
                 ? "Too far away to recognise. Show anyway to keep them in the photo."
                 : "Identify this person to keep them in the photo.")
        }
        // Quiet, honest note when a correction did not fully land (§4.7 / spec §14 — never silently
        // swallowed): too poor to teach, face not confirmed (then it also stayed blurred), or a storage
        // failure (named as exactly that — fail loud, house rule).
        .alert(correctionNote?.title ?? "",
               isPresented: Binding(get: { correctionNote != nil },
                                    set: { if !$0 { correctionNote = nil } })) {
            Button("OK") { correctionNote = nil }
        } message: {
            Text(correctionNote?.message ?? "")
        }
    }

    /// G10 — whether the face the "Who is this?" sheet is open over was refused by the identification
    /// floor (sealed at capture time on the `ReviewFace`). Drives the withheld roster names and the
    /// "Too far away to recognise." message line above.
    private var whoIsThisFaceBelowSizeFloor: Bool {
        guard let id = whoIsThisFaceId, let item = queue.current,
              let face = item.faces.first(where: { $0.id == id }) else { return false }
        return face.belowSizeFloor
    }

    /// Run the "Who is this?" correction for the sheet-selected face + member (slice d2). Un-blurs the face
    /// in this photo for every confirmed-face outcome and teaches the member's profile when the crop clears
    /// the quality gate; when reverse-detection cannot confirm the tapped face (proximity guard, spec §14)
    /// the face stays blurred and the refusal is surfaced honestly. Clears the sheet either way.
    private func identify(faceId: UUID?, asPersonID personID: UUID) {
        defer { whoIsThisFaceId = nil }
        guard let faceId else { return }
        switch queue.identify(faceID: faceId, asPersonID: personID) {
        case .taughtAndUnblurred, .noop:
            break   // un-blurred (and learned, when taught); nothing to surface.
        case .unblurredOnly(let name):
            // Honest about the limit: the face is kept in this photo, but it was too blurry to improve the
            // saved profile. No colour-coding, no emoji — a plain sentence.
            let who = name.isEmpty ? "this person's" : "\(name)'s"
            correctionNote = (title: "Added to this photo",
                              message: "Kept in this photo — too blurry to add to \(who) profile.")
        case .unblurredOnlyTooSmall(let name):
            // G10 — the identification-floor refusal, worded as exactly what it is: too far away, never
            // "too blurry" (a different refusal with a different fix — walk closer, not hold steadier).
            let who = name.isEmpty ? "this person's" : "\(name)'s"
            correctionNote = (title: "Added to this photo",
                              message: "Kept in this photo — too far away to add to \(who) profile.")
        case .notConfirmed(let name):
            // The proximity guard refused (spec §14): we couldn't confirm the face under the finger, so
            // nothing was taught AND it stays blurred ("Show anyway" remains the explicit reveal path).
            // The approved stack item 6 wording — this line is the contract.
            let who = name.isEmpty ? "this person's" : "\(name)'s"
            correctionNote = (title: "Couldn't read that face",
                              message: "Couldn't read that face — nothing was added to \(who) profile.")
        case .storageFailed(let name):
            // A storage failure is a storage failure — never dressed up as "too blurry" (fail loud).
            let who = name.isEmpty ? "this person's" : "\(name)'s"
            correctionNote = (title: "Added to this photo",
                              message: "Kept in this photo — couldn't save it to \(who) profile. Nothing was learned this time.")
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
            // Recognition-unavailable banner (issue #59): when the embedding pipeline was wholly down for
            // this capture, EVERY face fell to fail-closed/hidden — including the user's own enrolled
            // people. That is correct (better to obscure than leak) but it inverts the promise, so we say
            // so plainly here rather than let the user think the app misbehaved. Non-blocking: triage
            // still works, and tap-to-show on any face is still available. Hidden while zoomed, like the
            // trust chip. Shown only for a `.ready` card (a placeholder/failed card has no decided faces).
            if let item = queue.current, item.status == .ready, item.recognitionUnavailable, !zoomed {
                recognitionUnavailableBanner
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        // The top Discard floor band sits flush to the top safe-area edge (44pt, issue #153). The header
        // (close X, counter, trust chip) is offset BELOW it so they never collide — the order is
        // discard band -> header -> photo (issue #38). 8pt gap below the band.
        .padding(.top, EdgeDock.topHeight + 8)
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
                                          // Markers + handles stay live at ANY zoom (issue #70). Editing a
                                          // blur zone WHILE zoomed in is the whole point of inspect mode,
                                          // so the annotation layer must keep hit-testing past fit — turning
                                          // it off (the old `!zoomed`) made every zone/handle/delete tap
                                          // fall through to the scroll view's single-tap -> "add new blur".
                                          // A manual ellipse can't swallow a pan because the pan/pinch
                                          // ownership is handled the right way in the coordinator's
                                          // `shouldReceive`: the triage pan is rejected ONLY on a handle
                                          // (not the ellipse body), and the native pinch is always
                                          // simultaneous — so keeping the layer live costs no pan/zoom feel.
                                          markersInteractive: true,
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
                                          onWhoIsThis: { id in
                                              // Tapped an OBSCURED face -> offer "Who is this?" (slice d2).
                                              // Open the roster picker for this face. Only if there ARE roster
                                              // members to offer; with an empty roster, fall back to the plain
                                              // reveal so a tap is never a dead end.
                                              if queue.rosterMembers().isEmpty {
                                                  if let idx = item.faces.firstIndex(where: { $0.id == id }) {
                                                      queue.toggleFace(idx)
                                                  }
                                              } else {
                                                  whoIsThisFaceId = id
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
                                              // Progressive drag-driven shred/glaze (build-65 feedback,
                                              // build-68; #38): mount the matching effect overlay and bind
                                              // its engagement to the LIVE drag so the strips tear / the
                                              // glaze sweeps on continuously under the finger — not on commit.
                                              triageChanged(translation)
                                          },
                                          onTriageEnded: { translation in
                                              triageEnded(translation)
                                          },
                                          onTriageCancelled: {
                                              triageCancelled()
                                          },
                                          onBrowseChanged: { dx in
                                              browsePan(dx, cardWidth: display.width)
                                          },
                                          onBrowseEnded: { dx in
                                              browseRelease(dx, cardWidth: display.width)
                                          })
                            .frame(width: display.width, height: display.height)
                    }
                    // Sorting-table model (issue #38): the photo is a rigid sheet that slides with the
                    // finger (pure translation, applied below) — it must NOT resize or pixelate from a
                    // transform during the drag. The destructive/keep verbs are deferred to commit-driven
                    // overlays: the up-drag shreds (DiscardShatter) and the down-drag glazes — a frosted
                    // sheen sweeps over the whole photo (SaveSettle, build-68; no frame, no fold) before it
                    // slides off the bottom. The glaze ramps in with the drag, never at rest.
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
            // The TRIAGE transforms wrap the whole group. Sorting-table model (issue #38): the live
            // triage drag is a PURE RIGID TRANSLATION — the photo is a sheet of paper sliding on the
            // table. NO scale, NO fold, NO pixelation while dragging, in EITHER direction; the shred
            // (up) and the glaze + slide-off (down) play on their own overlays. The drag is
            // also locked to pure VERTICAL (`drag.width` dropped) so up tracks straight up and down
            // tracks straight down; horizontal PAGING is a separate axis-locked gesture on `browseDrag`.
            // The exit/entry scale + offset + fade below are still used by the SKIP absorb and the UNDO
            // grow-in (which are not part of the sorting-table verbs and keep their existing feel).
            .offset(x: exitOffset.width + entryOffset.width + browseDrag,
                    y: drag.height + exitOffset.height + entryOffset.height)
            .scaleEffect(exitScale)
            .scaleEffect(entryScale, anchor: .center)
            // While a triage effect overlay is mounted by a LIVE DRAG (engaged, not yet committing), the
            // card stays in the tree — so its scroll-view pan recogniser keeps firing (dead-drag fix, #38)
            // — but is hidden so only the overlay (the tearing strips / drawing-on frame) shows. On commit
            // the card is unmounted entirely by the body switch, so this is moot then.
            .opacity(triageEffectMounted ? 0 : exitOpacity)
            .onAppear {
                cardSize = display
                refreshObscuredCache(for: item)
            }
            .onChange(of: display) { _, newValue in cardSize = newValue }
            .onChange(of: item.blurRects) { _, _ in refreshObscuredCache(for: item) }
            // A new front item (commit completion OR scrubber jump): rebuild the obscured cache, RESET
            // THE SCROLL TO FIT (resetToken bump), and clear any leftover triage transform so a
            // mid-animation drag/exit can't bleed onto the next card.
            //
            // CRITICAL (FIX 3): `queue.undo()` ALSO changes `item.id`. It MUST NOT clobber the undo's
            // entry transform — so while an undo entry is in flight we reset everything EXCEPT the entry
            // transform; the undo branch animates entryOffset/entryScale to identity itself.
            .onChange(of: item.id) { _, _ in
                refreshObscuredCache(for: item)
                resetToken += 1   // tell the scroll view to return to fit for the new card (build 42)
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) {
                    drag = .zero; browseDrag = 0
                    exitOffset = .zero; exitScale = 1; exitOpacity = 1
                    if !undoInFlight { entryOffset = .zero; entryScale = 1 }
                    selectedManualFaceId = nil
                }
            }
        }
    }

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

    private func trustChip(_ item: ReviewItem) -> some View {
        Text("\(item.keptYoursCount) members kept · \(item.hiddenCount) blurred")
            .font(.caption.bold()).foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.black.opacity(0.5), in: Capsule())
    }

    /// Recognition-unavailable banner (issue #59). Same chip idiom as `trustChip` (capsule, dark
    /// backing, white text) so it reads as part of the header rather than an alert, but with an icon and
    /// a plain-English line because it is a state the user MUST be able to tell apart from a stray blur.
    /// Mono white-on-dark — meaning is carried by the icon + words, not colour (no colour-coding rule).
    private var recognitionUnavailableBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text("Recognition unavailable — everyone obscured")
        }
        .font(.caption.bold()).foregroundStyle(.white)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.black.opacity(0.5), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Recognition unavailable. Everyone has been obscured.")
    }

    // MARK: edge docks (the sorting-table boundaries, issue #38; overhead tabletop, issue #153)
    // The review screen is an OVERHEAD TABLETOP: the photo is the table surface, and the TOP and BOTTOM
    // bands are the floor seen below it. The TOP edge is the Discard shredder, the BOTTOM edge is the
    // Save filing cabinet, and left/right browse. Two FULL-WIDTH, SYMMETRIC 44pt floor bands sit flush to
    // the top and bottom screen edges — OPAQUE light "foam" tone, dark labels, a HARD edge line facing
    // the photo, and a flat drop shadow cast at that line (the table edge). They are the boundaries of
    // the table, so they stay present (not floating cues that fade) — the layout teaches the gesture map:
    // Discard at the top = swipe up; Save at the bottom = swipe down. The fall animations are clipped to
    // the tabletop and vanish exactly at the edge line, north (shred) or south (frost), never off-screen.
    //              [ ===== Discard (top floor band) ===== ]
    //    photo (left=skip, right=undo via horizontal browse)
    //              [ ====== Save (bottom floor band) ===== ]

    // The hidden Skip control's tint. The visible docks carry NO accent (dark label on the light band,
    // issue #153 / #135); this control is rendered at opacity 0 and is non-interactive, so its tint is
    // never seen — kept as the dark label ink so no coral feeds any dock chrome (no-coral rule).
    private let controlAccent: Color = DockShading.labelInk

    /// The edge docks + the hidden Skip/Undo anchors. `readyForFullTriage` is false for a
    /// `.processing`/`.failed` card (issue #40): Save is withheld (you cannot file a photo that isn't
    /// safe yet), leaving only the Discard dock so the card can always be cleared. The Skip/Undo anchors
    /// stay mounted (hidden) so any in-flight absorb/grow-in animation still resolves to a real target.
    private func directionalControls(readyForFullTriage: Bool) -> some View {
        ZStack {
            // TOP dock — Discard (the shredder). Full-width, flush to the top edge, armed (deeper cast
            // shadow) while the photo shreds over it. The TrashCenterKey anchor rides the WHOLE bar, so
            // ReviewView resolves both its centre (the bump) and its inner edge (the shred slot). ALWAYS
            // shown — a card can always be discarded, ready or not.
            VStack(spacing: 0) {
                EdgeDock(edge: .top, symbol: "trash", label: "Discard",
                         armed: discardArmed, height: EdgeDock.topHeight) { commit(.discard) }
                    .scaleEffect(trashBump ? 1.04 : 1, anchor: .top)
                    .animation(.spring(response: 0.25, dampingFraction: 0.5), value: trashBump)
                    .anchorPreference(key: TrashCenterKey.self, value: .bounds) { $0 }
                Spacer(minLength: 0)
            }
            // BOTTOM dock — Save (the filing cabinet). Full-width, flush to the bottom edge, armed while
            // the photo folds over it. The FolderCenterKey anchor rides the whole bar (centre = the
            // bump; inner edge = the filing lip). WITHHELD for a non-ready card (#40).
            if readyForFullTriage {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    EdgeDock(edge: .bottom, symbol: "folder", label: "Save",
                             armed: saveArmed, height: EdgeDock.bottomHeight) { commit(.save) }
                        .scaleEffect(folderBump ? 1.04 : 1, anchor: .bottom)
                        .animation(.spring(response: 0.25, dampingFraction: 0.5), value: folderBump)
                        .anchorPreference(key: FolderCenterKey.self, value: .bounds) { $0 }
                }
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
        // The BOTTOM dock is flush to the physical bottom edge (ignore the bottom safe area). The TOP
        // dock sits flush to the TOP safe-area edge — just below the status bar / Dynamic Island, like
        // the prototype's `top:22px` — so its label is never under the notch; the header is offset below
        // it. Mirrors the prototype: status bar -> discard dock -> header -> photo -> save dock.
        .ignoresSafeArea(edges: .bottom)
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
        // No coral anywhere (issue #135): the failed-card wash is a faint white over the dark backdrop,
        // not coral. The loud "couldn't make this safe" treatment carries on the bold glyph + copy.
        .background(Color.white.opacity(0.18))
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

    // MARK: progressive drag-driven shred/glaze (build-65 feedback, build-68; #38)
    // The triage effect is bound to the LIVE drag, not fired on commit. A vertical UP drag mounts the
    // DiscardShatter overlay and tears its strips with `discardEngage`; a vertical DOWN drag mounts the
    // SaveSettle overlay and sweeps the frosted glaze on with `saveEngage`. The overlay rides the
    // finger via `triageLiveDrag`. On release past threshold the matching `*Commit` driver animates to 1
    // and the queue mutates; below threshold the engage reverses to 0 and the overlay unmounts. The live
    // card is hidden whenever an effect overlay is mounted (the body switch gates on
    // `shatterImage`/`saveSettleImage`), so the overlay IS the photo during the gesture.

    /// Live drag: mount the matching effect overlay (if not already) and bind its engagement to the
    /// drag. The drag is locked VERTICAL ONLY here — the horizontal component is dropped so a discard
    /// flies straight up and a save straight down (fix #1). Engagement is `clamp(|dy| / threshold)`.
    private func triageChanged(_ translation: CGSize) {
        let dy = translation.height
        // Vertical-only: ignore any horizontal component on a triage drag.
        let vertical = CGSize(width: 0, height: dy)
        let progress = min(1, abs(dy) / threshold)
        // The shred/fold engagement tracks the finger with NO implicit animation (it IS the finger),
        // so set it inside a disabled transaction. The lip-deepen (`*Armed`) is set OUTSIDE so the
        // EdgeDock's own `.animation(value: armed)` can ease it.
        var snap = Transaction(); snap.disablesAnimations = true
        withTransaction(snap) {
            triageLiveDrag = vertical
            drag = vertical   // keep `drag` (the armed-cue source) in step, vertical-only
            if dy < 0 {
                // Dragging UP -> discard. Mount the shred overlay; tear the strips with the drag.
                if shatterImage == nil, let item = queue.current, let img = obscuredCache ?? queue.obscured(item) {
                    shatterImage = img
                    saveSettleImage = nil; saveEngage = 0; saveCommit = 0
                }
                discardEngage = progress
                discardCommit = 0
            } else if dy > 0 {
                // Dragging DOWN -> save. Mount the glaze overlay; sweep the frosted glaze on.
                if saveSettleImage == nil, let item = queue.current, let img = obscuredCache ?? queue.obscured(item) {
                    saveSettleImage = img
                    shatterImage = nil; discardEngage = 0; discardCommit = 0
                }
                saveEngage = progress
                saveCommit = 0
            }
        }
        // Lip deepens as the tear/fold gets serious (animated by EdgeDock's own value-scoped animation).
        discardArmed = (dy < 0 && progress > 0.5)
        saveArmed = (dy > 0 && progress > 0.5)
    }

    /// Finger up on a vertical triage drag. Past threshold -> commit (animate the matching `*Commit`
    /// 0 -> 1 straight along the axis and mutate the queue when it lands); below threshold -> snap the
    /// effect back out (`*Engage` -> 0) and unmount the overlay, restoring the live card.
    private func triageEnded(_ translation: CGSize) {
        let action = swipeAction(translation: translation, threshold: threshold)
        switch action {
        case .discard:
            commitGeneration += 1
            let generation = commitGeneration
            fireCommit(.warning)
            runDiscardCommit(generation: generation)
        case .save:
            commitGeneration += 1
            let generation = commitGeneration
            fireCommit(.impact(flexibility: .rigid))
            saveGeneration = generation
            runSaveCommit(generation: generation)
        default:
            // Below threshold (or no clear vertical action): reverse the effect out and snap back.
            triageCancelled()
        }
    }

    /// A triage drag was cancelled or released below threshold: reverse whichever effect is engaged back
    /// to 0, then unmount the overlay so the live card returns. Pure spring-out — no queue mutation.
    private func triageCancelled() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            discardEngage = 0; saveEngage = 0
            triageLiveDrag = .zero; drag = .zero; browseDrag = 0
            discardArmed = false; saveArmed = false
        } completion: {
            // Only unmount if nothing has re-committed in the meantime.
            if discardCommit == 0 { shatterImage = nil }
            if saveCommit == 0 { saveSettleImage = nil }
        }
    }

    /// Drive the DISCARD commit: animate engage + commit to 1 (the strips finish rising straight up
    /// through the dock and fade), arm the lip, then mutate the queue when the shred lands. Used by both
    /// the swipe release past threshold and the dock button tap.
    private func runDiscardCommit(generation: Int) {
        discardArmed = true
        withAnimation(.easeIn(duration: ReviewView.discardDuration)) {
            discardEngage = 1
            discardCommit = 1
        } completion: {
            finishDiscard(generation: generation)
        }
    }

    /// Drive the SAVE commit: animate engage + commit to 1 (the glaze holds full and the photo slides
    /// fully off the bottom of the screen), arm the lip, then write the save when the slide lands. Used by
    /// both the swipe release past threshold and the dock button tap.
    private func runSaveCommit(generation: Int) {
        saveArmed = true
        withAnimation(.easeIn(duration: ReviewView.saveDuration)) {
            saveEngage = 1
            saveCommit = 1
        } completion: {
            // Tear down the save overlay, then write the save (mutates the queue / advances the card).
            guard generation == commitGeneration else { return }   // a newer action superseded this (FIX 5)
            saveArmed = false
            var reset = Transaction(); reset.disablesAnimations = true
            withTransaction(reset) {
                saveSettleImage = nil
                saveEngage = 0; saveCommit = 0
                triageLiveDrag = .zero; exitOffset = .zero; drag = .zero
            }
            finishSave(generation: generation)
        }
    }

    /// Land the discard: mutate the queue, tear down the shred overlay, bump the trash dock, toast.
    /// Mirror of `finishSave`. Guarded by the generation stamp so a superseded shred can't double-discard.
    private func finishDiscard(generation: Int) {
        guard generation == commitGeneration else { return }   // a newer action superseded this (FIX 5)
        queue.discard()
        var reset = Transaction(); reset.disablesAnimations = true
        withTransaction(reset) {
            shatterImage = nil
            discardEngage = 0; discardCommit = 0
            discardArmed = false                  // lip relaxes back
            triageLiveDrag = .zero; drag = .zero
            entryOffset = .zero; entryScale = 1   // ensure the next card is un-offset/un-scaled (FIX 3)
        }
        reviewedCount += 1
        // Trash dock bumps as the strips land in it.
        trashBump = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { trashBump = false }
        showToast("Trashed — Undo")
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
            if seedOffset != .zero { withAnimation(.spring()) { drag = .zero } }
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
            // BUTTON-tap save (build-65 feedback, #38). The swipe path commits through `triageEnded`; the
            // dock button routes here. Mount the SaveSettle overlay from rest (zero live drag), then
            // animate BOTH the engage (glaze sweep-on) and the commit (glaze held full + slide fully off
            // the bottom) 0 -> 1 straight DOWN, and write the save when the slide lands. The live card is
            // hidden while it plays.
            if let item = queue.current, let img = obscuredCache ?? queue.obscured(item) {
                saveGeneration = generation
                var snap = Transaction(); snap.disablesAnimations = true
                withTransaction(snap) {
                    triageLiveDrag = .zero; drag = .zero
                    saveEngage = 0; saveCommit = 0
                    saveSettleImage = img
                }
                runSaveCommit(generation: generation)
            } else {
                // Fail-safe if rendering failed: save straight away with no beat.
                finishSave(generation: generation)
            }
        case .discard:
            fireCommit(.warning)
            // BUTTON-tap discard (build-65 feedback, #38). The swipe path commits through `triageEnded`;
            // the dock button routes here. Mount the DiscardShatter overlay from rest (zero live drag),
            // then animate BOTH the engage (strip tear) and the commit (rise up through the dock) 0 -> 1
            // straight UP, and mutate the queue when the shred lands. The live card is hidden while it
            // plays.
            if let item = queue.current, let img = queue.obscured(item) {
                var snap = Transaction(); snap.disablesAnimations = true
                withTransaction(snap) {
                    triageLiveDrag = .zero; drag = .zero
                    discardEngage = 0; discardCommit = 0
                    shatterImage = img
                }
                runDiscardCommit(generation: generation)
            } else {
                // Fail-safe if rendering failed. Reset drag so the next card doesn't inherit an offset.
                queue.discard(); reviewedCount += 1
                var reset = Transaction(); reset.disablesAnimations = true
                withTransaction(reset) { drag = .zero }
            }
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
                withTransaction(reset) { exitOffset = .zero; exitScale = 1; exitOpacity = 1; entryOffset = .zero; entryScale = 1; drag = .zero; triageExitImage = nil }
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
                        entryOffset = .zero; entryScale = 1   // grow to full scale + centre
                    } completion: {
                        undoInFlight = false
                        triageExitImage = nil   // restore the scroll view now the grow-in has settled
                    }
                }
                undoBump = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { undoBump = false }
            }
        case .none:
            withAnimation(.spring()) { drag = .zero }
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
                exitOffset = .zero; exitOpacity = 1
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
