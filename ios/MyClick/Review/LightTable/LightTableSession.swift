import SwiftUI
import Combine
import CoreImage
import AVFoundation
import CoreMedia

/// A91 — whether this process is a test host. The nil-`requestReRender` guards below trap the developer
/// (`assertionFailure`) on a binding that production must never lack — but under XCTest a nil binding is the
/// NORMAL headless shape, and the trap would crash the suite instead of letting it assert on the refusal.
/// Same gate `CameraSession.shouldTrapOnInputFailure` uses, for the same reason.
private let isRunningUnderXCTest = NSClassFromString("XCTestCase") != nil

/// The Light Table's model: a persistent, pocket-backed session. No camera, no
/// view chrome. Power on/off is view presentation; this owns the frames + decisions.
@MainActor
final class LightTableSession: ObservableObject {
    @Published private(set) var frames: [LightTableFrame] = []
    /// The inspected/centred negative's index in the strip. Moving it slides the HYDRATION WINDOW
    /// (wave-lazy-render): on every change the session hydrates frames entering `currentIndex ±
    /// hydrationWindowRadius` (loads their full render from the pocket, async) and dehydrates those leaving it
    /// (drops the in-memory full render — the disk pocket still holds it). So in-memory full renders are O(window)
    /// ≈ 11, regardless of whether the table holds 28 or 800 photos.
    @Published var currentIndex: Int = 0 {
        didSet { if currentIndex != oldValue { reconcileHydrationWindow() } }
    }

    /// How many frames either side of `currentIndex` keep a HYDRATED full render in memory (wave-lazy-render).
    /// The inspected frame plus this many either side = up to `2·radius + 1` full renders held at once (≈ 11 at
    /// radius 5). Pre-hydrating ±radius means scrolling WITHIN the window is instant (no disk stall); memory stays
    /// bounded because frames beyond it are dehydrated. A named constant so the memory/latency trade is tunable.
    static let hydrationWindowRadius = 5

    /// The set of in-flight async hydration loads, keyed by frame id, so a frame that leaves the window before
    /// its load finishes can be skipped on completion (and a re-entry doesn't double-load).
    private var hydrating: Set<UUID> = []

    /// Whether the Light Table SURFACE is on screen (wave-lazy-render). Hydration only runs while it is — so a
    /// rapid CAPTURE burst, with the user on the viewfinder (surface inactive), hydrates NOTHING: captured frames
    /// land thumbnail-only and burst memory stays flat. The view sets this true when it warms up and false when it
    /// powers down; powering down dehydrates every frame (drops all in-memory full renders). Default false so a
    /// freshly-constructed session (the camera's, alive for the whole app lifetime) holds no full renders until
    /// the table is actually opened.
    private var surfaceActive = false

    /// Mark the Light Table surface active / inactive (wave-lazy-render). Activating hydrates the window around
    /// the current index; deactivating dehydrates EVERY frame so closing the table releases all full renders back
    /// to O(0). Called by `LightTableView` on warm-up / power-down (and on disappear, belt-and-braces).
    func setSurfaceActive(_ active: Bool) {
        guard active != surfaceActive else { return }
        surfaceActive = active
        if active {
            reconcileHydrationWindow()
        } else {
            dehydrateAll()
            // Removal is a MODE, not a persisted toggle: reset it on close so reopening never starts in removal
            // mode (mirroring the manual-obscure placement-mode reset). The erased strangers themselves persist
            // (per-face `isRemoved`); only the tool mode resets.
            removeMode = false
            removeBrushMode = false
            // Tear down any pending confirm too, so reopening the table never starts mid-confirm.
            stripPendingRemoval = nil
            // The DoF brush is a live REFINE tool mode, not a persisted toggle: reset it on close so
            // reopening never starts mid-brush (mirroring `removeMode`). The corrected pixels persisted in
            // each frame's render remain — only the tool mode + its transient notice reset.
            dofBrushMode = false
            dofBrushRejectionNotice = nil
            // C49 — the refusal notice is transient by definition, and powering the table down
            // removes BOTH render sites. Drop it and hand ownership back to the table, so a
            // re-open can never start holding a stale refusal or pointing at a loupe that is no
            // longer up, and no clear-task dangles. (This is not a behaviour change: the old
            // view-owned `.task` already nilled the string on unmount.)
            dismissNotice()
            noticeSurface = .table
            pendingFocusRefineIDs.removeAll()
            focusRefineBaseline.removeAll()
            focusRefinePending = false
            pendingRemoveBrushMask = nil
            removeBrushPending = false
            // AH11 — Blur (manual obscure) and Face Markers now PERSIST across table-close AND app-kill, so we
            // no longer reset Blur to OFF on close: the user's last toggle state is remembered (seeded in init,
            // written on every change). Carl: "if I kill the app it must remember my settings."
        }
    }

    // MARK: - The refusal notice (C49 — the session owns the message AND its clock)

    /// THE LIVE REFUSAL. Carries its own owner and raise-instant so a message can never exist
    /// without a surface to draw it on. Read by exactly two banners; written only through
    /// `raiseNotice` / `dismissNotice`.
    @Published private(set) var notice: LightTableNotice?

    /// WHICH SURFACE IS PRESENTING. Set by `LightTableView.openInspect` / `closeInspect` — the
    /// only two writers of `inspecting` — and NOT by the loupe view's own lifecycle hooks: the
    /// loupe is `.id`-reminted on every page, so `onAppear`/`onDisappear` would toggle this
    /// spuriously mid-page. `@Published` because both banners gate on it; it changes only when
    /// the loupe opens or closes, moments at which both bodies re-render anyway.
    @Published private(set) var noticeSurface: LightTableNoticeSurface = .table

    /// Monotonic token. Every raise/dismiss bumps it; a sleeping clear compares before acting,
    /// so a stale completion is inert. This is what fixes "an identical string raised twice
    /// inherits the first countdown" — re-raising the same text bumps the generation, so the
    /// first clear can never take the second raise down.
    private var noticeGeneration: UInt64 = 0
    private var noticeTask: Task<Void, Never>?
    private let noticeClock = ContinuousClock()

    /// A user-facing message for the most recent failed or REFUSED action; nil when there's
    /// nothing to surface. FAÇADE over `notice` (C49) — kept under this name so all ~67 raise
    /// sites read exactly as they did, and so no refusal site can raise a message WITHOUT
    /// arming a dwell. It is no longer `@Published` itself, and that is safe: `notice` is, every
    /// reader observes the session, so `objectWillChange` still fires and
    /// `.animation(…, value: session.lastError)` still sees the change. Verified repo-wide at
    /// the time of writing: no `$lastError` binding, no `onChange(of: session.lastError)`, and
    /// nothing in production BRANCHES on it — all four reads are display reads.
    ///
    /// The DWELL is the session's: 4s raised on the table, 6s raised in the loupe. The banners
    /// only draw and (where they are tappable) dismiss.
    var lastError: String? {
        get { notice?.text }
        set {
            if let newValue { raiseNotice(newValue) } else { dismissNotice() }
        }
    }

    /// Raise a refusal on the surface that is currently presenting, and arm its dwell.
    func raiseNotice(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { dismissNotice(); return }
        notice = LightTableNotice(text: trimmed, surface: noticeSurface, raisedAt: noticeClock.now)
        scheduleNoticeClear(after: LightTableNoticeDwell.dwell(for: noticeSurface))
    }

    /// Clear the notice AND cancel its pending auto-clear. Cancelling is the point: the old
    /// tap-to-dismiss only nilled the string, leaving a live task that would later clear a
    /// message it was never armed for.
    func dismissNotice() {
        noticeGeneration &+= 1
        noticeTask?.cancel()
        noticeTask = nil
        notice = nil
    }

    /// Re-point the OWNER without touching the clock. Opening or closing the loupe changes
    /// which banner draws a live message; it does NOT restart or shorten its life. (Re-arming
    /// against the new surface was considered and rejected: it deleted a 6s loupe refusal on
    /// the spot if the loupe closed past 4s, and flashed a table refusal for 0.1s if the loupe
    /// opened at 3.9s.)
    func setNoticeSurface(_ surface: LightTableNoticeSurface) {
        noticeSurface = surface
    }

    /// ONE cancel-and-replace timer, main-actor by construction (`LightTableSession` is
    /// `@MainActor`, so this Task is a same-actor enqueue — no hop, no off-main `@Published`
    /// mutation). `do/catch { return }` rather than `try?` is deliberate: `try?` was the
    /// cancellation fallthrough that let an UNMOUNT destroy the message.
    private func scheduleNoticeClear(after dwell: Duration) {
        noticeGeneration &+= 1
        let generation = noticeGeneration
        noticeTask?.cancel()
        guard dwell > .zero else { notice = nil; noticeTask = nil; return }
        noticeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: dwell) } catch { return }
            guard !Task.isCancelled else { return }
            guard let self, self.noticeGeneration == generation else { return }
            self.notice = nil
            self.noticeTask = nil
        }
    }

    /// Test seam — whether an auto-clear is currently armed. Lets the unit tests assert
    /// cancellation structurally instead of racing a 6s wall clock.
    var noticeAutoClearIsArmed: Bool { noticeTask != nil }

    /// Light Table "manual obscure mode" — the floating tool pill's MANUAL OBSCURE toggle. SHARED across the
    /// strip and the loupe (one mode for the whole Light Table, NOT one per surface), which is why it lives
    /// on the session both surfaces already hold rather than as view `@State` (the loupe is `.id`-reminted on
    /// every page/open). While ON, an empty-image touch PLACES a manual obscure mask; while OFF it just
    /// browses / pans / zooms. The mode GATE is the fix for the existing bug where a manual mask drops
    /// accidentally while browsing zoomed (placement used to have no mode and competed with pan). Read LIVE by
    /// the pill toggle (never cached). Persisted (AH11): seeded from the stored toggle at init and written on
    /// every change, so it survives table-close and app-kill; it is deliberately NOT reset on surface deactivate.
    ///
    /// It stays MEDIA-BLIND on purpose, like `editToolArmed`: whether a mask may actually be placed is the
    /// separate, per-photo question `StillOnlyEditAvailability` answers (stills only, founder decision
    /// 2026-07-27), asked at every placement / edit seam. This flag is one persisted global; the photo under it
    /// changes with every scroll, so a mode that tried to also mean "and this photo accepts a mask" would be
    /// wrong the moment the strip moved.
    @Published var manualObscureMode: Bool = false {
        didSet { AppSettings.storeManualObscureMode(manualObscureMode, defaults: settingsDefaults) }   // AH11
    }

    /// Light Table "markers visible" — the floating tool pill's MARKERS toggle. SHARED across strip + loupe.
    /// Shows the obscuring FOOTPRINT (the marker stroke around where a face was caught) only; it NEVER reveals
    /// the face underneath (fail-closed, and distinct from the per-face "Show anyway" reveal). It gates the
    /// stroke's visibility, never a face's `isHidden`, so hiding markers can't un-obscure anyone. Read LIVE by
    /// the pill toggle. Defaults ON (the footprint is informative and privacy-safe).
    @Published var showMarkers: Bool = true {
        didSet { AppSettings.storeShowMarkers(showMarkers, defaults: settingsDefaults) }   // AH11
    }

    /// Light Table provenance pill visibility. This is shared by filmstrip and loupe and persists across
    /// relaunches, but remains presentation-only: it never changes a render, face state, or develop output.
    @Published var showProvenance: Bool = false {
        didSet { AppSettings.storeShowProvenance(showProvenance, defaults: settingsDefaults) }
    }

    /// THE SOUND PREFERENCE, AS THE LIGHT TABLE REACHES IT (AN4 Part 2 decision 5/6, widened by A79). ONE flag —
    /// the loupe's video transport and the loupe's Live key-photo scrub read and write it, the film strip's
    /// player follows it, so reviewing a batch does not mean unmuting every clip. The strip had a control of
    /// its own until C5 took the band's transport row off the filmstrip; it now only ever READS this.
    ///
    /// IT IS NO LONGER THE LIGHT TABLE'S OWN STATE. The storage moved to `PlaybackSoundPreference.shared`, which
    /// the Stream reads too — one rule about sound on every surface, which is the whole of A79. This property is
    /// the Light Table's DOOR onto it, kept at exactly its old name and shape so every call site here is
    /// unchanged and there is still only one flag to reason about. `soundPreferenceForwarder` republishes the
    /// preference's changes as the session's own, so an `@ObservedObject session` view still redraws its glyph.
    ///
    /// WHY IT CANNOT LIVE HERE ANY MORE. The three Light Table players are separate `@StateObject` instances of
    /// `EmbeddedRenderMovieController` (`LightTableView.stripVideoSurface`,
    /// `LightTableInspectEditor.videoSurface`, `LightTableInspectEditor.liveScrubSurface`), so the flag was
    /// always going to outlive any one view — but this session is ALSO optional (`ViewfinderModel.lightTable` is
    /// nil when the pocket store cannot open) and carries a store, an obscurer and a renderer that a Stream video
    /// surface has no business reaching through. See `PlaybackSoundPreference` for the lifetime and the
    /// deliberate refusal to persist.
    var playbackSoundOn: Bool {
        get { soundPreference.soundOn }
        set { soundPreference.soundOn = newValue }
    }

    /// The shared preference `playbackSoundOn` opens onto. Injectable so a test can pin the forwarding without
    /// reaching for (or leaking into) the app-wide instance.
    private let soundPreference: PlaybackSoundPreference
    /// Bridges the shared preference's change notifications up to the session's own, exactly as
    /// `removalFlowForwarder` does for the nested removal flow — without it a sound toggle would move the flag
    /// and leave every `@ObservedObject session` glyph drawing the previous answer.
    private var soundPreferenceForwarder: AnyCancellable?


    /// PER-PHOTO obscure style (spec section 5 layer 4 — the Light Table override). Seeded from each
    /// frame's persisted sidecar token on `load()`, written by the style rack via `setStyleOverride`.
    /// A photo listed here is PINNED to that style (its render was produced in it); a photo absent
    /// here renders in the stored app default. Pre-develop only by construction: develop removes the
    /// frame from the table, and the persisted render IS what develops — nothing re-renders after.
    @Published private(set) var styleOverrides: [UUID: ObscureStyle] = [:]

    /// PER-PHOTO depth-of-field OPTION (Obscure Styles spec section 4.1 — an OPTION, never a
    /// style: a deliberate per-photo act, never a default, never cascaded, spec section 2).
    /// Seeded from each frame's persisted sidecar flag on `load()`, flipped by the pill's DoF
    /// toggle via `setDepthOfField`. A photo in this set has its persisted render produced by the
    /// DoF renderer. Pre-develop only by construction: develop removes the frame from the table,
    /// and the persisted render IS what develops — develop locks it.
    @Published private(set) var dofPhotos: Set<UUID> = []

    /// DEPTH-OF-FIELD "auto-first-then-brush" REFINE (Obscure Styles design spec section 4.1). Auto runs
    /// first: turning DoF on keeps every recognised person sharp with no user action. This tool mode then
    /// lets the user CORRECT who stays sharp by brushing — the fix for auto mis-judging the sharp plane (a
    /// background painting and a recognised person's own hand both stayed crisp on a real photo). A SHARED
    /// tool mode like `removeMode`/`manualObscureMode`; while ON, the inspected photo shows the brush
    /// overlay seeded with the auto-kept set, and a stroke marks a person keep-sharp. Reset to OFF on
    /// surface deactivate. Reads LIVE by the pill toggle. Per-photo, never cascaded, never a default.
    @Published var dofBrushMode: Bool = false

    /// The per-photo brush selection once the user has ENGAGED brushing (nil/absent = pure auto: every
    /// recognised person kept). When present, the DoF render keeps ONLY the recognised people the brush
    /// resolves and MELTS every unbrushed one (fail-closed default-melt). Strangers are never keepable, so
    /// they can never appear here. Session state (a live pre-develop correction); the corrected pixels are
    /// what the persisted render bakes, so the correction survives in the developed frame.
    @Published private(set) var dofBrush: [UUID: PersonBrushMask] = [:]

    /// A gentle, non-alarming notice when a brush stroke crossed a STRANGER (a face not in your Click):
    /// the stroke is refused and the region stays obscured. The view surfaces it briefly and clears it.
    /// Never names or remembers the stranger — no biometric is created (POPIA s.11 / GDPR).
    @Published var dofBrushRejectionNotice: String?

    /// Photo currently targeted by Focus / Remove L2 chrome (X25 / X27).
    var chromeTargetPhotoID: UUID?

    /// X25 — photos with Refine preview strokes not yet committed via Apply refinements.
    private var pendingFocusRefineIDs: Set<UUID> = []
    /// Baseline brush before Refine preview began (restored on discard).
    private var focusRefineBaseline: [UUID: PersonBrushMask?] = [:]
    /// SwiftUI invalidation for pending Focus refinements.
    @Published private(set) var focusRefinePending: Bool = false

    /// X27 — pending erase-brush preview (not yet Apply brush).
    private var pendingRemoveBrushMask: PersonBrushMask?
    @Published private(set) var removeBrushPending: Bool = false

    /// THE USER-ADJUSTABLE BRUSH SIZE (item 4), as a fraction of the image's longest side. SHARED by BOTH the
    /// removal erase brush and the DoF refine brush (one size control for the whole "brush to indicate people"
    /// family), which is why it lives on the session both surfaces hold. Defaults to the finer
    /// `PersonBrushOverlay.defaultRadiusFraction`; the in-brush size control writes it, always CLAMPED into
    /// `[minRadiusFraction, maxRadiusFraction]` so a bad value can never make a hairline or a screen-wide dab.
    @Published var brushRadiusFraction: CGFloat = PersonBrushOverlay.defaultRadiusFraction {
        didSet {
            let clamped = min(max(brushRadiusFraction, PersonBrushOverlay.minRadiusFraction),
                              PersonBrushOverlay.maxRadiusFraction)
            if clamped != brushRadiusFraction { brushRadiusFraction = clamped }
        }
    }

    /// A gentle, non-alarming notice for a removal-brush soft refusal (e.g. empty stroke nudge). Recognised
    /// people are no longer hard-refused here — they go through the named-confirm path (build 1568 F3). The
    /// entanglement gate still refuses at erase time with `lastError`. The view surfaces this briefly and clears it.
    @Published var removalRejectionNotice: String?

    /// Filmstrip-native pending removal (#676 / build 1571). Resolved on the centre plate; confirm + erase +
    /// undo stay ON THE STRIP — the loupe is never auto-opened (Carl: loupe is a dedicated "need more space"
    /// action). Cleared on cancel / confirm / mode reset / surface deactivate.
    enum StripPendingRemoval: Equatable {
        case face(photoID: UUID, faceID: UUID)
        case trace(photoID: UUID, brush: PersonBrushMask)
        var photoID: UUID {
            switch self {
            case .face(let id, _), .trace(let id, _): return id
            }
        }
    }
    @Published var stripPendingRemoval: StripPendingRemoval?

    /// Light Table "removal tool mode" — the floating Action Toolbar's REMOVE toggle (Obscure Styles design
    /// spec section 4.2, Apple Clean-Up style). While ON, removable strangers get a highlight on the inspected
    /// photo and a tap on one erases them (LaMa inpaint); while OFF it just browses. A pill-TOGGLED tool mode,
    /// NOT a per-stranger long-press (the long-press was rejected at the workshop). SHARED across the strip +
    /// loupe like `manualObscureMode`, which is why it lives on the session both surfaces hold. Read LIVE by the
    /// pill toggle. Defaults OFF; reset to OFF whenever the surface deactivates so reopening never starts in
    /// removal mode. Removal is per-photo, never cascaded, never a default (spec section 2).
    @Published var removeMode: Bool = false

    /// The REMOVAL "touch-up brush" ARMED flag (redesign 2026-07-08 — the contextual sub-menu). Removal mode
    /// (`removeMode`) opens a sub-menu under the pill (mirroring the Styles rack); the brush is a MENU BUTTON in
    /// it that the user taps to ARM (and taps again to disarm) — it NEVER auto-arms when the mode turns on
    /// (pan/zoom stays the default until the user explicitly reaches for the brush). Only while ARMED does the
    /// loupe show the "brush to remove" surface and suspend its one-finger pan so the stroke paints. Reset with
    /// the mode (surface deactivate / mode switch). Symmetric to `dofBrushMode` (the DoF refine brush).
    @Published var removeBrushMode: Bool = false

    /// GESTURE PRECEDENCE (item 6): true when a DRAG-based edit tool is armed — the removal erase brush or the
    /// DoF refine brush. While armed, the OUTER Light Table strip's horizontal scroll (and any enclosing scroll)
    /// must NOT claim the drag: the armed edit surface owns it. The strip gates its own pan on `!editToolArmed`
    /// (the loupe container drag is already suspended via the editor's `brushArmed`), so a stroke at the
    /// un-zoomed strip level paints instead of scrolling the film (memory `gotcha_swiftui_drag_starved_by_child
    /// _gestures` — a parent scroll starves a child drag). Manual-obscure is a TAP, not a drag, so it is excluded.
    /// Photo-scoped brush mount (`LoupeBrushGesturePolicy.brushArmed`) also requires `removeMode` for the
    /// removal brush — `removeBrushMode` alone must not freeze the strip scroll without mounting a brush — AND,
    /// since 2026-07-26, that the photo is a STILL (`StillOnlyEditAvailability`). This coarse session flag stays
    /// media-blind on purpose: the modes cannot be armed on a Live Photo or a video in the first place (every
    /// surface gates before calling `toggleRemoveBrushMode`), so a stale `true` here would only ever cost a
    /// frozen strip scroll, never an erase.
    var editToolArmed: Bool { (removeMode && removeBrushMode) || dofBrushMode }

    /// THE REMOVE-PERSON UX FLOW (design spec section 4.2): the small guarded choreography around the erase —
    /// the zoom-gate (tap-while-zoomed-out magnifies) and the brush -> X54 arm-confirm ring (two-tap; the second
    /// tap erases), plus the `isRemoving` spinner flag. Take-back is the photo-level stack Undo (ADR-0035) and
    /// nothing else: the toolbar's Undo chip reads `editUndoDepth`, so the retired centre-confirm card AND the
    /// ~10s quick-undo window with its depleting countdown are DELETED, not merely unwired. SHARED like
    /// `removeMode` so BOTH the loupe editor (which drives the taps + the on-photo overlays) and the host
    /// toolbar observe one truth.
    /// The session forwards its `objectWillChange` (below), so a view observing the session re-renders on any
    /// flow change. Reset whenever the surface deactivates so reopening never starts mid-flow.
    let removalFlow = RemovalFlowController()
    /// Bridges the nested `removalFlow`'s change notifications up to the session's own, so `@ObservedObject
    /// session` views (the loupe editor + the host) refresh when only the flow's state changes.
    private var removalFlowForwarder: AnyCancellable?

    /// Per-photo edit undo stack (ADR-0035 Phase 2). Op-list persists on the pocket sidecar; checkpoints
    /// are runtime-only. Photo-level Undo on the pill reads `editUndoDepth` / `undoEdit`.
    let editHistory = PhotoEditHistoryStore()
    private var editHistoryForwarder: AnyCancellable?

    /// PER-PHOTO removal OPTION set (Obscure Styles spec section 4.2): the photos that carry at least one erased
    /// stranger. DERIVED from the persisted per-face `isRemoved` flags (removal is inherently per-face, so it
    /// rides the faces sidecar — no separate pocket field), seeded on `load()` and reconciled on every
    /// `applyFaceFix`. A deliberate per-photo act; pre-develop only by construction (develop removes the frame
    /// and the persisted render — with the stranger already erased — IS what develops).
    @Published private(set) var removedPhotos: Set<UUID> = []

    private var pendingShred: Set<UUID> = []
    private let store: EncryptedPocketStore
    /// Resolves the signed-in account's email for the provenance stamp's accountability field (ADR-0025) at the
    /// develop leak-boundary. Injected so tests supply a fixed email; production default reads the live GoTrue
    /// session. Returns `nil` when signed out / offline — the photo still develops (the stamp is a marker).
    private let photographerEmail: () async -> String?
    /// Where the AH11 toggle persistence reads/writes — `.standard` in production, an injected throwaway suite
    /// in the toggle tests so their default assertions stay isolated from one another.
    private let settingsDefaults: UserDefaults

    /// The "Who is this?" teach collaborator (item 52, PROTOCOL §4.7) — the SAME `FaceCorrecting` the
    /// in-memory review tray drives, threaded here so the LIVE review surface (`LightTableInspectEditor`)
    /// can identify-and-teach a wrongly-obscured face against the pocket frame's decrypted original, not
    /// only the degraded `ReviewView` fallback. nil disables identify entirely (the inspect editor then
    /// keeps the plain reveal toggle, and `rosterMembers` is empty) — so existing constructions and tests
    /// that don't wire it are unchanged. When present it teaches the named member's profile from a corrected
    /// crop via the d1 core, exactly as `ReviewQueue` does.
    private let correction: (any FaceCorrecting)?
    /// Live snapshot of the roster members (id + name) for the inspect editor's "Who is this?" picker — only
    /// EXISTING people, so the picker can never offer "add a new person" (the never-mint guarantee, §4.7
    /// step 1). Returns [] when no correction collaborator is wired.
    private let rosterMembersProvider: () -> [(id: UUID, name: String)]

    /// The obscurer + reverse-detector used by STRIP single-tap manual placement (Fix 3) — the SAME pair the
    /// loupe's `LightTableInspectEditor` and the review tray use, so a strip-placed mask is byte-identical to one
    /// placed in the loupe (and so the loupe, on a later open, just edits the same persisted region). Injectable
    /// for tests; the production defaults are the real Segmentation obscurer + the real tiered face capture.
    private let obscurer: any ImageObscuring
    /// The depth-of-field renderer the router below uses for photos whose option is ON — the SAME
    /// seam pattern as `obscurer`, injectable for tests; production default is the real renderer.
    private let dofRenderer: any DepthOfFieldRendering
    /// The person-removal engine the router uses to inpaint erased strangers (Obscure Styles spec section 4.2).
    /// SAME injectable-seam pattern; production default is the real remover (LaMa if bundled, else the honest
    /// stub / refusal). Removal only ever ERASES or REFUSES — it can never reveal or under-obscure (fail-closed).
    private let remover: any PersonRemoving
    /// The person-instance segmenter the brush-to-trace removal uses (person-removal v2, spec section 4.2): it
    /// scopes segmentation to a brushed ROI to trace an UNDETECTED person, and builds the recognised-body union
    /// the entanglement gate protects. SAME injectable-seam pattern; production default is the real Vision masker.
    private let instanceMasker: any PersonInstanceMasking
    private let removalTracer: RemovalBrushTracer
    private let manualCapture: ManualFaceCapture

    init(store: EncryptedPocketStore,
         correction: (any FaceCorrecting)? = nil,
         rosterMembers: @escaping () -> [(id: UUID, name: String)] = { [] },
         obscurer: any ImageObscuring = SegmentationObscurer(),
         dofRenderer: any DepthOfFieldRendering = DepthOfFieldRenderer(),
         remover: any PersonRemoving = PersonRemover(),
         instanceMasker: any PersonInstanceMasking = PersonInstanceMasker(),
         manualCapture: ManualFaceCapture = ManualFaceCapture(),
         photographerEmail: @escaping () async -> String? = { await Backend.auth.currentSession()?.user.email },
         defaults: UserDefaults = .standard,
         soundPreference: PlaybackSoundPreference = .shared) {
        self.store = store
        self.soundPreference = soundPreference
        self.photographerEmail = photographerEmail
        self.correction = correction
        self.rosterMembersProvider = rosterMembers
        self.obscurer = obscurer
        self.dofRenderer = dofRenderer
        self.remover = remover
        self.instanceMasker = instanceMasker
        self.removalTracer = RemovalBrushTracer(masker: instanceMasker)
        self.manualCapture = manualCapture
        self.settingsDefaults = defaults
        // AH11 — seed the persisted toggle state so a relaunch restores what the user last left.
        self.manualObscureMode = AppSettings.storedManualObscureMode(defaults: defaults)
        self.showMarkers = AppSettings.storedShowMarkers(defaults: defaults)
        self.showProvenance = AppSettings.storedShowProvenance(defaults: defaults)
        // Forward the removal-flow's change notifications up so `@ObservedObject session` surfaces refresh when
        // the guarded remove choreography (selection / undo window / countdown) changes state.
        self.removalFlowForwarder = removalFlow.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        self.editHistoryForwarder = editHistory.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // A79 — the sound preference is app-wide now, so its changes arrive from OUTSIDE this session (the
        // Stream's one-up can flip it). Forward them, or the Light Table's glyph draws the stale answer.
        self.soundPreferenceForwarder = soundPreference.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    /// Frames the surface should show — excludes those mid-undo-window. This is the WHOLE table (undecided
    /// + kept), the count the home pill on the viewfinder reads; its semantics are load-bearing for tests
    /// and UI and must not change. The darkroom split below derives from it.
    var visibleFrames: [LightTableFrame] { frames.filter { !pendingShred.contains($0.id) } }
    var keeperCount: Int { visibleFrames.filter { $0.isKept }.count }

    /// The frames STILL ON THE TABLE, in CAPTURE ORDER (wave-lt-count). This is exactly `visibleFrames`
    /// (undecided + kept, excluding the mid-undo-window shreds) — `frames` is kept sorted by `displayOrder`
    /// (= capture order) by load / append / splice, so this preserves that order. A frame leaves this set
    /// only when it is shredded (`confirmShred`) or developed (`develop` removes the stamped frames); a keep
    /// leaves it here (it just moves to the drying line). `onTableCount` is the persistent half of the shared
    /// on-table total the viewfinder badge and the Light Table `/ total` both read; `onTableIndex1Based(of:)`
    /// gives a frame's plain capture-order position within it for the `index / total` label.
    var onTableFrames: [LightTableFrame] { visibleFrames }
    var onTableCount: Int { visibleFrames.count }

    /// This frame's 1-based position in capture order among the photos still on the table, or nil if it is
    /// not on the table (shredded / developed / mid-undo). Used for the `index / total` numbering label.
    func onTableIndex1Based(of id: UUID) -> Int? {
        onTableFrames.firstIndex(where: { $0.id == id }).map { $0 + 1 }
    }

    /// The plain `index / total` numbering string the Light Table plate / loupe chip shows (wave-lt-count).
    /// Pure and testable, separate from the SwiftUI view that renders it: `index` is the frame's 1-based
    /// capture-order position on the table, `total` the SHARED on-table count (persistent + still-processing).
    static func onTableLabel(index: Int, total: Int) -> String { "\(index) / \(total)" }

    /// The NEGATIVES strip: undecided frames only (mirroring `visibleFrames`'s pendingShred exclusion), IN
    /// STRIP ORDER. `currentIndex` pages THIS array — a kept print has left the strip, so it can't be the
    /// centred negative. Shrinks on a keep, grows on a take-back; `clampIndex()` keeps the index in range. The
    /// order is `frames`' order, which `load`/`appendPersisted`/`unkeepSplice` keep sorted by `displayOrder`
    /// (issue #153 item 2), so the strip reads the same after a reopen.
    var negativeFrames: [LightTableFrame] {
        frames.filter { $0.state == .undecided && !pendingShred.contains($0.id) }
    }

    /// The negative currently addressed by `currentIndex`. Strip and loupe share this public session seam so a
    /// page change rebinds every per-photo presentation (including provenance) to the same frame.
    /// RESOLVES THROUGH THE PAGED SET, not `negativeFrames` (A53). While renders were appended last the two
    /// agreed for every index a negative could occupy; in capture order they do not, and indexing the negatives
    /// with a paged index would silently return the WRONG PHOTO — the C-series bug this seam was created to end.
    ///
    /// It can now return a still-rendering frame, which is correct: it answers "what is the user on", and the
    /// user can be on one. It is NOT a licence to edit — every per-photo tool resolves through
    /// `StillOnlyEditAvailability`, which answers `.rendering` and refuses.
    var currentNegativeFrame: LightTableFrame? { currentPageableFrame }

    /// THE STRIP PAGING SET: undecided negatives PLUS still-rendering video / Live tiles, **in capture order**.
    ///
    /// A RENDERING CLIP HOLDS ITS PLACE AND FILLS IT WHEN IT DEVELOPS (Carl 2026-08-06). This used to be
    /// `negativeFrames + renderingVideoFrames` — two segments, renders always last — which meant a clip JUMPED
    /// BACKWARDS past every still-rendering neighbour the moment it finished. Carl read that as the app deleting
    /// a clip ("it seems like the short clip got removed from the strip"), and he wrote the app. A parent would
    /// read it as losing their video.
    ///
    /// IT IS ONE FILTER BECAUSE IT ALWAYS COULD HAVE BEEN. Both halves were filters of `frames`, and `frames` is
    /// kept sorted by `displayOrder` at every mutation (`load` / `appendPersisted` / `unkeepSplice`), so a single
    /// filter over it IS capture order. Nothing needs sorting here.
    ///
    /// WHAT THE OLD SPLIT BOUGHT, AND WHY IT IS NOT NEEDED. Appending renders last kept the leading entries
    /// byte-identical to `negativeFrames`, so anything indexing `negativeFrames` by `currentIndex` agreed with
    /// the strip. That is an invariant maintained by luck of ordering rather than by construction, and it was
    /// already broken in one place (`StripGeometry.healShift` is handed `negativeFrames.count` while shifting
    /// tiles from THIS set). The positional readers now resolve through this set, and everything that cares
    /// about MEMBERSHIP rather than position — the shred table, the drying line — still reads `negativeFrames`
    /// and is untouched. The drying line stays sacred: a rendering clip is not undecided and never enters it.
    ///
    /// A rendering tile shows its progress but is fail-closed BLOCKED from keep/cut/develop/brush/scrub until it
    /// flips to `.undecided` — those guards resolve through `StillOnlyEditAvailability`, which answers
    /// `.rendering` on both surfaces, so widening what can be PAGED does not widen what can be EDITED.
    /// `.rendering` covers BOTH video and Live Photo renders, so Live is handled the same way for free.
    var pageableFrames: [LightTableFrame] {
        frames.filter {
            ($0.state == .undecided || $0.state == .rendering) && !pendingShred.contains($0.id)
        }
    }

    /// The tile `currentIndex` addresses in the widened paging set (X62) — an undecided negative or a
    /// still-rendering placeholder. `nil` when the strip is empty. The strip's centred frame resolves from this
    /// so a centred rendering tile shows (with its progress) rather than being unreachable.
    var currentPageableFrame: LightTableFrame? {
        let current = pageableFrames
        guard current.indices.contains(currentIndex) else { return nil }
        return current[currentIndex]
    }

    /// THE EDIT TARGET — "which photo is the user actually looking at?", answered ONCE, here, for every per-photo
    /// tool on every surface. `LightTableView` resolves the toolbar's target through this, and
    /// `LightTableInspectEditor.frame` (the picture the loupe DRAWS) resolves through the same call, so the
    /// toolbar cannot arm against a different photo than the one on screen.
    ///
    /// WHY IT IS A SESSION SEAM AND NOT A HOST COMPUTED PROPERTY (the wrong-photo-edit bug, C-series). The Light
    /// Table draws its photo on two surfaces and BOTH resolve it from `currentIndex`: the strip centres
    /// `currentPageableFrame`, and the loupe draws `currentNegativeFrame` — its loupe-slide advances
    /// `currentIndex` and reports nothing back to the host (`onClose` is its only callback). The host used to
    /// answer this question for itself and got it wrong in two independent ways:
    ///   1. it FROZE on the frame the loupe opened on, so the instant the user paged, every per-photo tool —
    ///      the stills-only gate, Style, Focus/DoF, Undo depth, `chromeTargetPhotoID` — targeted the photo the
    ///      user had paged AWAY from, silently mutating it;
    ///   2. on the strip it indexed `negativeFrames` ALONE while the strip pages `pageableFrames`, so a centred
    ///      still-RENDERING tile fell through to `negativeFrames.first` — an unrelated still. That is the DEFAULT
    ///      state right after capturing a video or Live Photo, because `focusNewestNegative()` lands on exactly
    ///      that tile, and it is how the stills-only gate came to read `.available` there.
    ///
    /// `inspectingID` is the id of the frame the loupe is open on, or nil when the loupe is closed and the strip
    /// is the surface. `nil` out means there is genuinely nothing under the tool (an empty table); every gate
    /// treats that as fail-closed (`StillOnlyEditAvailability.Verdict.noPhoto`), never as permission.
    func editTargetFrame(inspectingID: UUID?) -> LightTableFrame? {
        guard let inspectingID else { return currentPageableFrame }
        // THE LOUPE'S OWN RESOLUTION, verbatim: it pages the NEGATIVES strip, so the live index is the answer
        // whenever it is in range. Out of range (the strip shrank under it) it falls back to the frame it opened
        // on — looked up LIVE from `frames` so an edit landed since is reflected, and finally to the caller's own
        // copy when the frame has left the table entirely (`LightTableInspectEditor.frame`'s `?? initialFrame`).
        return currentNegativeFrame ?? frames.first(where: { $0.id == inspectingID })
    }

    /// X57 — the signed-in account email, resolved the SAME way `develop` resolves it (the injected
    /// `photographerEmail` closure → `Backend.auth.currentSession()?.user.email`). Surfaced live for the in-app
    /// Light Table provenance popups (band + loupe), which are built from the review record and so never carried
    /// the email the developed file is stamped with. `nil` when signed-out / offline (graceful absence).
    func currentPhotographerEmail() async -> String? { await photographerEmail() }

    /// Kept (stamped) frames, excluded from the pageable strip (again excluding pendingShred), in the same strip
    /// order. Currently reachable only via the legacy keep API (no live UI stamps frames); `develop()` remains the
    /// bulk commit API exercised by tests — the live leak-boundary path is the per-print flick (`saveToMyPhotos`).
    var keptFrames: [LightTableFrame] {
        frames.filter { $0.state == .stamped && !pendingShred.contains($0.id) }
    }

    func load() throws {
        // Sync path for unit tests / harnesses. The Light Table UI open path MUST use
        // `loadFromPocketAsync()` — `store.loadAll()` decrypts every thumbnail and must never
        // run on the main actor (X38 bean-handle watchdog kill).
        applyLoadedFrames(try Self.loadFramesFromStore(store: store, roster: rosterMembersProvider()))
    }

    /// UI open path (X38). Decrypts + heals the pocket OFF the main actor, then applies on MainActor.
    /// Fail-loud on error — surfaces `lastError`; never hangs the bean-handle transition.
    func loadFromPocketAsync() async {
        let store = self.store
        let roster = rosterMembersProvider()
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try Self.loadFramesFromStore(store: store, roster: roster)
            }.value
            applyLoadedFrames(loaded)
            // X51 — the Light Table opens scrolled to the NEWEST item. This is the UI open path (the sync
            // `load()` is test/harness-only and keeps its index untouched), so seeding here means every real open
            // lands on the latest capture, INCLUDING a newest item that is still rendering.
            focusNewestNegative()
        } catch {
            lastError = "Couldn't open the Light Table. Nothing was changed on disk."
            print("[LightTable] loadFromPocketAsync failed: \(error)")
        }
    }

    /// Pocket → frames (thumbnail-only) + identity heal. `EncryptedPocketStore` is `@unchecked Sendable`;
    /// safe to call from a detached task. Never call from the main actor on a large table.
    nonisolated private static func loadFramesFromStore(
        store: EncryptedPocketStore,
        roster: [(id: UUID, name: String)]
    ) throws -> [LightTableFrame] {
        // A89 — RECONCILE THE VERDICT RULE BEFORE READING THE FRAMES, so a clip the current rule would render
        // differently is already journaled as owed by the time `loadAll` reads it, and rides out on the SAME
        // load through `applyLoadedFrames` into A91's existing drain. Reconciling after the read would leave the
        // asks invisible until the next open.
        //
        // ON EVERY OPEN, NOT ONLY AT LAUNCH, AND DELIBERATELY. This is the one path both the UI open and the
        // test/harness `load()` share, it costs sidecar reads with no decryption, and it is idempotent — a
        // stamped clip is skipped and an already-owed one is not rewritten. Hanging it off a launch-once hook
        // would buy nothing and add a second thing to keep true.
        //
        // NOT FAIL-LOUD. A reconcile that throws must not cost the photographer the Light Table itself: the
        // failure mode it guards is stale pixels, which is exactly what happens if it does nothing, so it
        // degrades to today's behaviour rather than to a dead surface. It is reported, never swallowed.
        do {
            let reconciled = try store.reconcileRuleEpoch()
            if !reconciled.enqueued.isEmpty || !reconciled.unevaluable.isEmpty {
                print("[LightTable] A89 rule-epoch reconcile: \(reconciled.enqueued.count) owed a re-development, "
                      + "\(reconciled.confirmedUnchanged.count) confirmed unchanged, "
                      + "\(reconciled.unevaluable.count) had no sealed timeline to judge")
            }
        } catch {
            print("[LightTable] A89 rule-epoch reconcile failed, clips may hold pixels from an older rule: \(error)")
        }
        var loaded = try store.loadAll().map(LightTableFrame.init).sorted { $0.displayOrder < $1.displayOrder }
        // IDENTITY HEAL (build-1518 lens ledger fix). A recognised face that persisted with a name but NO
        // `personID` — a legacy pre-c7ae3a5a sidecar, or a face re-labelled by an identify path before those
        // stamped the id — is fail-closed obscured by every consent lookup (`id?` => obscure), including the
        // device owner in his own Click. Re-derive the id here from the SAME stable local source that
        // produced the name (the roster), and PERSIST the heal (sidecar-only rewrite) so the seal path —
        // which reads faces from the store, not from these in-memory frames — agrees with the lens. Genuinely
        // unknown faces (stranger / hidden / ambiguous name) are untouched and stay obscured; a persist
        // failure keeps the in-memory heal and logs loud (the disk copy heals on a later load or face-fix).
        if !roster.isEmpty {
            for i in loaded.indices {
                let healed = FaceIdentityHydration.hydrated(loaded[i].faces, roster: roster)
                guard healed.changed else { continue }
                loaded[i].faces = healed.faces
                do { try store.updateFaces(loaded[i].id, faces: healed.faces) } catch {
                    print("[LightTable] identity heal persist failed for \(loaded[i].id): \(error). In-memory heal stands.")
                }
            }
        }
        return loaded
    }

    private func applyLoadedFrames(_ loaded: [LightTableFrame]) {
        frames = loaded
        // Seed the per-photo style map from the persisted sidecar tokens, so an override (and the
        // exact style every existing render is in) survives a relaunch. Legacy/nil tokens stay out
        // of the map and read as the app default.
        styleOverrides = Dictionary(uniqueKeysWithValues: frames.compactMap { frame in
            frame.styleToken.flatMap(ObscureStyle.init(token:)).map { (frame.id, $0) }
        })
        // Seed the per-photo DoF set from the persisted sidecar flags (spec section 4.1), so the
        // option — and the exact treatment every existing render carries — survives a relaunch.
        dofPhotos = Set(frames.filter(\.dofApplied).map(\.id))
        // Seed the per-photo removal set from the persisted per-face `isRemoved` flags (spec section 4.2), so an
        // erased stranger — and the fact this photo carries a removal — survives a relaunch.
        removedPhotos = Set(frames.filter { $0.faces.contains { $0.isRemoved == true } }.map(\.id))
        // Seed the per-photo edit op-list from the sidecar (ADR-0035 / PROTOCOL §8.9) so undo depth
        // survives relaunch. Checkpoints are runtime-only and stay empty until the next expensive Apply.
        editHistory.restoreAll(from: frames)
        // A91 — a table reload is NOT a process death: a re-development accepted THIS run and still under way
        // must survive `applyLoadedFrames` running again (the Light Table reloads on EVERY open). Two of the
        // live memberships are deliberately unjournaled — a Retry of a failed re-development (the A69/A13
        // manual-retry rule) and a #669 correction re-render — so reassigning the set from the journal alone
        // wiped them mid-render: the chrome unmounted, the ticks were refused again, and the sidecar's stale
        // failure record re-raised a FAILED overlay over a render that was actually running (whose Retry
        // button would have enqueued a second identical pass). Membership is kept for every id still on the
        // table; its lifecycle ends only where it always ends — `applyVideoRender`, `markRenderFailed`, or
        // the cut.
        let loadedIDs = Set(frames.map(\.id))
        let liveReDeveloping = reDevelopingIDs.intersection(loadedIDs)
        // A69/A13 — seed the RENDER FAILURES from the sidecar, so a clip that failed stays failed across a
        // relaunch instead of being forgotten and silently re-run. Forgetting them is what let the launch drain
        // burn a full Pass-1 sweep on the same doomed clip on every single cold start. MINUS the live
        // re-developing set (A91): a retry under way already put its failure notice down in this run, and the
        // sidecar keeps the record until a render SUCCEEDS — re-seeding it would raise the failed overlay over
        // running work. The record itself is untouched on disk; it re-seeds honestly on a real relaunch.
        renderFailures = Dictionary(uniqueKeysWithValues:
            frames.compactMap { frame in frame.renderFailure.map { (frame.id, $0) } })
        for id in liveReDeveloping { renderFailures[id] = nil }
        terminalRenderFailures = Set(
            frames.filter { $0.renderFailureRepeats >= VideoRenderWorker.terminalFailureRepeats }.map(\.id))
        // A91 — seed the OWED RE-DEVELOPMENT asks from the journal, so a "Render again" the process died on
        // remounts its developing chrome immediately and the launch drain (`reRendersOwedOnLaunch`) can
        // re-enqueue it — UNIONED with the live in-flight set above, so a reload cannot forget a running
        // ask. An owed ask and a recorded failure cannot coexist on disk (`recordRenderFailure` clears the
        // journal entry), so no failure filter is needed on the journaled half.
        reDevelopingIDs = Set(frames.filter { $0.reRenderOwed }.map(\.id)).union(liveReDeveloping)
        // `clampIndex()` re-reconciles the hydration window: frames load thumbnail-only above (no full renders
        // decoded on load, even for an 800-photo table); when the surface is active the window then hydrates a
        // bounded ±radius set around the current index asynchronously.
        clampIndex()
    }

    /// X51 / X62 — point `currentIndex` at the NEWEST tile so the Light Table opens scrolled to the latest
    /// capture. The strip is ordered oldest→newest (ascending `displayOrder`, newest appended last), so the
    /// newest item is the LAST index of the PAGEABLE set (undecided + rendering). Deliberately the absolute last
    /// index: a newest item that is still rendering (a video / Live finishing its export) must STILL be the one
    /// we land on — `pageableFrames` INCLUDES it, so it is now genuinely reachable (before X62, `negativeFrames`
    /// excluded it and this landed on an older, already-rendered frame). An empty strip clamps harmlessly to 0.
    /// `currentIndex`'s didSet re-reconciles the hydration window around the new focus.
    func focusNewestNegative() {
        currentIndex = max(0, pageableFrames.count - 1)
    }

    /// Append ONE just-persisted capture to the in-memory `frames` without re-reading the disk. The
    /// store write (`putUndecided`) is the source of truth on disk; this keeps the open surface's
    /// in-memory view in sync cheaply. Mirrors the in-place-patch discipline below — a single new
    /// capture must NOT trigger a full `load()` (which re-decrypts + re-decodes the WHOLE pocket on the
    /// main actor, O(table size); that heavy reload on the capture hot path is exactly the shutter
    /// regression this method exists to avoid). The render passed is the obscured image the store
    /// already wrote — never the raw original. `createdAt` orders the frame in the strip; on the next
    /// real `load()` it reconciles to the store's exact value, so a best-effort capture-time stamp is
    /// acceptable here. `state` is `.undecided` for a fresh capture (it lands in the negatives strip).
    /// Re-clamps `currentIndex` against the grown strip. @MainActor: it mutates the @Published `frames`.
    ///
    /// `displayOrder` (issue #153 item 2) lands the new frame at the END of the strip order. When the caller
    /// knows the store-assigned value it passes it; otherwise (the default) we mint an end-of-order key one
    /// stride past the current in-memory maximum so the append lands last in the strip, exactly as the store's
    /// own end-of-order assignment will on the next real `load()` (which reconciles to the store's exact value).
    ///
    /// THUMBNAIL-ONLY ON APPEND (wave-lazy-render — the burst-crash fix). The full obscured `render` the caller
    /// produced is downscaled to a thumbnail and the frame lands holding ONLY that — its full render is NOT kept
    /// in memory. During a rapid CAPTURE burst the Light Table is not being scrolled (the user is on the
    /// viewfinder), so no hydration runs and the captured frames pile up as thumbnails only — bounded memory,
    /// no accumulation of 48 MB full renders. The full render is already persisted to the pocket by the store
    /// write that preceded this call, so opening + scrolling the table hydrates it on demand from disk.
    func appendPersisted(_ receipt: PocketAppendReceipt, render: CGImage, faces: [FaceRecord] = []) {
        let item = PocketItem(id: receipt.id, thumbnail: EncryptedPocketStore.thumbnail(of: render),
                              state: .undecided, createdAt: receipt.createdAt, faces: faces,
                              displayOrder: receipt.displayOrder, clickRefs: receipt.clickRefs,
                              mode: receipt.mode, styleToken: receipt.styleToken)
        frames.append(LightTableFrame(item))
        frames.sort { $0.displayOrder < $1.displayOrder }
        // `clampIndex()` re-reconciles the window. A fresh append can shift which frames fall inside it if the
        // table is OPEN (e.g. a capture while inspecting); during a burst on the viewfinder the surface is
        // inactive so this hydrates NOTHING — the burst frames stay thumbnail-only and memory stays flat.
        clampIndex()
    }

    func appendPersisted(id: UUID, render: CGImage, state: PocketState = .undecided,
                         createdAt: Date = Date(), faces: [FaceRecord] = [],
                         displayOrder: Double? = nil, mode: String? = nil,
                         contributingClickIDs: [UUID] = [], styleToken: String? = nil) {
        let order = displayOrder
            ?? PocketOrder.appendOrder(after: frames.map(\.displayOrder), now: createdAt.timeIntervalSince1970)
        let item = PocketItem(id: id, thumbnail: EncryptedPocketStore.thumbnail(of: render), state: state,
                              createdAt: createdAt, faces: faces, displayOrder: order,
                              clickRefs: contributingClickIDs, mode: mode, styleToken: styleToken)
        frames.append(LightTableFrame(item))
        frames.sort { $0.displayOrder < $1.displayOrder }
        clampIndex()
    }

    // MARK: - Video items (video / Live-Photo spine, Stage B)

    /// Any video whose obscured render movie is still being produced in the background (`.rendering`). The view
    /// shows a "finishing video" placeholder affordance while this is non-empty; the background worker flips each
    /// item to `.undecided` (a normal reviewable obscured poster) as its render completes.
    var renderingVideoFrames: [LightTableFrame] {
        frames.filter { $0.state == .rendering && !pendingShred.contains($0.id) }
    }
    var hasRenderingVideos: Bool { renderingVideoFrames.isEmpty == false }

    /// A69/A13 — the clips the LAUNCH DRAIN should actually pick up: everything still `.rendering` MINUS anything
    /// that already ended in a recorded failure.
    ///
    /// WHY THE SUBTRACTION EXISTS. The drain re-enqueued every `.rendering` item on every cold start, and a
    /// failure changed nothing on disk — so a clip that failed deterministically was re-run from scratch, burning
    /// a full Pass-1 recognition sweep, on every single launch, forever, to fail identically each time. A69's
    /// throw (right, and Carl's call: a lost render is recoverable, a leaked face is not) is exactly the kind of
    /// failure that repeats, which is what turned that from a theoretical loop into a real one.
    ///
    /// A FIRST FAILURE STILL HAS A WAY BACK, and it is the photographer's: the A13 tile's Retry. What stops here
    /// is the AUTOMATIC re-run — the one nobody asked for and nobody can see. Read against `renderFailures`,
    /// which is seeded from the pocket on load, so this holds across a relaunch rather than only within a run.
    var rendersOwedOnLaunch: [UUID] {
        renderingVideoFrames.filter { renderFailures[$0.id] == nil }.map(\.id)
    }

    /// A91 — the DEVELOPED clips whose journaled RE-development ask survived the process: the launch drain's
    /// second set, enqueued right beside `rendersOwedOnLaunch` so a kill mid-"Render again" cannot silently
    /// forget the photographer's ask. Read off `reDevelopingIDs` (seeded from the pocket's `reRenderOwed`
    /// journal in `applyLoadedFrames`), minus anything with a recorded failure — the same A69/A13 subtraction
    /// the first-render drain makes, and belt-and-braces here since `recordRenderFailure` already cleared the
    /// journal entry for anything that failed. The worker's pump finds the produced render plus the sealed
    /// timeline on these and takes the `timelineOverride` re-render path, exactly as a live ask does.
    var reRendersOwedOnLaunch: [UUID] {
        frames.filter {
            $0.isVideo && !$0.isRendering && reDevelopingIDs.contains($0.id) && renderFailures[$0.id] == nil
        }.map(\.id)
    }

    /// X46 — the REAL render-progress fraction (0…1) per still-rendering frame id, fed by the background
    /// `VideoRenderWorker`'s frame-counted `onProgress`. The Light Table filmstrip draws an IN-PLACE progress
    /// bar on the rendering tile off this — never a faked timer. Absent until the first real tick lands (the
    /// tile shows an empty bar then, honestly "nothing done yet"); cleared when the frame flips to `.undecided`.
    @Published private(set) var renderProgress: [UUID: Double] = [:]

    /// X46 — the current / estimated-total frame counts behind the render-progress bar, fed by the SAME
    /// `VideoRenderWorker` tick that drives `renderProgress`. Lets the rendering tile print an honest
    /// "Processing N / M frames" caption under the bar. Absent until the first real tick lands (the tile shows
    /// just the bar until then); a `total` of 0 means the clip's frame count couldn't be estimated (bar only,
    /// no caption). Cleared when the frame flips to `.undecided`.
    @Published private(set) var renderFrameCounts: [UUID: (current: Int, total: Int)] = [:]

    /// A47 — WHICH SWEEP each still-rendering clip is in, from the same worker tick that drives the two above.
    /// Absent until the first tick lands, and cleared with the counts when the render ends or fails. The tile
    /// names the phase beside the frame count ("Finding faces" / "Obscuring") so the raw, unblurred Pass-1
    /// preview cannot be mistaken for the obscurer failing. See `VideoRenderPhase` for why it is reported by the
    /// worker rather than derived from `renderProgress`.
    @Published private(set) var renderPhases: [UUID: VideoRenderPhase] = [:]

    /// A46 — the clip the worker is actually TURNING OVER right now, or nil when it is idle. Late-bound by the
    /// owner (`ViewfinderModel`) from `VideoRenderWorker.setOnRenderingIDChanged`, exactly as the progress hooks
    /// are, because the session cannot reach the worker directly.
    ///
    /// WHAT IT IS FOR, AND WHY NOTHING ELSE ANSWERS IT. Renders are single-flight, so a clip recorded while
    /// another is developing sits `.rendering` with no progress and no frame count — which drew as an empty ring
    /// with no caption at all, identical to a render broken at 0%. This is what lets the tile say "Waiting"
    /// instead. Nil in headless tests, which is honest: with no worker bound, nothing is in flight.
    @Published var renderInFlightID: UUID?

    /// A13 — the RENDER FAILED, keyed by frame id, holding the worker's raw reason.
    ///
    /// A frame in here is still `.rendering` in the pocket, and that is correct rather than a shortcut: its
    /// UNOBSCURED original is intact and sealed, nothing was written to Photos, and a retry is a re-run of the
    /// same work. What failed is the attempt, not the capture. This map is the difference between that and the
    /// symptom Carl hand-tested — a tile stuck on `.rendering` forever, its bar frozen at whatever fraction the
    /// worker reached, with no message and nothing to press.
    ///
    /// The stored string is the WORKER's description (`VideoRenderError`), not user copy: the tile writes the
    /// founder-voice sentence and carries this reason in its accessibility label and the log, so a device tester
    /// can say which failure they saw without the tile shouting AVFoundation at a parent.
    @Published private(set) var renderFailures: [UUID: String] = [:]

    /// A69/A13 — the clips that have now failed the SAME way twice, so another attempt is a loop rather than an
    /// offer. Subset of `renderFailures`.
    ///
    /// WHAT MADE THIS NECESSARY. Retry re-enqueues the same clip through the same code over the same bytes, so a
    /// DETERMINISTIC failure can never succeed — and A69 turned the Pass-2 obscure fail-open into exactly such a
    /// failure (rightly: a lost render is recoverable and a leaked face is not). Offering "Retry" forever to
    /// somebody whose clip will never finish is the app pretending it has an answer. Past the second identical
    /// failure the tile says the clip cannot be finished and offers no button; the swipe-up cut still destroys
    /// it, and the sealed original is untouched either way.
    ///
    /// Seeded from the pocket on load, because the whole point is that it survives the process.
    @Published private(set) var terminalRenderFailures: Set<UUID> = []

    /// AN4 A19 — the RENDER REVISION per frame id: how many obscured render movies have landed for that frame
    /// while this session has been alive. Absent means "the one it was loaded from the pocket with" (revision 0).
    ///
    /// WHY THIS EXISTS. A frame's obscured render movie is not written once. `applyVideoRender` also lands after
    /// a Retry (A13), after a STRIP Show-anyway re-render (`showAnywayTrack` → `requestReRender` →
    /// `VideoRenderWorker` → `setVideoRender`), and after an A-T91 "Render again" (`renderAgain` →
    /// `requestReRender`, the same worker path with the timeline untouched), and each of those replaces the
    /// movie bytes under the SAME frame id. Every playback surface guarded purely on the frame id
    /// (`loadedFrameID == frame.id`), so once a movie
    /// was loaded a NEWER render of that same frame could never replace it: the surface kept playing the
    /// superseded asset. That was invisible while it only meant a marginally older obscure. It stopped being
    /// invisible when clips gained SOUND — a mic-on clip played silently on the film strip and its sound control
    /// showed the "no audio in this clip" glyph, because the asset the strip was holding genuinely had no audio
    /// track, while the same clip developed to Photos played with sound (device, build 2232).
    ///
    /// WHAT BUMPS IT: `applyVideoRender`, and only `applyVideoRender` — the single point where a COMPLETED
    /// render is applied to the session. Deliberately NOT the decrypted temp URL: every decrypt mints a unique
    /// path (`LightTablePlaybackTemp`), so a URL-derived revision would force a reload on every decrypt and tear
    /// the player down under the user mid-playback for no content change. The revision moves when the CONTENT
    /// moved, and at no other time.
    @Published private(set) var renderRevisions: [UUID: Int] = [:]

    /// The current render revision for a frame id — 0 for a frame whose render has not been replaced during this
    /// session (the overwhelmingly common case: everything loaded from the pocket at open).
    func renderRevision(of id: UUID) -> Int { renderRevisions[id] ?? 0 }

    // MARK: - A80: does this clip carry sound?

    /// One clip's audio answer, stamped with the render it was read from. The stamp is the point: a Retry, a
    /// Show-anyway re-render, or an A-T91 "Render again" replaces the movie bytes under an unchanged frame id,
    /// and an answer read from the superseded bytes must expire rather than be believed.
    struct ClipAudioProbe: Equatable {
        let revision: Int
        let hasAudio: Bool
    }

    /// Completed audio probes by frame id. Published so a surface reading `clipHasAudio` repaints when an
    /// answer lands.
    @Published private(set) var clipAudio: [UUID: ClipAudioProbe] = [:]
    private var clipAudioInFlight: Set<UUID> = []

    /// Does `id`'s obscured render carry an audio track? `nil` means UNKNOWN — not probed, or probed against a
    /// render that has since been replaced — and callers must treat unknown as "say nothing", never as "no
    /// sound" (see `PublishSoundNotice`).
    ///
    /// This is the fallback answer. The playback surfaces already probe the clip they hold and are cheaper to
    /// ask; this exists for the case they cannot answer — chiefly a DESTINATION LENS being viewed, which tears
    /// both of them down (local render movies are not honest under a Click lens), and that is exactly a moment
    /// someone is about to publish.
    func clipHasAudio(_ id: UUID) -> Bool? {
        guard let probe = clipAudio[id], probe.revision == renderRevision(of: id) else { return nil }
        return probe.hasAudio
    }

    /// Read `id`'s obscured render movie for an audio track, once per (frame, render). A no-op for a still, a
    /// clip still rendering, an answer already held for the current render, and a probe already running — so
    /// paging back and forth over the same clip costs one decrypt for the life of that render.
    func probeClipAudio(for id: UUID) {
        guard let frame = frames.first(where: { $0.id == id }), frame.isVideo, !frame.isRendering else { return }
        let revision = renderRevision(of: id)
        if let probe = clipAudio[id], probe.revision == revision { return }
        guard clipAudioInFlight.insert(id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { self.clipAudioInFlight.remove(id) }
            guard let url = try? await self.renderMovieTempFileURLOffMain(for: id) else { return }
            defer { try? FileManager.default.removeItem(at: url) }
            guard let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio) else { return }
            // Stamp the revision READ BEFORE the decrypt, never the current one: a render landing mid-probe
            // would otherwise mark an answer from superseded bytes as current. Conservative in the safe
            // direction — the stale stamp simply expires and the next ask re-probes.
            self.clipAudio[id] = ClipAudioProbe(revision: revision, hasAudio: !tracks.isEmpty)
        }
    }

    /// A13 — late-bound re-render request, wired by `ViewfinderModel` to `VideoRenderWorker.enqueue`. The session
    /// has no worker of its own (it is constructed before one exists and is used headless in tests), so Retry
    /// asks through this rather than reaching for a dependency it cannot have. Nil is REFUSED loudly (A91):
    /// `renderAgain` / `resumeRender` / `retryRender` guard it, trap the developer (suppressed under XCTest,
    /// the one host where nil is the normal shape), and return false — never a no-op reported as success,
    /// which is how a nil binding once made "Render again" a button that visibly did nothing.
    var requestReRender: ((UUID) -> Void)?

    /// Stop a render the photographer no longer wants to wait for. Late-bound by the owner exactly as
    /// `requestReRender` is, because the session cannot reach the worker directly.
    var cancelRender: ((UUID) -> Void)?

    /// A-T91 — the WORKER-QUEUE TRUTH "Render again" consults: is a render for this id already in flight or
    /// waiting its turn? Wired by `ViewfinderModel` to `VideoRenderWorker.isOutstanding`, which answers under
    /// the worker's own lock — `renderInFlightID` is that queue's mirror published a main-actor hop later,
    /// so it alone can miss a render that has just started. Late-bound exactly as `requestReRender` is. Nil
    /// in headless tests: with no worker bound, nothing can be outstanding.
    var isRenderOutstanding: ((UUID) -> Bool)?

    /// Clips the photographer has PAUSED. Distinct from a clip that merely has not started: a paused clip has
    /// been deliberately set aside and must say so, rather than sitting in the queue looking identical to one
    /// that is simply waiting its turn. Under this project's no-silent-fallbacks rule a clip parked indefinitely
    /// has to be distinguishable from a clip that is broken.
    @Published private(set) var pausedRenders: Set<UUID> = []

    /// A72 (repaired) — the subset of `pausedRenders` the PHOTOGRAPHER DID NOT PAUSE. iOS took the render's
    /// background time back while the app was away, so the clip was set aside where it stood.
    ///
    /// IT IS A SUBSET, NOT A RIVAL STATE. Everything a paused clip already does is right for this one — the ring
    /// freezes, the live frame is dropped, the control becomes a play glyph, and pressing it resumes. The only
    /// thing the existing state cannot express is WHOSE decision it was, and that changes exactly two things:
    /// the caption says so ("Paused, picks up when you come back" rather than a bare "Paused", which would read
    /// as a choice the photographer made and forgot), and `resumeRendersPausedForBackground()` restarts these
    /// and only these when the app comes back to the foreground.
    ///
    /// A DELIBERATE Pause on a clip already parked here takes it over: from that moment the photographer owns
    /// the decision and the app must not restart it behind them.
    @Published private(set) var backgroundPausedRenders: Set<UUID> = []

    /// A91 — the DEVELOPED clips whose RE-development is currently owed: asked for ("Render again", a Retry
    /// of a failed re-development, a #669 correction — show-anyway / re-blur — with a worker bound) or parked
    /// mid-ask (an A72 background expiry), and not yet ended by `applyVideoRender`, `markRenderFailed`, or
    /// the clip's own destruction (`stopRenderForCut`).
    ///
    /// THE SESSION TRUTH THE DEVELOPING CHROME KEYS ON for a developed frame. A first render's truth is the
    /// frame's own `.rendering` state; a re-development leaves the state `.undecided` (the clip keeps the
    /// version it has), so without this set the tile drew NOTHING for the whole of a re-render — a ~3-minute
    /// working render that Carl read as a dead button (device build 2410, A-T93 Fail). Deliberately NOT
    /// inferred from `renderInFlightID` (that mirror misses the queue wait — a clip waiting its turn is owed
    /// chrome too) and NOT from `isRenderOutstanding` (a worker-lock read has no business in a view body).
    ///
    /// Membership SURVIVES a pause: a parked re-development is still owed, and the chrome keeps saying so
    /// with the play glyph exactly as a paused first render does. Seeded from the pocket's journaled
    /// `reRenderOwed` asks on load, so a process death cannot silently forget one (the honest-limit repair) —
    /// and a RELOAD of the table (`applyLoadedFrames`, which runs on every open) preserves the live in-flight
    /// ids too, because the Retry and #669 memberships are deliberately unjournaled and a reload is not a
    /// process death.
    @Published private(set) var reDevelopingIDs: Set<UUID> = []

    /// A91 — does this frame wear the DEVELOPING treatment (the grey live picture, the dim, the progress
    /// ring, the phase caption, pause)? A first render says yes through its `.rendering` state; a developed
    /// clip says yes while its re-development is owed. THE single predicate both surfaces mount chrome on —
    /// the strip's overlay arm and the loupe's picture/diag gates read this, never `isRendering` alone, so
    /// the two surfaces cannot drift on when the treatment shows.
    func showsDevelopingChrome(_ frame: LightTableFrame) -> Bool {
        frame.isRendering || reDevelopingIDs.contains(frame.id)
    }

    /// The newest OBSCURED frame of each clip still rendering, so the tile can show the work rather than a grey
    /// placeholder. Obscured, never the scene frame — the placeholder exists to keep unobscured pixels off the
    /// strip and that rule is untouched; these are the pixels being written into the sealed render.
    ///
    /// One image per rendering clip, replaced in place, dropped when the render ends. Renders are single-flight,
    /// so in practice this holds one image.
    @Published private(set) var latestRenderedFrame: [UUID: CGImage] = [:]

    /// Called about four times a second by the worker while a clip renders.
    func updateLatestRenderedFrame(id: UUID, image: CGImage) {
        guard frames.contains(where: { $0.id == id }) else { return }
        latestRenderedFrame[id] = image
    }

    /// Drop a clip's live frame. Called when its render ends, however it ends — finished, failed, discarded or
    /// paused — so a stale frame cannot outlive the work it was showing.
    func clearLatestRenderedFrame(id: UUID) {
        latestRenderedFrame.removeValue(forKey: id)
    }

    /// Set a render aside. The worker stops at its next frame boundary and moves to the next clip, which is the
    /// whole point — the photographer wants the worker back, not a quieter progress bar. The clip keeps its
    /// Pass-1 analysis, so resuming skips straight to writing frames.
    func pauseRender(id: UUID) {
        guard frames.contains(where: { $0.id == id }) else { return }
        pausedRenders.insert(id)
        // A72 — the photographer has now taken the decision over. A clip iOS parked and this app was going to
        // restart on the next foreground must stop being one, or their Pause would silently undo itself.
        backgroundPausedRenders.remove(id)
        cancelRender?(id)
    }

    /// A72 (repaired) — iOS took the render's background time back, so SET THE CLIP ASIDE where it stood.
    ///
    /// WHY THIS IS NOT `markRenderFailed`. A72's first cut sent an expiry there, which raises "Couldn't finish
    /// this video / Nothing was saved to Photos" with a Retry. But nothing failed and the photographer did
    /// nothing wrong: they put the phone in a pocket. Before A72 that froze the render (iOS suspends the
    /// process) and it carried on when they came back — so a failure message is a working behaviour turned into
    /// a chore. The clip is parked instead, keeps its Pass-1 head start, and
    /// `resumeRendersPausedForBackground()` starts it again the moment the app is back.
    ///
    /// The live frame goes with it, exactly as it does for a deliberate Pause (`clearLatestRenderedFrame` is
    /// called from the worker's cancel binding for that one) — a frozen picture of work that has stopped is the
    /// same lie either way.
    ///
    /// A RE-DEVELOPMENT of a finished clip parks here too (A-T91 "Render again" / a #669 correction
    /// re-render). Its frame is `.undecided`, but the ask is exactly as owed: the old `.rendering` guard
    /// dropped it, so backgrounding the app mid-re-render silently discarded the photographer's ask — never
    /// parked, never resumed, the tile simply re-enabled as if never tapped. Parked, it rides
    /// `resumeRendersPausedForBackground()` on the next foreground like any first render.
    ///
    /// HONEST LIMIT, REPAIRED FOR "RENDER AGAIN" (A91): the parked sets are in-memory, but a "Render again"
    /// ask is JOURNALED in the pocket sidecar (`reRenderOwed`) the moment it is accepted, so an app KILLED
    /// while the ask is queued, in flight, or parked no longer forgets it — the launch drain re-enqueues
    /// journaled asks exactly as it re-enqueues `.rendering` items (`reRendersOwedOnLaunch`). What REMAINS
    /// volatile across a kill is a #669 correction re-render: its timeline EDIT is persisted, only the
    /// automatic re-run is lost, so the clip keeps a consistent (if now stale) render until the next ask.
    /// Its LIVE run is not the volatile part: a correction accepted while the app runs wears the developing
    /// treatment like any other re-development (`showAnywayTrack` / `obscureTrack` insert into
    /// `reDevelopingIDs` on accept), and that membership survives a pause, a park, and a table reload.
    func markRenderPausedForBackground(id: UUID) {
        guard frames.contains(where: { $0.id == id && $0.isVideo }) else { return }
        pausedRenders.insert(id)
        backgroundPausedRenders.insert(id)
        clearLatestRenderedFrame(id: id)
    }

    /// A72 (repaired) — the app is back in the foreground: restart every clip iOS parked, and nothing else.
    ///
    /// AUTOMATIC ON PURPOSE, AND IT IS NOT THE A13 RETRY RULE IN DISGUISE. Carl's rule that a FAILED render is
    /// only ever retried by hand exists because a failure repeats: re-running it loops against whatever broke.
    /// This is the opposite case — the render was interrupted by something that has just stopped being true, and
    /// the launch drain already re-enqueues every `.rendering` clip on a cold start with nobody pressing
    /// anything. Restoring the pre-A72 behaviour (background, come back, the clip carries on) is what this is.
    ///
    /// A clip the PHOTOGRAPHER paused is untouched: it is not in this set.
    func resumeRendersPausedForBackground() {
        guard !backgroundPausedRenders.isEmpty else { return }
        let ids = backgroundPausedRenders
        backgroundPausedRenders.removeAll()
        for id in ids { resumeRender(id: id) }
    }

    /// Put a paused clip back in the queue. It resumes at the halfway mark if its analysis survived, and starts
    /// over if it was paused before analysis finished — either way `requestReRender` is the honest route,
    /// because the worker decides what it can skip, not the UI.
    ///
    /// A91 (fail-loud): with no re-render route bound this REFUSES — trap + false — BEFORE touching the
    /// parked sets, so the clip stays visibly parked rather than silently unparked over a no-op.
    @discardableResult
    func resumeRender(id: UUID) -> Bool {
        guard pausedRenders.contains(id) else { return false }
        guard let requestReRender else {
            if !isRunningUnderXCTest {
                assertionFailure("resumeRender(\(id)): no re-render route is bound — the clip stays parked")
            }
            return false
        }
        pausedRenders.remove(id)
        // A72 — whether iOS parked it or the photographer did, it is running again, so it is no longer owed an
        // automatic restart. Unconditional: this is also the route `resumeRendersPausedForBackground` takes.
        backgroundPausedRenders.remove(id)
        // A91 — a resumed DEVELOPED clip is a re-development back under way: the developing chrome must
        // remount with it. A `.rendering` frame's chrome keys on its own state and needs no entry here.
        if let frame = frames.first(where: { $0.id == id }), frame.isVideo, !frame.isRendering {
            reDevelopingIDs.insert(id)
        }
        requestReRender(id)
        return true
    }

    /// Stop an in-flight render because the clip is being CUT. Frees the worker at once rather than at the end
    /// of the undo window — somebody destroying a clip wants the worker back now — and leaves the destruction
    /// itself to the cut, which is the only path that actually crypto-shreds.
    ///
    /// THIS REPLACES `discardRender`, WHICH WAS A LIE (A54). That function called `requestShred` and nothing
    /// else. `requestShred` only ARMS: it hides the tile by putting the id in `pendingShred`. The COMMIT lives
    /// in the view's undo task, which the photo cut starts and `discardRender` never did — so the original was
    /// never shredded, the undo disc never appeared, the background safety net could not fire, and the clip came
    /// back on the next launch and re-rendered. Carl found it on build 2345. Rather than re-implement the
    /// commit beside the existing one, a rendering clip is now destroyed by the SAME swipe-up cut every other
    /// capture uses (A56, Carl's call), which inherits the real shred, the undo window and the safety net.
    func stopRenderForCut(id: UUID) {
        cancelRender?(id)
        pausedRenders.remove(id)
        // A72 — and never resume a clip that is being destroyed. Left in, the next foreground would re-enqueue a
        // render for a capture the photographer has just cut.
        backgroundPausedRenders.remove(id)
        // A91 — the re-development ask dies with the clip: a stuck id here would key developing chrome forever
        // on whatever frame next wore this id's slot. The journaled ask needs no separate clear — the cut's
        // shred deletes the whole sidecar, journal entry included.
        reDevelopingIDs.remove(id)
    }

    /// Record that a background render FAILED (A13). TWO SHAPES OF FRAME can be here: a `.rendering`
    /// placeholder whose FIRST render failed (the classic A13 tile), and a DEVELOPED clip whose
    /// RE-DEVELOPMENT failed — an A-T91 "Render again", a #669 correction re-render, or an A72 resume of
    /// either. The old guard demanded `.rendering` and silently dropped the second shape: the worker had
    /// already persisted the failure, but nothing here recorded it, the busy gate read idle again, and
    /// "Render again" became a button that visibly did nothing — the silent nothing this feature's brief
    /// forbids. The developed clip keeps its existing render either way; nothing about a recorded failure
    /// touches sealed bytes (see `renderFailedOverlay`'s second copy shape).
    ///
    /// Clears the progress bar and its frame caption — a frozen bar next to an error reads as "still
    /// working", which is the lie the tile was telling. Ignores frames that are gone (shredded), so a late
    /// worker callback cannot resurrect one. `terminal` (A69/A13): this clip has now failed the SAME way
    /// twice, so another identical attempt is a loop. The tile stops offering Retry and says so — see
    /// `terminalRenderFailures`.
    func markRenderFailed(id: UUID, reason: String, terminal: Bool = false) {
        guard frames.contains(where: { $0.id == id && $0.isVideo }) else { return }
        renderProgress[id] = nil
        renderFrameCounts[id] = nil
        renderPhases[id] = nil   // A47 — and the phase it was in; a failed tile names the failure, not a sweep
        renderFailures[id] = reason
        // A91 — a failed RE-development is over: the failure overlay owns the tile now, and the way back is
        // the photographer's Retry (which re-inserts). The worker's failure record already cleared the
        // journaled ask, so the launch drain will not re-run what just failed.
        reDevelopingIDs.remove(id)
        if terminal { terminalRenderFailures.insert(id) }
    }

    /// A-T91 — the photographer KEEPS THE VERSION THEY HAVE: put down a failed re-development's notice.
    ///
    /// Only exists for the developed-clip shape — a `.rendering` frame's failure has no version to keep, and
    /// its ways out stay Retry or the swipe-up cut. Without this, a TERMINAL re-development failure would
    /// cover a perfectly healthy clip forever with nothing to press. Clears the persisted failure record too
    /// (`clearRenderFailure`), so a notice the photographer has answered does not resurrect from the seed at
    /// `applyLoadedFrames` on the next launch — the seed deliberately re-raises only asks nobody answered.
    func dismissReRenderFailure(id: UUID) {
        guard let frame = frames.first(where: { $0.id == id }), frame.isVideo, !frame.isRendering else { return }
        renderFailures[id] = nil
        terminalRenderFailures.remove(id)
        store.clearRenderFailure(id: id)
    }

    /// Retry a failed render (A13). Carl's decision: the USER presses this — never an automatic re-run, which
    /// would loop silently against whatever made it fail the first time. Clears the failure so the tile returns
    /// to an honest empty bar, then asks the worker for another attempt.
    ///
    /// A69/A13 — AND IT REFUSES ONCE THE FAILURE IS TERMINAL. Retry runs the same two passes over the same bytes
    /// through the same code, so a clip that has already failed the same way twice will fail that way again,
    /// having burnt a full recognition sweep to get there. The tile draws no button in that state; this guard is
    /// the second half of the same statement, so no other caller can re-open the loop.
    ///
    /// A91 (fail-loud): with no re-render route bound this REFUSES — trap + false — BEFORE clearing the
    /// failure, so the notice stays up rather than being wiped over a no-op that enqueued nothing.
    @discardableResult
    func retryRender(id: UUID) -> Bool {
        guard renderFailures[id] != nil, !terminalRenderFailures.contains(id) else { return false }
        guard let requestReRender else {
            if !isRunningUnderXCTest {
                assertionFailure("retryRender(\(id)): no re-render route is bound — the failure notice stays up")
            }
            return false
        }
        renderFailures[id] = nil
        // A91 — a Retry of a failed RE-development is itself a re-development: the developing chrome must
        // mount for it exactly as it did for the ask it retries. A `.rendering` frame's chrome keys on its
        // own state and needs no entry here. Deliberately NOT re-journaled: a kill mid-retry re-seeds the
        // failure overlay from the pocket and Retry is offered again — the A69/A13 manual-retry rule, never
        // an automatic re-run against whatever failed.
        if let frame = frames.first(where: { $0.id == id }), frame.isVideo, !frame.isRendering {
            reDevelopingIDs.insert(id)
        }
        requestReRender(id)
        return true
    }

    // MARK: - A-T91: "Render again" — re-develop a finished clip from its sealed original

    /// Sealed-original presence by frame id, answered once per item per session. The store's answer costs a
    /// sidecar decrypt plus a file stat, and the toolbar asks on every chrome rebuild — while the answer can
    /// only change by the item leaving the table (`shred` deletes the whole item, and the frame lookup in
    /// `canRenderAgain` fails first). So one honest read, remembered.
    private var sealedOriginalVideoKnown: [UUID: Bool] = [:]

    /// MAY "RENDER AGAIN" BE OFFERED FOR THIS FRAME AT ALL? The HIDDEN gate, not the busy gate — a frame this
    /// refuses has no re-render path, and the toolbar does not vend the action for it (hidden by founder
    /// decision, unlike the stills-only edit tools' disable-with-reason: those tools exist for the medium and
    /// are refused; this path does not exist for a still, and a permanently disabled control would be a
    /// mystery that never resolves).
    ///
    /// YES for a developed clip or Live Photo whose sealed original is still in the pocket. NO for:
    ///   * a STILL — a still is corrected in place through `renderPipeline` (a CGImage re-obscure of the
    ///     recorded face decisions); there is no worker pass over a still and no Pass-1/Pass-2 verdict
    ///     machinery to re-apply, so "the same sealed-original re-render path" genuinely does not exist;
    ///   * a clip still on its FIRST render (`.rendering`) — the render it would ask for is the one running;
    ///   * a developed LEGACY clip with no sealed timeline (pre-#665, `videoTracks` nil) — the worker's
    ///     re-render contract requires the sealed timeline and refuses its absence loudly
    ///     (`sealedTimelineMissing`), so offering a button that can only fail would be worse than absence;
    ///     the same founder call as the still's;
    ///   * an item whose sealed original is gone (a torn pocket) — fail-closed, per `hasSealedOriginalVideo`.
    func canRenderAgain(_ id: UUID) -> Bool {
        guard let frame = frames.first(where: { $0.id == id }), frame.isVideo, !frame.isRendering,
              frame.videoTracks != nil else {
            return false
        }
        if let known = sealedOriginalVideoKnown[id] { return known }
        let present = store.hasSealedOriginalVideo(id)
        sealedOriginalVideoKnown[id] = present
        return present
    }

    /// IS A RENDER OF THIS CLIP ALREADY OWED? The BUSY gate — the toolbar disables the action on a yes (with
    /// the reason floated on a refused tap), and `renderAgain` refuses behind it, so a second tap during a
    /// render is a no-op rather than a second identical pass queued behind the first (`VideoRenderWorker.
    /// enqueue` de-duplicates against its waiting queue but deliberately not against the render in flight).
    ///
    /// Three sources, in trust order: the photographer's own PAUSE (their set-aside must not be restarted
    /// behind them — the resume control owns that, exactly the A72 rule); the published in-flight id (the
    /// mirror that drives the repaint); and the worker's own lock-guarded queue (`isRenderOutstanding`),
    /// which closes the main-actor-hop window the mirror leaves open.
    func isRenderAgainBusy(_ id: UUID) -> Bool {
        if pausedRenders.contains(id) { return true }
        if renderInFlightID == id { return true }
        return isRenderOutstanding?(id) ?? false
    }

    /// "RENDER AGAIN" — put the clip through the developer once more, from the SEALED ORIGINAL, with the
    /// verdicts it already has. MUTATES NOTHING: unlike `showAnywayTrack` / `obscureTrack` (which persist an
    /// edited timeline and then re-enqueue), this only re-enqueues. The worker's pump finds the sealed render
    /// movie plus the sealed timeline and hands the timeline back as a `timelineOverride`, so Pass 1 never
    /// re-runs and Pass 2 re-renders from the sealed encrypted original — re-applying the CURRENT
    /// verdict-application rules (the A87 corroboration floor and bridge) to the sealed record. That is the
    /// whole point: a clip rendered before a rules fix landed carries the old rules in its pixels, and
    /// nothing else re-enqueues an already-finished render.
    ///
    /// Completion arrives through the ordinary path — `applyVideoRender` refreshes the poster and bumps the
    /// render revision so every playback surface reloads — and the A87/A82F diag line fires as it does for
    /// any render. Returns false (and enqueues nothing) when the action is not offered for this frame or a
    /// render of it is already owed.
    @discardableResult
    func renderAgain(id: UUID) -> Bool {
        guard canRenderAgain(id), !isRenderAgainBusy(id) else { return false }
        // A91 (fail-loud): no re-render route bound means the ask CANNOT be enqueued — refuse (trap + false)
        // rather than report success after a no-op, which is precisely the dead-button shape A-T93 failed on.
        guard let requestReRender else {
            if !isRunningUnderXCTest {
                assertionFailure("renderAgain(\(id)): no re-render route is bound — refusing the ask")
            }
            return false
        }
        // A fresh ask puts down the previous attempt's failure notice, exactly as `retryRender` does — work
        // is genuinely under way again, so the overlay must not keep reporting the attempt this replaces.
        renderFailures[id] = nil
        // A91 — the session truth the developing chrome keys on, set BEFORE the enqueue so the treatment is
        // mounted from the first instant of the ask (queue wait included), never only once ticks arrive.
        reDevelopingIDs.insert(id)
        // A91 — JOURNAL the ask before enqueueing it, so a process death between here and the render landing
        // cannot silently forget it: the launch drain re-enqueues journaled asks (`reRendersOwedOnLaunch`)
        // exactly as it re-enqueues `.rendering` items. Journal first — the reverse order could lose an ask
        // that was already in the worker's queue. A journal-write failure does not refuse the ask (the
        // in-memory ask is enqueued and valid for this run); it is logged loud because what failed is the
        // kill-insurance, and pretending otherwise would be a silent fallback.
        do { try store.setReRenderOwed(id: id) } catch {
            print("[LightTable] renderAgain: could not journal the owed ask for \(id): \(error). "
                  + "The ask runs now but will not survive a process death.")
        }
        requestReRender(id)
        return true
    }

    /// Record a real render-progress tick for a still-rendering OR re-developing frame (X46 / A91). Ignores
    /// ticks for frames that are neither — flipped, shredded, or a re-development that already ended — so a
    /// late worker callback can't resurrect a stale bar. The `.rendering`-only guard this replaces is the
    /// traced A91 tick drop: a DEVELOPED clip re-rendering is `.undecided`, so every one of its ticks was
    /// discarded and the A46/A47 bar + phase captions had nothing to draw. The frame counts are stored only
    /// when the worker could estimate a total (`totalFrames > 0`); otherwise the tile keeps the bar with no
    /// frame caption.
    func updateRenderProgress(id: UUID, phase: VideoRenderPhase, fraction: Double,
                              currentFrame: Int = 0, totalFrames: Int = 0) {
        guard frames.contains(where: { $0.id == id && ($0.state == .rendering || reDevelopingIDs.contains(id)) })
        else { return }
        // A real tick means a retry is under way — drop any previous failure so the tile stops offering Retry
        // while work is actually happening.
        if renderFailures[id] != nil { renderFailures[id] = nil }
        renderProgress[id] = min(1, max(0, fraction))
        // A47 — the phase is stored on EVERY tick, including one with no frame estimate. It is what the caption
        // names, and it is the only thing here that distinguishes the raw Pass-1 preview from the obscured one.
        renderPhases[id] = phase
        if totalFrames > 0 {
            renderFrameCounts[id] = (current: min(max(currentFrame, 0), totalFrames), total: totalFrames)
        }
    }

    /// Whether a frame is a playable video (a video whose render is already produced — `.rendering` items are not
    /// yet playable). Drives the in-loupe play affordance.
    func isPlayableVideo(_ id: UUID) -> Bool {
        frames.first(where: { $0.id == id }).map { $0.isVideo && !$0.isRendering } ?? false
    }

    /// Append a just-captured VIDEO as a `.rendering` placeholder frame (the store already sealed its original
    /// movie via `putRenderingVideo`). It shows the content-free `placeholder` tile and is EXCLUDED from the
    /// interactive negatives / kept sets — so it can never be kept, developed, published, or opened — until the
    /// background render worker produces its obscured poster and calls `applyVideoRender` to flip it to
    /// `.undecided`. Counted in `onTableCount` (`visibleFrames`) the instant it lands, so the badge reflects the
    /// in-flight video. Mirrors `appendPersisted`'s thumbnail-only, no-reload discipline.
    func appendRenderingVideo(id: UUID, placeholder: CGImage, createdAt: Date = Date(),
                              displayOrder: Double? = nil, clickRefs: [UUID] = [],
                              isLivePhoto: Bool = false) {
        let order = displayOrder
            ?? PocketOrder.appendOrder(after: frames.map(\.displayOrder), now: createdAt.timeIntervalSince1970)
        let item = PocketItem(id: id, thumbnail: EncryptedPocketStore.thumbnail(of: placeholder),
                              state: .rendering, createdAt: createdAt, faces: [], displayOrder: order,
                              clickRefs: clickRefs, styleToken: nil, isVideo: true,
                              isLivePhoto: isLivePhoto)
        frames.append(LightTableFrame(item))
        frames.sort { $0.displayOrder < $1.displayOrder }
        clampIndex()
    }

    /// Flip a `.rendering` video frame to `.undecided` once the background worker has produced its obscured render
    /// (the store is already updated by `setVideoRender`). The frame adopts the obscured POSTER's thumbnail + the
    /// face set and enters the reviewable negatives strip; its full render + render movie are fetched on demand
    /// from the pocket. A no-op if the frame is gone (shredded while rendering). @MainActor: mutates `frames`.
    func applyVideoRender(id: UUID, poster: CGImage, faces: [FaceRecord],
                          timeline: VideoTrackTimeline? = nil) {
        guard let i = frames.firstIndex(where: { $0.id == id }) else { return }
        frames[i].thumbnail = EncryptedPocketStore.thumbnail(of: poster)
        frames[i].faces = faces
        frames[i].state = .undecided
        frames[i].render = nil   // the full render + render movie hydrate on demand from the pocket
        if let timeline { frames[i].videoTracks = timeline }
        renderProgress[id] = nil   // X46 — the in-place render bar is done; drop its progress entry
        renderFrameCounts[id] = nil   // X46 — and its frame-count caption
        renderPhases[id] = nil   // A47 — and the sweep it was in; there is no sweep once it is developed
        renderFailures[id] = nil   // A13 — a retry that succeeded clears the error state with it
        // A69/A13 — and the terminal mark with it. A clip that has now rendered is not a clip that cannot be
        // rendered, and leaving the mark would make its next, unrelated failure look like a repeat.
        terminalRenderFailures.remove(id)
        // A91 — the re-development this render answers is no longer owed: the developing chrome unmounts on
        // this same publish, which IS the developed flip. The journaled ask was already cleared on disk by
        // the worker's `setVideoRender` in the same seal.
        reDevelopingIDs.remove(id)
        // AN4 A19 — a NEW render movie now exists for this frame id. Bump the revision so every playback surface
        // holding the previous one reloads instead of early-returning on a matching frame id (see
        // `renderRevisions`). This is the ONLY bump: it is the one place a completed render reaches the session.
        renderRevisions[id] = renderRevision(of: id) + 1
        clampIndex()
    }

    /// Loupe key-photo pick for a Live Photo (#669 / D15). Scrubs the OBSCURED clip — never the original.
    /// `timeSeconds == nil` restores the default full-res shutter still when one exists. Updates the
    /// in-memory frame + pocket sidecar; the next develop uses the new key still (movie-res when picked).
    ///
    /// Does NOT overwrite the pocket `renderBlob` (full-res obscured shutter / poster) — develop extracts
    /// a movie-res frame when `keyPhotoTimeSeconds` is set, so restoring the shutter default stays cheap.
    @discardableResult
    func setKeyPhoto(id: UUID, timeSeconds: Double?) -> Bool {
        guard let i = frames.firstIndex(where: { $0.id == id }), frames[i].isLivePhoto else { return false }
        do {
            // Extract BEFORE persisting a movie-res key so we never leave transport on a key index
            // while the resting still is still the shutter poster (device 2082 AN-T4 B — slider at key,
            // plate on original until the scrub layer is touched).
            if let timeSeconds {
                let still = try Self.keyStillFromRenderMovie(store: store, id: id, at: timeSeconds)
                try store.setKeyPhoto(id: id, timeSeconds: timeSeconds)
                frames[i].keyPhotoTimeSeconds = timeSeconds
                frames[i].keyPhotoIsFullResShutter = false
                frames[i].thumbnail = EncryptedPocketStore.thumbnail(of: still)
                frames[i].render = still
            } else {
                try store.setKeyPhoto(id: id, timeSeconds: nil)
                frames[i].keyPhotoTimeSeconds = nil
                frames[i].keyPhotoIsFullResShutter = true
                // Restore loupe / strip preview from the preserved full-res render blob.
                frames[i].render = nil
                if let poster = try? store.decryptRender(id) {
                    frames[i].thumbnail = EncryptedPocketStore.thumbnail(of: poster)
                    frames[i].render = poster
                }
            }
            return true
        } catch {
            lastError = "Couldn't set the key photo. Nothing was changed."
            print("[LightTable] setKeyPhoto failed for \(id): \(error)")
            return false
        }
    }

    /// Show-anyway = A on a video track (#669): editorial whole-clip reveal for develop-to-Photos (stills
    /// parity). Does NOT assert roster identity — Stream publish re-obscures (Layer-2 consent hard).
    /// Persists the updated timeline and re-enqueues a re-render from the sealed original when a worker
    /// is available; otherwise updates the poster faces only (tests / headless).
    ///
    /// REACHED FROM the strip's "Who is this?" menu via `setDetectedFaceHidden` -> `setVideoTrackHidden`. It was
    /// written for #669 and left unwired for several builds, which is why revealing a person in a clip was
    /// unreachable on every surface.
    @discardableResult
    func showAnywayTrack(id: UUID, trackID: UUID, reRender: ((UUID) -> Void)? = nil) -> Bool {
        guard let i = frames.firstIndex(where: { $0.id == id }),
              var timeline = frames[i].videoTracks else { return false }
        timeline = timeline.applyingEditorialReveal(trackID: trackID)
        do {
            try store.setVideoTracks(id: id, timeline: timeline)
            frames[i].videoTracks = timeline
            // Update poster faces immediately so the strip + loupe reflect the editorial reveal.
            frames[i].faces = Self.refreshedPosterFaces(frames[i].faces, from: timeline)
            // A91 — a #669 correction re-renders this DEVELOPED clip from its sealed original, so the ask
            // must wear the developing treatment from this same accept (queue wait included), exactly as a
            // "Render again" ask does — this was the path the A91 invisibility survived on. Only when a
            // worker route is actually handed in: a headless call (tests, no worker) runs nothing, and
            // chrome mounted for it would freeze a lie onto the tile. Deliberately NOT journaled: across a
            // kill the timeline EDIT above is already persisted, only the automatic re-run is lost — the
            // honest limit documented at `markRenderPausedForBackground`.
            if reRender != nil { reDevelopingIDs.insert(id) }
            reRender?(id)
            return true
        } catch {
            lastError = "Couldn't show that person in this clip. Nothing was changed."
            print("[LightTable] showAnywayTrack failed for \(id): \(error)")
            return false
        }
    }

    /// The REVERSE of `showAnywayTrack` — re-blur a whole track the photographer had revealed (#669 / AH33
    /// parity). Mirrors it exactly: persist the updated timeline, refresh the poster faces, re-enqueue the
    /// re-render from the sealed original.
    ///
    /// THIS SHIPS BECAUSE A ONE-WAY REVEAL IS A TRAP. `VideoTrackTimeline.applyingEditorialObscure` existed with
    /// no wrapper and no caller, so once a clip's track was revealed there was no way back to blurred — in a
    /// privacy product, an action you cannot undo is worse than one you cannot reach.
    ///
    /// Like stills AH33, re-blurring DROPS identity: `applyingEditorialObscure` clears `personID` / `personName`
    /// along with the reveal, so a blurred-then-revealed-then-blurred track never silently re-asserts who
    /// somebody was.
    @discardableResult
    func obscureTrack(id: UUID, trackID: UUID, reRender: ((UUID) -> Void)? = nil) -> Bool {
        guard let i = frames.firstIndex(where: { $0.id == id }),
              var timeline = frames[i].videoTracks else { return false }
        timeline = timeline.applyingEditorialObscure(trackID: trackID)
        do {
            try store.setVideoTracks(id: id, timeline: timeline)
            frames[i].videoTracks = timeline
            frames[i].faces = Self.refreshedPosterFaces(frames[i].faces, from: timeline)
            // A91 — same treatment mount as `showAnywayTrack`'s accept (see the comment there): the
            // correction's re-render must be visible from this instant, and only a bound worker route earns
            // the chrome. NOT journaled, same honest limit.
            if reRender != nil { reDevelopingIDs.insert(id) }
            reRender?(id)
            return true
        } catch {
            lastError = "Couldn't blur that person again in this clip. Nothing was changed."
            print("[LightTable] obscureTrack failed for \(id): \(error)")
            return false
        }
    }

    /// Re-state the POSTER face set after a whole-track edit (#669 reveal / re-blur), so the strip marker and the
    /// loupe reflect the new decision immediately rather than at the end of the background re-render.
    ///
    /// RECTS ARE NEVER RE-DERIVED HERE, and that is the whole point. The persisted poster faces live in the
    /// POSTER's pixel space: `VideoRenderWorker` maps them out of native movie space through `posterFaces` and,
    /// for a Live Photo, scales them again onto the full-res shutter still. A `VideoTrackObservation.rect` is raw
    /// NATIVE movie space, so rebuilding a face from `observations.first.rect` — which `showAnywayTrack` did
    /// while it had no callers, and nothing caught because nothing called it — drops a 90-degree-wrong box on
    /// every portrait clip and a wrong-scale box on every Live Photo. Nobody MOVED, so each existing poster rect
    /// is already exactly right; only the decision fields change.
    ///
    /// Faces with no matching track pass through UNTOUCHED (a manual mask, or a legacy nil-id face), and a track
    /// with no poster face — one first observed mid-clip — is not invented here: it was never on the poster, and
    /// the re-render is what produces it.
    ///
    /// The field rules are `VideoTrackTimeline.faces(onFrame:)`'s, read at the same poster frame index
    /// `posterFaces` uses, so the two can only ever agree.
    private static func refreshedPosterFaces(_ existing: [FaceRecord],
                                             from timeline: VideoTrackTimeline) -> [FaceRecord] {
        let posterFrame = timeline.tracks.flatMap(\.observations).map(\.frameIndex).min() ?? 0
        let backfill = timeline.continuityBackfill()
        return existing.map { face in
            guard let faceID = face.id,
                  let track = timeline.tracks.first(where: { $0.id == faceID }) else { return face }
            let editorial = track.editorialReveal == true
            let kept = (track.verdict == .keep || editorial)
                && !track.shouldObscure(onFrame: posterFrame, backfill: backfill)
            let identified = kept && !editorial && track.verdict == .keep
            let posterObservation = track.observations.first(where: { $0.frameIndex == posterFrame })
            // G12 — the same backfilled reading `faces(onFrame:)` mints, at the same poster frame, so the
            // two can only ever agree: a backfilled poster frame withholds its noise cosine and carries
            // the flag the dev chip renders as `bf` instead.
            let backfilled = identified && posterObservation
                .map { track.isBackfillBeneficiary($0, backfill: backfill) } == true
            var updated = face
            updated.isHidden = !kept
            updated.isMatch = identified
            updated.name = identified ? track.personName : nil
            updated.personID = identified ? track.personID : nil
            updated.editorialReveal = editorial ? true : nil
            // AI4 dev diagnostic: the track's cosine on the poster frame, match-gated like the name/personID,
            // so a video marker shows the score after the name in a developer build — withheld when the
            // poster frame is backfilled (G12), exactly as `faces(onFrame:)` withholds it.
            updated.similarity = identified && !backfilled ? posterObservation?.similarity : nil
            updated.backfilled = backfilled ? true : nil
            return updated
        }
    }

    /// Extract an upright still from the OBSCURED render movie at `timeSeconds` (key-photo scrub).
    /// MUST run off the main actor — uses `DispatchSemaphore.wait` around async image generation.
    nonisolated private static func keyStillFromRenderMovie(
        store: EncryptedPocketStore, id: UUID, at timeSeconds: Double
    ) throws -> CGImage {
        let data = try store.decryptRenderVideo(id)
        // A FRESH path per extraction (`LightTablePlaybackTemp`). The old `key-<id>.mov` was one path per
        // frame, so two concurrent key-still extractions of the same frame shared a file and the first
        // `defer` below deleted it out from under the second generator — the same collision class as OCD3.
        let tmp = LightTablePlaybackTemp.url(for: .keyStill, frameID: id, pathExtension: "mov")
        try data.write(to: tmp, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: tmp))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let time = CMTime(seconds: timeSeconds, preferredTimescale: 600)
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<CGImage, Error>!
        generator.generateCGImageAsynchronously(for: time) { image, _, error in
            if let image { outcome = .success(image) }
            else { outcome = .failure(error ?? StoreError.codec) }
            sem.signal()
        }
        sem.wait()
        return try outcome.get()
    }

    /// Decrypt a video frame's OBSCURED render movie to a temp `.mov` for playback (in-loupe AVPlayer). NEVER the
    /// sealed original (privacy / fail-closed). The caller plays it and deletes the temp on dismiss. Throws loud
    /// if the frame is not a rendered video (no render movie yet) or the decrypt fails.
    /// Every call returns a DISTINCT path — see `writeRenderMovieTemp`.
    /// Prefer `renderMovieTempFileURLOffMain` from UI paths — this sync form blocks the calling thread.
    func renderMovieTempFileURL(for id: UUID) throws -> URL {
        try Self.writeRenderMovieTemp(store: store, id: id)
    }

    /// UI path (X38): decrypt the obscured render movie OFF the main actor.
    func renderMovieTempFileURLOffMain(for id: UUID) async throws -> URL {
        let store = self.store
        return try await Task.detached(priority: .userInitiated) {
            try Self.writeRenderMovieTemp(store: store, id: id)
        }.value
    }

    /// Decrypt the OBSCURED render movie onto a temp path that is UNIQUE TO THIS CALL.
    ///
    /// It used to be `play-<frame id>.mov` — one path per frame, shared by every decrypt of that frame.
    /// Two independent readers exist for one frame (the film-strip controller and the loupe controller),
    /// plus several `syncStripEmbeddedVideo()` triggers that fire in the same beat on open, so whichever
    /// one tore down first unlinked the file another was playing: OCD3's dead transport, and the same
    /// symptom again on loupe close. Uniqueness removes the collision at its root — each reader holds its
    /// own file and owns its own deletion. Orphans left by a crash are reaped by
    /// `LightTablePlaybackTemp.sweepAtLaunch`; the holder's eager delete stays the primary mechanism.
    nonisolated private static func writeRenderMovieTemp(store: EncryptedPocketStore, id: UUID) throws -> URL {
        let data = try store.decryptRenderVideo(id)
        let url = LightTablePlaybackTemp.url(for: .play, frameID: id, pathExtension: "mov")
        try FileProtection.writeProtected(data, to: url)
        return url
    }

    /// X5 — build paired HEIC + MOV temps from the OBSCURED still + render movie for in-aperture
    /// `PHLivePhoto` preview. Same pairing spine as develop (`LivePhotoPairing`); NEVER the sealed original.
    /// Caller must shred both URLs after stop / leave centre / dismiss loupe.
    /// Prefer `livePhotoPreviewResourceURLsOffMain` from UI — pairing uses semaphore waits that deadlock
    /// the MainActor when nested inside a MainActor `Task` (X38).
    func livePhotoPreviewResourceURLs(for id: UUID) throws -> (still: URL, movie: URL) {
        guard let i = frames.firstIndex(where: { $0.id == id }), frames[i].isLivePhoto else {
            throw StoreError.itemNotFound(id)
        }
        return try Self.buildLivePhotoPreviewResources(
            id: id, store: store, keyPhotoTimeSeconds: frames[i].keyPhotoTimeSeconds)
    }

    /// UI path (X38): pair Live preview temps OFF the main actor.
    func livePhotoPreviewResourceURLsOffMain(for id: UUID) async throws -> (still: URL, movie: URL) {
        guard let i = frames.firstIndex(where: { $0.id == id }), frames[i].isLivePhoto else {
            throw StoreError.itemNotFound(id)
        }
        let keySeconds = frames[i].keyPhotoTimeSeconds
        let store = self.store
        return try await Task.detached(priority: .userInitiated) {
            try Self.buildLivePhotoPreviewResources(
                id: id, store: store, keyPhotoTimeSeconds: keySeconds)
        }.value
    }

    nonisolated private static func buildLivePhotoPreviewResources(
        id: UUID,
        store: EncryptedPocketStore,
        keyPhotoTimeSeconds: Double?
    ) throws -> (still: URL, movie: URL) {
        let movieData = try store.decryptRenderVideo(id)
        // A FRESH set of paths per call (`LightTablePlaybackTemp`). The old `live-prev-<id>.*` were one
        // set per frame, and the strip aperture and the loupe aperture prepare the same frame
        // independently — so whichever tore down first shredded the pair the other was previewing. Same
        // collision as the render-movie play path; same fix.
        let rawMovie = LightTablePlaybackTemp.url(for: .livePairSource, frameID: id, pathExtension: "mov")
        let pairedStill = LightTablePlaybackTemp.url(for: .livePair, frameID: id, pathExtension: "heic")
        let pairedMovie = LightTablePlaybackTemp.url(for: .livePair, frameID: id, pathExtension: "mov")
        // Obscured preview temps still carry clear-ish media — same NSFileProtectionComplete +
        // backup-exclusion posture as pocket / Stream receive temps (ADR-0005).
        try FileProtection.writeProtected(movieData, to: rawMovie)
        defer { try? FileManager.default.removeItem(at: rawMovie) }

        let contentId = UUID().uuidString
        let keyTime: CMTime
        let stillImage: CGImage
        if let seconds = keyPhotoTimeSeconds {
            keyTime = CMTime(seconds: seconds, preferredTimescale: 600)
            stillImage = try keyStillFromRenderMovie(store: store, id: id, at: seconds)
        } else {
            keyTime = .zero
            stillImage = try store.decryptRender(id)
        }
        try LivePhotoPairing.writePairedStill(stillImage, contentIdentifier: contentId, to: pairedStill)
        try LivePhotoPairing.writePairedMovie(from: rawMovie, contentIdentifier: contentId,
                                              keyPhotoTime: keyTime, to: pairedMovie)
        try assertPreviewTempProtection(pairedStill)
        try assertPreviewTempProtection(pairedMovie)
        return (pairedStill, pairedMovie)
    }

    /// Pairing helpers write via ImageIO / AVAssetWriter (no `.completeFileProtection` option), so
    /// re-assert the pocket posture after they land. Fail-loud if attributes cannot be set.
    nonisolated private static func assertPreviewTempProtection(_ url: URL) throws {
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: url.path)
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }

    // Mutators persist via the store, then patch the in-memory `frames` array in place rather than
    // calling `load()` — `load()` re-decrypts and re-decodes every frame on the main actor (O(table
    // size) per gesture). Patching keeps the visible state in sync without touching the disk-backed
    // frames that didn't change.

    func keep(_ id: UUID) throws {
        try store.stamp(id)
        if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].state = .stamped }
        // The kept frame just left the negatives strip (it now hangs on the line), so the strip shrank —
        // re-clamp `currentIndex` against the smaller `negativeFrames`.
        clampIndex()
    }

    /// KEEP ALL: stamp every still-undecided negative onto the drying line in one pass — the bulk form of
    /// `keep(_:)`. No card action wires this any more (the bulk Keep all / Develop buttons were removed, #20 — a
    /// keep is the per-photo swipe-down and a publish is the per-print flick); it is retained as the subject of a
    /// no-leak REGRESSION TEST (`LightTableSessionTests`), which asserts that a bulk keep writes NOTHING to
    /// Photos. Like a single keep it does NOT develop: nothing leaves the device, the encrypted originals stay in
    /// the pocket, and the develop-to-Photos happens only via the deliberate per-print flick (`saveToMyPhotos`).
    /// Reversible per-print via the existing take-back. Enumerates `negativeFrames` (undecided-only BY
    /// CONSTRUCTION — `keptFrames` and the mid-undo-window shreds are excluded), so a kept print is never
    /// re-stamped and a pending shred is left to finish. Fail-loud: a `stamp` throw propagates (matching the
    /// per-frame `keep`); the next reload reconciles.
    func keepAll() throws {
        let ids = negativeFrames.map(\.id)   // undecided-only by construction — the drying line is untouched
        guard !ids.isEmpty else { return }
        for id in ids {
            try store.stamp(id)
            if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].state = .stamped }
        }
        // The whole strip emptied onto the line; re-clamp `currentIndex` against the now-smaller `negativeFrames`.
        clampIndex()
    }

    func unkeep(_ id: UUID) throws {
        try store.unstamp(id)
        if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].state = .undecided }
        // The taken-back frame re-entered the negatives strip, so it grew — re-clamp (the caller then
        // sets `currentIndex` to the returned frame's slot to fly it back to centre).
        clampIndex()
    }

    /// SPLICE-WHERE-YOU-ARE take-back (issue #153 item 1): bring the kept print back into the negatives strip
    /// at a CHOSEN strip position rather than its original capture slot. The returning frame is spliced between
    /// the two negatives whose strip-order keys straddle `order` — so it lands adjacent to wherever the user is
    /// viewing — and that new `displayOrder` is PERSISTED (in memory + on disk via the store) so the curated
    /// order survives a reopen. `order` is computed by the caller from the surrounding negatives' keys
    /// (`PocketOrder.spliceOrder`). Returns the index the spliced frame now occupies in `negativeFrames`, so
    /// the host can fly it to centre.
    @discardableResult
    func unkeepSplice(_ id: UUID, order: Double) throws -> Int? {
        try store.unstamp(id)
        try store.setOrder(id, order)
        if let i = frames.firstIndex(where: { $0.id == id }) {
            frames[i].state = .undecided
            frames[i].displayOrder = order
        }
        // Re-sort so the spliced frame sits at its new strip position; the negatives projection follows.
        frames.sort { $0.displayOrder < $1.displayOrder }
        clampIndex()
        return negativeFrames.firstIndex(where: { $0.id == id })
    }

    /// The strip-order keys of the two negatives that would straddle a splice at `targetIndex` in the CURRENT
    /// `negativeFrames` (before the returning print joins): the key just below and just above the slot. The
    /// take-back uses these to compute the spliced `displayOrder` (issue #153 item 1) so the returning print
    /// lands between them. `targetIndex` is clamped to `[0, count]` — `count` means "after the last negative".
    func spliceNeighbourOrders(at targetIndex: Int) -> (lower: Double?, upper: Double?) {
        let negs = negativeFrames
        let i = min(max(0, targetIndex), negs.count)
        let lower = i > 0 ? negs[i - 1].displayOrder : nil
        let upper = i < negs.count ? negs[i].displayOrder : nil
        return (lower, upper)
    }

    /// Start the undo window: the frame leaves the strip but is not yet shredded.
    func requestShred(_ id: UUID) {
        pendingShred.insert(id)
        objectWillChange.send()
        clampIndex()
    }

    /// Undo: bring the frame back; nothing was destroyed.
    func cancelShred(_ id: UUID) {
        pendingShred.remove(id)
        objectWillChange.send()
    }

    /// The window elapsed: make the crypto-shred permanent.
    ///
    /// ALL-OR-NOTHING (no silent fallbacks). The store write happens FIRST; the model is only unwound once the
    /// original is really gone. A throw used to leave the session half-mutated — `pendingShred` had already
    /// released the id (so `visibleFrames` / `negativeFrames` counted the frame again) while `frames` still held
    /// it and NOTHING published, so the "discarded" photo silently reappeared on the strip on some later,
    /// unrelated render tick with no explanation. Now a failure leaves ONE consistent state and says so.
    ///
    /// ON FAILURE the original SURVIVED, so the frame stays on the table under management: the arm is released
    /// (the photo comes back to the strip — same unwind as `cancelShred`), `objectWillChange` is published
    /// EXPLICITLY so the surface reflects reality on this tick rather than an incidental later one (`pendingShred`
    /// is not `@Published`, which is why `requestShred` / `cancelShred` send by hand), and the error is rethrown
    /// so the caller can tell the user. This is fail-CLOSED, not a leak: the original survives inside the
    /// encrypted pocket, still governed by the Light Table — nothing escapes to Apple Photos.
    ///
    /// `StoreError.itemNotFound` is SUCCESS, not a failure. The sidecar holds the wrapped content key, so an
    /// already-missing sidecar means the crypto-shred is already effective (ADR-0008) — the blobs cannot be
    /// opened whether or not their bytes are still on disk. Reporting that as an error would strand a frame on
    /// the table whose original can never be decrypted again, which is strictly worse than dropping it. The
    /// store's own `journal.remove` / `blobs.delete` are existence-guarded and idempotent, so a re-shred of an
    /// already-shredded id never throws for that reason alone.
    func confirmShred(_ id: UUID) throws {
        do {
            try store.shred(id)
        } catch StoreError.itemNotFound {
            // Already crypto-shredded (no wrapped content key on disk) — fall through and unwind the model.
        } catch {
            // The original is still recoverable (IO, decrypt, file protection while locked, a failed journal
            // remove). Un-arm so the model is consistent, publish so the strip shows the photo's return NOW,
            // and hand the error up — the discard-path call sites surface it as the fail-loud banner.
            pendingShred.remove(id)
            objectWillChange.send()
            clampIndex()
            throw error
        }
        pendingShred.remove(id)
        frames.removeAll { $0.id == id }   // @Published — publishes the removal
        editHistory.drop(photoID: id)
        // A69/A13 — the failure state goes with the item it described. A cut clip that left its entries behind
        // would keep an unreachable id in two published sets for the life of the session.
        renderFailures[id] = nil
        terminalRenderFailures.remove(id)
        // A91 — and the owed re-development with it, same rule: the ask dies with the clip. The cut paths
        // already cleared this through `stopRenderForCut`; this is the destruction commit making sure no
        // other route to a confirmed shred can leave an unreachable id in a published set.
        reDevelopingIDs.remove(id)
        clampIndex()
    }

    /// Develop: print the grease-penciled keepers to Apple Photos (the store's commit).
    /// Keepers leave the table (originals shredded); undecided frames stay.
    /// Burn collapses each developed item's edit history (ADR-0035) — the store shreds the sidecar,
    /// so we only drop the in-memory maps here.
    ///
    /// VIDEO / LIVE PHOTO (video/Live-Photo spine + #669): a stamped Live Photo develops via
    /// `livePhotoSaver` (obscured still + paired movie); a stamped plain video via `videoSaver`
    /// (obscured render movie only — never the sealed original). Savers default from the still saver
    /// when it conforms (`PhotoLibrarySaver` does both). Missing savers fail loud in the store.
    func develop(using saver: PhotoSaving, videoSaver: VideoSaving? = nil,
                 livePhotoSaver: LivePhotoSaving? = nil) async throws {
        let burned = frames.filter { $0.state == .stamped }.map(\.id)
        // Resolve the signed-in account's email HERE (the leak-boundary caller) so the store stays Backend-free;
        // it becomes the developed photos' accountability stamp (ADR-0025).
        let email = await photographerEmail()
        try await store.commit(using: saver,
                               videoSaver: videoSaver ?? (saver as? VideoSaving),
                               livePhotoSaver: livePhotoSaver ?? (saver as? LivePhotoSaving),
                               photographerEmail: email)
        // Commit develops the stamped frames and shreds their originals; undecided frames stay — so
        // dropping the stamped frames from `frames` mirrors the store without a full reload.
        frames.removeAll { $0.state == .stamped }
        for id in burned { editHistory.drop(photoID: id) }
        clampIndex()
    }

    /// §13 My Photos band — save ONE frame's obscured render to Apple Photos (the leak boundary; the rename
    /// of the old develop-to-Photos action). Unlike `develop`, the frame STAYS on the table (you may also
    /// Publish it into a Click). Returns true on a successful save, false on any failure (fail-loud via the
    /// returned bool; the caller surfaces the loud caption). The provenance stamp is written on-device.
    /// Edit history is NOT cleared here — the encrypted original remains, so further pre-shred undo is
    /// still honest. History collapses on `develop` (stamped commit + shred) and on discard shred.
    func saveToMyPhotos(_ id: UUID, using saver: PhotoSaving, videoSaver: VideoSaving? = nil,
                        livePhotoSaver: LivePhotoSaving? = nil) async -> Bool {
        do {
            // Resolve the signed-in account's email at this leak-boundary caller for the accountability stamp
            // (ADR-0025); the store forwards it onto the provenance stamp without ever persisting it.
            let email = await photographerEmail()
            try await store.saveOneToPhotos(id, using: saver,
                                            videoSaver: videoSaver ?? (saver as? VideoSaving),
                                            livePhotoSaver: livePhotoSaver ?? (saver as? LivePhotoSaving),
                                            photographerEmail: email)
            return true
        } catch {
            lastError = "Couldn't save that photo to My Photos. Nothing was written."
            print("[LightTable] My Photos save failed for \(id): \(error)")
            return false
        }
    }

    /// The small thumbnail for a frame (for the flowing-river glyph render — the obscured pixels, never the
    /// raw original). nil if the frame is gone.
    func thumbnail(of id: UUID) -> CGImage? { frames.first(where: { $0.id == id })?.thumbnail }

    /// The original, for entering inspect / face-fix on a persisted frame.
    func original(of id: UUID) throws -> CGImage { try store.decryptOriginal(id) }

    /// The FULL-RES obscured render for a persisted frame, decrypted on demand (wave-lazy-render). The loupe and
    /// the animation snapshots use this when a frame's full render is not already hydrated. Never the raw
    /// original (privacy / fail-closed).
    func render(of id: UUID) throws -> CGImage { try store.decryptRender(id) }

    /// Persist a manual face-fix (re-obscured render + corrected faces). The store re-writes BOTH the full render
    /// blob and the thumbnail blob; here we patch the in-memory frame to match — the new thumbnail always (so the
    /// strip plate reflects the fix even when dehydrated) and the hydrated full render only if the frame is
    /// currently in-window (wave-lazy-render). A face-fix is always performed on the inspected frame, which is
    /// in-window, so the full render is normally patched too.
    func applyFaceFix(id: UUID, render: CGImage, faces: [ReviewFace], styleToken: String? = nil,
                      dof: Bool? = nil, dofTier: String? = nil) throws {
        // DURABLE IDENTITY (build-1518 lens ledger fix): a face-set rewrite must never silently drop a
        // recognised face's `personID`. Inherit the id a previous record for the SAME face carried (exact
        // identity continuation only), then fill any still-missing ids from the roster — the same two
        // fail-closed passes `load()` runs, so a persisted photo can only ever gain known identity here,
        // never lose it. A re-blurred face (`setHidden` cleared `isMatch`) is untouched by both passes.
        let previous = frames.first(where: { $0.id == id })?.faces ?? []
        let merged = FaceIdentityHydration.mergingLastKnownGoodIdentity(into: faces.map(FaceBridge.record),
                                                                        from: previous)
        let records = FaceIdentityHydration.hydrated(merged, roster: rosterMembersProvider()).faces
        // Resolve the style token ONCE, then use that SAME value for both the store write and the in-memory patch
        // below. It must not be re-derived down there: `setStyleOverride` calls us BEFORE it commits
        // `styleOverrides[id]`, so a second `effectiveStyle(for:)` would read the PREVIOUS style and rebuild the
        // very disk/memory skew this resolves (#837).
        let persistedStyleToken = styleToken ?? effectiveStyle(for: id).token
        try store.update(id, render: render, faces: records,
                         styleToken: persistedStyleToken,
                         dof: dof, dofTier: dofTier)
        if let i = frames.firstIndex(where: { $0.id == id }) {
            frames[i].thumbnail = EncryptedPocketStore.thumbnail(of: render)
            frames[i].faces = records
            // The token the store just recorded, mirrored onto the mounted frame — the frame is what the provenance
            // pill reads (`ProvenanceOverlaySummary` -> `frame.styleToken ?? legacyStyleToken`), so leaving it stale
            // rendered "(legacy)" over a photo whose disk record already held the real token, until a relaunch
            // reloaded it (#837). Display-only: the BAKED stamp reads the disk record via `ProvenanceStamp
            // .from(record:)` and was never wrong.
            frames[i].styleToken = persistedStyleToken
            if let dof { frames[i].dofApplied = dof }
            // Keep the hydrated full render in sync only when the frame is in-window (it holds one). If it is
            // dehydrated, leave it nil — the persisted disk render is the new one, and a future hydrate brings it.
            if frames[i].render != nil { frames[i].render = render }
        }
        // Reconcile the per-photo removal set from the persisted faces — the SINGLE place removedPhotos is kept
        // true, whatever path erased (or un-erased) a stranger (the loupe editor's persist-on-close, the
        // session's `removeStranger`). Removal rides the per-face `isRemoved` flag, so this derives it.
        if records.contains(where: { $0.isRemoved == true }) { removedPhotos.insert(id) } else { removedPhotos.remove(id) }
    }

    // MARK: - Per-photo edit undo stack (ADR-0035 Phase 2)

    /// Stack depth for the centred / inspected photo — drives the pill Undo badge. 0 => hidden.
    func editUndoDepth(for photoID: UUID) -> Int { editHistory.depth(for: photoID) }

    /// Whether photo-level edit Undo is available for this photo (distinct from shred-undo).
    func isEditUndoAvailable(for photoID: UUID) -> Bool { editHistory.isUndoAvailable(for: photoID) }

    private func persistEditOps(_ photoID: UUID, _ ops: [EditOp]) throws {
        try store.updateEditOps(photoID, editOps: ops)
        if let i = frames.firstIndex(where: { $0.id == photoID }) {
            frames[i].editOps = ops
        }
    }

    /// Record one Applied edit after a successful persist. Failures here surface `lastError` but do not
    /// roll back the already-persisted render (the pixels are correct; only history is incomplete — loud).
    private func recordAppliedEdit(_ op: EditOp, for photoID: UUID, checkpointRender: CGImage? = nil) {
        do {
            try editHistory.append(op, for: photoID, checkpointRender: checkpointRender,
                                   persist: persistEditOps)
        } catch {
            lastError = "Couldn't save the undo history for that edit. The change itself is kept."
            print("[LightTable] edit-history append failed for \(photoID): \(error).")
        }
    }

    /// Loupe-owned removal commit (ADR-0035): push a Removal op + pre-op checkpoint. Called after the
    /// loupe has already persisted the erased render via `applyFaceFix`.
    func recordLoupeRemoval(faceID: UUID, on photoID: UUID, checkpointRender: CGImage?) {
        recordAppliedEdit(.removal(id: UUID(), faceID: faceID), for: photoID,
                          checkpointRender: checkpointRender)
    }

    /// Clear op-list + checkpoints for one photo and persist the empty list (burn while the sidecar still exists).
    private func burnEditHistory(for photoID: UUID) throws {
        try editHistory.burn(photoID: photoID, persist: persistEditOps)
    }

    /// Photo-level Undo: restore the prior picture, then truncate the stack. Fail-closed: if the
    /// inverse re-derive / persist fails, the op-list and checkpoint stay intact (nothing was changed).
    ///
    /// THE LOUPE DOES NOT ROUTE THROUGH HERE — the host toolbar calls this directly while the loupe may be open
    /// drawing its own working copy of the SAME photo. Every op therefore rewrites state under a live view; the
    /// loupe adopts the result off the stack DEPTH (`LoupeEditStackResync`), because a `.removal` inverts into
    /// `frames[i].faces[].isRemoved` — which the loupe mirrors privately, so nothing else it watches moves.
    @discardableResult
    func undoEdit(on photoID: UUID) -> Bool {
        guard let peeked = editHistory.peekUndo(for: photoID) else { return false }
        let ok = applyInverse(of: peeked.op, on: photoID, checkpoint: peeked.checkpoint)
        guard ok else { return false }
        do {
            _ = try editHistory.commitUndo(photoID: photoID, persist: persistEditOps)
            Haptics.tap()
            return true
        } catch {
            // Pixels were restored but the truncated list failed to persist — loud. The in-memory
            // stack still holds the op until a later successful commit; next undo would re-apply.
            lastError = "Couldn't save the undo history. The picture was restored."
            print("[LightTable] edit-undo persist failed for \(photoID): \(error).")
            return true
        }
    }

    /// Re-derive the picture as it stood before `op` was Applied. Removal uses the pre-op checkpoint when
    /// present; otherwise re-renders from the encrypted original with the face un-removed.
    private func applyInverse(of op: EditOp, on photoID: UUID, checkpoint: CGImage?) -> Bool {
        switch op {
        case .doF(_, let enabled):
            // Undo flips DoF back. Use the internal path WITHOUT recording a new stack op.
            return setDepthOfField(!enabled, for: photoID, recordHistory: false)
        case .focusStroke(_, _, let previous), .blurStroke(_, _, let previous):
            return restoreDoFBrush(previous, for: photoID)
        case .style(_, _, let previousStyleToken):
            let previous = previousStyleToken.flatMap(ObscureStyle.init(token:))
            return setStyleOverride(previous, for: photoID, recordHistory: false)
        case .removal(_, let faceID):
            return undoRemoval(faceID: faceID, on: photoID, checkpoint: checkpoint)
        case .lensTweak:
            // Phase 2 does not yet emit lens tweaks; a restored legacy op is a no-op (loud).
            lastError = "That edit can't be undone yet."
            return false
        }
    }

    private func restoreDoFBrush(_ brush: PersonBrushMask?, for photoID: UUID) -> Bool {
        guard frames.contains(where: { $0.id == photoID }) else { return false }
        let original: CGImage
        do { original = try store.decryptOriginal(photoID) }
        catch {
            lastError = "Couldn't undo that edit. Nothing was changed."
            return false
        }
        let faces = (frames.first(where: { $0.id == photoID })?.faces ?? []).map(FaceBridge.face)
        let previousBrush = dofBrush[photoID]
        if let brush {
            dofBrush[photoID] = brush
        } else {
            dofBrush.removeValue(forKey: photoID)
        }
        let dofOn = isDepthOfField(photoID) || brush != nil
        let depth = dofOn ? (try? store.decryptDepthMap(photoID)) : nil
        guard let outcome = rerender(original: original, faces: faces,
                                     style: effectiveStyle(for: photoID), dof: dofOn,
                                     brush: brush, depthMap: depth) else {
            dofBrush[photoID] = previousBrush
            lastError = "Couldn't undo that edit. Nothing was changed."
            return false
        }
        do {
            try applyFaceFix(id: photoID, render: outcome.image, faces: faces, dof: dofOn,
                             dofTier: dofOn ? outcome.dofTier : nil)
            if dofOn { dofPhotos.insert(photoID) }
            return true
        } catch {
            dofBrush[photoID] = previousBrush
            lastError = "Couldn't undo that edit. Nothing was changed."
            return false
        }
    }

    private func undoRemoval(faceID: UUID, on photoID: UUID, checkpoint: CGImage?) -> Bool {
        // Instant path: restore the pre-removal checkpoint when still in memory.
        if let cached = checkpoint {
            var faces = (frames.first(where: { $0.id == photoID })?.faces ?? []).map(FaceBridge.face)
            if let i = faces.firstIndex(where: { $0.id == faceID }) {
                faces[i].isRemoved = false
                faces[i].isHidden = true
                faces[i].isMatch = false
            } else {
                faces.removeAll { $0.id == faceID }
            }
            do {
                try applyFaceFix(id: photoID, render: cached, faces: faces)
                return true
            } catch {
                lastError = "Couldn't undo that removal. Nothing was changed."
                return false
            }
        }
        // Cold-launch / evicted checkpoint: re-derive from the encrypted original (correct, slower).
        guard frames.contains(where: { $0.id == photoID }) else { return false }
        let original: CGImage
        do { original = try store.decryptOriginal(photoID) }
        catch {
            lastError = "Couldn't undo that removal. Nothing was changed."
            return false
        }
        var faces = (frames.first(where: { $0.id == photoID })?.faces ?? []).map(FaceBridge.face)
        if let i = faces.firstIndex(where: { $0.id == faceID }) {
            faces[i].isRemoved = false
            faces[i].isHidden = true
            faces[i].isMatch = false
        } else {
            faces.removeAll { $0.id == faceID }
        }
        guard let render = rerender(original: original, faces: faces,
                                    style: effectiveStyle(for: photoID), for: photoID) else {
            lastError = "Couldn't undo that removal. Nothing was changed."
            return false
        }
        do {
            try applyFaceFix(id: photoID, render: render, faces: faces)
            return true
        } catch {
            lastError = "Couldn't undo that removal. Nothing was changed."
            return false
        }
    }

    // MARK: - Per-photo obscure style (Obscure Styles v2, spec section 5 layer 4)

    /// The style THIS photo renders in: its pinned per-photo style if set, else the app default.
    func effectiveStyle(for id: UUID) -> ObscureStyle {
        styleOverrides[id] ?? AppSettings.storedObscureStyle(defaults: settingsDefaults)
    }

    // MARK: - Per-photo depth-of-field option (Obscure Styles spec section 4.1)

    /// Whether this photo currently renders with the fake depth-of-field option.
    func isDepthOfField(_ id: UUID) -> Bool { dofPhotos.contains(id) }

    /// THE ONE RENDER ROUTER every Light Table edit path uses (style override, manual mask, blur
    /// toggle, identify — and the loupe editor via this internal entry): routes through the DoF
    /// renderer when the photo's depth-of-field option is ON, else the plain obscurer — so a face
    /// edit or restyle can never silently drop (or gain) the lens look. nil = fail-closed: the
    /// caller changes and persists NOTHING.
    ///
    /// SYNCHRONOUS entry — fine for cheap restyles / DoF toggles. The LaMa erase path MUST use
    /// `rerenderOffMain` so the main actor stays free to paint the "Removing…" spinner (build 1568 F2).
    /// Decrypts Mode A capture-depth when DoF is on (fail closed to segmentation if absent/bad).
    func rerender(original: CGImage, faces: [ReviewFace], style: ObscureStyle,
                  for id: UUID, traceErase: (mask: CIImage, keptUnion: CIImage?)? = nil) -> CGImage? {
        let depth = isDepthOfField(id) ? (try? store.decryptDepthMap(id)) : nil
        return rerender(original: original, faces: faces, style: style,
                        dof: isDepthOfField(id), brush: dofBrush[id],
                        traceErase: traceErase, depthMap: depth)?.image
    }

    /// Internal sync entry with an explicit DoF flag / brush (used by `setDepthOfField` / `applyDoFBrush`
    /// before the session's published state has flipped). Same pipeline as the public router.
    /// Returns the image and (when DoF) the quality tier that burned for provenance `dofTier`.
    private func rerender(original: CGImage, faces: [ReviewFace], style: ObscureStyle,
                          dof: Bool, brush: PersonBrushMask? = nil,
                          traceErase: (mask: CIImage, keptUnion: CIImage?)? = nil,
                          depthMap: CaptureDepthMap? = nil) -> (image: CGImage, dofTier: String?)? {
        Self.renderPipeline(original: original, faces: faces, style: style,
                            dof: dof, brush: brush, traceErase: traceErase, depthMap: depthMap,
                            remover: remover, obscurer: obscurer, dofRenderer: dofRenderer)
    }

    /// OFF-MAIN twin of `rerender` (build 1568 F2). Runs the heavy CoreImage / LaMa erase + composite +
    /// obscure on a background executor so SwiftUI can paint `removalFlow.isRemoving` before the work
    /// blocks. Hop back to MainActor only to publish / persist. Same fail-closed contract: nil = refuse,
    /// nothing persisted.
    func rerenderOffMain(original: CGImage, faces: [ReviewFace], style: ObscureStyle,
                         for id: UUID, traceErase: (mask: CIImage, keptUnion: CIImage?)? = nil) async -> CGImage? {
        let dof = isDepthOfField(id)
        let brush = dofBrush[id]
        let depth = dof ? (try? store.decryptDepthMap(id)) : nil
        let remover = self.remover
        let obscurer = self.obscurer
        let dofRenderer = self.dofRenderer
        return await Task.detached(priority: .userInitiated) {
            Self.renderPipeline(original: original, faces: faces, style: style,
                                dof: dof, brush: brush, traceErase: traceErase, depthMap: depth,
                                remover: remover, obscurer: obscurer, dofRenderer: dofRenderer)?.image
        }.value
    }

    /// THE SHARED RENDER PIPELINE both the sync and off-main entries funnel through. Pure over its
    /// injected collaborators — no session / MainActor state — so `Task.detached` can run it safely.
    /// When DoF is on, `dofTier` is `"depth"` or `"seg"` for provenance; otherwise nil.
    nonisolated private static func renderPipeline(
        original: CGImage, faces: [ReviewFace], style: ObscureStyle,
        dof: Bool, brush: PersonBrushMask?,
        traceErase: (mask: CIImage, keptUnion: CIImage?)?,
        depthMap: CaptureDepthMap?,
        remover: any PersonRemoving, obscurer: any ImageObscuring,
        dofRenderer: any DepthOfFieldRendering
    ) -> (image: CGImage, dofTier: String?)? {
        // 1. REMOVAL (spec section 4.2): erase each removed stranger from the base FIRST, inpainting from the
        //    immutable original. Fail-closed: a removal that can no longer be honoured (segmentation now fails,
        //    too entangled, the model is gone) returns nil so the caller keeps the PRIOR render — an erased
        //    stranger must NEVER silently reappear un-removed. Composes with DoF + style below on the erased base.
        var base = original
        let removed = faces.filter { $0.isRemoved }
        if !removed.isEmpty {
            let keptRects = faces.filter { !$0.isHidden && !$0.isRemoved }.map(\.rect)
            for face in removed {
                switch remover.remove(targetFaceRect: face.rect, keptFaceRects: keptRects, from: base) {
                case .removed(let img): base = img
                case .refused:          return nil
                }
            }
        }
        // 1b. BRUSH-TRACED removal (person-removal v2, spec section 4.2): a person the detector MISSED, traced
        //     from a brushed ROI into a whole-body mask, erased through the mask entry (strict entanglement).
        //     Same fail-closed contract — a refusal aborts the whole render so nothing under-obscures. This is
        //     the FIRST erase of a traced person; the persisted synthesized removal face re-derives it (via the
        //     face-box path above) on a later restyle.
        if let traceErase {
            switch remover.remove(targetMask: traceErase.mask, keptUnionMask: traceErase.keptUnion, from: base) {
            case .removed(let img): base = img
            case .refused:          return nil
            }
        }
        // 2. The REMAINING faces (removed strangers dropped — they are gone, neither kept nor obscured): DoF or
        //    plain obscure over the erased base. An empty hidden set returns the erased base unchanged.
        let remaining = faces.filter { !$0.isRemoved }
        if dof {
            // AUTO-FIRST-THEN-BRUSH (spec section 4.1): with no brush engaged, keep every recognised person
            // sharp (auto). Once the user has brushed, keep ONLY the recognised people the brush resolves and
            // DROP the unbrushed recognised ones so they MELT into the bokeh as background (fail-closed
            // default-melt — coverage never shrinks below the safe default). Strangers stay in the set as
            // hidden faces so the renderer's conditional stranger-obscure still runs; a stranger is NEVER
            // keepable, so the brush can never make one sharp. An empty brush (no dab landed) is treated as
            // auto so a stray tap can't blank the frame.
            let dofFaces: [ReviewFace]
            // ADR-0039 two-way Refine: strangers the SHARPEN brush touched keep their BODY sharp while their
            // face stays obscured. Resolved from the brush at render time (state rides in the DoF brush /
            // edit-op history — not separately persisted, per the deferred-persistence scope), so it re-derives
            // over the encrypted original on every re-render.
            var faceOnlyStrangerRects: [CGRect] = []
            if let brush, !brush.isEmpty {
                let candidates = remaining.filter { !$0.isRemoved }.map {
                    PersonBrushResolver.Candidate(id: $0.id, rect: $0.rect, isRecognised: !$0.isHidden)
                }
                let resolution = PersonBrushResolver.resolve(
                    brush: brush, candidates: candidates,
                    imageSize: CGSize(width: base.width, height: base.height))
                dofFaces = remaining.filter { $0.isHidden || resolution.keptFaceIDs.contains($0.id) }
                // The refined strangers stay in `dofFaces` as HIDDEN faces (head knocked out + obscured); their
                // rects ALSO go to the renderer's body-trace set so only the body returns sharp.
                faceOnlyStrangerRects = remaining
                    .filter { resolution.refinedToFaceOnlyIDs.contains($0.id) }
                    .map(\.rect)
            } else {
                dofFaces = remaining
            }
            guard let outcome = dofRenderer.render(original: base, faces: dofFaces.map(FaceBridge.record),
                                                   style: style, quality: .develop, depthMap: depthMap,
                                                   faceOnlyStrangerRects: faceOnlyStrangerRects) else {
                return nil
            }
            return (outcome.image, outcome.tier.rawValue)
        }
        let hiddenRects = remaining.filter { $0.isHidden }.map(\.rect)
        guard let image = obscurer.obscure(base, blurring: hiddenRects, style: style, quality: .develop) else {
            return nil
        }
        return (image, nil)
    }

    /// Turn the fake depth-of-field OPTION on/off for ONE photo (spec section 4.1): decrypt the
    /// original, re-render (DoF renderer on; plain obscurer off) with the SAME face set, persist
    /// render + flag, and pin the set. A deliberate per-photo act — never a default, never
    /// cascaded (spec section 2). Lossless up to the leak boundary: the encrypted original is
    /// untouched, so the option flips freely pre-develop; develop locks it. FAIL-CLOSED end to
    /// end: any failure changes + persists NOTHING and surfaces `lastError` — in particular a
    /// photo the instance segmenter cannot resolve simply REFUSES the option; it never ships an
    /// under-blurred or leaky render. Returns true on a successful persist (or a same-state no-op).
    @discardableResult
    func setDepthOfField(_ on: Bool, for id: UUID) -> Bool {
        setDepthOfField(on, for: id, recordHistory: true)
    }

    /// Internal DoF toggle. `recordHistory:false` is used by photo-level Undo so inverting a DoF op
    /// does not push a new stack entry.
    @discardableResult
    func setDepthOfField(_ on: Bool, for id: UUID, recordHistory: Bool) -> Bool {
        guard frames.contains(where: { $0.id == id }) else { return false }
        guard on != isDepthOfField(id) else { return true }
        // VIDEO ONLY (founder decision 2026-07-28) — the LAST backstop under the pill's gate and the host's
        // guards. A plain video has no still `original` (`originalBlob` is a phantom name never written for one),
        // so the decrypt below used to throw and surface "Couldn't re-render that photo. Nothing was changed." —
        // a storage accident blaming the photo instead of naming the rule. Refuse BEFORE the decrypt and say why.
        // Asked as `.focus`, so a Live Photo passes: it has a real original and renders its still half fine.
        // See `StillOnlyEditAvailability`.
        let mediaVerdict = StillOnlyEditAvailability.verdict(for: frames.first(where: { $0.id == id }))
        guard mediaVerdict.isAvailable(for: .focus) else {
            lastError = mediaVerdict.refusalHint(for: .focus)
            print("[LightTable] dof: refused for \(id) — media verdict \(mediaVerdict). No change.")
            return false
        }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't re-render that photo. Nothing was changed."
            print("[LightTable] dof: could not decrypt original for \(id): \(error). No change.")
            return false
        }
        let faces = (frames.first(where: { $0.id == id })?.faces ?? []).map(FaceBridge.face)
        let depth = on ? (try? store.decryptDepthMap(id)) : nil
        guard let outcome = rerender(original: original, faces: faces,
                                     style: effectiveStyle(for: id), dof: on,
                                     depthMap: depth) else {
            lastError = on ? "Depth of field isn't available for this photo."
                           : "Couldn't re-render that photo. Nothing was changed."
            print("[LightTable] dof: re-render failed for \(id) (on=\(on)). No change (fail-closed).")
            return false
        }
        do {
            try applyFaceFix(id: id, render: outcome.image, faces: faces, dof: on,
                             dofTier: on ? outcome.dofTier : nil)
            if on {
                dofPhotos.insert(id)
            } else {
                dofPhotos.remove(id)
                // Turning DoF off drops any brush correction — it only means anything while DoF is on.
                dofBrush.removeValue(forKey: id)
            }
            if recordHistory {
                recordAppliedEdit(.doF(id: UUID(), enabled: on), for: id)
            }
            return true
        } catch {
            lastError = "Couldn't save that change. Nothing was changed."
            print("[LightTable] dof: persist failed for \(id): \(error). No change persisted.")
            return false
        }
    }

    // MARK: - Mutually-exclusive edit modes (redesign 2026-07-08 — item 2)

    // Depth of field and person-Remove are the two per-photo edit MODES, and they are MUTUALLY EXCLUSIVE: you
    // are never in both. Each opens its own contextual sub-menu under the pill (mirroring the Styles rack), each
    // holding the shared touch-up brush as a menu button. Entering one cleanly tears the OTHER down — its mode,
    // its armed brush, and (for Remove) its guarded flow — so a stale brush/sub-menu from the other mode can never
    // linger. Styles is orthogonal and untouched here. These are the ONE place the switch is enforced, so the
    // view's pill buttons are thin calls and the exclusivity is unit-tested with no SwiftUI host.

    /// Whether the DEPTH-OF-FIELD edit mode is active for `id` — i.e. the photo carries the DoF option, which is
    /// also what surfaces its sub-menu. A thin alias over `isDepthOfField` so the view reads "mode" not "option".
    func isDepthOfFieldMode(_ id: UUID) -> Bool { isDepthOfField(id) }

    /// Apply Focus (X25) — first DoF commit. Disarms Remove UI only; keeps applied removals (X27 coexistence).
    @discardableResult
    func applyFocus(for id: UUID) -> Bool {
        chromeTargetPhotoID = id
        discardPendingFocusRefinements(for: id)
        dofBrushMode = false
        if removeMode || removeBrushMode {
            deactivateRemoveMode()
        }
        guard !isDepthOfField(id) else { return true }
        return setDepthOfField(true, for: id, recordHistory: true)
    }

    /// Toggle Refine focus brush (X25). Arming alone never pushes undo.
    func toggleDoFBrushMode() {
        if dofBrushMode {
            discardPendingFocusRefinements(for: chromeTargetPhotoID)
            dofBrushMode = false
        } else {
            guard let id = chromeTargetPhotoID, isDepthOfField(id) else { return }
            if removeMode || removeBrushMode {
                discardPendingRemoveBrush()
                deactivateRemoveMode()
            }
            focusRefineBaseline[id] = dofBrush[id]
            pendingFocusRefineIDs.remove(id)
            dofBrushMode = true
        }
    }

    /// Preview-only DoF brush stroke while Refine is armed (X25). Updates render without undo.
    @discardableResult
    func previewDoFBrush(_ brush: PersonBrushMask, for id: UUID) -> Bool {
        guard dofBrushMode, isDepthOfField(id) else { return false }
        if focusRefineBaseline[id] == nil {
            focusRefineBaseline[id] = dofBrush[id]
        }
        let ok = applyDoFBrush(brush, for: id, recordHistory: false)
        if ok {
            pendingFocusRefineIDs.insert(id)
            focusRefinePending = true
        }
        return ok
    }

    var hasPendingFocusRefinements: Bool {
        guard let id = chromeTargetPhotoID else { return false }
        return pendingFocusRefineIDs.contains(id)
    }

    /// Commit pending Refine strokes as one undo step (X25 Apply refinements).
    @discardableResult
    func applyFocusRefinements(for id: UUID) -> Bool {
        guard pendingFocusRefineIDs.contains(id), let brush = dofBrush[id] else { return false }
        let previous = focusRefineBaseline[id] ?? nil
        recordAppliedEdit(.focusStroke(id: UUID(), brush: brush, previous: previous), for: id)
        pendingFocusRefineIDs.remove(id)
        focusRefineBaseline.removeValue(forKey: id)
        focusRefinePending = !(chromeTargetPhotoID.map { pendingFocusRefineIDs.contains($0) } ?? false)
        return true
    }

    /// Discard pending Refine preview; restore baseline brush / render (X25 leave without Apply).
    func discardPendingFocusRefinements(for id: UUID?) {
        guard let id else { return }
        guard pendingFocusRefineIDs.contains(id) || focusRefineBaseline[id] != nil else {
            pendingFocusRefineIDs.remove(id)
            focusRefineBaseline.removeValue(forKey: id)
            return
        }
        let baseline = focusRefineBaseline[id] ?? nil
        pendingFocusRefineIDs.remove(id)
        focusRefineBaseline.removeValue(forKey: id)
        focusRefinePending = !(chromeTargetPhotoID.map { pendingFocusRefineIDs.contains($0) } ?? false)
        _ = restoreDoFBrush(baseline, for: id)
    }

    /// Toggle the DEPTH-OF-FIELD option for `id` (legacy helper / tests). Prefer `applyFocus` from L2.
    @discardableResult
    func toggleDepthOfFieldMode(for id: UUID) -> Bool {
        if isDepthOfField(id) {
            discardPendingFocusRefinements(for: id)
            dofBrushMode = false
            return setDepthOfField(false, for: id)
        }
        return applyFocus(for: id)
    }

    /// Arm Remove-person tap targeting (X27). Does NOT tear applied DoF. No undo.
    func armRemovePerson() {
        discardPendingFocusRefinements(for: chromeTargetPhotoID)
        dofBrushMode = false
        removeMode = true
        removeBrushMode = false
        discardPendingRemoveBrush()
    }

    /// Disarm Remove-person / erase brush UI without clearing applied removals.
    func disarmRemovePerson() {
        discardPendingRemoveBrush()
        deactivateRemoveMode()
    }

    /// Toggle erase brush (X27). Preview strokes only until Apply brush.
    func toggleRemoveBrushMode() {
        if removeBrushMode {
            discardPendingRemoveBrush()
            removeBrushMode = false
        } else {
            discardPendingFocusRefinements(for: chromeTargetPhotoID)
            dofBrushMode = false
            if !removeMode { removeMode = true }
            pendingRemoveBrushMask = PersonBrushMask()
            removeBrushPending = false
            removeBrushMode = true
        }
    }

    /// Accumulate a preview erase stroke (X27). No undo; no confirm yet.
    func previewRemoveBrushStroke(_ brush: PersonBrushMask) {
        guard removeMode, removeBrushMode else { return }
        pendingRemoveBrushMask = brush
        removeBrushPending = !brush.strokes.isEmpty
    }

    var hasPendingRemoveBrush: Bool { removeBrushPending }

    // MARK: - C19/C45 — the LOUPE's pending removal, published so the SHARED toolbar can host its confirm

    /// WHY THIS EXISTS. Carl on device, 2026-07-27: "If I'm in the strip and I erase somebody, I get the correct
    /// floating toolbar behavior — all the action buttons are in the actual menu. If I do it in the loupe, the
    /// button is outside of the menu." The strip was already right; the loupe raised its own arm-confirm ring and
    /// a Cancel ON THE GLASS, positioned by `RemovalFlowController.confirmFrame`.
    ///
    /// The root of that divergence was structural, not cosmetic: the loupe's resolved target lived in the
    /// editor's private `@State`, and the toolbar is hosted by `LightTableView` — so the shared Apply-brush tile
    /// could not confirm a target it could not see, and the loupe had no choice but to draw its own. These three
    /// properties are the seam that removes the choice. The PAYLOAD stays in the editor (it resolves against
    /// `editFaces`, the loupe's own working copy); only the facts the toolbar needs are published.
    ///
    /// This is the fifth defect of one shape on this branch — a fix applied where the bug was reported, with
    /// nobody checking the sibling surface (the stills-only gate, the tap leaks, the edit target, the erase
    /// confirm). `EraseConfirmHostingParityTests` asserts the two surfaces now answer the same.

    /// Something is resolved and awaiting confirm IN THE LOUPE. Distinct from `removeBrushPending`, which only
    /// says a stroke exists — this says the stroke resolved to a target.
    @Published private(set) var loupeRemovalPending: Bool = false

    /// The recognised person's name under that pending removal, or nil for a stranger / an undetected trace.
    /// Feeds the toolbar's named cue ("Tap again to remove Alex") so the loupe keeps the named confirm it always
    /// had — the strip now gets it too, because it resolves on finger-lift as well (C42).
    @Published private(set) var loupeRemovalTargetName: String?

    /// Raised by the toolbar's confirming tap; the loupe observes it and runs its own `confirmRemoval`. A token
    /// rather than a bool so two confirms in a row are distinguishable, and so the loupe cannot miss an edge.
    @Published private(set) var loupeRemovalConfirmToken: UUID?

    /// The loupe reports a resolved target (on finger-lift). `name` is nil for a stranger or a trace.
    func setLoupeRemovalPending(_ pending: Bool, targetName name: String?) {
        loupeRemovalPending = pending
        loupeRemovalTargetName = pending ? name : nil
        if !pending { loupeRemovalConfirmToken = nil }
    }

    /// The toolbar's confirming tap. Never erases here — the loupe owns the working copy and does the work.
    func requestLoupeRemovalConfirm() {
        guard loupeRemovalPending else { return }
        loupeRemovalConfirmToken = UUID()
    }

    /// Hand pending erase brush to the host for the existing resolve/confirm commit path.
    func takePendingRemoveBrushForCommit() -> PersonBrushMask? {
        guard removeBrushPending, let mask = pendingRemoveBrushMask, !mask.strokes.isEmpty else { return nil }
        pendingRemoveBrushMask = nil
        removeBrushPending = false
        return mask
    }

    func discardPendingRemoveBrush() {
        pendingRemoveBrushMask = nil
        removeBrushPending = false
    }

    /// Toggle REMOVE edit mode. Arming does NOT tear applied DoF (X27 sequential applied effects).
    func toggleRemoveMode(currentPhotoID: UUID?) {
        chromeTargetPhotoID = currentPhotoID
        if removeMode {
            disarmRemovePerson()
        } else {
            armRemovePerson()
        }
    }

    /// Fully leave Remove mode: clear the mode flag, the armed brush, the transient rejection notice, and any
    /// pending confirm. Shared by the mode switch + the toggle-off path.
    private func deactivateRemoveMode() {
        removeMode = false
        removeBrushMode = false
        removalRejectionNotice = nil
        stripPendingRemoval = nil
    }

    // MARK: - Depth-of-field "auto-first-then-brush" refine (Obscure Styles spec section 4.1)

    /// The recognised, keepable faces on a photo — the ones auto keeps sharp and the brush corrects
    /// (`!isHidden && !isRemoved`). The overlay seeds a dab over each so brush mode starts as a correction
    /// of auto, not a blank slate. A stranger (hidden) is deliberately absent — never keepable.
    func recognisedKeepableFaces(for id: UUID) -> [ReviewFace] {
        (frames.first(where: { $0.id == id })?.faces ?? [])
            .map(FaceBridge.face)
            .filter { !$0.isHidden && !$0.isRemoved }
    }

    /// Build resolver candidates from the working faces: recognised = `!isHidden && !isRemoved`. An
    /// already-removed face is not a candidate (it is gone). A hidden face is a stranger candidate so the
    /// resolver can REJECT a stroke that crosses it (never keeping it) and surface the gentle notice.
    private func brushCandidates(from faces: [ReviewFace]) -> [PersonBrushResolver.Candidate] {
        faces.filter { !$0.isRemoved }.map {
            PersonBrushResolver.Candidate(id: $0.id, rect: $0.rect, isRecognised: !$0.isHidden)
        }
    }

    /// The auto-kept brush seed for a photo (a dab over each recognised face), so the brush overlay opens
    /// ALREADY covering the recognised people — the user corrects auto rather than starting from scratch
    /// (spec section 4.1). Needs the image size; the caller passes the decrypted original's size, or the
    /// frame's stored render size as a fallback.
    func seedDoFBrush(for id: UUID, imageSize: CGSize) -> PersonBrushMask {
        PersonBrushResolver.seed(recognisedFaces:
            recognisedKeepableFaces(for: id).map {
                PersonBrushResolver.Candidate(id: $0.id, rect: $0.rect, isRecognised: true)
            }, imageSize: imageSize)
    }

    /// APPLY a brush correction to a photo's depth-of-field keep-set: resolve the brush against the faces,
    /// pin the brush (so every later edit re-renders through it), re-render keeping ONLY the resolved
    /// recognised people (everything else melts), and persist. DoF is turned ON if it wasn't (the brush is
    /// meaningless without it). FAIL-CLOSED end to end: a decrypt / render / persist failure changes and
    /// persists NOTHING and surfaces `lastError`; a brush that keeps NOBODY refuses (the option needs a
    /// sharp subject). A stranger the brush crossed is REJECTED — never kept — and the gentle notice fires.
    /// Returns true on a successful persist. Positive segmentation is judged on device; this logic is
    /// unit-tested with an injected renderer.
    @discardableResult
    func applyDoFBrush(_ brush: PersonBrushMask, for id: UUID) -> Bool {
        applyDoFBrush(brush, for: id, recordHistory: true)
    }

    /// Internal DoF brush apply. `recordHistory:false` is used for X25 Refine preview strokes.
    @discardableResult
    func applyDoFBrush(_ brush: PersonBrushMask, for id: UUID, recordHistory: Bool) -> Bool {
        guard frames.contains(where: { $0.id == id }) else { return false }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't re-render that photo. Nothing was changed."
            print("[LightTable] dof-brush: could not decrypt original for \(id): \(error). No change.")
            return false
        }
        let faces = (frames.first(where: { $0.id == id })?.faces ?? []).map(FaceBridge.face)
        let imageSize = CGSize(width: original.width, height: original.height)

        // Resolve up front so we can surface the stranger-guard notice and enforce the fail-closed
        // "keeps nobody" refusal BEFORE touching the render.
        let resolution = PersonBrushResolver.resolve(
            brush: brush, candidates: brushCandidates(from: faces.filter { !$0.isRemoved }),
            imageSize: imageSize)
        if resolution.didRefineStranger {
            // ADR-0039: sharpening a stranger no longer REFUSES — it narrows their extent to face-only. Honest
            // about what happened and what did not: the body returns, the face stays obscured (never a reveal).
            dofBrushRejectionNotice = "Their body's back — the face stays blurred."
        }
        guard !resolution.keepsNobody else {
            lastError = "Brush over the people you want to keep sharp."
            dofBrushRejectionNotice = "Brush over the people you want to keep sharp."
            print("[LightTable] dof-brush: brush kept nobody for \(id). No change (fail-closed).")
            return false
        }

        // Pin the brush so `rerender` keeps exactly this set, then render + persist through the ONE router.
        let previousBrush = dofBrush[id]
        dofBrush[id] = brush
        let depth = try? store.decryptDepthMap(id)
        guard let outcome = rerender(original: original, faces: faces,
                                     style: effectiveStyle(for: id), dof: true, brush: brush,
                                     depthMap: depth) else {
            dofBrush[id] = previousBrush   // roll back the pin — nothing was persisted (fail-closed)
            lastError = "Depth of field isn't available for this photo."
            print("[LightTable] dof-brush: re-render failed for \(id). No change (fail-closed).")
            return false
        }
        let render = outcome.image
        do {
            try applyFaceFix(id: id, render: render, faces: faces, dof: true,
                             dofTier: outcome.dofTier)
            dofPhotos.insert(id)
            if recordHistory {
                recordAppliedEdit(
                    .focusStroke(id: UUID(), brush: brush, previous: previousBrush),
                    for: id)
            }
            return true
        } catch {
            dofBrush[id] = previousBrush
            lastError = "Couldn't save that change. Nothing was changed."
            print("[LightTable] dof-brush: persist failed for \(id): \(error). No change persisted.")
            return false
        }
    }

    /// The brush fingerprint folded into the centre-plate / destination-lens render keys, so a brush
    /// correction invalidates the cached render EXPLICITLY (the same covenant `dofApplied` follows). 0
    /// when no brush is engaged for the photo — the identity is then unperturbed.
    func dofBrushFingerprint(for id: UUID) -> Int { dofBrush[id]?.fingerprint ?? 0 }

    // MARK: - Per-photo removal option (Obscure Styles spec section 4.2)

    /// Whether this photo currently carries at least one erased stranger.
    func isRemoved(_ id: UUID) -> Bool { removedPhotos.contains(id) }

    /// The strangers on this photo the removal tool may highlight — the hidden, not-yet-removed faces.
    /// (Brush-to-trace also targets recognised people via named confirm — build 1568 F3; those are not in this
    /// highlight set.) An already-erased stranger is gone. The tool-mode UI draws a highlight over each of these;
    /// the erase itself runs through `confirmStripRemoval` (strip) or the loupe's own removal overlay.
    func removableStrangers(for id: UUID) -> [ReviewFace] {
        (frames.first(where: { $0.id == id })?.faces ?? [])
            .map(FaceBridge.face)
            .filter { $0.isHidden && !$0.isRemoved }
    }

    // MARK: - Brush-to-trace removal targeting (person-removal v2, spec section 4.2)

    /// The candidate faces a "brush to remove" stroke resolves against (`RemovalBrushResolver`): recognised =
    /// `!isHidden && !isRemoved` (named-confirm path — build 1568 F3), strangers = hidden + not-yet-removed. An
    /// already-removed face is gone (not a candidate). Built from a working face set so the loupe can pass its
    /// live edit copy; the frame's persisted faces are the default.
    func removalCandidates(from faces: [ReviewFace]) -> [RemovalBrushResolver.Candidate] {
        faces.filter { !$0.isRemoved }.map {
            RemovalBrushResolver.Candidate(id: $0.id, rect: $0.rect, isRecognised: !$0.isHidden)
        }
    }

    /// Trace a brushed region into a whole-body removal target (spec section 4.2) — scopes person segmentation to
    /// the brushed ROI, snapping to the silhouette when confident else the smoothed brush region. nil (fail-
    /// closed) when nothing traceable is under the brush. DEVICE-TRUTH: real segmentation needs the iPhone.
    func traceRemoval(brush: PersonBrushMask, in image: CGImage) -> TracedRemoval? {
        removalTracer.trace(brush: brush, in: image)
    }

    /// The recognised-body union mask the removal entanglement gate protects (spec section 4.2): white over every
    /// recognised person's instance, so the strict gate refuses a trace that overlaps someone you're keeping. nil
    /// when nobody recognised is present (nothing to protect). DEVICE-TRUTH: real segmentation needs the iPhone.
    func recognisedBodyMask(in image: CGImage, recognisedRects: [CGRect]) -> CIImage? {
        recognisedRects.isEmpty ? nil : instanceMasker.keptUnionMask(in: image, keptFaceRects: recognisedRects)
    }

    /// Confirm + erase a filmstrip-resolved pending removal (#676 / build 1571). Stays on the strip — no loupe.
    /// Runs the heavy LaMa path OFF the main actor (spinner paints). On success arms the shared ~10s undo window
    /// with a strip-owned snapshot. Fail-closed: entanglement / decrypt / persist refuse with `lastError`.
    func confirmStripRemoval() async {
        let pending = stripPendingRemoval
        stripPendingRemoval = nil
        dismissNotice()
        guard let pending else { return }
        await removalFlow.withRemoving {
            switch pending {
            case .face(let photoID, let faceID):
                await eraseFaceOnStrip(faceID: faceID, photoID: photoID)
            case .trace(let photoID, let brush):
                await eraseTraceOnStrip(brush: brush, photoID: photoID)
            }
        }
    }

    /// Cancel a filmstrip pending confirm without erasing.
    func cancelStripRemoval() {
        stripPendingRemoval = nil
        removalRejectionNotice = nil
    }

    private func eraseFaceOnStrip(faceID: UUID, photoID: UUID) async {
        let original: CGImage
        do { original = try store.decryptOriginal(photoID) }
        catch {
            lastError = "Couldn't open that photo to remove someone. Nothing was changed."
            return
        }
        var faces = (frames.first(where: { $0.id == photoID })?.faces ?? []).map(FaceBridge.face)
        guard let i = faces.firstIndex(where: { $0.id == faceID }) else {
            lastError = "Couldn't find that person to remove. Nothing was changed."
            return
        }
        // THE UNDO CHECKPOINT IS THE FULL-RES RENDER OR NOTHING. It must never fall back to `displayRender`,
        // which yields the THUMBNAIL on a dehydrated frame — `undoRemoval` persists the checkpoint verbatim as
        // the restored render, so a thumbnail here would silently downgrade the photo to strip-plate resolution
        // on take-back. nil is the correct answer when the frame holds no full render: undo then re-derives from
        // the encrypted original (slower, always right).
        let preRender = frames.first(where: { $0.id == photoID })?.render
        faces[i].isRemoved = true
        faces[i].isHidden = false
        guard let out = await rerenderOffMain(original: original, faces: faces,
                                              style: effectiveStyle(for: photoID), for: photoID) else {
            lastError = "Can't remove that person cleanly — they're too close to someone you're keeping, or removal isn't available."
            return
        }
        do {
            try applyFaceFix(id: photoID, render: out, faces: faces)
            // ADR-0035: removal is a stack op; take-back is photo-level Undo (no 10s countdown).
            let opID = UUID()
            recordAppliedEdit(.removal(id: opID, faceID: faceID), for: photoID,
                              checkpointRender: preRender)
            Haptics.shutter()
        } catch {
            lastError = "Couldn't save that change. Nothing was changed."
        }
    }

    private func eraseTraceOnStrip(brush: PersonBrushMask, photoID: UUID) async {
        let original: CGImage
        do { original = try store.decryptOriginal(photoID) }
        catch {
            lastError = "Couldn't open that photo to remove someone. Nothing was changed."
            return
        }
        guard let traced = traceRemoval(brush: brush, in: original) else {
            lastError = "Couldn't find a person there to remove. Try brushing over them again."
            return
        }
        let faces = (frames.first(where: { $0.id == photoID })?.faces ?? []).map(FaceBridge.face)
        // Full-res render or nil — never the thumbnail `displayRender` falls back to. See `eraseFaceOnStrip`.
        let preRender = frames.first(where: { $0.id == photoID })?.render
        let recognisedRects = faces.filter { !$0.isHidden && !$0.isRemoved }.map(\.rect)
        let keptUnion = recognisedBodyMask(in: original, recognisedRects: recognisedRects)
        guard let out = await rerenderOffMain(original: original, faces: faces,
                                              style: effectiveStyle(for: photoID), for: photoID,
                                              traceErase: (traced.mask, keptUnion)) else {
            lastError = "Can't remove that person cleanly — they're too close to someone you're keeping, or removal isn't available."
            return
        }
        let synth = ReviewFace(rect: traced.bbox, isMatch: false, isHidden: false,
                               source: .manual, isRemoved: true)
        do {
            try applyFaceFix(id: photoID, render: out, faces: faces + [synth])
            let opID = UUID()
            recordAppliedEdit(.removal(id: opID, faceID: synth.id), for: photoID,
                              checkpointRender: preRender)
            Haptics.shutter()
        } catch {
            lastError = "Couldn't save that change. Nothing was changed."
        }
    }

    /// Set (or clear, with nil) the per-photo style: decrypt the original, re-obscure the SAME
    /// hidden-face set in the new style, persist render + token, and pin the map. Lossless up to the
    /// leak boundary: the encrypted original is untouched, so styles flip freely pre-develop.
    /// FAIL-CLOSED end to end: any failure changes + persists NOTHING (the previous render stands)
    /// and surfaces `lastError`. Returns true on a successful persist.
    @discardableResult
    func setStyleOverride(_ style: ObscureStyle?, for id: UUID) -> Bool {
        setStyleOverride(style, for: id, recordHistory: true)
    }

    @discardableResult
    func setStyleOverride(_ style: ObscureStyle?, for id: UUID, recordHistory: Bool) -> Bool {
        guard frames.contains(where: { $0.id == id }) else { return false }
        let previousToken = styleOverrides[id]?.token
        let effective = style ?? AppSettings.storedObscureStyle(defaults: settingsDefaults)
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't restyle that photo. Nothing was changed."
            print("[LightTable] style: could not decrypt original for \(id): \(error). No restyle.")
            return false
        }
        let faces = (frames.first(where: { $0.id == id })?.faces ?? []).map(FaceBridge.face)
        guard let render = rerender(original: original, faces: faces, style: effective, for: id) else {
            lastError = "Couldn't restyle that photo. Nothing was changed."
            print("[LightTable] style: re-obscure failed for \(id). No restyle (fail-closed).")
            return false
        }
        do {
            try applyFaceFix(id: id, render: render, faces: faces, styleToken: effective.token)
            if let style {
                styleOverrides[id] = style
            } else {
                styleOverrides[id] = nil
            }
            if recordHistory {
                recordAppliedEdit(
                    .style(id: UUID(), styleToken: style?.token, previousStyleToken: previousToken),
                    for: id)
            }
            return true
        } catch {
            lastError = "Couldn't save that style. Nothing was changed."
            print("[LightTable] style: persist failed for \(id): \(error). No restyle persisted.")
            return false
        }
    }

    /// Whether a frame can accept a strip-placed manual mask: a recognised id whose original is still decryptable
    /// AND — since 2026-07-27 — a STILL (`StillOnlyEditAvailability`). Pure read used by the view to gate the
    /// single-tap (so a tap on a frame we can't decrypt, or on motion media the mask could never reach, is a
    /// clean no-op, never a fake or a leak).
    func canPlaceManualMask(on id: UUID) -> Bool {
        StillOnlyEditAvailability.allows(frames.first(where: { $0.id == id }))
    }

    /// THE MANUAL-BLUR MEDIA GATE, resolved for one frame (founder decision 2026-07-27). Every manual-blur seam
    /// on this session runs it BEFORE touching the store, so a refusal names the RULE ("Photos only for now…")
    /// instead of the storage accident underneath it. Returns true when the edit may proceed; on a refusal it
    /// sets `lastError` to the founder-voice reason and returns false. A `.noPhoto` verdict carries no copy (the
    /// limit is "there is nothing here"), so it refuses silently — the callers all guard the id first anyway.
    ///
    /// WHY manual blur is gated at all: an edit persists through `applyFaceFix`, which writes `renderBlob` only
    /// and never `renderVideoBlob`. A hand-placed mask on a Live Photo therefore covers the still while develop
    /// ships the untreated movie beside it — and because manual blur is the fallback for a person the DETECTOR
    /// MISSED, that person has no track on the movie either, so they are fully visible there. See
    /// `StillOnlyEditAvailability` for the whole shape.
    private func allowManualBlur(on id: UUID) -> Bool {
        let verdict = StillOnlyEditAvailability.verdict(for: frames.first(where: { $0.id == id }))
        guard !verdict.isAvailable else { return true }
        if let hint = verdict.refusalHint(for: .manualBlur) { lastError = hint }
        print("[LightTable] manual blur: refused on \(id) — verdict \(verdict) (stills only).")
        return false
    }

    /// STRIP single-tap manual-obscure placement (Fix 3 — Carl's locked "option B"). Drops a COARSE manual mask
    /// AT THE TAPPED POINT on the frame WITHOUT opening the loupe, reusing the EXACT model the loupe uses so the
    /// loupe (on a later double-tap) edits the SAME persisted region:
    ///   1. decrypt the in-memory original (Flow A — never written),
    ///   2. reverse-detect a hidden, blur-only manual `ReviewFace` at `imagePoint` (the tiered `ManualFaceCapture`
    ///      chain — a real face there is snapped to, else a default ellipse; always obscures),
    ///   3. re-obscure the original with the full hidden-face set, and
    ///   4. persist the re-obscured render + faces via `applyFaceFix` (rewrites the render + thumbnail blobs).
    ///
    /// FAIL-CLOSED, end to end: a decrypt failure or a re-obscure failure places NOTHING and persists NOTHING —
    /// the clear original is never surfaced and the frame keeps its previous obscured render. The new mask is
    /// `isHidden: true` from birth (blur-only, no embedding — manual masks hide, they never recognise), so the
    /// placement can only ADD obscuring, never reveal a face. `imagePoint` is in FULL-RES image pixels — the
    /// caller un-projects the strip tap through the SAME aspect-fill the marker layer uses (AH32), so the mask
    /// lands under the finger inside the visible cropped region; the user fine-tunes position in the loupe
    /// (double-tap), where the same persisted region is already shown. Returns the NEW mask's id on success
    /// (AH16: the caller opens the loupe with it selected, so the dashed outline + handles appear), or nil on any
    /// fail-closed bail (the caller surfaces nothing extra; `lastError` carries the reason on a real failure).
    ///
    /// STILLS ONLY (founder decision 2026-07-27), refused BEFORE step 1. A Live Photo used to sail through here:
    /// the mask covered the still and develop shipped the untreated movie beside it, with the person the
    /// detector missed fully visible on play. A plain video refused only by accident, at the decrypt in step 1,
    /// with a message that blamed the photo. See `StillOnlyEditAvailability`.
    @discardableResult
    func placeManualMask(atImagePoint imagePoint: CGPoint, on id: UUID) -> UUID? {
        guard frames.contains(where: { $0.id == id }) else { return nil }
        guard allowManualBlur(on: id) else { return nil }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't open that photo to add a blur. Nothing was changed."
            print("[LightTable] strip place: could not decrypt original for \(id): \(error). No mask placed.")
            return nil
        }
        // Reverse-detect at the TAPPED point, reusing the loupe's tiered capture (snaps to a real face there if
        // present, else a default ellipse — always something obscured). The face is hidden + blur-only by
        // construction (`ManualFaceCapture` returns `.manual`, isHidden true), so this only ever adds obscuring.
        let newFace = manualCapture.face(atImagePoint: imagePoint, in: original)
        var faces = (frames.first(where: { $0.id == id })?.faces ?? []).map(FaceBridge.face)
        faces.append(newFace)
        guard let render = rerender(original: original, faces: faces,
                                    style: effectiveStyle(for: id), for: id) else {
            lastError = "Couldn't add the blur to that photo. Nothing was changed."
            print("[LightTable] strip place: re-obscure failed for \(id). No mask placed (fail-closed).")
            return nil
        }
        do {
            try applyFaceFix(id: id, render: render, faces: faces)
            return newFace.id
        } catch {
            lastError = "Couldn't save the blur to that photo. Nothing was changed."
            print("[LightTable] strip place: applyFaceFix failed for \(id): \(error). No mask persisted.")
            return nil
        }
    }

    /// Centre-placement fallback (AH32) — places the mask at the IMAGE CENTRE when no tap location is available
    /// (e.g. a non-spatial trigger). The strip tap path now passes the tapped image point to
    /// `placeManualMask(atImagePoint:on:)`; this preserves the prior centred behaviour for any caller without a
    /// location. Decrypts ONLY to read the image dimensions for the centre; a decrypt failure is the same
    /// fail-closed bail as the placement itself (nothing placed, `lastError` set). STILLS ONLY, refused before
    /// its own decrypt as well as inside `placeManualMask` — this path decrypts FIRST, so leaning on the
    /// placement's gate alone would still have opened the original on media the mask can never reach.
    @discardableResult
    func placeManualMaskCentered(on id: UUID) -> UUID? {
        guard frames.contains(where: { $0.id == id }) else { return nil }
        guard allowManualBlur(on: id) else { return nil }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't open that photo to add a blur. Nothing was changed."
            print("[LightTable] strip place: could not decrypt original for \(id): \(error). No mask placed.")
            return nil
        }
        let centre = CGPoint(x: CGFloat(original.width) / 2, y: CGFloat(original.height) / 2)
        return placeManualMask(atImagePoint: centre, on: id)
    }

    // MARK: - "Who is this?" correction on the live surface (item 52, PROTOCOL §4.7)

    /// The EXISTING roster members the inspect editor's "Who is this?" picker offers (id + name). Only ever
    /// existing people — there is NO "add a new person" entry — so a correction can only re-label among
    /// already-consented members and never mints a biometric for a non-consenting subject (§4.7 step 1).
    /// Empty when no correction collaborator is wired (the inspect editor then keeps the plain reveal toggle).
    func rosterMembers() -> [(id: UUID, name: String)] { rosterMembersProvider() }

    /// Identify a wrongly-obscured face as roster member `personID`, teaching that member's profile from the
    /// tapped face crop on the IN-MEMORY decrypted `original` (item 52, PROTOCOL §4.7). The exact ReviewQueue
    /// teach contract, run against the inspect editor's working copy: teach FIRST (its outcome gates the
    /// un-blur), then for every CONFIRMED-face outcome the caller un-blurs the face in this frame; the one
    /// exception is `.notConfirmed` (proximity guard, spec §14) where nothing is taught AND nothing is
    /// un-blurred. The un-blur lives in the editor (it owns `editFaces` / the re-obscure / the persist), so
    /// this returns only the outcome — the same enum `ReviewView` maps to its honest notes — and the editor
    /// drives the reveal + persist. A guarded no-op (`.noop`) when no correction collaborator is wired.
    func identify(faceRect: CGRect, in original: CGImage, asPersonID personID: UUID) -> ReviewQueue.IdentifyOutcome {
        guard let correction else { return .noop }
        let name = rosterMembersProvider().first(where: { $0.id == personID })?.name ?? ""
        // Teach against the in-memory original (Flow A — never written): crop -> confirm the tapped face ->
        // score -> align -> embed -> zero the crop -> fold into the member's set. The outcome decides whether
        // the editor un-blurs (every confirmed-face case) or leaves the blur in place (`.faceNotConfirmed`).
        switch correction.teach(personID: personID, faceRect: faceRect, in: original) {
        case .taught:           return .taughtAndUnblurred
        case .faceNotConfirmed: return .notConfirmed(name: name)
        case .storageFailed:    return .storageFailed(name: name)
        case .tooPoorToLearn, .unknownPerson:
            // `.unknownPerson` should never occur (the picker only offers existing members); reported the
            // same honest way rather than crashing (fail-loud, no silent swallow). Either way the profile was
            // not improved this time — but the face still un-blurs.
            return .unblurredOnly(name: name)
        case .tooSmallToLearn:
            // G10 — the identification-floor refusal (the menu already withholds roster names for a
            // sub-floor face; this is the service-side defence in depth). Un-blurred like
            // `.tooPoorToLearn`, reported apart so the note says "too far away", never "too blurry".
            return .unblurredOnlyTooSmall(name: name)
        }
    }

    // MARK: - "Who is this?" actions ORCHESTRATED on the STRIP (AH34a — manage faces in place, no zoom)

    /// STRIP "Blur / Unblur" on a DETECTED face (AH34a) — flip its obscure state and re-persist WITHOUT opening
    /// the loupe, reusing the EXACT fail-closed orchestration `placeManualMask` uses (decrypt the in-memory
    /// original — Flow A, never written; modify the face set; re-obscure via the obscurer; persist via
    /// `applyFaceFix`). The loupe's `toggleDetected` does the same against its own in-memory `editFaces`; this
    /// runs the same edit against the pocket frame so the strip menu can blur/unblur a face in place.
    ///
    ///   1. decrypt the in-memory original (Flow A — never written),
    ///   2. map the persisted faces to `ReviewFace`, find the DETECTED face whose rect == `faceRect`,
    ///   3. apply the AH33 rule via `ReviewFace.setHidden(hidden)` (blurring a matched face CLEARS name + isMatch;
    ///      revealing never touches identity),
    ///   4. re-obscure the original with the full hidden-face set, and
    ///   5. persist the re-obscured render + faces via `applyFaceFix`.
    ///
    /// FAIL-CLOSED, end to end: a decrypt failure or a re-obscure failure changes NOTHING and persists NOTHING —
    /// the clear original is never surfaced, the frame keeps its previous obscured render, and `lastError` carries
    /// the reason. Returns true on a successful persist, false (fail-closed, or no detected face at that rect)
    /// otherwise.
    ///
    /// STILL faces are matched by RECT (CGRect equality). A VIDEO frame is a different thing entirely and is
    /// branched off FIRST, before any still work: a clip has no still original to decrypt (`decryptOriginal`
    /// would throw on every video, which is exactly the defect this branch closes — the strip offered a
    /// photo-worded "Couldn't open that photo" on every clip), and its blur decisions live on whole TRACKS in
    /// the sealed `videoTracks` timeline, not on one poster rect. The video path therefore needs `faceID` — the
    /// poster `FaceRecord.id`, which for a track-backed face IS the track id (`VideoTrackTimeline.faces(onFrame:)`
    /// and `posterFaces` both mint `FaceRecord(id: track.id)`). `faceID` stays optional so every still call site
    /// is unchanged; on a video a nil / unresolvable id FAILS LOUD rather than guessing.
    ///
    /// THE BRANCH ASKS `isVideo`, NOT "does it have a timeline" (A35). Those diverge on a LEGACY clip, and the
    /// timeline test sent that clip down the still path — where a plain legacy clip threw the photo-worded error
    /// again, and a legacy LIVE PHOTO was worse than a wrong word: it HAS a decryptable still original
    /// (`setLivePhotoShutterStill`), so the still path succeeded and wrote a poster-only blur change the movie
    /// never honoured and the next re-render discarded. Asking the frame's real media kind routes every clip to
    /// the track path, which then refuses loudly when there are no tracks to act on.
    ///
    /// THE STILL PATH IS STILL MANUAL BLUR, AND STILL GATED (founder decision 2026-07-27). `allowManualBlur` runs
    /// on everything the video branch did NOT claim, BEFORE step 1, so a `.rendering` frame refuses with the rule
    /// named rather than dying at the decrypt. The two gates do not overlap and neither is redundant: the video
    /// branch owns every clip because a clip now has a REAL path (`setVideoTrackHidden` -> `showAnywayTrack` /
    /// `obscureTrack`, which re-enqueue the render movie, so the still/movie pair cannot disagree), and
    /// `StillOnlyEditAvailability` deliberately trusts `isLivePhoto` on its own even when a caller passes
    /// `isVideo: false` — so the gate below is also the backstop if a frame's two media flags ever disagree.
    @discardableResult
    func setDetectedFaceHidden(_ hidden: Bool, faceRect: CGRect, faceID: UUID? = nil, on id: UUID) -> Bool {
        guard frames.contains(where: { $0.id == id }) else { return false }
        // VIDEO FIRST — before the still-only gate and before `decryptOriginal`, neither of which has anything
        // to offer a clip: the gate would refuse the whole-track reveal that DOES work, and the decrypt has no
        // still original to hand back.
        if frames.first(where: { $0.id == id })?.isVideo == true {
            return setVideoTrackHidden(hidden, faceID: faceID, on: id)
        }
        guard allowManualBlur(on: id) else { return false }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't open that photo to change the blur. Nothing was changed."
            print("[LightTable] strip blur toggle: could not decrypt original for \(id): \(error). No change.")
            return false
        }
        var faces = (frames.first(where: { $0.id == id })?.faces ?? []).map(FaceBridge.face)
        // Match the DETECTED face under the marker by rect (CGRect equality), mirroring the strip hit-test that
        // opened this menu. A manual mask at the same rect is never the target — only a detected marker carries
        // the "Who is this?" menu.
        guard let i = faces.firstIndex(where: { $0.source == .detected && $0.rect == faceRect }) else {
            return false
        }
        // AH33 — `setHidden` carries the rule: BLURRING a recognised face clears its name + isMatch; revealing
        // never touches identity. So a blurred-then-unblurred face comes back as a visible unnamed face the user
        // can re-identify, never silently re-asserting an identity the user chose to obscure.
        faces[i].setHidden(hidden)
        guard let render = rerender(original: original, faces: faces,
                                    style: effectiveStyle(for: id), for: id) else {
            lastError = "Couldn't update the blur on that photo. Nothing was changed."
            print("[LightTable] strip blur toggle: re-obscure failed for \(id). No change (fail-closed).")
            return false
        }
        do {
            try applyFaceFix(id: id, render: render, faces: faces)
            return true
        } catch {
            lastError = "Couldn't save the change to that photo. Nothing was changed."
            print("[LightTable] strip blur toggle: applyFaceFix failed for \(id): \(error). No change persisted.")
            return false
        }
    }

    /// The VIDEO half of `setDetectedFaceHidden` — a clip's blur decisions are whole-TRACK, not per-poster-rect.
    ///
    /// THE ID IS THE ONLY KEY, AND THAT IS DELIBERATE. `faceID` is the tapped poster `FaceRecord.id`, which for a
    /// track-backed face IS the track id — `VideoTrackTimeline.faces(onFrame:)` and `posterFaces` both mint
    /// `FaceRecord(id: track.id)`, and the loupe's marker router leans on the same equality. There is NO rect
    /// fallback here and there must never be one: a legacy sidecar can carry `FaceRecord.id == nil`, in which case
    /// `FaceBridge.face` mints a fresh unrelated id, so rect-matching a nil-id face against a track would be a
    /// guess. In a product whose whole promise is that the wrong child is never revealed, a guess is the worst
    /// possible outcome — so an unresolvable id FAILS LOUD and changes nothing.
    ///
    /// The reveal is `showAnywayTrack` (#669) — an EDITORIAL whole-clip reveal that does NOT assert identity: it
    /// nulls `personID` / `personName`, so the person is clear in this phone's copy and in a develop-to-Photos
    /// export, and `DestinationRender.verdicts` re-obscures them in any Stream publish. See the strip menu's
    /// video copy, which says exactly that in the user's words.
    ///
    /// A LEGACY CLIP (no timeline at all) REFUSES OUT LOUD (A35). It used to `return false` in silence, which is
    /// the silent fallback this house does not allow: the user tapped a button and nothing happened, with nothing
    /// said. The strip no longer offers the toggle there at all (`StripFaceMenuOffer.offersBlurToggle`), so this
    /// is defence in depth for any other caller — but a refusal nobody can see is how a defect survives a fix.
    @discardableResult
    private func setVideoTrackHidden(_ hidden: Bool, faceID: UUID?, on id: UUID) -> Bool {
        guard let timeline = frames.first(where: { $0.id == id })?.videoTracks else {
            lastError = "This clip was made before myClick could follow people through a video, "
                      + "so nothing was changed."
            print("[LightTable] strip blur toggle: video \(id) carries no track timeline (legacy clip). "
                  + "No change (fail-loud — a clip's blur is a whole-track decision).")
            return false
        }
        guard let faceID, timeline.tracks.contains(where: { $0.id == faceID }) else {
            lastError = "Couldn't tell which person that marker belongs to in this clip. Nothing was changed."
            print("[LightTable] strip blur toggle: no track resolves for face id \(String(describing: faceID)) "
                  + "on video \(id). No change (fail-loud, never a rect guess).")
            return false
        }
        return hidden ? obscureTrack(id: id, trackID: faceID, reRender: requestReRender)
                      : showAnywayTrack(id: id, trackID: faceID, reRender: requestReRender)
    }

    /// STRIP "Who is this?" identify on a DETECTED face (AH34a) — teach the member's profile and un-blur the face
    /// IN PLACE, without opening the loupe. The SAME teach contract the loupe runs (`identify(faceRect:in:…)`),
    /// then — for every CONFIRMED outcome — the un-blur + re-obscure + persist the loupe defers to its editor,
    /// run here against the pocket frame so the strip menu can identify in place:
    ///
    ///   1. decrypt the in-memory original (Flow A — never written),
    ///   2. run the shared `identify(faceRect:in:asPersonID:)` teach (it crops -> confirms -> scores -> embeds ->
    ///      zeroes the crop -> folds into the member's set, returning the outcome),
    ///   3. for every CONFIRMED-face outcome (`.notConfirmed` is the sole exception — proximity guard, spec §14)
    ///      set that detected face un-hidden + matched + named, re-obscure, and persist via `applyFaceFix`.
    ///
    /// `.notConfirmed` changes + persists NOTHING (the face stays blurred, the explicit reveal is the Unblur
    /// action). On a decrypt failure, a no-correction-wired `.noop`, a re-obscure failure, or a persist failure
    /// NOTHING is changed and the clear original is never surfaced (fail-closed; `lastError` set on a real
    /// failure). Returns the outcome so the strip surfaces the SAME honest note the loupe does. Faces are matched
    /// by RECT (CGRect equality) — robust and matching the shared `identify` signature; the face id is not relied on.
    ///
    /// STILLS ONLY, AND IT SAYS SO OUT LOUD (A35). Naming a person in a CLIP is separate, unbuilt work, and this
    /// orchestration cannot fake it: a plain clip has no still original to decrypt, so `decryptOriginal` threw and
    /// the user got "Couldn't open that photo to identify that face." about a video; a LIVE PHOTO is worse,
    /// because it does have one (`setLivePhotoShutterStill`) — so the teach succeeded and stamped an identity onto
    /// the POSTER while the movie's `videoTracks` timeline, the only thing that decides who is blurred in a clip,
    /// ignored it and overwrote the poster faces on the next re-render. The strip no longer offers roster names on
    /// a clip at all (`StripFaceMenuOffer.offersRosterNames`), so nothing reaches this guard today; it exists
    /// because an unreachable path that would emit photo-worded copy for a clip is exactly how this class of
    /// defect survives being fixed once. Mirrors `setDetectedFaceHidden`, which branches on the same question.
    @discardableResult
    func identifyDetectedFace(faceRect: CGRect, on id: UUID, asPersonID personID: UUID) -> ReviewQueue.IdentifyOutcome {
        guard frames.contains(where: { $0.id == id }) else { return .noop }
        // VIDEO FIRST — before `decryptOriginal`, exactly as the blur toggle does. `.noop` is the honest outcome:
        // nothing was taught, nothing was persisted, and the strip adds no correction note on top of the banner.
        if frames.first(where: { $0.id == id })?.isVideo == true {
            lastError = "Naming someone in a clip isn't something myClick can do yet. Nothing was changed."
            print("[LightTable] strip identify: refused on video \(id) — naming a person in a clip is not built "
                  + "(a clip's identity lives on its track timeline, not a poster rect). No change.")
            return .noop
        }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't open that photo to identify that face. Nothing was changed."
            print("[LightTable] strip identify: could not decrypt original for \(id): \(error). No change.")
            return .noop
        }
        // TEACH FIRST against the in-memory original (Flow A — never written). Its outcome gates the un-blur:
        // `.notConfirmed` leaves the face blurred and persists nothing; every other outcome un-blurs.
        let outcome = identify(faceRect: faceRect, in: original, asPersonID: personID)
        switch outcome {
        case .noop, .notConfirmed:
            // No collaborator wired, or the proximity guard refused — change + persist NOTHING (the face stays
            // blurred; the strip surfaces the honest note for `.notConfirmed`).
            return outcome
        case .taughtAndUnblurred, .unblurredOnly, .unblurredOnlyTooSmall, .storageFailed:
            break   // un-blur this face below for every confirmed-face outcome (G10's too-far refusal included)
        }
        let name = rosterMembersProvider().first(where: { $0.id == personID })?.name ?? ""
        var faces = (frames.first(where: { $0.id == id })?.faces ?? []).map(FaceBridge.face)
        guard let i = faces.firstIndex(where: { $0.source == .detected && $0.rect == faceRect }) else {
            // The teach already ran (and any profile write already landed); we simply have no detected face at
            // that rect to reveal, so nothing more to persist. Surface the teach outcome unchanged.
            return outcome
        }
        // Re-label the obscured face as the named recognised member and reveal it — mirroring the loupe's `unblur`.
        faces[i].isMatch = true
        faces[i].isHidden = false
        faces[i].name = name
        // Stamp the ROSTER PERSON ID too (build-1518 lens ledger fix): without it the identified member
        // persisted as a named match with `personID == nil`, which every consent lookup then fail-closed
        // obscured (ledger reason "id?") — in every shared copy, forever. The id is the picker's own
        // parameter: the single stable identity the distribute/publish path keys consent on.
        faces[i].personID = personID
        guard let render = rerender(original: original, faces: faces,
                                    style: effectiveStyle(for: id), for: id) else {
            lastError = "Couldn't reveal that face. Nothing was changed."
            print("[LightTable] strip identify: re-obscure failed for \(id). Face not revealed (fail-closed).")
            return outcome
        }
        do {
            try applyFaceFix(id: id, render: render, faces: faces)
        } catch {
            lastError = "Couldn't save the change to that photo. Nothing was changed."
            print("[LightTable] strip identify: applyFaceFix failed for \(id): \(error). Reveal not persisted.")
        }
        return outcome
    }

    /// `currentIndex` pages the NEGATIVES strip, so it is clamped against `negativeFrames` (not the whole
    /// `visibleFrames` table). Called after every load / keep / unkeep / shred / develop so the centred
    /// negative is always a valid undecided frame.
    ///
    /// NOTE: this is called after EVERY membership change (load / keep / unkeep / shred / develop / append), so
    /// it always re-reconciles the hydration window (wave-lazy-render): a keep/shred shifts which frames sit
    /// inside `currentIndex ± radius` even when the index value itself doesn't move. If the clamp DOES move the
    /// index, the `didSet` reconcile and this one coincide — both idempotent, so the double call is harmless.
    private func clampIndex() {
        // Clamp against the PAGEABLE set (undecided + rendering) so `currentIndex` can address a still-rendering
        // tile — it would otherwise be pulled back onto the last undecided negative the instant it was reached.
        //
        // The trailing sentence here used to say the hydration window still indexes `negativeFrames`. It does
        // not any more (A53): the window is centred on `currentIndex`, which addresses THIS set, and in capture
        // order the two no longer agree. A rendering tile inside the window is free — it has no render to hold.
        if currentIndex >= pageableFrames.count { currentIndex = max(0, pageableFrames.count - 1) }
        reconcileHydrationWindow()
    }

    // MARK: - hydration window (wave-lazy-render — the rapid-fire-burst memory fix)

    /// THE PURE WINDOW FUNCTION (wave-lazy-render). Given a strip `count`, the centred `index`, and the window
    /// `radius`, return the set of strip positions whose full render should be HYDRATED: `index ± radius`,
    /// clamped to `[0, count)`. Pure + deterministic so the window policy is unit-testable with no store, no
    /// images, no async — the session below maps these positions to frame ids and drives the load/drop. An empty
    /// strip (`count == 0`) or a negative index yields the empty set.
    static func hydrationWindow(count: Int, index: Int, radius: Int) -> Set<Int> {
        guard count > 0 else { return [] }
        let lo = max(0, index - radius)
        let hi = min(count - 1, index + radius)
        guard lo <= hi else { return [] }
        return Set(lo...hi)
    }

    /// Reconcile the in-memory hydration window to the current index (wave-lazy-render). HYDRATE frames newly
    /// inside `currentIndex ± hydrationWindowRadius` of the NEGATIVES strip (kick off an async render load),
    /// DEHYDRATE frames now outside it (drop their in-memory full render — the disk pocket still holds it, so this
    /// writes nothing). A no-op while the surface is inactive (the burst case): captured frames stay
    /// thumbnail-only and burst memory stays flat. The window indexes the `negativeFrames` strip (the same strip
    /// `currentIndex` pages); kept (drying-line) frames are dehydrated — the take-back snapshot loads their render
    /// on demand. Idempotent: re-running with the same index hydrates/dehydrates nothing new.
    private func reconcileHydrationWindow() {
        guard surfaceActive else { return }
        // A53 — the hydration window is centred on `currentIndex`, which addresses the PAGED set. Measuring it
        // against the negatives put the window around the wrong frames as soon as a render sat earlier in the
        // strip. A rendering tile in the window costs nothing: it has no `render` to hold.
        let negatives = pageableFrames
        let windowPositions = Self.hydrationWindow(count: negatives.count, index: currentIndex,
                                                   radius: Self.hydrationWindowRadius)
        let windowIDs = Set(windowPositions.map { negatives[$0].id })

        // DEHYDRATE: any frame holding a full render that is no longer in the window (negatives outside it, and
        // every kept frame) drops it. The pocket on disk is untouched.
        for i in frames.indices where frames[i].render != nil && !windowIDs.contains(frames[i].id) {
            frames[i].render = nil
        }
        // HYDRATE: in-window negatives that are not yet hydrated (and not already loading) kick off an async load.
        for id in windowIDs {
            guard let i = frames.firstIndex(where: { $0.id == id }),
                  frames[i].render == nil, !hydrating.contains(id) else { continue }
            hydrate(id)
        }
    }

    /// Load one frame's full render from the pocket asynchronously and patch it into the in-memory frame — but
    /// only if the frame is STILL in the window when the load completes (wave-lazy-render). The decrypt runs off
    /// the main actor (it is AES-decrypt + JPEG-decode of a 12-megapixel image); the patch hops back to the main
    /// actor. On a load failure (e.g. the frame raced a shred) the frame simply stays on its thumbnail placeholder
    /// — never the raw original (privacy / fail-closed).
    private func hydrate(_ id: UUID) {
        hydrating.insert(id)
        let store = self.store
        // Capture the key time this load is FOR. A Make Key Photo that lands while decrypt is in flight
        // must not be clobbered by a late shutter poster (AN-T4 B filmstrip resting still).
        let keySecondsAtStart = frames.first(where: { $0.id == id })?.keyPhotoTimeSeconds
        Task.detached(priority: .userInitiated) {
            let render: CGImage?
            if let keySecondsAtStart {
                render = try? Self.keyStillFromRenderMovie(store: store, id: id, at: keySecondsAtStart)
            } else {
                render = try? store.decryptRender(id)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.hydrating.remove(id)
                guard let render else { return }   // load failed / shredded — keep the thumbnail placeholder
                // Only adopt the render if the frame is STILL in the window (the index may have moved past it
                // while the load ran). Re-derive the window rather than trusting a stale set.
                guard self.surfaceActive else { return }
                let negatives = self.pageableFrames   // A53 — paged, same reasoning as the sync path
                let windowPositions = Self.hydrationWindow(count: negatives.count, index: self.currentIndex,
                                                           radius: Self.hydrationWindowRadius)
                let stillInWindow = windowPositions.contains { negatives[$0].id == id }
                guard stillInWindow, let i = self.frames.firstIndex(where: { $0.id == id }) else { return }
                let currentKey = self.frames[i].keyPhotoTimeSeconds
                guard LoupeKeyPhotoDisplaySync.shouldInstallHydratedRender(
                    hydratedForKeySeconds: keySecondsAtStart,
                    currentKeySeconds: currentKey,
                    hasInMemoryRender: self.frames[i].render != nil) else { return }
                self.frames[i].render = render
            }
        }
    }

    /// Drop EVERY in-memory full render (wave-lazy-render) — the surface powered down, so the window is empty.
    /// The disk pocket is untouched; reopening re-hydrates the window.
    private func dehydrateAll() {
        for i in frames.indices where frames[i].render != nil { frames[i].render = nil }
    }
}
