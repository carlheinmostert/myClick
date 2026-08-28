import SwiftUI
import AVFoundation

extension View {
    /// AI4 — the shared match-score tap-to-explain alert, factored into ONE modifier so the large Light Table
    /// bodies (the strip `LightTableView` and the loupe `LightTableInspectEditor`) stay under the SwiftUI
    /// type-checker's expression-complexity ceiling — a second inline `.alert` tipped the loupe body over. Driven
    /// by a tuple-note binding (the same `(title, message)?` idiom as the correction notes), cleared on dismiss.
    /// A standard `.alert`, so it renders identically in portrait and landscape.
    func scoreExplanationAlert(_ note: Binding<(title: String, message: String)?>) -> some View {
        alert(note.wrappedValue?.title ?? "",
              isPresented: Binding(get: { note.wrappedValue != nil },
                                   set: { if !$0 { note.wrappedValue = nil } })) {
            Button("OK") { note.wrappedValue = nil }
        } message: {
            Text(note.wrappedValue?.message ?? "")
        }
    }
}

/// The Light Table surface — the darkroom "clothesline". A film-frame plate of UNDECIDED negatives floats
/// over a frosted live viewfinder; 2-axis gestures cut (up), keep (down), or page (sideways). An UP drag
/// cuts (laser shred behind a 4s undo window); a DOWN flick PUBLISHES the centred negative to the armed
/// bands (Click streams and/or My Photos — the leak boundary). Leaving the table is pure navigation
/// (`dismissWithoutDevelop()`): nothing is written to Photos and the pocket persists. The old drying line
/// / light-switch-develops model is retired.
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
/// keep / cut) owns the gesture cleanly. A pinch or double-tap on the plate enters the full-screen LOUPE
/// (`LightTableInspectEditor`) — a self-contained SwiftUI inspect + manual face-fix surface (issue #153
/// loupe rebuild). The loupe owns EVERY touch (one continuous hand-driven zoom axis to 8x, a pinch-to-
/// dismiss that flows into the photo shrinking back to plate size, a guaranteed double-tap escape, a 1:1
/// loupe-slide to the neighbouring negatives) and renders a frosted live-viewfinder backdrop + a complete
/// film negative; the face-fix model (interactive marker add / select / move / resize / delete + reverse-
/// detect-on-tap) re-obscures against the frame's decrypted original and persists via `session.applyFaceFix`
/// on close / page / dismiss. While `inspecting != nil` the table chrome — strip gesture, washing line,
/// power switch, drag hints — is gated OFF so the loupe stands alone and nothing leaks to the reel beneath.

// MARK: - LightTableBands — the five vertical bands the surface lays out into (spec: light-table-layout-spec.md)
//
// The Light Table is laid out as FIVE vertical bands, expressed as shares of SCREEN HEIGHT (the full glass incl.
// safe areas). This replaces the old magic `stripLiftForStreams = 150` lift (ADR-0028) with proportions:
//
//   ┌─ No Man's Land  (7%)  — top of screen to just below the Dynamic Island
//   ├─ B1            (7%)  — the gap ABOVE the film strip (laser table → strip top)
//   ├─ Film strip    (51%) — KEEPS its fixed 444pt height (the plate); the % is the OUTCOME on an 874pt glass
//   ├─ b1            (2%)  — the gap BELOW the film strip
//   └─ Streams UI    (33%) — the rest; the strip slides down below the enlarged B1 gap and Streams takes the loss
//
// THE STREAMS BAND IS A CEILING, NOT A HEIGHT, as of the fit-to-content panel (spec:
// docs/design/light-table-streams-panel-fit-to-content-spec.md). The 33% is what the panel is allowed to be and
// what it expands to; at rest it fits its content, anchored at the glass bottom, and gives the difference back at
// the TOP. The freed glass stays EMPTY — the filmstrip must not grow into it, because its 444pt is calibrated to
// keep a sliver of the previous and next photo showing, and that sliver is the only cue that the strip scrolls.
//
// GOVERNING RULE (revised 2026-07-12 — the laser-balance revision): B1 == No Man's Land (the laser table is
// centred between the Dynamic Island and the film strip). The laser sits at the BOTTOM of No Man's Land, so it
// already carries 7% of air above it; B1 — the gap below it — grows to match at 7%, so the laser has equal air on
// both sides. b1 (the tight gap below the strip) stays at 2% and is DELIBERATELY not part of this balance. This
// supersedes the earlier B1 == b1 lock, which centred the STRIP rather than the laser. The strip band centres at
// `noMansLand + gapAbove + stripHeight/2`, so its top edge sits `gapAbove` (B1, 7%) below No Man's Land and its
// bottom edge sits `gapBelow` (b1, 2%) above the Streams UI.
//
// The strip (51%) and Streams (33%) shares are DERIVED, not independent inputs: with the strip pinned to 444pt and
// the top three bands fixed by percentage, the Streams UI is simply `height − (noMansLand + gapAbove + stripHeight
// + gapBelow)` — which lands at ~33% on a 874pt glass (the ~5% B1 grew by comes out of Streams, not the strip,
// which keeps its full height and simply slides down). Feed this the device-true full screen height (`deviceScreenSize.height`,
// captured behind the viewfinder's `.ignoresSafeArea()` backdrop), falling back to the measured `geo.size.height`
// for previews / rigs that don't thread the device size.
private struct LightTableBands {
    /// The reference height these bands are shares of — the FULL glass height including safe areas.
    let height: CGFloat
    /// The film strip's fixed height (the plate). Preserved verbatim; the strip never resizes to fit a band.
    let stripHeight: CGFloat

    /// No Man's Land — top of screen to just below the Dynamic Island.
    static let noMansLandShare: CGFloat = 0.07
    /// B1 — the gap ABOVE the film strip (laser table → strip top). The laser-balance revision (2026-07-12) grows
    /// this to 7% so it equals No Man's Land: the laser is centred between the Dynamic Island and the strip.
    static let gapAboveShare: CGFloat = 0.07
    /// b1 — the tight gap BELOW the film strip (strip bottom → Streams UI). Stays at 2%; deliberately NOT part of
    /// the laser balance.
    static let gapBelowShare: CGFloat = 0.02

    /// No Man's Land height.
    var noMansLand: CGFloat { height * Self.noMansLandShare }
    /// B1 — the gap above the strip (laser-balance: == No Man's Land).
    var gapAbove: CGFloat { height * Self.gapAboveShare }
    /// b1 — the tight gap below the strip.
    var gapBelow: CGFloat { height * Self.gapBelowShare }

    /// The film strip's top edge in screen-y — below No Man's Land + the B1 gap.
    var stripTop: CGFloat { noMansLand + gapAbove }
    /// The film strip's CENTRE in screen-y — the layout anchor for the plate (which is centre-positioned).
    var stripCentreY: CGFloat { stripTop + stripHeight / 2 }
    /// The film strip's bottom edge in screen-y.
    var stripBottom: CGFloat { stripTop + stripHeight }

    // DEAD CODE — READ THIS BEFORE CHANGING EITHER OF THE NEXT TWO PROPERTIES.
    //
    // Neither is read anywhere at runtime, and no whole-band `LightTableBands` value is ever materialised for the
    // Streams panel: `bands(for:)` has exactly one caller, `stripLift(for:)`, which reads only `stripCentreY`.
    // The Streams panel derives its band live in `PublishBandRackMount` from the strip's RENDERED bottom, and the
    // two shares it genuinely needs (`gapAboveShare`, `gapBelowShare`) are read as statics straight off this type
    // in `LightTableView.body`.
    //
    // So a change here compiles, reads sensibly in review, and has NO effect on the rendered panel. The
    // fit-to-content spec's original code-sites table pointed an implementer at exactly these two properties and
    // had to be amended (§16) once that was discovered. They are kept only because deleting them is a separate
    // cleanup with its own risk of touching `bands(for:)`.

    /// The Streams UI's top edge in screen-y. NOT READ — see the note above.
    var streamsTop: CGFloat { stripBottom + gapBelow }
    /// The Streams UI height — the rest of the screen below its top. Never negative (a pathologically short
    /// screen just yields a zero-height dock rather than a wrap-around, so the layout fails visibly-empty, not
    /// silently inverted). NOT READ — see the note above; the panel's real ceiling is computed in
    /// `PublishBandRackMount`.
    var streamsHeight: CGFloat { max(0, height - streamsTop) }
}

struct LightTableView: View {
    @ObservedObject var session: LightTableSession
    let liveFrame: CGImage?                 // ViewfinderModel.livePreview.displayImage, for the frosted backdrop
    let saver: PhotoSaving
    /// The §13 Publish context: the streaming relay seam + the on-device Click-name resolver + the
    /// first-publish blast-radius counts. Optional + defaulted nil so existing call sites (the repro harness,
    /// tests, previews) compile unchanged — when nil the band rack runs against the in-memory mock relay so it
    /// still renders structurally; the live host (`ViewfinderView`) passes the real relay so a flick publishes
    /// for real. The My Photos band routes through the table's existing leak-boundary save regardless.
    var publishContext: PublishContext? = nil
    /// Live streaming-on destination Click ids from `ViewfinderModel.streamingClickIDs`. The host threads this
    /// separately from `publishContext` so toggling streaming in the hub updates the rack without rebuilding the
    /// publish model. Defaults empty for previews / rigs.
    var streamingClickIDs: [UUID] = []
    /// THE DEVICE-TRUE SAFE-AREA INSETS, captured by the host (`ViewfinderView`) at the viewfinder ROOT where they
    /// are still real (issue #153 items 12 + 14). The table is presented as a safe-area-respecting `.overlay`, so
    /// this view's OWN body GeometryReader reports `safeAreaInsets == .zero` ON DEVICE (the parent already consumed
    /// the safe area) — the sim reports the real insets, which is the device-vs-sim divergence that hid the loupe
    /// chrome bug. The loupe insets its film + chrome by THIS (preferred over the device-zero nested reader), so
    /// the exit xmark + frame chip clear the Dynamic Island on a real device. Defaults to `.zero` so non-host
    /// callers (e.g. previews) fall back to the nested reader. See `effectiveSafeArea(_:)`.
    var deviceSafeArea: EdgeInsets = EdgeInsets()
    /// THE DEVICE-TRUE SCREEN SIZE, captured by the host at the same viewfinder root as `deviceSafeArea` (issue
    /// #153 item 22 — the loupe horizontal-overflow device bug). The loupe's own nested GeometryReader inflates
    /// the width ~45% on device (`-LoupeDiagnostic` caught 583.5 vs the real ~402), so the photo mis-centred and
    /// the exit disc ran off the right edge. The loupe lays out against THIS (preferred over its nested reader
    /// when they disagree — `LoupeFrame.loupeScreenSize`), so the film + photo centre on the real glass. Defaults
    /// to `.zero` so non-host callers (previews) fall back to the nested reader, exactly like `deviceSafeArea`.
    var deviceScreenSize: CGSize = .zero
    /// Captured-but-still-processing shots not yet persisted into the pocket (`ViewfinderModel.processingCount`),
    /// threaded in so the `index / total` label's `total` matches the viewfinder badge's SHARED on-table count
    /// exactly (wave-lt-count). The table itself can't see in-flight captures — only the persisted `visibleFrames`
    /// — so the host passes this in; `total = session.onTableCount + processingCount`. Defaults to 0 for non-host
    /// callers (previews / repro harnesses) which have no live capture pipeline.
    var processingCount: Int = 0
    /// The microphone mute state (`AppSettings.micEnabled`), threaded in by the host so the Light Table's
    /// heads-up status strip can show the mic glyph. Defaults muted for non-host callers (previews / rigs).
    var micEnabled: Bool = false
    /// Flip the mic mute from the Light Table card's Mute toggle (item 5). The host wires this to
    /// `settings.micEnabled.toggle()`; its `onChange(of:)` then applies the audio-session change, exactly as the
    /// viewfinder's mic toggle does. A no-op for non-host callers (previews / rigs).
    var onMicToggle: () -> Void = {}
    var onPowerOff: () -> Void              // the light switch: dismiss; the table persists
    /// MODE B — run the import on a picked batch of externally-taken photos (spec §6). The host (ViewfinderView)
    /// wires this to `ViewfinderModel.importImages`, which resolves the active Click context the same way the
    /// camera does, recognises + obscures each image, seals it into the encrypted pocket, and appends it to THIS
    /// open Light Table session (so the imported frames roll onto the strip in place). The two import entry points
    /// — the empty-table on-glass CTA and the card's Import action — call this. Defaults to a `.blocked` no-op so
    /// non-host callers (the repro harness / previews) compile with no import pipeline.
    ///
    /// `onProgress(done, total)` fires on the main actor after each image is processed (`done` counts 1...N over
    /// `total`). The attended UI does not show that as a global header; `onTick(ProgressTick)` drives the
    /// pre-import warm-up panel first, then the filling-grid cell states and cumulative FAILED count while
    /// photos trickle in one-by-one.
    var onImport: (_ batch: ModeBImportBatch,
                   _ onProgress: @escaping @MainActor (_ done: Int, _ total: Int) -> Void,
                   _ onTick: @escaping @MainActor (_ tick: ModeBImporter.ProgressTick) -> Void) async -> ModeBImporter.Result = { _, _, _ in .blocked(reason: "Import isn't available here.") }
    /// MODE B — request the in-flight import stop (ADR-0026, item #19): finish-current-then-stop. The host wires
    /// this to `ViewfinderModel.cancelImport()`; the Cancel control on the progress surface calls it. A no-op for
    /// non-host callers (previews / rigs).
    var onCancelImport: () -> Void = {}
    /// K36b — the pill's LEADING SYSTEM CONTROLS (myClick + Settings) threaded through so they ride THIS surface's
    /// FloatingToolPill too, matching Carl's intent that they be reachable independent of surface (K36 wired only the
    /// viewfinder pill). The host (ViewfinderView's showReview mount, RingNavShell's Light Table panel) builds it the
    /// SAME way `viewfinderSystemControls` does — the contributing-Clicks count, the K14 offline `wifi.slash` +
    /// tap-to-reconnect, the owed-approvals badge, opening the Clicks hub, and opening Settings — since all that
    /// state lives on the host's viewfinder model + app-wide connectivity, not on this view. Defaulted nil so the
    /// repro harness / previews / tests compile unchanged and render the bar exactly as before (no system controls).
    var systemControls: PillSystemControls? = nil
    /// Host-presented modals that cover this surface (Hub sheet, Settings push, offline reconnect dialog).
    /// When true, strip / plate / publish gestures must not receive taps (X29 overlay hit-test audit).
    var externalModalPresented: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    /// Shared matched-geometry namespace for the keep-and-hang fly AND the take-back rise: each negative's
    /// view is the source, each drying-line thumbnail the destination. A keep moves the frame negatives ->
    /// kept in one transaction and SwiftUI interpolates the shrink + fly from plate to clothesline slot; a
    /// take-back runs it in reverse (line -> centre). The source modifier rides each frame's PERSISTENT view
    /// identity (`frameView`) at the same chain position as the shipped build-356 keep, so the approved keep
    /// fly is byte-unchanged — only the slot-content swap that used to sit under it is gone.
    @Namespace private var lineNS

    /// The SINGLE frame currently transacting with the drying line (issue #153 item 1 — the fly-back-in
    /// artifact fix). Only this frame's strip plate carries a LIVE `lineNS` source (`LineMatchID.flight(id)`,
    /// `isSource: true`) so its keep-and-hang fly pairs with its line thumbnail; every OTHER mounted plate
    /// carries a per-frame UNIQUE PARKED throwaway (`LineMatchID.parked(id)`, `isSource: false`) that can
    /// never pair with any destination. That kills the unpaired-source mis-resolution: the old build made
    /// EVERY neighbour/successor an unconditional live source, so when a second cut's `commitPendingShred()`
    /// fired with prints hung on the line (live destinations), the matched-geometry graph snapped one of those
    /// unpaired plates in from the upper-left anchor. Set ONLY on a keep, just before the move transaction (so
    /// the leaving plate is still a source on the tick it exits the window, which is what enables the fly), and
    /// cleared once the fly completes. The take-back NEVER sets a live source: its rise is carried by the
    /// `takeBackRiseOverlay` + `liveTakeBack` overlay path, not by matched geometry, so the returning frame
    /// stays a `.parked` (unpaired-by-construction) source the whole way in. nil at rest — no live source.
    @State private var lineFlightID: UUID?

    /// The frame currently open in the full-screen inspect overlay; nil at rest (on the table).
    @State private var inspecting: LightTableFrame?
    /// Whether the STYLE RACK (Obscure Styles v2) is open — flipped by the pill's Styles toggle.
    @State private var stylesRackOpen = false
    /// AF47 — mirrors "the floating toolbar has a menu open (any level)", derived from the toolbar's per-branch
    /// open/close callbacks (`withToolbarExpansionTracking`). Drives the STREAMS-band GLAZE so the backdrop dims
    /// while the toolbar is expanded and restores on collapse. Reset on every pill remint (surface change) so a
    /// loupe round-trip cannot leave it stuck true.
    @State private var toolbarExpanded = false
    /// Build 901/902/908: frames flicked-to-publish, awaiting the delivery outcome. Build 908 SYNTHESIS: the
    /// frame STAYS in `negativeFrames` for the whole drain (the slot is held + the cover-flow stays centred — no
    /// removal-at-flick), the drain dissolves IN PLACE at the held cell's LIVE rect, and the strip heals only at
    /// drain-end — via the PROVEN `disablesAnimations` swap (`healStripAfterDrain`), the centering-safe delta from
    /// build 906's bare drain-end removal. The delivery outcome still gates the IRREVERSIBLE shred: success →
    /// `confirmShred`; failure → `cancelShred` (the frame returns). HARD INVARIANT: the shred waits for confirmed
    /// delivery to ALL armed destinations.
    @State private var consumingFrameIDs: Set<UUID> = []
    /// Build 908: consuming frames whose DRAIN has finished (the strip has healed for them via the proven swap).
    /// A delivery outcome landing AFTER the drain applies immediately; one landing DURING the drain waits (stashed
    /// in `pendingPublishOutcome`) until drain-end — so the held slot is never disturbed mid-drain by a fast
    /// upload, and the heal is always the drain-end proven swap.
    @State private var drainedFrameIDs: Set<UUID> = []
    /// Build 908: a delivery outcome (success/failure) that resolved while the frame was STILL draining. Applied
    /// by `healStripAfterDrain` at drain-end so the heal/shred/restore order is deterministic.
    @State private var pendingPublishOutcome: [UUID: Bool] = [:]
    /// Build 908: the latest captured strip-photo rect (in `teleportSpace`), updated by the geometry preference.
    /// The flicked frame now STAYS in the strip (slot held) and the drain reads the LIVE cell rect; this
    /// snapshot is only the fallback for a teleport entry that passed no live cell.
    @State private var lastStripPhotoRect: CGRect?
    /// AH16 / K16 — the manual mask to select when the loupe opens, so the loupe shows it with its dashed outline +
    /// handles. K16 (Carl's corrected spec) revives this: PLACING a blur at the FILMSTRIP level auto-advances to
    /// that photo at 100% (the loupe) with the new mask selected — the strip single-tap sets this to the placed
    /// mask's id and calls `openInspect`, and the loupe (mounting at fit/100%) seeds `selectedFaceId` from it. nil
    /// for a plain double-tap open (no pre-selection). Cleared on close.
    @State private var loupeInitialSelection: UUID?
    /// Filmstrip brush stroke in progress (#676). Shared by DoF refine + removal erase on the centre
    /// plate; seeded when DoF brush arms, cleared on disarm / mode switch / stroke resolve.
    @State private var stripBrush = PersonBrushMask()

    // MARK: X60 — the strip removal ARM-CONFIRM ring state (REPLACES the retired centre-screen modal confirm CARD)

    /// Whether the strip removal tile is ARMED (first tap taken, awaiting the confirm tap). The SHARED `ActionTile`
    /// ring renders off this + `stripRemovalArmProgress`, EXACTLY as the loupe's removal ring and the tool-card
    /// Develop / Shred actions do — the component is reused, never reinvented. Carl: NO modal confirms anywhere.
    @State private var stripRemovalArmed = false
    /// The armed countdown ring's raced fraction (0→1), driven by `stripRemovalArmTask`. Pinned FULL (static) under
    /// reduce-motion, mirroring the pill and the loupe.
    @State private var stripRemovalArmProgress: CGFloat = 0
    /// The wall-clock countdown that races the ring and auto-DISARMS at the end (it never removes on its own — only
    /// the confirm tap does). Cancelled on confirm / cancel / re-arm / pending-cleared. Mirrors the loupe: the host
    /// owns the timer BY DESIGN so `ActionGate` stays a pure, testable law.
    @State private var stripRemovalArmTask: Task<Void, Never>?
    /// AH34a — the detected face the strip's "Who is this?" menu is open over, or nil when no menu is up. A
    /// single tap on a detected-face marker on the strip sets this (instead of zooming into the loupe), so the
    /// SAME identify / blur menu the loupe shows pops IN PLACE on the strip. Holds the frame id, the detected
    /// face's full-res rect (the strip matches faces by rect — no zoom needed), whether it is currently hidden
    /// (so the menu labels Blur vs Unblur), and the name it is currently identified as (nil = unidentified, so
    /// the menu can mark the current member "(identified)"). Cleared when the menu closes / an action fires.
    @State private var stripFaceMenu: StripFaceMenuTarget?
    /// AH34a — a quiet, honest note shown on the strip when an identify did not fully land (the tapped face
    /// could not be confirmed — proximity guard, spec §14 — then it also stays blurred). Identical copy to the
    /// loupe's `correctionNote`, so the two surfaces read as one. nil when there is nothing to surface.
    @State private var stripCorrectionNote: (title: String, message: String)?
    /// AI4 — the tap-to-explain popup for a face's match score. Set when a tap lands on a scored face's caption
    /// band (`StripScoreCaptionBand`); presents the founder-approved `RecognitionScoreExplanation` copy. Purely a
    /// UI overlay — never written into the photo. nil when nothing is being explained.
    @State private var scoreExplanation: (title: String, message: String)?
    /// In-place obscured-movie player for the centred plain-video plate. The loupe owns a separate controller.
    @StateObject private var stripVideoSurface = EmbeddedRenderMovieController()
    /// X5 / AN-T6 — in-aperture Live Photo long-press play-once (`PHLivePhotoView`) for the centred Live plate.
    /// Strip has no slider/play chrome; key-photo commits only via the loupe Make Key Photo prompt.
    @StateObject private var stripLiveAperture = LivePhotoApertureController()
    @State private var drag: CGSize = .zero
    /// The axis the current table drag is locked to. Once the dominant direction is clear (past a small
    /// threshold) the gesture commits to ONE straight axis for the rest of the drag — pure vertical
    /// (keep/shred) OR pure horizontal (page), never diagonal. Reset to `.none` on gesture end.
    @State private var dragAxis: DragAxis = .none
    @State private var pendingUndo: UUID?
    @State private var undoTask: Task<Void, Never>?
    /// THE BULK-SHRED UNDO SET — the floating tool pill's SHRED TABLE finalizer. Holds the ids armed by one
    /// table-wide shred (the UNDECIDED negatives only — the drying line is sacred, see `shredTable()`), so the
    /// same 4s undo window the per-photo cut uses covers the whole batch. Empty at rest. On expiry every id is
    /// `confirmShred`'d; on undo every id is `cancelShred`'d (the prints return). Parallel to `pendingUndo` so
    /// the per-photo cut's single-frame visuals (the laser tear, the draining ring) are untouched.
    @State private var pendingBulkShred: [UUID] = []
    @State private var bulkUndoTask: Task<Void, Never>?
    /// The loupe's live photo zoom, mirrored UP from `LightTableInspectEditor` via its `loupeZoomBinding`, so
    /// the floating-tool-pill surface can switch between `.loupeAtFit` and `.loupeZoomed` (each with its own
    /// persisted rest). 1 (fit) at rest; only meaningful while `inspecting != nil`.
    @State private var loupeZoom: CGFloat = 1

    /// X57 — the signed-in account email, resolved LIVE from the session (the SAME source develop stamps into the
    /// file). Threaded into the band + loupe provenance popups as the "Taken by <email>" line. nil until resolved
    /// / when signed-out (graceful absence).
    @State private var accountEmail: String?
    // K33 — `loupeZoomToFitTick` (the bar's zoom-back-to-fit command) is RETIRED: double-tap toggles
    // fit <-> zoom (K32) and pinch handles finer zoom, so the bar carries no zoom-out control any more.
    /// Legacy draining-ring trim for the retired top-right undo disc. Still written by
    /// `finishCut`/`commitPendingShred` (cheap, keeps the cut path unchanged) but painted nowhere — the
    /// take-back affordance is the bar's undo chip + the card's Undo action.
    @State private var undoRingTrim: CGFloat = 0

    /// THE §13 PUBLISH MODEL HOLDER. The publish band rack's model (`LightTablePublishModel`) owns per-photo
    /// band arming, coverage pre-arm, the flick-publish dispatch, and the flowing-river glyphs. It is built
    /// LAZILY on first appear from `publishContext` (or the in-memory mock when no context is wired), because
    /// `LightTableView` uses the synthesized memberwise initializer (no explicit `init` to seed a `@StateObject`
    /// from `publishContext`). The holder is the stable `@StateObject`; `configureIfNeeded()` populates its
    /// `model` once. nil `model` before configuration (the rack simply renders empty until `onAppear` runs).
    @StateObject private var publishHost = PublishModelHolder()

    private enum DragAxis { case none, horizontal, vertical }

    // MARK: Mode B — import entry state (the empty-table CTA + the card's Import action)
    //
    /// True while the "Import from" source choice (Photos / Files) is shown. Both import entry points — the
    /// empty-table on-glass CTA and the card's Import action — set this; picking a source clears it and sets
    /// `importSource`.
    @State private var showingImportSource = false
    /// Which picker to present, or nil when none is up. Drives the `.sheet`; cleared when the picker dismisses.
    @State private var importSource: ImportSource?

    /// UIKit-presented modal presence (confirmationDialog / sheet / Hub) mirrored from the window.
    /// Catches dismiss→next-sheet gaps where SwiftUI `@State` briefly reads "idle" while a VC is still up.
    @State private var windowModalPresented = false

    /// True while any LT-owned or host-owned overlay must silence strip/plate/publish hit testing (X23/X29).
    private var overlayBlocksUnderlyingHits: Bool {
        LightTableOverlayHitGate.blocksUnderlyingHits(
            showingImportSource: showingImportSource,
            importPickerPresented: importSource != nil,
            identityMenuPresented: stripFaceMenu != nil,
            blockingAlertPresented: stripCorrectionNote != nil || importBlockedReason != nil,
            externalModalPresented: externalModalPresented,
            windowModalPresented: windowModalPresented)
    }
    /// The plain banner shown after a successful import — the gate's "everyone obscured" note when recognition is
    /// degraded (non-nil banner), else a short "Imported N photos" confirmation. nil at rest; auto-clears.
    @State private var importBanner: String?
    /// A blocking reason from the gate (off-premises / no capture Click / signed out / table not ready), shown in
    /// an alert. nil at rest.
    @State private var importBlockedReason: String?
    /// Live import progress while a batch is warming up or being recognised + obscured, or nil at rest.
    /// During `.warmingUp` the Light Table shows a traditional pre-progress panel (stage text + bar). Once
    /// `.importing`, ADR-0026's attended filling grid takes over — no global top count/progress bar.
    @State private var importProgress: ModeBImporter.ProgressTick?
    /// The number of on-table frames already present before the current import started. During attended import the
    /// filling grid shows only the batch being imported, while the normal Light Table review state returns after it.
    @State private var importBaseFrameCount = 0
    /// True once the user has tapped Cancel on an in-flight import (ADR-0026): finish-current-then-stop is in
    /// motion, so the label switches to "Stopping…" and the Cancel control disables. Cleared when the run ends.
    @State private var importCancelling = false

    /// The two import sources, `Identifiable` so it keys the `.sheet(item:)`.
    private enum ImportSource: String, Identifiable {
        case photos, files
        var id: String { rawValue }
    }

    // Choreography state (issue #153 item 6 — the room open/close, rebuilt as discrete beats).
    //
    // The table is a ROOM that lights up empty, then the film rolls in; on the way out the prints pluck
    // off the line, the film peels back out the side, and the room dissolves to the viewfinder. Two
    // orthogonal flags drive it so the beats compose cleanly and reverse on error:
    //   - `roomLit`  — the backlit glass, the always-on FIXTURES (washing line + placeholder + any lane
    //     fixture layer), the power switch. ON for switch-on beat 1; OFF for switch-off beat 3 (dissolve).
    //   - `filmIn`   — the negatives strip, parked off-screen right when false and rolled to rest when
    //     true. ON for switch-on beat 2 (the reel slides in as one rigid film); OFF for switch-off beat 2
    //     (the reel peels back out the side it came from). The film carries its own shadow off `filmIn`.
    // The `.id(lightTableOpenCount)` remint in ViewfinderView gives a brand-new view per open, so both
    // flags start false on every entry and `playActivation()` replays the warm-up from scratch.
    @State private var roomLit = false               // beat 1 (on) / beat 3 (off): backlight + fixtures
    @State private var filmIn = false                // beat 2 (on) / beat 2 (off): the reel rolled to rest
    @State private var pageOffset: CGFloat = 0       // paging slide
    @State private var shred: ShredState?            // the cut tear, in flight (hand-driven; release → fly off top)
    @State private var switchingOff = false          // dismiss-without-develop reverse-then-power-off guard (also a pluck flag)

    /// True only while the FINGER is down on a table drag (set on the first `onChanged` tick, cleared in
    /// `onEnded`). The verdict HINT ("Cut"/"Keep") reads this rather than `drag != 0`, because the committed
    /// release leg holds `drag` non-zero while the laser feeds the plate through and the strip closes — and
    /// the hint must VANISH the instant the hand lets go, not linger across the destruction (issue #153 item
    /// 1, build-361 feedback: "the Cut word stays up through the whole tear"). The hand has spoken; the word
    /// goes with it.
    @State private var dragActive = false

    /// THE STREAMS PANEL'S RESIZE-FREEZE SIGNAL — true while the hand is dragging the centred photo DOWN toward
    /// the streams, i.e. while a flick-to-publish is in flight under the finger.
    ///
    /// WHY THE PANEL NEEDS IT. The panel now fits its content, so it can resize while the photographer is
    /// mid-gesture — and the thing it would resize is the DRAG TARGET, moving under the finger during the one
    /// gesture that commits a photo past the leak boundary. `PublishBandRack` freezes its height on this (and on
    /// its own active lanes, which it reads off the model directly).
    ///
    /// THE `.vertical` + `height > 0` PAIR IS THE WHOLE TEST. `dragAxis` is locked once the drag disambiguates,
    /// and `drag.height > 0` is the down direction — the only one that publishes. An UP drag is the laser cut and
    /// never targets this panel, so it deliberately does not freeze it.
    private var publishDragInFlight: Bool {
        dragActive && dragAxis == .vertical && drag.height > 0
    }

    /// RELEASE-LEG HEAL BOOST (issue #153 item 1 — the cut must CLOSE the strip DURING the destruction, not as
    /// a separate late beat). At rest 0; on a committed cut release it animates 0 → 1 over `tearHealCloseDur`
    /// ALONGSIDE the laser feeding the plate through, so the successor's tail has fully slid to dead-centre by
    /// the time `finishCut` re-indexes the model. Folded into `effectiveHeal` UNGATED by drag/dragAxis (the
    /// frozen released drag value can't drive the heal home — the boost does). `finishCut` resets it to 0 in
    /// the SAME transaction that re-indexes, so the full-heal end state is pixel-identical to the post-removal
    /// `restX` and NOTHING moves after the destruction ends (the rig's "full pull shows zero post-tear motion"
    /// calm, for every cut).
    @State private var tearHealBoost: CGFloat = 0

    /// HAND-DRIVEN TEAR snapshot (issue #153 item 1, build-356 feedback). Pre-rasterised ONCE per up-drag —
    /// the whole-plate render + the 13 kerf-cropped shreds — before the finger reaches the commit boundary, so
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

    /// True only on the CUT'S RELEASE LEG — set the moment the finger lets go on a committed cut (or the RM
    /// cross-fade begins) and the cut starts feeding the remainder up on its own; cleared in `finishCut`/on
    /// spring-back. The empty-band cutoff in `LaserCurtainCut` reads this so the pictureless rebate sliver is
    /// dropped ONLY during the release leg — during the live hand-driven drag the below-beam render stays
    /// byte-identical to before (the hand-driven law; issue #153 item 2).
    @State private var cutReleasing = false
    /// True once `Haptics.cutTear()` has fired for the CURRENT up-drag (one shot at the boundary crossing),
    /// so a finger that hovers across the boundary doesn't re-buzz every tick. Reset on gesture end / when
    /// the finger fully retreats below the boundary (the tear un-mounts and can re-fire on the next crossing).
    @State private var tearHapticFired = false

    /// THE LASER-CUT HAPTIC ENGINE (issue #153 item 29, Carl: a prolonged buzz "to simulate the idea of lasers
    /// cutting paper… as long as I'm sliding up, it needs to be felt"). A CONTINUOUS Core Haptics buzz — DISTINCT
    /// from the one-shot `Haptics.cutTear()` snap at the boundary — sustained while the plate feeds up through
    /// the beam and modulated by feed velocity (faster = the lasers bite harder). The view feeds the per-tick
    /// `CutHaptics.Action` (pure math, `LightTableLayout`) into this seam; the engine owns the Core Haptics
    /// lifecycle and fails SILENT on the sim / unsupported hardware. `@State` so it survives body re-evaluation
    /// and is reminted per Light Table open (`.id(lightTableOpenCount)`), giving a fresh engine each session.
    /// Reduce Motion is irrelevant — haptics are an independent channel (the buzz plays regardless).
    @State private var cutHaptics: CutHapticsDriving = CutHapticsEngine()
    /// Mirrors whether the cut buzz is currently playing — the `playing` argument the pure `CutHaptics.action`
    /// decision reads to choose start-vs-update-vs-stop. Set true on a dispatched `start`, false on a dispatched
    /// `stop`; reset to false (and the engine stopped) on gesture end / spring-back / cancellation.
    @State private var cutHapticPlaying = false
    /// The previous up-drag `dy` and its timestamp, for deriving the feed VELOCITY (pt/s, positive when feeding
    /// up) that modulates the buzz. nil at rest and reset on gesture end; seeded on the first up tick so the
    /// first velocity reads from real motion, not from a stale baseline.
    @State private var lastFeedSample: (dy: CGFloat, time: TimeInterval)?

    /// TAKE-BACK in flight (issue #153 item 2 — the take-back must OPEN the strip visibly with the print
    /// travelling into the gap, not mount instantly at dead-centre on top of the old centre). While set, the
    /// returning frame's strip plate renders INVISIBLE (`frameView`'s opacity gates on it, the same discipline
    /// as the shred gate) so the gap-open plays into an actually-vacant slot; a RISE OVERLAY snapshot of the
    /// print flies from the drying-line slot up into that gap, then a pixel-aligned swap clears this id and
    /// reveals the real plate. Holds the frame id AND a pre-rasterised render of the print so the overlay is
    /// the same pixels the plate will show.
    private struct TakeBackFlight: Equatable {
        let id: UUID
        let render: CGImage
    }
    @State private var takeBackFlight: TakeBackFlight?

    /// The RISE OVERLAY's travel (0 → 1) for the in-flight take-back (issue #153 item 2). At 0 the snapshot
    /// sits down at the drying-line slot (small); at 1 it is dead-centre at full plate size, exactly where the
    /// real plate will be revealed. Animated 0 → 1 over `takeBackInsertDuration` once the gap has opened, so
    /// the print is SEEN travelling up into the vacant slot rather than mounting on top of the old centre.
    /// Mounted with the overlay (set to 0 in the same tick the snapshot mounts, then driven to 1 on the next
    /// runloop tick — the two-tick mount discipline, so the rise starts from a painted baseline rather than
    /// coalescing straight to 1 and showing no travel, the same lesson as the cut mount).
    @State private var takeBackRise: CGFloat = 0

    /// CONTINUOUS (hand-driven) TAKE-BACK in flight (issue #153 item 4 — Carl: "it must continuously work, not
    /// just when I release it"). Set on the FIRST upward tick of a drag off the drying line, holding the
    /// returning print's id + a pre-rasterised render for the rise overlay. The reel does NOT reposition (item
    /// 1, splice-where-you-are): the print splices adjacent to the current centre. While set,
    /// the strip parts LIVE with the finger (`takeBackOpen`) and the rise overlay flies up with it
    /// (`takeBackRise`), all UN-COMMITTED — the model `unkeep` runs only on release (`takeBack`), which then
    /// COMPLETES the open from wherever the hand left it (no restart, no second beat). nil at rest and under
    /// Reduce Motion (the RM fallback is the release-only path).
    private struct LiveTakeBack: Equatable {
        let id: UUID
        let render: CGImage
    }
    @State private var liveTakeBack: LiveTakeBack?

    /// How far the strip's gap has parted for the live take-back (0…1), driven directly by the lift fraction
    /// every tick (issue #153 item 4). At 0 the strip is closed; at 1 the frames the open vacates have slid one
    /// full page step out on the HOVER side, vacating that slot for the returning print. The inverse of the
    /// keep/cut heal — `takeBackOpenShift` reads it. Reversible: dropping the finger drives it back to 0.
    @State private var takeBackOpen: CGFloat = 0

    /// THE LIVE HAND-CARRY POSITION (issue #153 item 27, Carl: "move it horizontally, and then that side of the
    /// center picture must open up"). The carried print's horizontal position relative to dead-centre, in the
    /// strip's centred frame — the finger's horizontal drift during the lift, fed straight in so the print is
    /// carried 1:1 with the hand. 0 == dead-centre (a straight-up lift, byte-true). The rise overlay tracks THIS
    /// in x (via `TakeBackCarry.overlayX`) and the gap-open reads it directly (via the carryX-keyed
    /// `gapOpenShift`) so the part crosses the centre line smoothly with the carry — no snap at the deadband edge.
    /// Driven to 0 at rest and as the commit lands the print at its new-centre slot.
    @State private var takeBackCarryX: CGFloat = 0

    /// SPLICE-WHERE-YOU-ARE (issue #153 items 1/27 — Carl: "it should be sensitive to where I am… right now it
    /// resets the filmstrip to some predetermined point which is weird"). The absolute insertion slot in
    /// `negativeFrames` the live take-back is parting open. The reel NEVER repositions on a take-back (the
    /// far-jump pre-roll is gone): the returning print splices ADJACENT to the current centre, resolved from the
    /// carry's HOVER side — straight-up / left hover inserts BEFORE the centre (the print becomes the new centre,
    /// the old centre steps right); a right hover inserts AFTER it. `takeBackOpenShift` parts the strip on the
    /// hover side and the rise overlay is carried into it. nil at rest.
    @State private var takeBackSpliceSlot: Int?

    /// The deadband of stillness around dead-centre (pt) — within it the carry reads as a straight-up `.centre`
    /// splice (byte-true to today), past it the strip parts left or right with the hand (issue #153 item 27).
    /// First-pass; Carl tunes on device.
    private let carryDeadband: CGFloat = 40
    /// The maximum horizontal reach of the rise overlay, in page steps each way (issue #153 item 27) — the
    /// carried print can travel up to one slot left or right of dead-centre, the normal splice reach.
    private let carryMaxStep: CGFloat = 1
    /// The width (pt) over which the gap-open crosses from the left/centre part to the right part as the carry
    /// passes the deadband (issue #153 item 27 — the SMOOTH swap). The strip's part blends continuously across
    /// this band instead of teleporting `2·open·pageStep` at the deadband edge: the held centre frame slides
    /// through 0 at the band midpoint. First-pass; Carl tunes on device alongside `carryDeadband`.
    private let carryTransition: CGFloat = 60

    /// Vestigial: incremented on gesture-cancellation paths; nothing reads it since the DryingLine was retired.
    /// Remove with the dead take-back machinery.
    @State private var gestureResetTick = 0

    /// The plate's resting size. The plate stays ~320pt wide so the neighbours peek at the screen edges.
    private let plateSize = CGSize(width: 320, height: 444)

    /// The kerf SHRED rects for THIS plate (issue #153 item 24) — the 13 physically-narrower slices the 12
    /// edge-inset beams cut, in plate-POINT space. Derived from the SAME `laserDotCount` / `laserBeamEdgeInset` /
    /// `laserKerfWidth` the curtain draws its dots from, so the dots, the vaporised channels, and the crop are
    /// one geometry. Used to crop the snapshot (`ShredStrips.shreds`) and to position the lifting shreds
    /// (`LaserCurtainCut`). Pure math lives in `Kerf.shredRects` (regression-pinned in LightTableLayoutTests).
    private var shredRects: [CGRect] {
        Kerf.shredRects(plateWidth: plateSize.width, plateHeight: plateSize.height,
                        beamCount: laserDotCount, edgeInset: laserBeamEdgeInset, kerfWidth: laserKerfWidth)
    }
    /// The film rebate band height (top AND bottom) of a plate — `NegativeTrimGeometry.rebate`, the single
    /// source (NegativeTrimFrame.swift). Threaded into the laser cut so it knows where the picture aperture
    /// ends and the bare black sprocket band begins, for the empty-band cutoff (issue #153 item 2).
    private let plateRebate: CGFloat = NegativeTrimGeometry.rebate
    /// The horizontal black GUTTER of a plate (each side) — `NegativeTrimGeometry.gutter`, the single source
    /// (NegativeTrimFrame.swift). With `plateRebate` it bounds the plate's PICTURE area: the image content sits
    /// inset by `plateGutter` left/right and `plateRebate` top/bottom, so its size is `plateSize - (2·gutter,
    /// 2·rebate)`. The strip-tap un-projection (AH32) needs this to convert a plate-space tap into the SAME
    /// picture space the marker layer projects into, so the placed mask lands exactly under the finger.
    private let plateGutter: CGFloat = NegativeTrimGeometry.gutter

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

    // TAKE-BACK RISE-OVERLAY geometry (issue #153 item 2). The overlay snapshot starts down at the drying-line
    // slot and rises to dead-centre. The line is pinned at the screen bottom, so the rise START is BELOW the
    // strip's centre by this much, in the strip's local (centred) frame. Derived from the measured screen so it
    // tracks the real line position the way `beamYLocal` tracks the real beam; the constants below place it on
    // the line and size the thumbnail.
    /// How far above the very screen bottom the line's prints sit (the `DryingLine` lifts them clear of the home
    /// indicator + the peg headroom). Matches the line's own bottom padding + thumb half-height so the overlay
    /// launches from where the pegged print actually hangs. Tunable on device.
    private let takeBackLineInset: CGFloat = 66
    // PERCENTAGE-BAND LAYOUT (spec: docs/light-table-layout-spec.md). The old fixed `stripLiftForStreams = 150`
    // lift + a bottom-docked Streams UI left a much larger gap BELOW the strip than above it (the "dead gap").
    // The lift is now DERIVED from the five vertical bands (`LightTableBands`): the strip centres on `stripCentreY`
    // (below No Man's Land + the 7% B1 gap), so growing B1 slides the whole strip DOWN. See `bands(for:)`,
    // `stripLift(for:)`, and the body `centreOffset`.

    /// The band model for a given reference height (the full glass height incl. safe areas). Uses the fixed
    /// plate height as the strip band; every other position falls out as a share of `height`.
    private func bands(for height: CGFloat) -> LightTableBands {
        LightTableBands(height: height, stripHeight: plateSize.height)
    }

    /// The reference screen height the bands are computed against — the DEVICE-TRUE full glass height when the
    /// host threaded it in (`deviceScreenSize`, measured behind the viewfinder's `.ignoresSafeArea()` backdrop),
    /// else the locally-measured `geo.size.height` for previews / rigs. On device the nested reader under this
    /// overlay depth reports a safe-area-reduced (and width-inflated) size, so the threaded value is preferred —
    /// the SAME precedence the loupe uses (`deviceScreenSize` over the nested reader).
    private func referenceScreenHeight(geoHeight: CGFloat) -> CGFloat {
        deviceScreenSize.height > 0 ? deviceScreenSize.height : geoHeight
    }

    /// How far the strip is lifted ABOVE the screen centre so its centre lands on the band anchor
    /// (`stripCentreY`). Positive = up. Derived from the bands, replacing the old magic 150pt. Because the strip
    /// and the laser curtain share the same centred frame + offset, they move up together and the cut geometry
    /// stays self-consistent (the `beamYLocal` runway is re-derived from the DI, below).
    private func stripLift(for height: CGFloat) -> CGFloat {
        let b = bands(for: height)
        return height / 2 - b.stripCentreY
    }
    /// The overlay's starting scale — the print is a small pegged thumbnail on the line, growing to a full plate
    /// (1.0) as it rises into the gap. ~0.2 reads as the line thumb's footprint against the plate. Tunable.
    private let takeBackStartScale: CGFloat = 0.2

    // HAND-DRIVEN CUT tuning (issue #153 items 1/4 — Carl, build 356: "it's only doing it once it gets
    // released, not while it's swiping up… it does it very quickly… it can be slowed down"; build 361: the
    // laser-curtain rework). The cut is now driven by GEOGRAPHY — `feedFraction`, the plate fed up through the
    // beam — so there is no longer a hand-progress CAP: the strips separate exactly as far as the picture has
    // fed through the laser, and the release leg feeds the remainder. The only canned beat left is that
    // release leg.
    /// The release leg: after the finger lets go with the plate top past the beam, the cut completes from its
    /// hand-driven fed-through fraction to 1 over this duration (the rest of the plate feeds up and the strips
    /// fly off the top). SLOWER than the old 0.62 self-playing shred (Carl: too fast) so the fly-off reads.
    /// Tunable on device.
    private let tearReleaseDuration: Double = 0.75
    /// The release-leg HEAL close (item 1): how long `tearHealBoost` takes to drive the strip shut (0 → 1)
    /// once the cut commits. SHORTER than `tearReleaseDuration` so the successor is settled dead-centre
    /// BENEATH the strips while they're still flying off the top — the close happens DURING the destruction,
    /// not after it. First-pass; Carl tunes on device.
    private let tearHealCloseDur: Double = 0.4
    private let reduceMotionCrossfade: Double = 0.25

    // LASER-CURTAIN CUT tuning (issue #153 item 4 — Carl-specified: "the room has a laser trimmer"). The cut
    // is no longer an in-the-air tear; the negative is FED UP through a horizontal row of white laser beams
    // that slice the picture by GEOGRAPHY — above the beam it's vertical strips peeling off, below it's the
    // intact plate. Cut progress IS the fed-through fraction (no mapping constant); these only style the
    // beam row + the contact sparkle. All first-pass; Carl tunes the feel on device.
    /// How many laser beams idle across the curtain — DOUBLED to 12 (issue #153 item 24a, Carl 2026-06-11:
    /// supersedes the old 6-dot spec). Twelve edge-inset beams cut twelve channels strictly inside the plate, so
    /// the picture tears into 13 physically-narrower shreds (`Kerf`). The dots, the cut channels, and the crop
    /// all derive from this one count, so the comb and the destruction can never disagree.
    private let laserDotCount = 12
    /// Idle dot radius (pt). The dots brighten as the plate approaches but never grow. DOUBLED (issue #153 item
    /// 7a, Carl 2026-06-10: "twice the current size") from the old 2.5 so the trimmer's beam comb reads more
    /// boldly at idle. One constant — the dress-up is a single value change here. The KERF width (below) is tied
    /// to this so the vaporised channel is exactly the beam's diameter.
    private let laserDotRadius: CGFloat = 5.0
    /// The far-left and far-right beams are INSET from the plate edges by this much (issue #153 item 24b, Carl
    /// 2026-06-11: "the one on the far left and the far right shouldn't be right on the edge of the picture,
    /// because then it means it's sort of trimming the edge, which is not natural"). So the 12 beams cut 12
    /// channels STRICTLY INSIDE the plate → 13 shreds, and the two outermost shreds keep their uncut outer edges.
    /// First-pass; Carl tunes on device.
    private let laserBeamEdgeInset: CGFloat = 16.0
    /// The KERF width (pt) each beam vaporises as it cuts (issue #153 item 24c, Carl 2026-06-11: "those parts of
    /// the picture behind the laser will actually be the width of the laser, and the shreds that are left will be
    /// physically narrower"). Tied to the beam DIAMETER (`laserDotRadius * 2`) so the channel the laser removes is
    /// exactly as wide as the beam — the shreds between the cuts are narrower than a clean geometric split by the
    /// kerf they lose on each cut side. One source of truth: change the dot size and the kerf follows.
    private var laserKerfWidth: CGFloat { laserDotRadius * 2 }
    /// Resting (no plate near) dot opacity — subtly present while the table is on, per the spec ("ALWAYS
    /// visible … subtle at idle").
    private let laserIdleOpacity: Double = 0.35
    /// How many sparkle particles ride the contact line where the plate feeds through the beam. Cheap; a
    /// `TimelineView`/`Canvas` scatters small white motes along the slice. None under Reduce Motion.
    private let sparkleCount = 14

    // SPARK SHOWERS (issue #153 item 7c, Carl 2026-06-10: "the dots themselves throw spark showers" while the
    // film feeds). Discrete spark particles fly OFF each dot — a cutting-tool's spray — DISTINCT from and
    // ADDITIONAL to the contact-line `sparkle`. Drawn by a `TimelineView`/`Canvas` in `LaserCurtain`; only
    // while `feed > 0`; none under Reduce Motion. All FIRST-PASS named constants — Carl tunes the feel on device.
    /// How many sparks each dot emits at once. A small fan reads as a shower without choking the Canvas.
    private let sparkShowerPerDot = 5
    /// A spark's launch speed (pt per second). Sets how far the spray throws before its life runs out.
    private let sparkShowerSpeed: CGFloat = 130
    /// A spark's lifetime (seconds) — born at the dot, it flies its arc and fades out over this long, then the
    /// deterministic time-phase respawns it (a continuous shower, no per-frame RNG).
    private let sparkShowerLife: Double = 0.42
    /// Downward pull (pt per second^2) bending each spark's arc back down — the cutting-tool fall-off that makes
    /// the spray read as sparks, not a starburst.
    private let sparkShowerGravity: CGFloat = 320

    // ROOM OPEN/CLOSE CHOREOGRAPHY (issue #153 item 6 — Carl re-confirmed). The table is a darkroom that
    // lights up empty, then the film rolls in; switching off reverses it. All FIRST-PASS NAMED constants —
    // Carl tunes the feel on device.
    /// Switch-on BEAT 1: the empty room warms up — the backlit glass + the always-on fixtures (washing
    /// line, placeholder, lane fixture layers) fade into place. NO film yet.
    ///
    /// DOUBLED-AND-THEN-SOME (issue #153 item 6 — Carl: "the empty glowing room must READ before the film
    /// rolls in"). Was 0.45, which the OUTER 1.0s cross-dissolve in ViewfinderView swallowed whole — beat 1
    /// finished while the live feed was still dissolving away, so the empty room never registered on device.
    /// At 1.40 the warm-up CLEARLY OUTLASTS that 1.0s dissolve (the room is still warming for ~0.4s after the
    /// feed has fully gone), so the glowing-empty beat is its own readable moment before beat 2 rolls the film
    /// in. Beat 2 is scheduled `+ warmUpDuration` (see `playActivation`), so the beats stay STRICTLY sequential
    /// — doubling this just lengthens the empty beat; it does not overlap the roll-in. First-pass; Carl tunes.
    private let warmUpDuration: Double = 1.40
    /// Switch-on BEAT 2 — the dramatic THROW-IN (issue #153 item 18, Carl 2026-06-11: "the film strip being
    /// thrown down from the right more dramatically"). The reel is FLUNG in from off-screen right as one rigid
    /// film: a SNAPPIER spring than the old settle (lower response = faster arrival) with a STRONGER overshoot
    /// (lower damping = the reel overshoots dead-centre and rocks back to rest, a thrown-object bounce rather
    /// than a soft glide). Was `rollInResponse 0.52` / `rollInDamping 0.82` (a gentle settle — Carl wanted more
    /// drama). First-pass; Carl tunes the throw on device.
    private let throwInResponse: Double = 0.34
    private let throwInDamping: Double = 0.62
    /// Switch-off BEAT 1 — the reel is PULLED OFF FIRST, carrying THE THROW-IN'S BEAT IN REVERSE (issue #153
    /// item 21, Carl on build 372: the pull-off "should be just following the same beat as [switch-on], just in
    /// reverse… still extremely fast" before). The reel LEAVES with the same drama it arrived with: the SAME
    /// spring family as the throw-in (`throwInResponse` / `throwInDamping`), played OUT to the right edge —
    /// NOT a quick 0.34s exit ease. The order is unchanged (film out first, de-glow after); only the tempo
    /// changes. `peelOutSettle` is the spring's perceptual settle, used ONLY to schedule the de-glow strictly
    /// AFTER the pull-off completes (a spring has no exact "duration", so the schedule reads its settle time).
    /// Matched to the throw-in's perceptual arrival so the two beats are mirror-symmetric in length.
    private var peelOutResponse: Double { throwInResponse }
    private var peelOutDamping: Double { throwInDamping }
    private let peelOutSettle: Double = 0.55
    /// Switch-off BEAT 2 — the slow DE-GLOW, carrying THE WARM-UP'S BREATH IN REVERSE (issue #153 item 21, Carl:
    /// the de-glow "should… follow the same beat as [the warm-up]"). The de-glow now takes EXACTLY as long as the
    /// warm-up (`warmUpDuration`, 1.40s — VERDICT-LOCKED on the warm-up side) and uses the SAME timing-curve
    /// family, so the room cools over the same breath it warmed up in. It begins ONLY once the strip has fully
    /// peeled off the table (scheduled after `peelOutSettle`). The room dissolving back to the viewfinder is the
    /// exact reverse of the empty room warming up.
    private var deGlowDuration: Double { warmUpDuration }

    // RETIRED top-right undo disc (issue #153 item 32): the disc is gone (see the part-4 note near `finishCut`);
    // the four geometry constants here (undoDiscSize/undoDiscTrailingInset/undoDiscTopInset/undoRingWidth) are
    // unused, kept for reference only.
    private let undoDiscSize: CGFloat = 46
    /// The named coordinate space the floating tool pill measures its own rect + drag-start against (the table's
    /// outer surface, above both the strip and the loupe).
    static let tablePillSpace = "tablePillSpace"
    /// Build 899: the ROOT coordinate space the teleport overlay draws in — so the DRAIN can sit exactly over
    /// the REAL strip negative (captured at its on-screen rect) and the CHANNEL can pour from the strip's
    /// actual bottom edge down to the lane middles (also captured here). One space spanning strip + lanes.
    static let teleportSpace = "teleportSpace"
    private let undoDiscTrailingInset: CGFloat = 18
    private let undoDiscTopInset: CGFloat = 6
    private let undoRingWidth: CGFloat = 3
    /// THE TAKE-BACK WINDOW (seconds) — how long the undo stays available after a cut, and the EXACT span the
    /// draining ring empties over. The auto-confirm task waits this long; the ring animates 1 → 0 with a linear
    /// curve of this duration, so the ring reaching empty and the window elapsing are the same instant (the pure
    /// mapping is `RoomStaging.undoWindowRemaining`). Was an inline `.seconds(4)` in `finishCut`; named here so the
    /// timer and the stroke share one source of truth. First-pass; Carl tunes the window on device.
    private let undoWindowSeconds: Double = 4

    /// THE DRAG-DOWN-TO-SAVE HINT's bottom inset (issue #153 item 23, Carl 2026-06-11: "the hint is currently
    /// showing behind the washing line area, so it's not very helpful. It should be between the film strip and
    /// the washing line, so a little bit higher"). The keep ("save") hint floats this far up from the bottom
    /// edge so it sits in the CLEAR BAND between the strip's bottom edge and the line's top edge — fully ABOVE
    /// the line's territory and below the strip, so it is never occluded by the line, its pegs, or hung prints.
    ///
    /// RIG-MEASURED BAND (S6, iPhone 17 Pro, 844pt screen): at rest the focused strip plate spans pt[269..679]
    /// and the washing-line territory (pegs/prints, including prints hung) begins at pt ~731 — so the truly
    /// clear gap is pt[679..731] (centre ~705). The OLD 256 put the hint at pt ~588, INSIDE the strip plate;
    /// 135 lands the word's ~20pt block centred in the [679..731] gap (≈pt 689..709), clearing BOTH the plate
    /// above and the line/pegs/prints below.
    private let keepHintBottomInset: CGFloat = 135

    /// An in-flight shred: the frame being torn, its render, the 13 precomputed kerf-cropped shreds, and the
    /// animated progress (0 → 1). `strips` is cropped once when the shred starts, not per animation tick.
    /// `progress` is the FED-THROUGH fraction (issue #153 item 4): 0 = plate fully below the beam, 1 = the
    /// whole plate has fed up through the laser curtain and the strips have flown off the top. Hand-driven
    /// while the finger feeds the plate up; the release leg animates it the rest of the way.
    private struct ShredState: Equatable {
        let id: UUID
        let render: CGImage
        let strips: [CGImage?]
        var progress: Double
    }

    // LASER-CURTAIN GEOMETRY (issue #153 item 4). The beam row sits at a fixed y in the STRIP's local frame
    // (the centred ZStack the plates live in). It is "halfway between the resting plate's top edge and the
    // screen top", so it needs the measured screen height and the strip's centre offset — both captured from
    // the body's `GeometryReader` into state on layout, so the gesture handlers (which compute the fed-through
    // fraction on every tick) can read them without a geo in scope.
    @State private var screenHeight: CGFloat = 0
    @State private var stripCentreOffset: CGFloat = 0

    /// How far BELOW the Dynamic Island's bottom edge the laser row sits (spec: "the laser table below the
    /// Dynamic Island"). Small — the beam should hug just under the DI, in the No Man's Land / B1 boundary above
    /// the strip. The DI bottom is taken as the top safe-area inset (with a 5.5%-of-glass floor so a device that
    /// under-reports the inset still clears the island). Carl tunes the exact clearance on device.
    private let beamBelowDynamicIsland: CGFloat = 4

    /// The laser curtain's y in the strip's LOCAL (centred) coordinate frame — where the plates and strips
    /// are positioned. Anchored just BELOW the Dynamic Island. `screenHeight` / `stripCentreOffset` must be
    /// the same full-glass pair the curtain `.frame` and strip lift use (see appear / geo.size sync) — a
    /// nested-reader height paired with a device-true centreOffset was the build-2070 sprocket-row miss.
    private var beamYLocal: CGFloat {
        LaserCurtainGeometry.beamYLocal(glassHeight: screenHeight,
                                        centreOffset: stripCentreOffset,
                                        safeTop: deviceSafeArea.top,
                                        beamBelow: beamBelowDynamicIsland,
                                        plateHeight: plateSize.height)
    }

    /// The drying-line slot's y in the strip's LOCAL (centred) frame — where the take-back rise overlay
    /// LAUNCHES from (issue #153 item 2). The line is pinned at the screen bottom, so this is the screen
    /// bottom in that same centred frame (`+screenHeight/2 - stripCentreOffset`) lifted by `takeBackLineInset`
    /// to land on the pegged print. Mirrors `beamYLocal`'s screen-top derivation, on the opposite edge. Falls
    /// back to a sensible gap below the plate before the first layout measures the screen.
    private var takeBackStartYLocal: CGFloat {
        guard screenHeight > 0 else { return plateSize.height / 2 + 120 }
        let screenBottomLocal = screenHeight / 2 - stripCentreOffset
        return screenBottomLocal - takeBackLineInset
    }

    /// The plate's current TOP-edge y in the strip's local frame for the CURRENT frame under a vertical
    /// up-drag: its centre follows the finger (`drag.height`, negative when up) so the top edge is
    /// `drag.height - plateSize.height/2`. Used to derive the fed-through fraction by geography.
    private func plateTopLocal(dragY: CGFloat) -> CGFloat {
        LaserFeed.plateTopLocal(dragY: dragY, plateHeight: plateSize.height)
    }

    /// The FED-THROUGH fraction (issue #153 item 4) — cut progress BY GEOGRAPHY, no mapping constant. How much
    /// of the plate has crossed up past the laser curtain: `(beamY - plateTopY) / plateHeight`, clamped 0…1.
    /// 0 while the plate top is still below the beam (nothing fed); 1 once the whole plate has fed up past it.
    /// Driven directly by the finger via `drag.height` while up-dragging; reverses naturally when pulled back
    /// down (the strips rejoin below the beam). Only meaningful on a vertical up-drag.
    private func feedFraction(dragY: CGFloat) -> Double {
        LaserFeed.feedFraction(dragY: dragY, beamYLocal: beamYLocal, plateHeight: plateSize.height)
    }

    /// The live fed-through fraction for the centred plate under the current up-drag (0 when not up-dragging).
    private var liveFeedFraction: Double {
        guard dragAxis == .vertical, drag.height < 0 else { return 0 }
        return feedFraction(dragY: drag.height)
    }

    private var current: LightTableFrame? { frame(at: session.currentIndex) }

    /// X62 — the centred tile is a still-rendering video / Live placeholder. It is reachable by paging and shows
    /// its X46 progress, but the vertical keep/cut/publish verdict and the strip brush are fail-closed BLOCKED
    /// until it flips to a reviewable negative. Keyed on `.isRendering`, so it covers Live exactly like video.
    private var isCurrentRendering: Bool { current?.isRendering == true }

    /// A frame at an absolute index in the PAGEABLE strip (undecided negatives + still-rendering tiles, X62), or
    /// nil when out of range (so the filmstrip can ask for prev/next and get nothing past the ends — no neighbour
    /// peeks there). Kept prints have left for the drying line; a still-rendering video/Live tile rides the
    /// newest end and is reachable here (shown with its X46 progress, verdict/brush fail-closed blocked).
    private func frame(at index: Int) -> LightTableFrame? {
        let f = session.pageableFrames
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
        // X46 / X62 — the PAGEABLE set is undecided negatives followed by still-rendering video / Live tiles
        // (which ride the reel's newest end with their in-place X46 progress bar). Windowing the unified set
        // (rather than special-casing rendering at `base + k`) keeps ONE index→frame map so a rendering tile can
        // now be the centred `current` — reachable + shown, but fail-closed blocked from keep/cut/develop/brush
        // until it flips to `.undecided`. Only `|index - centre| <= radius` mount; the rest stay unmounted.
        let frames = session.pageableFrames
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
        StripGeometry.restX(index: index, currentIndex: session.currentIndex,
                            pageStep: pageStep, stripOffsetX: stripOffsetX)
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
        // Gate on `effectiveHeal` (NOT `dragAxis`): the release-leg `tearHealBoost` must keep closing the
        // strip AFTER the finger lets go (issue #153 item 1), and `effectiveHeal > 0` is precisely "a vertical
        // verdict is in progress OR a cut is committing" — `tearHealBoost` is only ever non-zero during a
        // committed cut release, and the live heal only during a vertical drag, so the old `dragAxis` guard is
        // now redundant. During the release leg `dragAxis` is still `.vertical` anyway (we don't zero it until
        // `finishCut`), so this is a strict superset of the old behaviour with the late-beat lurch removed.
        // A60 — the PAGED count. `index` comes from the mounted window over `pageableFrames`, so measuring the
        // strip with `negativeFrames.count` was short by however many clips were rendering.
        return StripGeometry.healShift(index: index, currentIndex: session.currentIndex,
                                       frameCount: session.pageableFrames.count,
                                       pageStep: pageStep, heal: effectiveHeal)
    }

    /// The LIVE take-back gap-open shift for the frame at absolute `index` (issue #153 items 1/4/27). The INVERSE
    /// of the heal: while a continuous take-back is in flight the strip must VACATE a slot on the HOVER side so
    /// the carried print can settle into it, MIRRORED about the centre line (item 27, Carl: "that side of the
    /// center picture must open up"). A `.centre`/`.left` hover parts the centre + its right tail RIGHT (the
    /// byte-true straight-up open — room opens on the left); a `.right` hover parts the centre + its left tail
    /// LEFT (room opens on the right). Proportional to `takeBackOpen`; at `takeBackOpen == 1` the parting tail
    /// sits exactly one step out — pixel-identical to where the post-`unkeepSplice` `restX` will place it once
    /// the print becomes the centre (the seamless swap, pinned in the carry hand-off tests). Gated on
    /// `liveTakeBack` so it is zero at rest and during a committed take-back, where `restX` already carries it.
    ///
    /// CONTINUOUS ACROSS THE CENTRE LINE (issue #153 item 27). It reads the carryX-keyed `gapOpenShift`, which
    /// BLENDS the left/centre part into the right part across the `carryTransition` band rather than flipping at the
    /// deadband edge — so crossing the centre mid-carry slides the strip smoothly instead of teleporting it
    /// `2·open·pageStep` beneath the carried print (the snap the review caught). Left of the deadband it is
    /// byte-true to the straight-up / left-carry open; at the band's far edge it is byte-true to the right part.
    private func takeBackOpenShift(index: Int) -> CGFloat {
        guard takeBackOpen > 0, liveTakeBack != nil else { return 0 }
        return TakeBackCarry.gapOpenShift(index: index, currentIndex: session.currentIndex,
                                          carryX: takeBackCarryX, deadband: carryDeadband,
                                          transition: carryTransition, open: takeBackOpen, pageStep: pageStep)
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

    /// The ROLL-IN offset of the WHOLE reel (issue #153 item 6, switch-on beat 2 / switch-off beat 1). The
    /// film parks fully off-screen right (`!filmIn`) and rests dead-centre (`filmIn`); animating `filmIn`
    /// throws the entire rigid strip in (switch-on) or peels it back out the same side (switch-off). Applied to
    /// the strip CONTAINER, so it composes with — and never disturbs — the per-frame paging math (`restX`,
    /// `stripOffsetX`): those position frames WITHIN the reel; this moves the reel as one body.
    ///
    /// COMPLETELY ABSENT THROUGH THE WARM-UP (issue #153 item 18, Carl 2026-06-11: "initially I should not see
    /// [the strip] at all"). The park distance is `screenWidth + pageStep` — a full screen-width past
    /// dead-centre PLUS one page step — so even the LEFT-spilling neighbour (its centre at `-pageStep`) clears
    /// the right edge of the glass on any device. The strip is parked off-screen the WHOLE time the surface is
    /// cross-dissolving in over the live feed (the outer 1.0s dissolve in ViewfinderView): a thing parked off
    /// the right edge is invisible whether the surface is at 0% or 100% opacity, so the warm-up (beat 1) shows
    /// NO film, and the only thing the dissolve can reveal is the empty glowing room. The throw-in (beat 2)
    /// brings it from this park to dead-centre.
    private func rollInOffsetX(screenWidth: CGFloat) -> CGFloat {
        RoomStaging.rollInOffsetX(filmIn: filmIn, screenWidth: screenWidth, pageStep: pageStep)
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
    /// DOWN to the drying line (keep) or UP through the laser curtain (cut), the strip CLOSES behind it the
    /// same way. So heal is the max of the keep progress and — for the cut — the FED-THROUGH fraction
    /// (`liveFeedFraction`), so the strip closes exactly as much of the picture has been consumed by the beam.
    /// At most one is ever non-zero (a vertical drag is one direction); unifying them keeps keep and cut on
    /// the identical close (issue #153).
    private var healProgress: Double { max(keepProgress, liveFeedFraction) }

    /// The EFFECTIVE heal that `healShift` reads: the live `healProgress` OR the release-leg `tearHealBoost`,
    /// whichever is larger (issue #153 item 1). During the drag this is the live heal; on a committed cut
    /// release the boost takes over and drives it to 1 ALONGSIDE the laser feeding the plate through, so the
    /// successor is settled dead-centre beneath the strips by the time `finishCut` re-indexes — nothing moves
    /// after the destruction ends.
    private var effectiveHeal: Double { max(healProgress, Double(tearHealBoost)) }

    /// Cover-flow scale — DISABLED (Carl: the neighbours "shouldn't grow bigger"; a real strip doesn't do
    /// that, and the shrunk neighbours left open-air gaps between the pictures instead of the black film
    /// frame-line). Every plate stays full size (1.0) so they butt FLUSH; the black gutter inside each
    /// `NegativeTrimFrame` is what separates the pictures. Kept as a stub — and still derived from the
    /// frame's effective screen-x (`effectiveX`) so re-enabling the curve is a one-line change at the call
    /// site rather than re-threading geometry through the position-driven strip.
    private func coverFlowScale(effectiveX: CGFloat) -> CGFloat { 1.0 }

    /// The dev peak-memory HUD ("current / peak"), shown on the Light Table too. Gated on the Settings >
    /// Developer "Memory watchdog" master switch (read straight from UserDefaults — the Light Table holds no
    /// `AppSettings`) and `#if DEBUG` (the watchdog is DEBUG-only). SAME SWITCH as the one that decides whether
    /// the watchdog samples at all, deliberately: "off" is one concept, so the HUD can never draw a reading the
    /// sampler is no longer producing. With the switch off, `MemoryWatchdog.currentMB`/`peakMB` would just
    /// return a stale last value, so gating the HUD on the same key is what keeps the two honest together.
    ///
    /// THE GATE IS OUTSIDE THE `TimelineView`, deliberately, matching `ViewfinderView`'s shape. It used to be
    /// inside: the `TimelineView` mounted unconditionally and only the `Text` was gated, so with the HUD OFF —
    /// its default, i.e. always, for everyone — the Light Table still ran a 2Hz clock over an empty overlay.
    /// An ungated tick contradicting its own stated intent.
    ///
    /// The trade this makes, since the old shape's "re-reads the toggle each ~0.5s tick" was load-bearing here
    /// in a way it is not in `ViewfinderView`: that view gates on `settings.memoryWatchdog`, an `@Published` on
    /// an observed `AppSettings`, so its gate re-evaluates reactively. This view has no `AppSettings` and reads
    /// UserDefaults statically, so the toggle is now sampled when the body evaluates rather than twice a second.
    /// In practice the HUD is reached by leaving the Light Table for Settings and coming back, which remounts
    /// this view and re-reads the toggle; the cost of the alternative is a permanent 2Hz clock in every session
    /// to serve a toggle that flips approximately never.
    @ViewBuilder private var memoryHUD: some View {
        #if DEBUG
        if AppSettings.storedMemoryWatchdog() {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                Text("\(Int(MemoryWatchdog.shared.currentMB.rounded())) / \(Int(MemoryWatchdog.shared.peakMB.rounded())) MB")
                    .font(.system(size: 7, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.4), in: Capsule())
            }
            .padding(.leading, 14).padding(.bottom, 52)
            .allowsHitTesting(false)
        }
        #endif
    }

    private func provenanceClickName(_ id: UUID) -> String? {
        guard let publishContext else { return nil }
        let name = publishContext.clickName(id)
        return name == String(id.uuidString.prefix(8)) ? nil : name
    }

    // (`stripProvenance` retired with the on-photo pill — the band computes its own always-on summary via
    //  `bandProvenance`, independent of the toolbar toggle.)

    private func loupeProvenance(for frame: LightTableFrame) -> ProvenanceOverlaySummary? {
        ProvenanceOverlayPresentation.loupe(isVisible: session.showProvenance, currentFrame: frame,
                                            clickName: provenanceClickName,
                                            photographerEmail: accountEmail)   // X57 — "Taken by <email>"
    }

var body: some View {
        // PIN the surface to the MEASURED screen size. The filmstrip is intentionally wider than the
        // screen (neighbours spill past both edges); on a real device that spill was expanding the surface
        // past the screen width, so every LEFT-anchored element (the power switch, the drying line) slid
        // off the left edge while the centred plate still looked fine — exactly Carl's report. A hard
        // `.frame(width:)` from the GeometryReader can't be overridden by oversized content, so the surface
        // is EXACTLY the screen and the left-anchored chrome stays on-screen. (The simulator computed the
        // width differently and hid this; the device exposed it. `maxWidth: .infinity` was not enough.)
        GeometryReader { geo in
            // The reference full-glass height the five vertical bands are shares of (spec:
            // light-table-layout-spec.md). `refH` prefers the device-true `deviceScreenSize` the host threaded in
            // (the nested reader here reports a safe-area-reduced height on device), so the bands are computed
            // against the same honest glass the loupe trusts. The strip lift + laser curtain read `refH` via
            // `stripLift(for:)`; the Streams rack derives its band from the strip's rendered bottom + `refH`
            // directly (see `PublishBandRackMount`), so no whole-band `LightTableBands` value is materialised here.
            let refH = referenceScreenHeight(geoHeight: geo.size.height)
            // The strip's centre nudge — half the safe-area asymmetry (the Dynamic Island top inset is larger
            // than the bottom), so the film roll is balanced on the actual glass. Shared by the strip, the
            // hint, AND the laser curtain so they all sit in the SAME centred local frame the cut geometry
            // (`beamYLocal`) is computed in.
            // BAND LAYOUT: LIFT the whole strip up by the band-derived `stripLift(for:)` (no longer a magic 150)
            // so its centre lands on the band anchor (`stripCentreY`) — the gaps above (B1) and below (b1) the
            // strip come out EQUAL by construction. The shred-laser curtain shares this same centred frame +
            // offset, so it moves up with the strip and the cut geometry stays self-consistent; the beam's own y
            // is re-anchored just below the Dynamic Island (see `beamYLocal`).
            let centreOffset = (geo.safeAreaInsets.bottom - geo.safeAreaInsets.top) / 2 - stripLift(for: refH)
            ZStack {
                // X38 — do NOT blur the live camera frame while the room is still dark. The backdrop used to
                // mount (opacity 0) on the bean-tap turn and pay a full-frame SwiftUI `.blur` during first
                // layout — work that blocked paint before `onAppear` ever ran.
                if roomLit {
                    FrostedViewfinderBackdrop(frame: liveFrame)
                        // Switch-on beat 1 / switch-off beat 3: the backlit glass ramps in with the room.
                        .transition(.opacity)
                }

                if let progress = importProgress {
                    switch progress.phase {
                    case .warmingUp:
                        importWarmUpSurface(progress, size: geo.size)
                            .opacity(roomLit ? 1 : 0)
                    case .importing:
                        attendedImportSurface(progress, size: geo.size)
                            .opacity(roomLit ? 1 : 0)
                    }
                } else if current != nil {
                    // X38 — beat 1 is an EMPTY room. The filmstrip used to mount (parked off-screen) on the
                    // bean-tap turn over an already-loaded pocket, so first layout did full plate work before
                    // paint. Gate on `roomLit` so the first frame after open is cheap black chrome only;
                    // `playActivation` lights the room, then this mounts for the roll-in.
                    if roomLit {
                    // The filmstrip spills past both edges on purpose. Host it inside a `Color.clear` so the
                    // spill is VISUAL ONLY and does not expand the pinned surface.
                    Color.clear
                        .overlay {
                            filmstrip
                                // ROLL-IN (issue #153 item 6, beat 2): the reel is a RIGID film parked
                                // off-screen right in beat 1 and rolled to rest in beat 2 — it slides in as one
                                // body, never fades or floats or staggers in. The whole strip is moved by a
                                // single container offset (`rollInOffsetX`); the per-frame paging math is
                                // untouched. On switch-off this same offset peels it back out the right side.
                                .offset(x: rollInOffsetX(screenWidth: geo.size.width))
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
                                // ITEM 6 — GESTURE PRECEDENCE AT THE UN-ZOOMED STRIP LEVEL. When a drag-based edit
                                // tool is armed (`editToolArmed` — the removal/DoF brush), DISABLE this strip pan
                                // (`including: .subviews`) so the armed edit surface owns the drag and the film no
                                // longer scrolls under the finger. Not armed -> full strip pan as before (`.all`).
                                // X23/X29 — while Import / identity / host modals are up, disable the
                                // strip pan AND plate taps (`.none`). `.subviews` would still let plate
                                // `onTapGesture` fire under a confirmationDialog.
                                // A84 — the AN-T6 play-once freeze is GONE from this mask; a pan now cancels
                                // playback instead. The whole law is `StripPanAvailability.mask`.
                                .highPriorityGesture(dragGesture, including: stripPanGestureMask)
                                // X37 / AN-T6 — UIKit pass-through long-press → play-through-once (not press-and-hold).
                                // Window observer recognizes simultaneously with strip pan; drag past
                                // allowableMovement cancels recognition so paging is never starved.
                                .overlay {
                                    StripLivePressCatcher(
                                        enabled: LivePhotoApertureChrome.stripPressEnabled(
                                            roomLit: roomLit,
                                            inspecting: inspecting != nil,
                                            isLivePhoto: centredLivePhotoFrame != nil,
                                            isDeveloping: centredLivePhotoIsDeveloping)
                                            && !overlayBlocksUnderlyingHits
                                            && !session.editToolArmed,
                                        onPlayOnce: {
                                            guard LivePhotoApertureChrome.stripPressEnabled(
                                                roomLit: roomLit,
                                                inspecting: inspecting != nil,
                                                isLivePhoto: centredLivePhotoFrame != nil,
                                                isDeveloping: centredLivePhotoIsDeveloping),
                                                  !overlayBlocksUnderlyingHits,
                                                  !session.editToolArmed else { return }
                                            stripLiveAperture.playThroughOnce()
                                        }
                                    )
                                }
                        }
                        // GESTURE EXCLUSIVITY while inspecting (issue #153 loupe rebuild): the loupe owns
                        // every touch, so the strip — its pan AND its full-width hit band — must receive
                        // nothing underneath the overlay. Dropping hit-testing here is the structural half of
                        // the fix (the overlay's own full-screen high-priority gesture set is the other);
                        // together no left/right swipe can leak through to page the reel behind the loupe.
                        // X23/X29 — same gate for Import / Who is this? / Hub / Settings: the strip's
                        // `highPriorityGesture` otherwise steals taps from confirmationDialog + picker sheets
                        // and fires face "Who is this?" underneath.
                        .allowsHitTesting(inspecting == nil && !overlayBlocksUnderlyingHits)
                        // Dead-centre on the FULL SCREEN, not the safe content area. The surface is pinned to
                        // `geo.size` (safe-area-reduced), so a plain centre sits low because the Dynamic
                        // Island makes the top inset larger than the bottom. Nudge up by half that asymmetry
                        // so the film roll is balanced on the actual glass (Carl: "a hair low").
                        .offset(y: centreOffset)

                    // LASER CUT (issue #153 item 4) — the geographic split: below the beam the plate is intact,
                    // above it the picture is 13 lifting shreds (12 beam channels). It is a SIBLING of the strip (not a plate
                    // overlay) so it owns the feed geometry against the FIXED beam rather than inheriting the
                    // plate's finger-follow offset. Behind the beam comb (the plate feeds UP through the
                    // beams). Present only while a cut is mounted.
                    cutLayer
                        .frame(width: plateSize.width, height: plateSize.height)
                        .offset(y: centreOffset)
                        .allowsHitTesting(false)

                    // TAKE-BACK RISE (issue #153 item 2) — the print travelling up off the drying line INTO the
                    // gap the strip just opened. A snapshot of the returning print (the same pixels the real
                    // plate will show), positioned in the strip's centred frame and driven by `takeBackRise`
                    // from the line slot (`takeBackStartYLocal`, small) up to dead-centre (full size). The real
                    // plate is held invisible beneath it (the shred/take-back gate in `plate`) so the gap reads
                    // as genuinely vacant; at the landing the overlay clears and the real plate is revealed in a
                    // pixel-aligned swap. Above the strip so it floats over the parting neighbours.
                    takeBackRiseOverlay
                        .offset(y: centreOffset)
                        .allowsHitTesting(false)
                    } // roomLit — X38 deferred filmstrip mount
                } else if roomLit {
                    // K18 — lift the empty cluster (glyph + "Nothing left on the table" + Import) UP to just
                    // NORTH of screen centre so it stands proud in its own space instead of crowding the Streams
                    // UI docked in the lower ~33% of the glass. A fraction of the glass height above dead-centre.
                    // X38 — also gated on roomLit so dark first paint stays empty black.
                    emptyState
                        .offset(y: -geo.size.height * 0.14)
                        // X23/X29 — Import dialog over empty table must not leave the CTA hittable under the sheet.
                        .allowsHitTesting(!overlayBlocksUnderlyingHits)
                }

                // ALWAYS-ON FIXTURES (issue #153 item 6). The table's permanent furniture — anything that is
                // PART OF THE ROOM, not part of the film. It warms in with beat 1 and dims out with beat 3 via
                // one shared opacity group, so a fixture layer composes here without its own choreography. The
                // washing line is a fixture too but keeps its own bottom overlay (below) for its safe-area
                // pinning; lane A's laser curtain is wired as its own sibling layer above (it needs the beam
                // geometry + live feed), so `fixtures` is the generic seam for any FUTURE always-on layer.
                // X38 — mount only when lit (same class as filmstrip / LaserCurtain).
                if roomLit {
                    fixtures
                }

                // LASER CURTAIN (issue #153 item 4) — the trimmer's beam comb. A row of RED laser dots (a
                // white-hot core in a red bloom — the one sanctioned colour, descriptive of the object) idles at
                // `beamYLocal` ALWAYS while the table is on (subtle at idle, brightening as the plate feeds up to
                // it), with NO downward beam (items 7a/7b dropped it). It shares the strip's centred frame
                // (`centreOffset`) so the cut geography (`beamYLocal`, the plate top edge) lines up. No hit
                // testing (it never steals the pan). A ROOM FIXTURE: it warms in with beat 1 and dims out with
                // beat 3, keyed to `roomLit` (lane C's room choreography) — the trimmer's beam comb is part of
                // the room, present the whole time the table is lit, INDEPENDENT of whether the film has
                // rolled in yet (so it does not vanish when the strip empties — every negative kept/shredded).
                // Its geometry (`beamYLocal`, `plateSize`) is constant-derived, not plate-derived, and `feed`
                // is harmlessly 0 with no cut in flight, so idle rendering is correct with an empty strip.
                // Hidden while the loupe is up (`inspecting == nil`) so it doesn't show through the inspect
                // surface, matching the other room chrome. Mounted here, alongside `fixtures`, rather than
                // inside the `current != nil` branch where it used to live — that wiring made the room's one
                // permanent fixture disappear whenever there was no film.
                // X38 — do NOT mount LaserCurtain while the room is dark. It owns multiple
                // `TimelineView(.animation)` Canvas layers; mounting at opacity 0 still schedules them
                // on the first LT body evaluation and contended with bean-tap paint.
                if roomLit {
                LaserCurtain(beamYLocal: beamYLocal,
                             plateWidth: plateSize.width,
                             dotCount: laserDotCount,
                             dotRadius: laserDotRadius,
                             edgeInset: laserBeamEdgeInset,
                             idleOpacity: laserIdleOpacity,
                             sparkleCount: sparkleCount,
                             sparkShowerPerDot: sparkShowerPerDot,
                             sparkShowerSpeed: sparkShowerSpeed,
                             sparkShowerLife: sparkShowerLife,
                             sparkShowerGravity: sparkShowerGravity,
                             feed: shred?.progress ?? 0,
                             reduceMotion: reduceMotion)
                    // Full-glass frame (same `refH` the strip lift uses). Nested `geo.size` + device-true
                    // centreOffset was the build-2070 sprocket-row miss — Canvas mid-Y drifted from beamYLocal.
                    .frame(width: deviceScreenSize.width > 1 ? deviceScreenSize.width : geo.size.width,
                           height: refH)
                    .offset(y: centreOffset)
                    .opacity(inspecting == nil && importProgress == nil ? 1 : 0)
                    .allowsHitTesting(false)
                }

                // Item 8 — the hand-driven verdict HINT. Only while the FINGER is down on a vertical drag: the
                // word grows in as |drag.height| nears the commit threshold and VANISHES the instant the hand
                // lets go — `dragActive`, not `drag != 0`, because the committed cut release holds `drag`
                // non-zero while the laser feeds the plate through (issue #153 item 1: the word must not linger
                // through the destruction). Suppressed while the loupe is up (`inspecting == nil`) — the
                // strip's gesture is disabled then, so this can't fire, but gating it keeps the table chrome
                // fully hidden behind the inspect surface. Placed below the filmstrip so it sits over the
                // surface, above the plate.
                if inspecting == nil, importProgress == nil, dragActive, dragAxis == .vertical, drag.height != 0 {
                    dragHint
                        .offset(y: centreOffset)
                }

                // NOTE: no undo chrome mounts here — the shred take-back lives on the floating tool bar
                // (undo chip + card Undo; see the part-4 note near `finishCut`).
                if let frame = inspecting {
                    inspectOverlay(frame, safeArea: effectiveSafeArea(geo.safeAreaInsets))
                    // X30 — loupe provenance mounts as a GeometryReader overlay (below), not a ZStack sibling:
                    // centering a full-glass-tall frame here shoved it under the Island on device (build 1598).
                }

                // FILMSTRIP-NATIVE REMOVAL (#676 / build 1571): confirm / spinner stay on the strip.
                // Undo lives on floating-toolbar L1 only (X32) — no duplicate on-photo Undo chrome.
                // Mounted above the plates, below the loupe (so a deliberate loupe open still owns the glass).
                if inspecting == nil, importProgress == nil, roomLit {
                    stripRemovalChrome(screen: geo.size, safeArea: effectiveSafeArea(geo.safeAreaInsets))
                        .allowsHitTesting(!overlayBlocksUnderlyingHits)
                        // X60 — whenever the pending removal clears from ANY path (confirm auto-clears it, Cancel,
                        // mode reset, surface deactivate), tear down the armed ring + its countdown so no task
                        // dangles and the ring never lingers armed with nothing pending.
                        .onChange(of: session.stripPendingRemoval) { _, pending in
                            if pending == nil { disarmStripRemoval() }
                        }
                }

                // C49 — THE TABLE'S NOTICE LAYER. Build 1568 F3 mounted the refusal banner ABOVE the
                // loupe because a refusal raised under the full-screen inspect overlay was invisible
                // (Carl: "nothing happened"). That is now fixed on the loupe's own side —
                // `LightTableInspectEditor.loupeRefusalBanner` draws at loupe level, for every media
                // type and every mode — so the table's copy genuinely does NOT MOUNT while the loupe
                // presents. It must not be `.opacity(0)` or `.allowsHitTesting(false)` instead: the
                // window-level `LoupeTapCatcher` would still be handed the tap.
                noticeLayer(glassWidth: pillLayoutSize(geo: geo).width)

                // Hit sink mounts as an OUTER overlay (after the pill) — see `.overlay` below. Keeping
                // it out of this ZStack avoids racing the pill / Streams overlays for hit ownership.
            }
            // The hard pin: exactly the screen, never wider (the fix for the off-screen left-anchored chrome).
            .frame(width: geo.size.width, height: geo.size.height)
            // LIVE PEAK-MEMORY HUD on the Light Table too (Carl's request) — same "current / peak" readout as
            // the viewfinder, so memory can be watched while scrolling the table (the ±5 hydration window).
            .overlay(alignment: .bottomLeading) { memoryHUD }
            // THE STANDALONE BULK-SHRED UNDO DISC IS GONE (this wave, part 4). The bulk-shred take-back now rides
            // the bar's temporary undo chip + the card's gated Undo action (both backed by `undoAvailable` /
            // `performUndo`, which handle the single AND the bulk pending sets), so there is no separate corner disc.
            // AH34a — the STRIP "Who is this?" menu, popped IN PLACE on a detected-face tap (NO zoom). On a PHOTO
            // it mirrors the loupe's `confirmationDialog` (`LightTableInspectEditor`): the EXISTING roster members
            // (never an "add a new person" entry — the never-mint guarantee, §4.7), the current identity marked
            // "(identified)", a Blur / Unblur action, and Cancel. Picking a member teaches their profile + un-blurs
            // the face through the session's `identifyDetectedFace`; Blur / Unblur flips the obscure state through
            // `setDetectedFaceHidden` (AH33 — blurring a recognised face clears its identity).
            //
            // A35 — WHAT IT OFFERS NARROWS ON A CLIP, and every part of the menu narrows together off ONE value:
            // `StripFaceMenuTarget.offer`, computed once from the frame. A clip offers the reveal but no names
            // (video identity is unbuilt); a LEGACY clip with no track timeline offers neither, only the honest
            // reason. See `StripFaceMenuOffer` for why each case can or cannot work. The actions are hoisted into
            // `stripFaceMenuActions` so the conditionals stay out of this already-enormous body.
            .confirmationDialog("Who is this?",
                                isPresented: Binding(get: { stripFaceMenu != nil },
                                                     set: { if !$0 { stripFaceMenu = nil } }),
                                titleVisibility: .visible) {
                if let target = stripFaceMenu { stripFaceMenuActions(target) }
            } message: {
                if let target = stripFaceMenu {
                    Text(target.offer.message(currentName: target.currentName,
                                              belowSizeFloor: target.belowSizeFloor))
                }
            }
            // AH34a — the honest note when a strip identify did not fully land (§4.7 / spec §14 — never silently
            // swallowed): the tapped face could not be confirmed (proximity guard — then it also stayed blurred).
            // Identical copy to the loupe's `correctionNote`, so the two surfaces read as one.
            .alert(stripCorrectionNote?.title ?? "",
                   isPresented: Binding(get: { stripCorrectionNote != nil },
                                        set: { if !$0 { stripCorrectionNote = nil } })) {
                Button("OK") { stripCorrectionNote = nil }
            } message: {
                Text(stripCorrectionNote?.message ?? "")
            }
            // AI4 — the tap-to-explain popup for a face's match score (strip). A standard `.alert` (framework-first,
            // renders identically in portrait + landscape); the copy is the shared `RecognitionScoreExplanation`.
            // Factored into `scoreExplanationAlert` so this large body stays under the type-checker's ceiling.
            .scoreExplanationAlert($scoreExplanation)
            // MODE B — the "Import from" source choice. Both import entry points (the empty-table on-glass CTA and
            // the card's Import action) set `showingImportSource`; this offers Photos (camera roll) vs Files (where
            // an AirDrop / WeTransfer / SD-card delivery lands). Picking a source sets `importSource`, which the
            // `.sheet` below presents.
            .confirmationDialog("Import from",
                                isPresented: $showingImportSource,
                                titleVisibility: .visible) {
                Button("Photos") { importSource = .photos }
                    .accessibilityIdentifier("lighttable.import.source.photos")
                Button("Files") { importSource = .files }
                    .accessibilityIdentifier("lighttable.import.source.files")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Pull in externally-taken photos to recognise and obscure against this Click.")
            }
            // MODE B — present the chosen picker. Its `onPicked` decodes the batch and runs the import through the
            // host handler; an empty pick (cancel) is a no-op. The sheet dismisses itself; `runImport` clears
            // `importSource` so it can't re-present.
            // X29 — wrap UIViewControllerRepresentable pickers in a full-bleed hit sink. Bare representables
            // can leave transparent sheet regions; combined with the strip's highPriorityGesture that passed
            // taps through to face markers ("Who is this?") on build 1595.
            .sheet(item: $importSource) { source in
                ZStack {
                    Color(.systemBackground)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                    switch source {
                    case .photos: PhotosImportPicker(onPicked: runImport)
                    case .files:  FilesImportPicker(onPicked: runImport)
                    }
                }
                .presentationBackground(Color(.systemBackground))
            }
            // VIDEO (video/Live-Photo spine, Stage B) — X46 retired the top "finishing video" banner. A
            // still-rendering capture now appears IN THE FILMSTRIP immediately, as a non-interactive tile at the
            // reel's newest end (see `windowedFrames`) carrying an in-place render-progress bar
            // (`renderProgressOverlay`). It can't be kept / developed / published / played; the worker flips it
            // to a normal reviewable negative when the render completes.
            // MODE B — the gate's blocking reason (off-premises / no capture Click / signed out / table not ready),
            // shown plainly rather than importing an all-blurred batch or failing silently (no silent fallbacks).
            .alert("Can't import",
                   isPresented: Binding(get: { importBlockedReason != nil },
                                        set: { if !$0 { importBlockedReason = nil } })) {
                Button("OK") { importBlockedReason = nil }
            } message: {
                Text(importBlockedReason ?? "")
            }
            // MODE B — the post-import banner (the gate's "everyone obscured" note when recognition is degraded,
            // else a short "Imported N photos" confirmation). Reuses the SAME `errorBanner` chrome as the session's
            // own notices so the two read as one; auto-clears.
            .overlay(alignment: .top) {
                // MODE B — after import, show the plain completion banner. During import there is deliberately no
                // top/global progress card; the filling grid plus Cancel chrome is the attended progress surface.
                if importProgress == nil, let banner = importBanner {
                    importBannerView(banner, glassWidth: pillLayoutSize(geo: geo).width)
                }
            }
            // X57 — resolve the signed-in account email once the surface appears (same source as develop's
            // stamp), so the band + loupe provenance popups can show the "Taken by <email>" accountability line.
            .task { accountEmail = await session.currentPhotographerEmail() }
            .onAppear {
                LightTableOpenTrace.complete("LightTableView.onAppear")
                // X38 — capture geometry + configure + warm-up ALL off this appear turn.
                // `publishHost.configure` assigns `@Published model` (objectWillChange during view update);
                // `playActivation` sets `roomLit` and remounts blur/filmstrip/LaserCurtain/Streams;
                // sync `@State` geometry writes here also trip the runtime-issue. First paint stays empty black.
                // Snapshot the SAME full-glass height the strip / curtain frame use — never the nested
                // reader height that can race the orientation-gate and desync beamYLocal from the strip.
                let appearHeight = refH
                let appearCentre = centreOffset
                Task { @MainActor in
                    await Task.yield()
                    await Task.yield()
                    screenHeight = appearHeight
                    stripCentreOffset = appearCentre
                    // Hoist the three publish callbacks into typed locals to keep the model initializer's
                    // trailing-closure nest within the type-checker's budget (adding onRetryArmed pushed it over).
                    let outcomeSink: (UUID, Bool) -> Void = { frameID, success in
                        consumePublishedFrame(frameID, success: success)
                    }
                    let teleportSink: (UUID) -> Void = { frameID in
                        healStripAfterDrain(frameID)
                    }
                    let retryArmSink: (UUID) -> Void = { frameID in
                        rearmPublishHandshake(frameID)
                    }
                    publishHost.configure(context: publishContext,
                                          saveToMyPhotos: { [session, saver] id in
                                              await session.saveToMyPhotos(id, using: saver)
                                          },
                                          // Build 901: a SUCCESSFULLY-published photo leaves the table (consumed);
                                          // a failed publish restores it. The teleport visually drains the photo
                                          // into the stream, and a sticky multi-arm flick is done in one go — so on
                                          // delivery to ALL armed destinations we remove the frame via the same
                                          // crypto-shred path develop uses (ADR-0008, crash-safe). On failure we
                                          // un-hide the negative so the user can retry. HARD INVARIANT: removed
                                          // ONLY after delivery to every armed destination (never gone + undelivered).
                                          onPublishOutcome: outcomeSink,
                                          // Build 908: the in-place DRAIN finished — HEAL the strip now via the proven
                                          // `disablesAnimations` swap (centering-safe). The slot was held + centred for
                                          // the whole drain; this is the deferred, centering-safe removal.
                                          onTeleportEnd: teleportSink,
                                          // AN15 / UI2S-2: re-arm the publish handshake at retry start so the
                                          // retry's success reaches confirmShred instead of being dropped by the
                                          // consumingFrameIDs guard (the failure already evicted the id).
                                          onRetryArmed: retryArmSink)
                    // A80 — hand the publish model the clip's own audio answer, so every publish path (the
                    // flick AND the honest gate's "publish the first N seconds") says the same thing at the
                    // same moment. Assigned after `configure` because the model does not exist until then.
                    publishHost.model?.clipHasAudio = { frame in centredClipHasAudio(frame) }
                    LightTableOpenTrace.checkpoint("publishHost.configure")
                    LightTableOpenTrace.checkpoint("playActivation.deferred")
                    playActivation()
                    LightTableOpenTrace.checkpoint("loadFromPocketAsync.start")
                    await session.loadFromPocketAsync()
                    LightTableOpenTrace.checkpoint("loadFromPocketAsync.done")
                    // The table is now on screen — activate the hydration window (wave-lazy-render). `load()` above
                    // brought frames in thumbnail-only; this hydrates the ±radius window around the current index so
                    // the inspected frame + its neighbours have full renders ready. (While the surface is NOT mounted
                    // — during a capture burst on the viewfinder — the window is inactive and nothing hydrates, which
                    // is what keeps burst memory flat.)
                    session.setSurfaceActive(true)
                    publishHost.model?.setCurrentFrame(current)
                    syncStripEmbeddedVideo()
                    syncStripLiveAperture()
                    LightTableOpenTrace.checkpoint("surfaceActive+stripSync")
                }
                #if DEBUG
                // DEVICE-TRUTH DUMP (issue #153 items 22 / 12 / 25). Under `-LoupeDiagnostic`, auto-open the loupe
                // on the FIRST real pocket frame so the diagnostic runs over Carl's real photo + real device
                // geometry with no manual navigation. Launch-arg gated (NOT a sim check — this MUST run on
                // device); after the warm-up settles so the strip + frame have laid out. No-op in normal runs.
                if LoupeDiagnostic.enabled {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if let first = session.negativeFrames.first {
                            session.currentIndex = 0
                            openInspect(first)
                        } else {
                            print("[LoupeDiagnostic] auto-open skipped — pocket has no negative frames")
                        }
                    }
                }
                // Build 907: the REAL-STRIP publish repro. Under `-LightTablePublishRepro` (or the stall variant
                // `-LightTablePublishReproStall`), after the warm-up settles: navigate to a MIDDLE frame (so the
                // heal runs with neighbours on BOTH sides — the exact case the device showed collapsing), arm the
                // contributing Click + My Photos, then drive the REAL `publishCurrentFromStrip` (flick-time
                // animation-free swap → drain over the frozen rect → cover-flow stays centred). This exercises the
                // production strip layout the mock TeleportSimRig never touched; the stall variant additionally
                // hangs the delivery outcome (the device's stalled-upload worst case).
                let args = ProcessInfo.processInfo.arguments
                // Toolbar repro: auto-open the south-growing Style picker toolbar on the camera-less sim so it
                // can be screenshotted + real-tapped (palette drop, drill cascade, glyph discs, transient
                // label, double-tap collapse). No-op in normal runs. Gated behind `-MultiLevelToolbarRepro`
                // (the legacy `-StyleWheelRepro` flag still triggers it, so existing rig scripts keep working).
                if args.contains("-MultiLevelToolbarRepro") || args.contains("-StyleWheelRepro") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        stylesRackOpen = true
                    }
                }
                if args.contains("-LightTablePublishRepro") || args.contains("-LightTablePublishReproStall") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                        let negs = session.negativeFrames
                        guard negs.count >= 3, let model = publishHost.model else {
                            print("[LightTablePublishRepro] skipped — need >=3 frames + a model")
                            return
                        }
                        let mid = negs.count / 2
                        session.currentIndex = mid
                        guard let f = current else { return }
                        model.setCurrentFrame(f)
                        for cid in f.contributingClickIDs { model.toggleArm(cid, for: f) }
                        model.toggleArm(model.myPhotosID, for: f)
                        // Fire the REAL flick path one beat later, after arming + centring settle.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            publishCurrentFromStrip()
                        }
                    }
                }
                #endif
            }
            // The table left the screen — deactivate the hydration window (wave-lazy-render) so closing the
            // surface drops every in-memory full render back to O(0). `dismissWithoutDevelop` powers down via
            // `onPowerOff`; this disappear hook is belt-and-braces for any other dismissal (e.g. the view being
            // torn down by the host) so a closed table never holds full renders.
            .onDisappear {
                session.setSurfaceActive(false)
                stripVideoSurface.tearDown()
                stripLiveAperture.tearDown()
            }
            // §13 Publish — keep the band rack's armed photo synced to the centred negative as the user pages.
            // Re-pre-arms from THIS photo's own coverage; the armed set is per-photo and never inherited.
            .onChange(of: session.currentIndex) { _, _ in
                publishHost.model?.setCurrentFrame(current)
                syncStripEmbeddedVideo()
                syncStripLiveAperture()
                // Filmstrip brush (#676): a page change drops any in-progress stroke + pending confirm;
                // re-seed DoF dabs for the newly centred photo when refine is armed.
                session.cancelStripRemoval()
                if session.dofBrushMode, let id = current?.id, session.isDepthOfField(id) {
                    let img = current?.render ?? current?.displayRender
                    let size = CGSize(width: img?.width ?? 1, height: img?.height ?? 1)
                    stripBrush = session.seedDoFBrush(for: id, imageSize: size)
                } else {
                    stripBrush = PersonBrushMask()
                }
            }
            .onChange(of: inspecting?.id) { _, _ in
                syncStripEmbeddedVideo()
                syncStripLiveAperture()
                // AF47 — a loupe round-trip reminits the pill (openBranchID -> nil) WITHOUT firing onBranchClose,
                // which could strand the STREAMS-band glaze on. Resync here (folded into this existing handler
                // rather than a separate .onChange, to keep the LightTableView body under the type-checker budget).
                if toolbarExpanded { toolbarExpanded = false }
            }
            .onChange(of: publishHost.model?.viewingDestinationID) { _, _ in
                // A Click lens may add recipient-specific obscuring that the local movie does not contain.
                // Stop local motion rather than showing it under destination chrome.
                syncStripEmbeddedVideo()
                syncStripLiveAperture()
            }
            .onChange(of: stripPlaybackSyncKey) { (_: Int, _: Int) in
                syncStripEmbeddedVideo()
                syncStripLiveAperture()
            }
            // Filmstrip brush seed / clear (#676): when DoF refine arms, seed the auto-kept dabs on the centre
            // photo (same as the loupe); disarming either brush clears the in-progress stroke.
            .onChange(of: session.dofBrushMode) { _, on in
                if on, let id = current?.id, session.isDepthOfField(id) {
                    let img = current?.render ?? current?.displayRender
                    let size = CGSize(width: img?.width ?? 1, height: img?.height ?? 1)
                    stripBrush = session.seedDoFBrush(for: id, imageSize: size)
                } else if !on {
                    stripBrush = PersonBrushMask()
                }
            }
            .onChange(of: session.removeBrushMode) { _, on in
                if !on {
                    stripBrush = PersonBrushMask()
                    session.cancelStripRemoval()
                }
            }
            .onChange(of: session.removeMode) { _, on in
                if !on {
                    stripBrush = PersonBrushMask()
                    session.cancelStripRemoval()
                }
            }
            // Toolbar Undo while the strip owns the removal snapshot is retired (ADR-0035) —
            // photo-level Undo on the pill L1 calls `session.undoEdit` directly (X32: no on-photo chip).
            .onChange(of: streamingClickIDs) { _, ids in
                publishHost.syncStreamingDestinations(ids)
            }
            // Re-measure on a size change (rotation / split view) so gesture feedFraction stays placed correctly.
            // Recompute centre against the NEW size + current device glass — do not capture the previous
            // body's `centreOffset` (that pairing parked idle lasers on the sprocket row).
            .onChange(of: geo.size) { _, size in
                let newRefH = referenceScreenHeight(geoHeight: size.height)
                let newCentre = (geo.safeAreaInsets.bottom - geo.safeAreaInsets.top) / 2 - stripLift(for: newRefH)
                DispatchQueue.main.async {
                    screenHeight = newRefH
                    stripCentreOffset = newCentre
                }
            }
            // Persist a deferred (undo-window) shred before the app backgrounds — otherwise a quick kill
            // loses the crypto-shred and the photo reappears on relaunch. Then clear any in-flight gesture:
            // iOS CANCELS a live `DragGesture` on background WITHOUT a reliable `.onEnded`, so a take-back/cut
            // caught mid-lift would strand its half-open gap + frozen overlay on return (the release-only
            // handlers never run). `resetInFlightGestures()` covers that cancellation path.
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    commitPendingShred()
                    resetInFlightGestures()
                }
            }
            // THE TOP CONTROL BAND IS GONE (this wave, parts 3 + 4). The standalone power switch (top-leading)
            // and the undo disc (top-trailing) used to live in a single top `.safeAreaInset` band. The undo moved
            // ONTO the floating tool bar (its temporary undo chip + the card's gated Undo action). The power
            // switch first became the bar's drill-OUT handle, but F16 removed even that: leaving the Light Table
            // is the RingNavShell left/right surface tabs' job now, so the strip carries no leave control on the
            // bar. Leaving is still PURE NAVIGATION — it routes to `dismissWithoutDevelop()`, which closes the
            // table WITHOUT developing; publishing is the per-print flick, not a card action. The band is just gone.
            // The drying line is FURNITURE (issue #153 item 3): always present while the room is lit, not
            // gated on prints existing. When empty it shows the dashed placeholder (the keep-and-hang drop
            // target); a keep hangs a real print and retires the placeholder. It warms in with beat 1 (off
            // `roomLit`) and on a leave its prints PLUCK away left-to-right (off `switchingOff`)
            // before the room dissolves. The kept thumbnails are the matched-geometry destinations for the
            // keep-and-hang fly. Anchored to the pinned surface so its prints stay on-screen. HIDDEN while
            // the loupe is up (issue #153 loupe rebuild) — the washing line is table furniture, not part of
            // the inspect surface — so the frosted loupe stands alone over the whole screen.
            .overlay(alignment: .top) {
                // §13 — the destination BAND RACK: the STREAMS UI band (spec: light-table-layout-spec.md). One
                // chip per the centred photo's contributing Clicks + My Photos; tap to arm, flick the photo down
                // to publish. The old `DryingLine` is retired; its implementation file stays for reference.
                //
                // BAND LAYOUT: the Streams band runs from the b1 gap (2%) below the strip's RENDERED bottom down
                // to the true glass bottom — ~33% of the glass AS RENDERED (verified on sim under `-LTBandDiag`).
                // `PublishBandRackMount` measures the overlay's global top to compute it.
                //
                // THAT 33% IS THE RACK'S CEILING, NOT ITS HEIGHT. The rack FITS ITS CONTENT below it and is
                // anchored at the glass BOTTOM, so the freed glass comes back at the top (spec:
                // light-table-streams-panel-fit-to-content-spec.md). It composes its own height from a handle, a
                // fixed-point header, an empty-state note, the publish lanes and the chip rows — see
                // `StreamsPanelHeight`. (It used to fill the band unconditionally and split it into a 16% header
                // plus two equal halves; there are no halves any more.)
                //
                // THE FREED GLASS STAYS EMPTY — the filmstrip does NOT grow into it. Its pinned 444pt is
                // calibrated to keep a SLIVER of the previous and next photo visible at the strip's edges, and
                // that sliver is the only cue telling the user the strip scrolls. Grow the strip and the slivers
                // are the first thing eaten. 444 is a scroll affordance expressed as a height, not a number
                // waiting to be optimised.
                //
                // INV-5 (build 896 — the REAL fix). Streams live ONLY in the STRIP. Gated purely on
                // `inspecting == nil`: opening the loupe (the double-tap) IS the level-1 zoom — the EDITING
                // posture, not a publish surface — and the loupe NEVER shows a rack (its `bottomBandRack` is
                // always EmptyView, just above). So the moment the loupe opens the strip rack unmounts (and
                // with it every per-lane Matrix `Canvas`/`TimelineView` — no lingering animation/CPU), and on
                // close it returns. Warmed in with the room (off `roomLit`) exactly as the line was.
                // X38 — gate on `roomLit` so Matrix TimelineViews / TeleportGeometry preferences do not
                // mount (even at opacity 0) on the dark first paint. Opacity-0 still schedules work.
                streamsBandOverlayContent(geo: geo, centreOffset: centreOffset, refH: refH)
            }
            // BUILD 899 — the ROOT-level teleport overlay. The DRAIN now operates on the REAL strip photo (its
            // captured on-screen rect, in `teleportSpace`) so the actual negative appears to dissolve out of
            // the strip in place — no separate shrunken copy — and the CHANNEL pours from that photo's real
            // bottom edge down to each captured lane middle, where the glyph reconstitutes bottom-up. Reads the
            // strip rect + lane middles captured via `TeleportGeometryKey`. Active only while a teleport runs.
            .overlayPreferenceValue(TeleportGeometryKey.self) { geometry in
                if inspecting == nil, let publishModel = publishHost.model, let teleport = publishModel.teleport {
                    TeleportRootOverlay(teleport: teleport,
                                        geometry: geometry,
                                        thumbnail: { session.thumbnail(of: $0) })
                        .allowsHitTesting(false)
                }
            }
            // THE CONTROL BAND (feat/lt-overlay-band) — the static chrome band on the bottom edge of the centred
            // photo, carrying the Lens + Provenance tap-to-popup labels and the merged Status chip. ONE row for
            // every media type: C5 took the plain-video play/pause + scrubber row off the strip (the loupe owns
            // every transport), so the band no longer changes height with the centred frame. An OUTER overlay
            // AFTER Streams/teleport so those bands cannot bury it, and NOT a plate descendant so the filmstrip's
            // `.highPriorityGesture(drag)` cannot starve its tap targets (the reason the old in-aperture
            // play/pause lived here too).
            //
            // C3 — IT OVERLAYS THE PICTURE AND RESERVES NOTHING. The centred plate used to give the band a strip
            // of its own aperture, which shrank every photo as it reached the centre and grew it back as it left
            // (the pulse Carl filmed). Now `bandCentreOffsetY` seats the band's BOTTOM edge on the picture
            // aperture's bottom edge — the bottom of the photo — and its soft scrim fades up over the picture
            // from there. Inset by `plateGutter` so it stays inside the picture and never rides the plate's
            // rebate / sprocket bands.
            .overlay(alignment: .center) {
                // Hidden while a drag is live (paging / keep-cut) — the band is a fixed root overlay and must not
                // slide out of sync with the moving plate. Nothing in the plate changes when it disappears (it
                // reserves nothing), so it simply reappears on settle with no layout jump.
                if centreBandVisible, !dragActive, let frame = current {
                    let bandH = LightTableControlBandLayout.bandHeight
                    let bandW = LightTableControlBandLayout.bandWidth(plateSize: plateSize, gutter: plateGutter)
                    controlBand(for: frame, sound: stripBandSound)
                        .frame(width: bandW, height: bandH)
                        .offset(y: LightTableControlBandLayout.bandCentreOffsetY(
                            plateCentreOffsetY: centreOffset, plateSize: plateSize,
                            rebate: plateRebate, bandHeight: bandH))
                        .allowsHitTesting(!overlayBlocksUnderlyingHits)
                        .zIndex(25)
                }
            }
            // Build 899: the ROOT teleport coordinate space — encloses the strip negative AND the lanes AND the
            // teleport overlay above, so the captured strip-photo rect + lane middles + the overlay all share
            // ONE basis (the screen). The reporters measure `.frame(in: .named(teleportSpace))` against this.
            .coordinateSpace(name: Self.teleportSpace)
            // Build 902: keep the latest captured strip-photo rect so a flick can FREEZE it onto the teleport
            // (the frame is optimistically removed from the strip on flick, so the live rect vanishes at once).
            .onPreferenceChange(TeleportGeometryKey.self) { geo in
                // X38 — PreferenceKey application is still inside a view update; defer the @State write.
                guard let r = geo.stripPhotoRect, r != lastStripPhotoRect else { return }
                DispatchQueue.main.async { lastStripPhotoRect = r }
            }
            // The old always-on status strip is GONE (item A): the mic / manual-obscure / face-markers
            // indicators now live on the merged toolbar (`FloatingToolPill`, the genuinely-outermost overlay
            // below), where each glyph is BOTH the live state read AND a one-tap shortcut — fed from the same
            // shared `LightTableSession` state, so there is still exactly one source of truth. One bar, no
            // separate HUD.
            // THE FLOATING TOOL PILL — the GENUINELY-OUTERMOST overlay, applied LAST so it floats ABOVE the
            // strip, the loupe (mounted INSIDE the ZStack), AND the drying line. It never zooms / pans with the
            // content. `.id(currentPillSurface)` remints it on every surface change, restoring that surface's
            // own persisted rest and resetting any in-flight hold/drag. The pill reads/writes the rest via the
            // construction-free `AppSettings.storedPillRest` statics (the Light Table holds no `AppSettings`
            // instance, and this view is itself reminted on each reopen).
            //
            // #255 — Z-ORDER + HIT-TEST FIX. This overlay USED to be applied BEFORE the `DryingLine` overlay
            // (above, alignment `.bottom`). SwiftUI paints — and hit-tests — overlays in source order, last on
            // top, so the drying line ended up ABOVE the pill: it painted over the pill's bottom-band corner AND
            // its full-band `.contentShape(Rectangle())` + `.gesture(lineDrag)` swallowed every touch that fell
            // over the pill there (the same "the line eats the control beneath it" trap that killed the bottom
            // undo capsule in item 21). The pill (its sliders glyph reads as the settings/adjustments control on
            // this surface) was therefore both occluded and untappable wherever it overlapped the line's lane.
            // Moving the pill overlay to be the LAST one on the GeometryReader restores the intent stated above —
            // genuinely outermost — so it sits ABOVE the drying line in BOTH paint and hit order and owns its own
            // touches again. Orientation-independent by construction: overlay order doesn't change on rotation,
            // and the pill's resting position re-resolves against the CURRENT safe frame (`pillSafeFrame` /
            // `restingCenter`) every layout pass, so it stays on top + tappable in portrait AND landscape.
            // X30 — loupe provenance BEFORE the floating tool pill so the toolbar stays above it; topLeading
            // overlay (not ZStack + `.position`) so a taller-than-parent true-glass frame cannot shove Y negative.
            .overlay(alignment: .topLeading) {
                if let frame = inspecting {
                    loupeProvenanceOverlay(inspectingFrame: frame, geo: geo,
                                           safeArea: effectiveSafeArea(geo.safeAreaInsets))
                }
            }
            .overlay(alignment: .topLeading) {
                // ONE DEVICE-TRUE COORDINATE BASIS for the pill (Fix 2 — the sim-invisible coordinate mismatch).
                // The TABLE's body GeometryReader REPORTS `geo.size` as the phantom-inflated container on device
                // (the same nested-reader lie the loupe corrects — `-LoupeDiagnostic` caught ~583.5 vs the real
                // ~402), so applying the pill's `.position` and naming its drag coordinate space against `geo`
                // would place the pill in inflated coords while `pillSafeFrame` resolves against the device-true
                // `deviceScreenSize` — a divergence that only shows on a real device. The fix is the SAME
                // discipline the loupe uses: lay the pill out inside a frame sized to the device-true geometry
                // (`pillLayoutSize`), anchored topLeading, and put the named coordinate space on THAT frame. Then
                // the pill's resting `.position`, its drag coordinate space, the start-inside hit test, AND
                // `pillSafeFrame` ALL share one basis. DEVICE-VERIFY PENDING: the sim reports `geo == device`, so
                // this correction is invisible there and can only be confirmed on real glass (drag the pill, check
                // it stays under the finger + snaps to the true edge). Do not try to verify it on the sim.
                if importProgress == nil, roomLit {
                    FloatingToolPill(
                        surface: currentPillSurface,
                        tools: [],
                        safeFrame: pillSafeFrame(geo: geo),
                        coordinateSpaceName: Self.tablePillSpace,
                        restFor: { AppSettings.storedPillRest(for: $0, orientation: $1) },
                        onRestChanged: { AppSettings.storedSetPillRest($2, for: $0, orientation: $1) },
                        cardBottomInset: pillVerticalOverhang(geo: geo),
                        outHandle: outHandleState(for: currentPillSurface),
                        undoAvailable: undoAvailable,
                        editUndoDepth: centredEditUndoDepth,
                        onUndo: { performUndo() },
                        systemControls: systemControls,
                        chrome: lightTablePillChrome,
                        composeEnv: PillComposeEnv(
                            surface: currentPillSurface,
                            context: lightTableComposeContext,
                            undoStackNonEmpty: undoAvailable
                        ),
                        // X32 — while erase/DoF brush owns the plate, do not let the L2 dismiss scrim
                        // steal strokes; arming from L2 also retracts the branch without tearing mode down.
                        plateBrushArmed: { session.editToolArmed }
                    )
                    .id(currentPillSurface)
                    // The device-true layout frame: the pill positions + drags inside THIS, not the inflated `geo`.
                    .frame(width: pillLayoutSize(geo: geo).width, height: pillLayoutSize(geo: geo).height,
                           alignment: .topLeading)
                    // The pill measures its own rect + drag-start in this named space — now device-true sized, the
                    // same basis `pillSafeFrame` (and so `restingCenter`) is expressed in. ONE basis, end to end.
                    .coordinateSpace(name: Self.tablePillSpace)
                    // X23/X29 — while Import / identity / host modals are up, do not let the pill steal or
                    // forward hits under the presentation.
                    .allowsHitTesting(!overlayBlocksUnderlyingHits)
                }
            }
            // X23/X29 — outermost full-glass UIKit hit sink. Mounted AFTER Streams / video / pill so nothing
            // in the LT tree can claim a tap while Import Photos / Who is this? / Hub / Settings is up.
            // System dialogs/sheets present above this view in the window, so their controls stay live.
            .overlay {
                if overlayBlocksUnderlyingHits {
                    LightTableOverlayHitSink()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(true)
                        .accessibilityHidden(true)
                }
            }
            // Mirror UIKit presented-VC presence into the gate (covers confirmationDialog + sheet races).
            .background {
                LightTablePresentedModalReader(hasPresentedModal: $windowModalPresented)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .animation(.easeOut(duration: 0.2), value: session.removeMode)
            .animation(.easeOut(duration: 0.2), value: session.dofPhotos)
        }
        // C24b — THE SURFACE STAMP. Every chrome plate below this point claims AS the Light Table, and the
        // loupe's window-level tap observer asks AS the Light Table, so a claim planted by another surface's
        // toolbar cannot swallow a tap on this picture. It lives HERE, on the table's own body, rather than on
        // whichever shell mounts it: the ring mounts this as its right-hand surface and `ViewfinderView` mounts
        // it in place for the `-LoupeDiagnostic` dump, and both must stamp the same way. See `ChromeTouchClaim`.
        .chromeTouchSurface(.lightTable)
    }

    /// Compose-env context string for Light Table surfaces (model: strip / loupeAtFit / loupeZoomed).
    private var lightTableComposeContext: String {
        switch currentPillSurface {
        case .table: return "strip"
        case .loupeAtFit: return "loupeAtFit"
        case .loupeZoomed: return "loupeZoomed"
        default: return "strip"
        }
    }

    /// Redesigned Light Table pill tree — AF27 consolidation: Misc · Faces (Blur · Markers · Styles) ·
    /// Edit (Remove · Focus) · Undo. Styles folds under Faces (families kept, variants one level deeper);
    /// Remove + Focus group under a new Edit branch. (No StyleRack cascade — styles drill in L2.)
    /// Build-fix — extracted from `body` so the STREAMS-band overlay (a PublishBandRackMount with ~14 args plus
    /// two trailing closures) type-checks as its own expression. Inlined it, on top of AF47's `dimmed:` arg,
    /// pushed the already-huge body past the compiler's "unable to type-check in reasonable time" budget.
    /// `centreOffset` / `refH` are body-locals so they're passed in; everything else is a view property.
    @ViewBuilder
    private func streamsBandOverlayContent(geo: GeometryProxy, centreOffset: CGFloat, refH: CGFloat) -> some View {
        if inspecting == nil, importProgress == nil, roomLit, let publishModel = publishHost.model {
            let boxH = geo.size.height
            let stripRenderedBottom = boxH / 2 + centreOffset + plateSize.height / 2
            let gapBelowPx = refH * LightTableBands.gapBelowShare    // b1 (2%) — strip bottom → Streams top
            let gapAbovePx = refH * LightTableBands.gapAboveShare    // B1 (7%) — for the diag's No Man's Land reconstruction
            let streamsTopLocal = stripRenderedBottom + gapBelowPx
            PublishBandRackMount(model: publishModel,
                                 frame: current,
                                 refH: refH,
                                 boxH: boxH,
                                 streamsTopLocal: streamsTopLocal,
                                 gapPx: gapBelowPx,
                                 gapAbovePx: gapAbovePx,
                                 plateHeight: plateSize.height,
                                 roomLit: roomLit,
                                 width: geo.size.width,
                                 frameLookup: { id in session.negativeFrames.first(where: { $0.id == id }) },
                                 thumbnail: { session.thumbnail(of: $0) },
                                 // AF47 — glaze the STREAMS band while the floating toolbar is expanded.
                                 dimmed: toolbarExpanded,
                                 // The fit-to-content panel's resize FREEZE — see `publishDragInFlight`.
                                 publishDragging: publishDragInFlight)
                .allowsHitTesting(!overlayBlocksUnderlyingHits)
        }
    }

    private var lightTablePillChrome: PillChrome {
        withToolbarExpansionTracking(PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            // The pill reads this to DISABLE (never hide) the Face blur toggle on a Live Photo, a video, or a
            // still-rendering frame, and to carry the founder-voice reason on a refused tap. Same verdict the
            // Remove sub-tree reads below — one predicate, two tools, two sentences.
            manualBlurVerdict: { stillOnlyEditVerdict },
            manualObscureOn: { session.manualObscureMode },
            toggleManualObscure: {
                // Belt-and-braces behind the pill's own gate: the seam into the session refuses too, so a
                // surface that ever forgets to consult the verdict still cannot arm Blur mode on motion media.
                guard StillOnlyEditAvailability.allows(styleTargetFrame) else { return }
                session.manualObscureMode.toggle()
            },
            markersOn: { session.showMarkers },
            toggleMarkers: { session.showMarkers.toggle() },
            provenanceOn: { session.showProvenance },
            toggleProvenance: { session.showProvenance.toggle() },
            stylesSelected: {
                guard let id = styleTargetFrameID else { return AppSettings.storedObscureStyle() }
                return session.effectiveStyle(for: id)
            },
            appDefaultStyle: { AppSettings.storedObscureStyle() },
            applyStyle: { style in
                guard let id = styleTargetFrameID else { return }
                _ = session.setStyleOverride(style, for: id)
            },
            // The pill reads this to DISABLE (never hide) the whole Focus sub-tree on a plain video or a
            // still-rendering frame, and to carry the founder-voice reason on a refused tap. SAME predicate as
            // Blur and Remove above, DIFFERENT tool — `.focus` accepts a Live Photo, which is the one media kind
            // the three tools disagree about. See `StillOnlyEditAvailability`.
            focusVerdict: { stillOnlyEditVerdict },
            dofOn: { styleTargetFrameID.map { session.isDepthOfField($0) } ?? false },
            applyFocus: {
                // Belt-and-braces behind the pill's own gate, exactly as Blur and Remove do it: the seam into the
                // session refuses too, so a surface that ever forgets to consult the verdict still cannot run
                // Focus on a video. `setDepthOfField`'s decrypt failure stays the final backstop below this.
                guard StillOnlyEditAvailability.allows(styleTargetFrame, for: .focus) else { return }
                guard let id = styleTargetFrameID else { return }
                session.chromeTargetPhotoID = id
                _ = session.applyFocus(for: id)
            },
            dofBrushOn: { session.dofBrushMode },
            toggleDoFBrush: {
                // Same belt-and-braces as `applyFocus`: Refine touches up a Focus render, so it cannot be live
                // on media Focus itself is refused on.
                guard StillOnlyEditAvailability.allows(styleTargetFrame, for: .focus) else { return }
                session.chromeTargetPhotoID = styleTargetFrameID
                session.toggleDoFBrushMode()
            },
            pendingFocusRefinements: { session.hasPendingFocusRefinements },
            applyFocusRefinements: {
                guard let id = styleTargetFrameID else { return }
                _ = session.applyFocusRefinements(for: id)
            },
            discardFocusRefinements: {
                session.discardPendingFocusRefinements(for: styleTargetFrameID)
            },
            // The pill reads this to DISABLE (never hide) the whole Remove sub-tree on a Live Photo, a video, or
            // a still-rendering frame, and to carry the founder-voice reason on a refused tap.
            removalVerdict: { stillOnlyEditVerdict },
            removeOn: { session.removeMode },
            armRemovePerson: {
                // Belt-and-braces behind the pill's own gate: the seam into the session refuses too, so a
                // surface that ever forgets to consult the verdict still cannot arm removal on motion media.
                guard StillOnlyEditAvailability.allows(styleTargetFrame) else { return }
                session.chromeTargetPhotoID = styleTargetFrameID
                session.armRemovePerson()
            },
            disarmRemovePerson: { session.disarmRemovePerson() },
            removeBrushOn: { session.removeBrushMode },
            toggleRemoveBrush: {
                guard StillOnlyEditAvailability.allows(styleTargetFrame) else { return }
                session.chromeTargetPhotoID = styleTargetFrameID
                session.toggleRemoveBrushMode()
            },
            // C42 — the cue's name, from whichever surface owns the photo. Same predicate on both sides, so the
            // two surfaces cannot name the same person differently.
            removalTargetName: { inspecting != nil ? session.loupeRemovalTargetName : stripRemovalTargetName },
            pendingRemoveBrush: { session.hasPendingRemoveBrush },
            applyRemoveBrush: {
                // The pill's arm-confirm ring already gated this — the confirming SECOND tap is the approval, so
                // ERASE directly. No centre confirm card (Carl: never a modal confirm). The target is already
                // resolved by now on BOTH surfaces: the strip resolves in `handleStripBrushStroke` (C42) and the
                // loupe in `resolveRemovalBrush`.
                //
                // C19/C45 — ONE TILE, TWO SURFACES. This closure is the shared toolbar's Apply brush, so it must
                // dispatch on which surface owns the photo. In the loupe the erase runs against `editFaces`, the
                // editor's own working copy, so the host cannot do the work itself — it raises a token the loupe
                // observes. On the strip nothing changed. Before this, the loupe drew its own ring on the glass
                // because it had no way to be reached from here at all.
                if inspecting != nil {
                    session.requestLoupeRemovalConfirm()
                    return
                }
                guard session.takePendingRemoveBrushForCommit() != nil,
                      let id = styleTargetFrameID,
                      let frame = session.frames.first(where: { $0.id == id }),
                      // Stills only — the last host-side stop before the erase runs. `confirmStripRemoval`'s
                      // decrypt failure stays the final backstop below it.
                      StillOnlyEditAvailability.allows(frame) else { return }
                _ = frame
                if session.stripPendingRemoval != nil {
                    Task { @MainActor in await session.confirmStripRemoval() }
                }
            },
            discardRemoveBrush: { session.discardPendingRemoveBrush() },
            hasAppliedRemovals: {
                guard let id = styleTargetFrameID else { return false }
                return session.isRemoved(id)
            },
            // A-T91 — "Render again" for the toolbar's current clip. Both gates are hoisted computed
            // properties (the type-checker-ceiling rule for this file); the availability read is what hides
            // the action on a still, and the busy read is what disables it while a render is outstanding.
            renderAgainAvailable: { renderAgainAvailableForTarget },
            renderAgainBusy: { renderAgainBusyForTarget },
            // A91 — the tap's outcome is no longer discarded: `performRenderAgain` floats a refusal notice
            // on false. Hoisted per this file's type-checker-ceiling rule.
            onRenderAgain: { performRenderAgain() },
            undoAvailable: { undoAvailable },
            undoDepth: { centredEditUndoDepth },
            onUndo: { performUndo() },
            micEnabled: { micEnabled },
            onMicToggle: { onMicToggle() },
            shredEnabled: { !session.negativeFrames.isEmpty },
            shredCount: { session.negativeFrames.count },
            onShred: { shredTable() },
            onImport: { showingImportSource = true },
            nav: systemControls.map { PillChromeBuilders.NavInputs(from: $0) }
        )))
    }

    /// AF47 — mirror the toolbar's "a menu is open (any level)" state into `toolbarExpanded`, which glazes the
    /// STREAMS band. There is NO published expansion flag on `FloatingToolPill` (its `openBranchID` is private
    /// `@State`, and that file is owned elsewhere this wave), so the host derives the signal from the ONE public
    /// seam it already controls: each TOP-LEVEL branch node's `onBranchOpen` / `onBranchClose`. The pill fires
    /// `onBranchOpen` when a branch opens and `onBranchClose` when it closes (resolved via the passed tree), and
    /// drilling into L2/L3 keeps the SAME L1 branch open — so wrapping just the top-level branches captures
    /// "expanded at ANY level". `PillComposition.visible()` copies nodes by value, so these wrapped closures
    /// survive composition. One benign gap: arming a DoF/erase plate brush retracts the menu WITHOUT firing
    /// `onBranchClose` (FloatingToolPill's keep-mode path), so the glaze lingers until the next branch tap — which
    /// is acceptable, since the band is meant to recede while you edit the plate; the surface-change reset and the
    /// next open/close resync it.
    private func withToolbarExpansionTracking(_ chrome: PillChrome) -> PillChrome {
        var chrome = chrome
        chrome.nodes = chrome.nodes.map { node in
            guard node.kind == .branch else { return node }
            var node = node
            let originalOpen = node.onBranchOpen
            let originalClose = node.onBranchClose
            node.onBranchOpen = { originalOpen?(); toolbarExpanded = true }
            node.onBranchClose = { originalClose?(); toolbarExpanded = false }
            return node
        }
        return chrome
    }

    /// THE STYLE CASCADE — RETIRED as pill chrome (styles drill in L2). Kept for any harness that still
    /// references `stylesRackOpen`; the redesigned pill no longer mounts this as `cascade`.
    private var styleCascade: AnyView? {
        guard stylesRackOpen, let targetID = styleTargetFrameID else { return nil }
        return AnyView(
            StylePickerBar(
                selected: session.effectiveStyle(for: targetID),
                appDefault: AppSettings.storedObscureStyle(),
                isOpen: $stylesRackOpen,
                onSelect: { style in _ = session.setStyleOverride(style, for: targetID) },
                onCommit: { style in _ = session.setStyleOverride(style, for: targetID) }
            )
            .id(targetID)
        )
    }

    /// Legacy cascade slot — unused by the redesigned pill (DoF/Remove brushes live on L2 under their branches).
    private var activeCascade: AnyView? { nil }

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
        // The film carries its OWN shadow off `filmIn` — the empty room (beat 1) has no film and so no film
        // shadow; the shadow arrives as the reel rolls in and leaves as it peels back out.
        .shadow(color: .black.opacity(filmIn ? 0.55 : 0), radius: 22, y: filmIn ? 18 : 0)
    }

    // MARK: always-on fixtures (the room's furniture — composes lane fixture layers behind one opacity group)

    /// The table's ALWAYS-ON FIXTURES — the parts of the ROOM that are not the film and not the drying line
    /// (which keeps its own bottom overlay for safe-area pinning). This is a deliberately GENERIC opacity
    /// group (the body wraps it in `.opacity(roomLit ? 1 : 0)`) so a new always-on fixture layer — e.g. lane
    /// A's laser-dot row (issue #153 item 4) — composes here by adding to this builder, with no choreography
    /// of its own: it simply warms in with beat 1 and dims out with beat 3. Empty today; the slot is the
    /// point. `EmptyView` keeps the builder valid until a fixture lands.
    @ViewBuilder
    private var fixtures: some View {
        EmptyView()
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
        // X46 — a still-rendering tile is NEVER the interactive current frame, even when it happens to sit at
        // `currentIndex` (the lone-video case: an empty negatives strip). It rides the reel for its position +
        // in-place progress bar only; keep / cut / publish / loupe / the control band all key off `isCurrent`,
        // so this one guard keeps the rendering tile non-interactive with no per-frame modifier-chain churn.
        let isCurrent = (index == session.currentIndex) && !frame.isRendering
        // The vertical keep/cut transform reaches the CURRENT frame only, and only while the drag is vertical.
        let verticalActive = isCurrent && dragAxis == .vertical
        let keep = verticalActive ? keepProgress : 0
        let keepScale = 1.0 - 0.30 * keep                       // 1.0 → 0.70 as the keep develops
        let keepExtraDescent = CGFloat(keep) * 70               // extra sink on top of the finger follow
        let lifting = verticalActive && cutProgress > 0         // CUT: float out of the slot, on top
        // The finger-follow: only the current frame under a vertical drag moves up/down with the hand.
        let dragY = verticalActive ? drag.height : 0
        // Effective screen-x of this frame's centre — its rest position plus the drag-time heal plus any live
        // take-back gap-open. Drives the (currently no-op) cover-flow scale; recomputed live so re-enabling the
        // curve needs no plumbing.
        let effectiveX = restX(index: index) + healShift(index: index) + takeBackOpenShift(index: index)
        let pageScale = coverFlowScale(effectiveX: effectiveX)
        // CONDITIONAL lineNS source (issue #153 item 1). Only the frame transacting with the drying line is a
        // LIVE source paired to its line thumbnail (`.flight(id)`, isSource: true); every other plate carries a
        // per-frame UNIQUE PARKED id (`.parked(id)`, isSource: false) that can pair with nothing. The id is a
        // stable function of the frame's id either way, so the modifier chain is structurally identical across
        // all frames (no view-identity churn), and no two views ever share an id unintentionally — the whole
        // fix for the unpaired-source plate that snapped in from the upper-left.
        let isLineSource = (frame.id == lineFlightID)
        let lineID: LineMatchID = isLineSource ? .flight(frame.id) : .parked(frame.id)

        // Build 899/908: hide the real strip negative's PHOTO while THIS frame is teleporting, so the overlay's
        // in-place draining dissolve is the only visual in the slot. This gate is LOAD-BEARING (build 908): the
        // flicked frame STAYS in `negativeFrames` for the whole drain (the slot is held + centred; it heals only
        // at drain-end via the proven swap), so its real photo would otherwise sit intact in the cell UNDER the
        // drain. Hiding it (opacity 0) makes the dissolve the single render at the live cell rect, and the photo
        // reappears automatically if the publish FAILS (the teleport clears, this gate releases, and `cancelShred`
        // brings the frame back). The CELL stays in the cover-flow layout — only its photo render is hidden — so
        // the strip's centering is untouched through the drain.
        let teleportingThisFrame = (publishHost.model?.teleport?.frameID == frame.id)

        plate(frame, at: index)
            .frame(width: plateSize.width, height: plateSize.height)
            // X46 — a still-rendering tile carries its IN-PLACE render-progress bar (the ONLY affordance while
            // it finishes). Attached inside the plate footprint so it rides every transform below; a no-op
            // (EmptyView) for a finished frame, so the modifier chain stays structurally identical across frames.
            .overlay { renderProgressOverlay(for: frame) }
            // Build 899: capture the CURRENT negative's PICTURE rect in `teleportSpace` so the teleport DRAIN
            // sits exactly over the real photo (same size + position) and the channel pours from its real
            // bottom edge. The reader is placed BEFORE the offset/scale transforms — it reports the resting
            // layout frame, which IS the on-screen rect because the plate is at rest during a teleport (the
            // flick released the drag and `springBackVertical` settled it). The picture area is the plate
            // inset by the rebate (top/bottom) + gutter (left/right) — `pictureAperture`, which since C3 is
            // exactly where `plate` draws the photo on the centred plate too (the band's reserve used to make
            // the drawn picture `bandHeight` shorter than this rect, so the drain sat over a rect the photo did
            // not fill).
            .background {
                if isCurrent {
                    GeometryReader { g in
                        let f = g.frame(in: .named(Self.teleportSpace))
                        let ap = LightTableControlBandLayout.pictureAperture(
                            plateSize: f.size, gutter: plateGutter, rebate: plateRebate,
                            isCentrePlate: true, bandVisible: centreBandVisible)
                        let picture = CGRect(x: f.minX + plateGutter, y: f.minY + plateRebate,
                                             width: ap.width, height: ap.height)
                        Color.clear.preference(key: TeleportGeometryKey.self,
                                               value: TeleportGeometry(stripPhotoRect: picture))
                    }
                }
            }
            // Hide the real negative for the teleporting frame (the overlay's drain stands in for it).
            .opacity(teleportingThisFrame ? 0 : 1)
            // The CUT is no longer a plate overlay (it inherited the plate's finger-follow `offset(y:)`, which
            // double-counted against the laser's geographic feed). It renders as a SIBLING `cutLayer` in the
            // body, positioned at the fixed beam in the strip frame and driven purely by the fed-through
            // fraction — see `cutLayer` / `LaserCurtainCut` (issue #153 item 4). The plate stays HIDDEN here
            // while its own cut is mounted (the shred gate in `plate`), so nothing intact is left behind.
            // Source of BOTH the keep-and-hang fly (negatives -> kept) and the take-back rise (kept ->
            // negatives), riding the frame's PERSISTENT identity (the items 2/3/4 fix — the discarded
            // negative carries its own view OUT; the successor is a different identity and inherits nothing).
            // Placed at the SAME point in the chain as the shipped build-356 keep (before the scale/offset
            // transforms), so the keep fly Carl already approved is byte-unchanged — only the slot-content
            // swap underneath it is gone. The drag reset rides the commit transaction, so on release the fly
            // and the neighbours' slide-close start together from their released/healed positions. CONDITIONAL
            // (issue #153 item 1): live `.flight` source only for the in-flight frame; a unique `.parked`
            // throwaway for the rest, so no neighbour is ever an unpaired live source.
            .matchedGeometryEffect(id: lineID, in: lineNS, isSource: isLineSource)
            // Live hand-driven scale: page cover-flow × keep shrink, anchored centre so the keep shrink pulls
            // toward the middle as it heads for the line.
            .scaleEffect(pageScale * keepScale, anchor: .center)
            // Vertical finger-follow + extra keep descent (current frame only); a cut carries the same
            // negative `drag.height` as the lift.
            .offset(y: dragY + keepExtraDescent)
            // Horizontal position along the reel: rest slot + drag-time heal + live take-back gap-open. THIS is
            // the open/close — on a keep/cut/take-back the model re-indexes and `restX` slides each persistent
            // frame to its new rest inside the commit's `withAnimation`; the heal is the drag-time half of a
            // keep/cut close, and `takeBackOpenShift` is the hand-driven half of a take-back OPEN (issue #153
            // item 4) — the centre slot and its right tail part outward with the lifting finger.
            .offset(x: restX(index: index) + healShift(index: index) + takeBackOpenShift(index: index))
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
            // STRIP single-tap MANUAL-OBSCURE placement (Fix 3 — Carl's locked "option B"). While the shared
            // `manualObscureMode` is ON, a SINGLE tap on the centred frame drops a coarse manual mask AT THE
            // TAPPED POINT (AH32 — the same persisted region the loupe edits); a DOUBLE tap opens the loupe to
            // fine-tune it. SwiftUI disambiguates the two `onTapGesture` counts on this one view — a double tap
            // fires ONLY `count: 2` (so the placement DEFERS to the double-tap and a double tap zooms cleanly with
            // no stray mask), a lone tap fires `count: 1` after the double-tap window. The location-providing
            // overload reports the tap point in the plate's LOCAL space (the `plateSize` rect this modifier sits
            // on). GATED on `manualObscureMode`: with the mode OFF a single tap is a pure no-op (browse/pan only —
            // never a stray mask, the same browse-safe gate the loupe enforces) — AND on MEDIA KIND since
            // 2026-07-27: manual blur is stills-only (`StillOnlyEditAvailability`), so a tap on a Live Photo or a
            // video plate refuses with the reason instead of placing. Fail-closed lives in `placeManualMask`
            // (decrypt/obscure failure places nothing and never surfaces the clear original).
            .onTapGesture(count: 1, coordinateSpace: .local) { platePoint in
                guard isCurrent else { return }
                // X23/X29 — never open face "Who is this?" under Import / sheets / host modals.
                // Belt-and-suspenders with `.allowsHitTesting(false)` on the strip container.
                guard !overlayBlocksUnderlyingHits else { return }
                // Un-project the plate-space tap to a FULL-RES image point (AH32). The picture area sits inset by
                // the plate's gutter (left/right) and rebate (top/bottom), so shift the tap into picture space
                // FIRST, then invert the SAME aspect-fill the `StripMarkerLayer` projects through — using the
                // identical picture size (`pictureAperture`), so the inverse matches the forward projection
                // exactly and the mask lands under the finger. Image extent = the displayed render's pixel size
                // (what the marker layer's `imagePixelSize` uses). Computed BEFORE the Blur-mode gate so a
                // detected-face tap can open the identity menu in ANY mode (below).
                //
                // C3 — this basis and the DRAWN picture agree again. The centred plate used to reserve the
                // band's height out of its aperture while this un-projection still assumed the full aperture, so
                // every tap on the centred plate mapped through a picture ~34pt taller than the one on screen.
                // The reserve is gone; both are `pictureAperture` and the projection maths is untouched.
                let picture = LightTableControlBandLayout.pictureAperture(
                    plateSize: plateSize, gutter: plateGutter, rebate: plateRebate,
                    isCentrePlate: true, bandVisible: centreBandVisible)
                let picturePoint = CGPoint(x: platePoint.x - plateGutter, y: platePoint.y - plateRebate)
                let imageSize = CGSize(width: frame.displayRender.width, height: frame.displayRender.height)
                let imagePoint = StripFaceProjection.imagePoint(fromPicturePoint: picturePoint,
                                                                imageSize: imageSize, picture: picture)
                // A36 — HIT-TEST WHAT THE PLATE DREW. `plateFaces` is the SAME call the picture branches above
                // are handed, so "on a marker" means the marker you can actually see. This line replaced two
                // separate `frame.faces` searches: `plate` was repointed at the tracking set in July and the
                // hit-tests were not, so from that commit on, a tap on a MOVING clip's face matched the box the
                // subject had already walked out of, fell past the caption band, and landed on the play/pause
                // toggle below. The comment that used to sit here claimed the two matched "exactly what the
                // `StripMarkerLayer` drew"; it was the defect's cover story. `StripPlateTapTarget` now owns both
                // searches so the claim is structural rather than asserted.
                let drawnFaces = plateFaces(for: frame, at: index)
                // AH34a — a tap that lands INSIDE an existing DETECTED face pops the SAME "Who is this?" menu the
                // loupe shows, IN PLACE on the strip — NO zoom (the founder's principle: manage faces on the strip;
                // the loupe is only for fine-tuning a blur). It supersedes AH34's old `openInspect` zoom here. Like
                // AH29 the menu must be reachable in ANY mode, so this runs regardless of `manualObscureMode` (the
                // Blur-mode gate below covers ONLY the empty-photo placement). Hit-tested in the same full-res image
                // space the placement uses. Erased faces and the markers-off case are handled inside the seam.
                if let hit = StripPlateTapTarget.detectedFace(atImagePoint: imagePoint,
                                                              among: drawnFaces,
                                                              showMarkers: session.showMarkers) {
                    // THE MENU IS WORDED FROM THE POSTER ENTRY, resolved by id — the drawn box is where you
                    // POINTED, not what the menu is ABOUT. Mid-clip a track face's `isHidden` carries a per-frame
                    // `associationAmbiguous` term, so an already-revealed person can report hidden on one frame
                    // and the dialog would offer to show someone who is already showing. See `StripFaceMenuState`.
                    // The timeline rides along for the track with NO poster entry (first observed mid-clip,
                    // G1/A96): the seam words that one from the track's whole-clip state, same as the loupe.
                    let target = StripFaceMenuState.resolve(hit: hit, posterFaces: frame.faces,
                                                            timeline: frame.videoTracks)
                    let currentName = (target.isMatch && !(target.name ?? "").isEmpty) ? target.name : nil
                    // A36 — PAUSE BEFORE THE MENU, exactly as the loupe's `.identify` branch does. What you see
                    // must be what you act on: with the clip still running the picture keeps moving between the
                    // tap and the choice, and the face you were looking at is no longer under the dialog by the
                    // time you answer. A no-op on a still or an unloaded surface.
                    stripVideoSurface.pause()
                    // CARRY THE FACE ID, not just the rect. On a VIDEO the poster face id IS the track id
                    // (`VideoTrackTimeline.posterFaces` mints `FaceRecord(id: track.id)`), and the session's video
                    // branch resolves the tapped marker to its track by that id alone — there is no rect fallback,
                    // because a legacy nil-id face would rect-match a track it has nothing to do with. Throwing the
                    // id away here was why the strip could only ever act on stills.
                    //
                    // A35 — and derive the OFFER here, once, from the frame. This is the only place the frame's
                    // kind is read for the menu; everything the dialog shows follows from the stored value, so no
                    // two parts of it can disagree about whether the user tapped a photo, a clip, or a legacy clip.
                    stripFaceMenu = StripFaceMenuTarget(frameId: frame.id, faceRect: target.rect,
                                                        faceID: target.id,
                                                        offer: StripFaceMenuOffer.of(frame),
                                                        isHidden: target.isHidden, currentName: currentName,
                                                        // G10 — from the RESOLVED record (poster entry or
                                                        // whole-track mint), the same whole-person answer the
                                                        // rest of the menu is worded from.
                                                        belowSizeFloor: target.belowSizeFloor == true)
                    return
                }
                // AI4 — a tap on a recognised face's SCORE CAPTION (the pill BELOW the marker) opens the
                // plain-English explanation of the number, NOT the identity menu. Runs AFTER the face-rect check
                // above (so identifying a person is never intercepted) and hit-tests a band just under each scored
                // face's projected box in PICTURE space — the SAME `StripFaceProjection` the caption is drawn
                // through — so it lands where the caption actually sits in ANY orientation. Against `drawnFaces`
                // for the A36 reason above: the caption is drawn under the DRAWN box and travels with it.
                if let scored = StripPlateTapTarget.scoredFace(atPicturePoint: picturePoint,
                                                               among: drawnFaces,
                                                               imageSize: imageSize, picture: picture,
                                                               showMarkers: session.showMarkers) {
                    scoreExplanation = (title: RecognitionScoreExplanation.title,
                                        message: RecognitionScoreExplanation.message(forName: scored.name))
                    return
                }
                // AN35 / AN-T9 — browse-mode tap on a focused plain Video toggles play/pause (after face/score
                // gates above). Live stays long-press play-once; Blur mode still places a mask below, but ONLY
                // on media where a mask can land: manual blur is stills-only since 2026-07-27, so on a plain
                // video Blur mode no longer reserves this tap. Without that term the gate below would have left
                // this tap dead for anyone who happened to leave Blur mode on — and after C5 it is the ONLY way
                // to pause a strip video without opening the loupe.
                let focusedPlainVideo = frame.isVideo && !frame.isLivePhoto && !frame.isRendering
                    && localMotionPlaybackAllowed
                // AN4 A19 — "ready" means ready WITH THE CURRENT RENDER. A surface still holding a superseded
                // movie must not accept a play tap: the reload is already in flight, and playing the stale asset
                // is exactly the silent, sound-control-lying playback this revision exists to stop.
                let surfaceReady = stripVideoSurface.isCurrent(frameID: frame.id,
                                                               revision: session.renderRevision(of: frame.id))
                if StripVideoFocusPlayback.shouldToggleOnPlateTap(
                        focusedIsPlayablePlainVideo: focusedPlainVideo,
                        surfaceReadyForFocusedFrame: surfaceReady,
                        manualObscureMode: session.manualObscureMode,
                        manualBlurAvailable: StillOnlyEditAvailability.allows(frame)) {
                    stripVideoSurface.togglePlayPause()
                    return
                }
                // EMPTY-PHOTO placement is gated on Blur mode: with the mode OFF a single tap on empty picture is a
                // pure no-op (browse/pan only — never a stray mask, the same browse-safe gate the loupe enforces).
                guard session.manualObscureMode else { return }
                // ...and gated on MEDIA KIND (founder decision 2026-07-27). `placeManualMask` persists through
                // `applyFaceFix`, which writes `renderBlob` and NEVER `renderVideoBlob`, so on a Live Photo the
                // mask covered the still while develop shipped the untreated movie beside it — and since manual
                // blur is the fallback for a person the DETECTOR MISSED, that person has no track on the movie
                // either and is fully visible there. A plain video refused only by accident, at the decrypt
                // inside the session, with a message that blamed the photo. Refused here with the RULE named,
                // in the table's own error banner. The session's gate is the model-level backstop.
                let blurVerdict = StillOnlyEditAvailability.verdict(for: frame)
                guard blurVerdict.isAvailable else {
                    session.lastError = blurVerdict.refusalHint(for: .manualBlur)
                    return
                }
                // K16 (Carl's corrected spec) — PLACING a blur at the FILMSTRIP level AUTO-ADVANCES to that photo
                // at the 100% single-photo level (the loupe), with the new blur SELECTED there so its
                // move/resize/delete toolbar shows. Carl: "At the filmstrip level, if I place a blur, it should
                // automatically go to the 100% level and select the blur there." This supersedes AH34b's
                // "place and STAY ON THE STRIP": the strip places the persisted mask (`placeManualMask` returns its
                // id), then we seed `loupeInitialSelection` with it and open the loupe — which mounts at fit/100%
                // (`defaultOpenLevel = .fit`) and seeds `selectedFaceId` from `initialSelection`, so the mask is
                // placed AND selected at 100%. A fail-closed bail (nil id) places nothing and does NOT open the
                // loupe. The auto-advance happens ONLY here (filmstrip -> 100%); a tap already at 100% edits in place.
                if let newId = session.placeManualMask(atImagePoint: imagePoint, on: frame.id) {
                    loupeInitialSelection = newId
                    openInspect(frame)
                }
            }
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

    /// The floating hand-driven hint: "Keep" (down) sits in the clear band between the strip and the washing
    /// line, "Cut" (up) sits high — each in the direction of travel. Its grow-in `progress` is the live
    /// |drag.height| normalised toward the commit threshold, so it tracks the finger and vanishes the instant
    /// the gesture ends. Text-only; no colour verdict.
    @ViewBuilder
    private var dragHint: some View {
        let down = drag.height > 0
        // Normalise toward the COMMIT point (not full verdictTravel) so the word is ~full strength right as
        // the drag becomes committable.
        let progress = min(Double(abs(drag.height) / commitTravel), 1)
        // The KEEP ("save") hint is lifted off the bottom edge into the clear band above the washing line
        // (issue #153 item 23); the CUT hint keeps its approved high placement (its `bottomInset` is ignored).
        DragHint(text: down ? "Keep" : "Cut",
                 edge: down ? .bottom : .top,
                 progress: progress,
                 bottomInset: keepHintBottomInset)
    }

    // MARK: notice banner (a quiet, on-theme surface for a refused or failed action — Develop, every Light Table edit refusal, and the Publish status caption)

    /// WHO OWNS THE REFUSAL RIGHT NOW, from the table's side. Deliberately permissive rather than
    /// strict: the loupe's banner is the ONLY thing that can suppress this one, and only while the
    /// session says the loupe is presenting. If a future open path ever forgets
    /// `setNoticeSurface(.loupe)`, the failure mode is a table banner drawn over the loupe (loud,
    /// what HEAD did) rather than no banner at all (silent). Fail-closed cuts that way.
    private var tableOwnsNotice: Bool {
        inspecting == nil || session.noticeSurface != .loupe
    }

    /// The table's top notices, in ONE stack so they can never draw on top of each other. Before C49
    /// the refusal and the Publish status were two independent mounts with byte-identical geometry:
    /// the Publish capsule drew second, so a refusal arriving behind a flash sat underneath a
    /// translucent capsule and read as mush — a second way for a refusal to be effectively silent.
    /// The refusal takes the slot; Publish sits below it.
    ///
    /// The Publish status is DELIBERATELY NOT gated on the loupe (Carl, C49 decision 3): the loupe
    /// renders no publish status anywhere and publishing is strip-only, so a status raised before the
    /// loupe opened must stay visible while it is up.
    @ViewBuilder
    private func noticeLayer(glassWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            if tableOwnsNotice, let message = session.lastError {
                errorBanner(message, glassWidth: glassWidth, onDismiss: { session.dismissNotice() })
            }
            // A80 (repair) — THE SOUND LINE HAS ITS OWN SLOT, ABOVE THE DELIVERY CONFIRMATION.
            //
            // It used to share `status`, and `flash` is cancel-and-replace — so the confirmation of the very
            // same publish overwrote it: "Saved to My Photos" on a fixed 2.25-second timer, inside the
            // 2.4-second dwell, every time. The line that says other people's voices are going with this clip
            // was the one most likely to be cut short. Same reasoning C49 used to separate the refusal from the
            // Publish flash, applied to the second pair of messages that were fighting over one slot.
            if let soundNotice = publishHost.model?.soundNotice {
                errorBanner(soundNotice, glassWidth: glassWidth,
                            onDismiss: { publishHost.model?.soundNotice = nil })
            }
            if let publishStatus = publishHost.model?.status {
                errorBanner(publishStatus, glassWidth: glassWidth, onDismiss: { publishHost.model?.status = nil })
            }
            Spacer(minLength: 0)
        }
        .animation(.easeOut(duration: 0.2), value: session.lastError)
    }

    /// A frosted capsule at the top that names what went wrong in plain language. RENDER ONLY — it does
    /// NOT own the dwell any more. C49 moved auto-clear onto the session (one cancel-and-replace `Task`
    /// behind a generation token), because a view-owned `.task` had three defects: no `isCancelled`
    /// guard, so `try?` swallowed `CancellationError` and the next line still ran — UNMOUNTING the view
    /// DESTROYED the message; no `id:`, so an identical repeated string kept view identity and inherited
    /// the first countdown; and the body nilled `session.lastError` unconditionally regardless of WHICH
    /// string it had been handed, so a 2.4s Publish flash wiped a live refusal. Dismissal is now injected
    /// (`onDismiss`), which is what makes the Publish copy structurally unable to touch the refusal.
    ///
    /// `glassWidth` IS LOAD-BEARING, not decoration. This banner lives in the body ZStack, which is pinned to
    /// `geo.size.width` — and on device that reader reports a PHANTOM container ~45% wider than the real glass
    /// (a recorded `-LoupeDiagnostic` dump caught 583.5 against a true 402 on an iPhone 17 Pro; see the notes at
    /// :174 and :1832). The capsule was therefore offered ~499pt of wrap budget instead of ~318pt, so a sentence
    /// of any length never reached its wrap point, rendered as one long line, and — being CENTRED inside a
    /// phantom that is itself centred on the glass — ran off BOTH physical edges by the same amount. Carl
    /// photographed it losing exactly 5 characters from the front and 5 from the end.
    ///
    /// Passing the device-true width puts the wrap budget back on the real glass. Centre alignment is
    /// DELIBERATELY kept: anchoring this `.leading` (as the pill does) would slide every banner ~90pt off centre
    /// on device — and that regression is INVISIBLE on the simulator, where the two readers agree.
    ///
    /// The loupe's own notices resolve their own device-true `screen`, so the phantom READER never reached them
    /// — but `LightTableInspectEditor.loupeRefusalBanner` is `.position`ed, and `.position` hands its child the
    /// child's IDEAL size, so it overflowed the same way for a different reason and is bounded separately
    /// (`LightTableBannerLayout.loupeRefusalMaxWidth`). Named by SYMBOL, not by line: C49 lifted the refusal
    /// banner out of `removalOverlay` and the old `:1749` reference went stale.
    private func errorBanner(_ message: String, glassWidth: CGFloat,
                             onDismiss: @escaping () -> Void) -> some View {
        Text(message)
            .font(.subheadline.weight(.medium))
            // Grey, not white: this text sits on a frosted `.ultraThinMaterial` capsule (a
            // transparent surface that lets the scene through), and the app rule is grey-on-frosted /
            // white-on-solid. `.secondary` is the established adaptive grey on the dark theme.
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            // Take every line the sentence needs. `glassWidth` decides where the text WRAPS; this decides that
            // the wrapped lines are all drawn — without it the capsule can be handed a height that clips it back
            // to one, which is the unreadable banner again from the other direction.
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            // C24 — a DRAWN capsule owns every tap that lands on it, including the ones the loupe's
            // window-level observer would otherwise also route to the photo. This banner had no claim
            // at all, and the Publish copy of it stays mounted over the loupe (C49 decision 3), so a
            // tap on it placed a manual blur mask on the picture underneath. Claimed on the capsule,
            // before the outer padding, so the gutters either side stay the picture's.
            .claimsChromeTouches("lightTable.notice")
            .padding(.horizontal, 24)
            .padding(.top, 60)
            .onTapGesture(perform: onDismiss)
            // The real glass, not the phantom the enclosing reader proposes. Centre alignment comes from
            // `noticeLayer`'s VStack and must stay — see the note on this function.
            .frame(width: glassWidth)
            .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// MODE B — the post-import banner (Mode B). Same frosted chrome as `errorBanner` so the table's notices read
    /// as one surface; tap to dismiss, auto-clears after 4s. Drives `importBanner` (nil at rest).
    ///
    /// Takes `glassWidth` for the SAME reason `errorBanner` does — it is a copy of that chrome mounted in the
    /// same phantom-width container. Its own strings are short today (the longest is ~30 characters), so it
    /// probably never overflowed in practice; but `runImport` forwards an ARBITRARY caller-supplied note through
    /// the Mode B gate, so it is not safe by construction. Fixed alongside rather than left as the one copy that
    /// still trusts the wrong reader. Its `.fixedSize(vertical:)` below is the same wrap guarantee `errorBanner`
    /// carries.
    private func importBannerView(_ message: String, glassWidth: CGFloat) -> some View {
        VStack {
            Text(message)
                .font(.subheadline.weight(.medium))
                // Grey, not white: frosted `.ultraThinMaterial` surface — grey-on-frosted / white-on-solid.
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 24)
                .padding(.top, 60)
                .onTapGesture { importBanner = nil }
                .task {
                    try? await Task.sleep(for: .seconds(4))
                    importBanner = nil
                }
            Spacer()
        }
        .frame(width: glassWidth)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// MODE B — pre-import warm-up panel. Shown AFTER the picker returns and BEFORE the attended filling
    /// grid. Surfaces the cold-start work (roster, face model, Vision/obscure compile) that used to hide
    /// inside a silent stall on photo 1. Traditional determinate bar + stage text; Cancel stops with nothing
    /// sealed. Once warm-up finishes, `phase` flips to `.importing` and `attendedImportSurface` takes over
    /// (ADR-0026: the grid remains the per-photo progress surface).
    @ViewBuilder
    private func importWarmUpSurface(_ progress: ModeBImporter.ProgressTick, size: CGSize) -> some View {
        let stage: ModeBImporter.WarmUpStage = {
            if case .warmingUp(let s) = progress.phase { return s }
            return .roster
        }()
        VStack(spacing: 22) {
            Spacer(minLength: 0)
            VStack(spacing: 10) {
                Text("Getting ready to import")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                Text(stage.title)
                    .font(.headline.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("lighttable.import.warmup.stage")
                Text(stage.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if progress.total > 0 {
                    Text("\(progress.total) photo\(progress.total == 1 ? "" : "s") selected")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 28)

            ProgressView(value: progress.warmUpFraction, total: 1.0)
                .progressViewStyle(.linear)
                .tint(.primary)
                .frame(maxWidth: 280)
                .accessibilityIdentifier("lighttable.import.warmup.bar")
                .accessibilityValue(Text("\(Int((progress.warmUpFraction * 100).rounded())) percent"))

            HStack {
                Spacer(minLength: 0)
                Button {
                    Haptics.tap()
                    importCancelling = true
                    onCancelImport()
                } label: {
                    Text(importCancelling ? "Stopping..." : "Cancel")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 18).padding(.vertical, 9)
                        .overlay(Capsule().stroke(.secondary.opacity(0.9), lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .disabled(importCancelling)
                .opacity(importCancelling ? 0.5 : 1)
                .accessibilityIdentifier("lighttable.import.cancel")
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            Spacer(minLength: 0)
        }
        .frame(width: size.width, height: size.height, alignment: .center)
        .accessibilityIdentifier("lighttable.import.warmup")
    }

    /// MODE B — ADR-0026's attended filling grid. During import the normal strip + streams are replaced by this
    /// scrollable batch grid; each successfully sealed photo appears as a picture cell, failures occupy visible
    /// failure cells, and the current work cell carries an animated edge stroke. There is no global top progress
    /// bar or "N of M" header — progress is read from the filling cells themselves.
    @ViewBuilder
    private func attendedImportSurface(_ progress: ModeBImporter.ProgressTick, size: CGSize) -> some View {
        let importedFrames = Array(session.onTableFrames.dropFirst(min(importBaseFrameCount, session.onTableFrames.count)))
        let states = ModeBImportGrid.cellStates(total: progress.total,
                                                done: progress.done,
                                                failed: progress.failed,
                                                sealedCount: importedFrames.count)
        let activeIndex = ModeBImportGrid.activeCellIndex(total: progress.total, done: progress.done)
        VStack(spacing: 14) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 132), spacing: 10)],
                              spacing: 10) {
                        ForEach(states.indices, id: \.self) { index in
                            ModeBImportGridCell(state: states[index],
                                                frame: importedFrames.indices.contains(index) ? importedFrames[index] : nil,
                                                label: "\(index + 1)",
                                                activeFraction: states[index] == .active ? progress.activeFraction : 0)
                                .id(index)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                }
                .frame(maxHeight: max(220, size.height - 168))
                .onAppear {
                    if let activeIndex { proxy.scrollTo(activeIndex, anchor: .center) }
                }
                .onChange(of: activeIndex) { _, index in
                    guard let index else { return }
                    withAnimation(.easeInOut(duration: 0.22)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
                .onChange(of: session.onTableFrames.count) { _, _ in
                    if let activeIndex {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            proxy.scrollTo(activeIndex, anchor: .center)
                        }
                    }
                }
                .accessibilityIdentifier("lighttable.import.grid")
            }

            HStack(spacing: 12) {
                if progress.failed > 0 {
                    Text("\(progress.failed) couldn't be processed")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("lighttable.import.failures")
                }
                Spacer(minLength: 0)
                Button {
                    Haptics.tap()
                    importCancelling = true
                    onCancelImport()
                } label: {
                    Text(importCancelling ? "Stopping..." : "Cancel")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 18).padding(.vertical, 9)
                        .overlay(Capsule().stroke(.secondary.opacity(0.9), lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .disabled(importCancelling)
                .opacity(importCancelling ? 0.5 : 1)
                .accessibilityIdentifier("lighttable.import.cancel")
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 18)
        }
        .frame(width: size.width, height: size.height, alignment: .center)
        .accessibilityIdentifier("lighttable.import.surface")
    }

    // MARK: the plate (static at rest; render hidden while its own strips shred)

    // MARK: - Video (video/Live-Photo spine, Stage B)

    /// The centred negative when it is a PLAYABLE video (a rendered video, not a `.rendering` placeholder). Drives
    /// the centred play affordance. nil when the centred negative is a still or nothing is centred.
    ///
    /// A91 — "playable" excludes the whole DEVELOPING TREATMENT, not `.rendering` alone: a developed clip
    /// re-developing is `.undecided`, so keying on the state kept its OLD render movie autoplaying — with
    /// sound — UNDER the developing chrome. The strip surface tears down on the same
    /// `stripPlaybackSyncKey` change that mounts the chrome, and comes back when the treatment ends.
    private var centredPlayableVideoFrame: LightTableFrame? {
        guard localMotionPlaybackAllowed else { return nil }
        // A53 — the PAGED set: `currentIndex` addresses it. The developing-treatment test below is what
        // keeps a still-developing clip out, and it is the honest place for that decision.
        let negs = session.pageableFrames
        guard session.currentIndex >= 0, session.currentIndex < negs.count else { return nil }
        let frame = negs[session.currentIndex]
        return (frame.isVideo && !frame.isLivePhoto && !showsDevelopingTreatment(for: frame)) ? frame : nil
    }

    /// Centred Live Photo ready for X5 long-press in-aperture preview (not plain video, not developing —
    /// the same A91 widening as the plain-video reader above; a re-developing Live's paired movie is the
    /// superseded one).
    private var centredLivePhotoFrame: LightTableFrame? {
        guard localMotionPlaybackAllowed else { return nil }
        // A53 — the PAGED set, same reasoning as the plain-video reader above.
        let negs = session.pageableFrames
        guard session.currentIndex >= 0, session.currentIndex < negs.count else { return nil }
        let frame = negs[session.currentIndex]
        return (frame.isLivePhoto && !showsDevelopingTreatment(for: frame)) ? frame : nil
    }

    /// A91 — the strip Live press gate's developing input, hoisted so the two `stripPressEnabled` callsites
    /// read one answer. `centredLivePhotoFrame` already excludes a developing Live (returns nil), so this is
    /// belt-and-braces defence in depth on the same predicate rather than a second opinion.
    private var centredLivePhotoIsDeveloping: Bool {
        centredLivePhotoFrame.map { showsDevelopingTreatment(for: $0) } ?? false
    }

    /// Local render movies are honest for your copy / My Photos only. A Click lens can apply stricter
    /// recipient consent, and this baseline has no destination-specific movie preview.
    private var localMotionPlaybackAllowed: Bool {
        guard let publishModel = publishHost.model,
              let destination = publishModel.viewingDestinationID else { return true }
        return publishModel.isMyPhotos(destination)
    }

    // MARK: - Control band (feat/lt-overlay-band) — chrome gathered onto the photo's bottom edge, under a scrim

    /// Whether the band overlay mounts over the centred photo. Inside the filmstrip `roomLit` is always true
    /// (the reel only mounts when lit), so this is really "a centred photo, not inspecting, not importing".
    /// C3: it no longer gates any plate GEOMETRY — the band reserves nothing, so the only thing this decides is
    /// whether the overlay draws and whether the on-photo counter chip is suppressed in favour of the band's.
    private var centreBandVisible: Bool {
        current != nil && inspecting == nil && importProgress == nil && roomLit
    }

    /// The provenance summary for the band label, computed regardless of the toolbar toggle (the band's label is
    /// always present; the old toggle-gated on-photo pill is retired). nil only when the frame carries no stamp.
    private func bandProvenance(for frame: LightTableFrame) -> ProvenanceOverlaySummary? {
        ProvenanceOverlayPresentation.strip(isVisible: true, frame: frame, clickName: provenanceClickName,
                                            photographerEmail: accountEmail)   // X57 — "Taken by <email>"
    }

    /// Assemble the control band for the centred frame: Lens + Provenance tap-to-popup labels (left) and the
    /// merged Status chip (right). That is the whole band since C5 — the plain-video play/pause + scrubber row it
    /// used to grow on top is gone, because playback transport belongs to the loupe. The band is still a ROOT
    /// overlay (mounted below), never a plate descendant, so the filmstrip's `.highPriorityGesture(drag)` cannot
    /// starve the labels' taps — the same discipline as the in-aperture play/pause (build 1594).
    ///
    /// The loupe mounts this SAME view as its `bottomBandRack` (below), which is why neither surface can duplicate
    /// the other's transport: there is exactly one band. The two surfaces differ by `contentInset` — the band's
    /// WIDTH must be the picture's width on both (C3: the scrim's vertical edges have to land on the photo's
    /// edges, or they draw as visible seams over it), so the loupe insets its TEXT by
    /// `LoupeChromeStack.contentInset` rather than padding the whole band in by it — by `scrimRampHeight` (A63:
    /// the loupe's ramp reaches past the transport stacked above the band, the strip's has nothing above it), and
    /// by `sound` (A45: the STRIP passes the glyph, the loupe passes nil because its transport row already has
    /// one — feeding both would draw two).
    ///
    /// EACH SURFACE HAS TO EARN THAT WIDTH SEPARATELY — the C3 build claimed it for both and only delivered it
    /// here. On the STRIP the photo fills its plate aperture, so the band takes `bandWidth(plateSize:gutter:)`
    /// and lines up. In the LOUPE the photo is aspect-FIT inside a full-screen-wide aperture, so the band has to
    /// be seated at the FITTED PICTURE's x-origin and width (`LoupeChromeStack.Placement.bandMinX` /
    /// `.bandWidth`); it was seated at the screen's, which spread the scrim's black across the frosted backdrop
    /// on both sides of any height-limited fit — worst in landscape, ~163pt each side of a 16:9 photo.
    ///
    /// THE SAME GUARANTEE HAS A VERTICAL HALF NOW, and only the loupe needs it. Its band anchors to the SCREEN's
    /// bottom (the founder's screen-bottom stack), so on most aspects the row sits BELOW the aspect-fit picture
    /// — where the gradient must not draw at all. `scrim` carries how much of the ramp may paint; the strip's
    /// own mount leaves it at `.full`, because there the band seats on the picture's own bottom edge.
    @ViewBuilder
    private func controlBand(for frame: LightTableFrame, contentInset: CGFloat = 10,
                             scrim: LightTableBandScrimExtent = .full,
                             scrimRampHeight: CGFloat = LightTableControlBandLayout.scrimHeight,
                             sound: (state: PlaybackSoundState, onToggle: () -> Void)? = nil) -> some View {
        let lens: (label: LensCornerLabel, context: ContributingClicksContext)? = publishHost.model.map { model in
            (label: LensCornerLabel(activeLensName: model.activeLensName),
             context: ContributingClicksContext(contributingClickIDs: frame.contributingClickIDs,
                                                 resolveName: { model.name(for: $0) }))
        }
        LightTableControlBand(
            lens: lens,
            provenance: bandProvenance(for: frame),
            statusCounter: positionTop(frame),
            statusMode: CaptureMode.forLightTableMedia(isVideo: frame.isVideo, isLivePhoto: frame.isLivePhoto),
            contentInset: contentInset,
            scrim: scrim,
            scrimRampHeight: scrimRampHeight,
            sound: sound)
    }

    /// A45 — THE STRIP'S SOUND GLYPH, resolved here so the band stays free of the session and the surface.
    ///
    /// `nil` — no glyph at all — unless a PLAYABLE PLAIN VIDEO is centred. A still has nothing to sound, and a
    /// dead control on a photo is worse than no control: `PlaybackSoundState` already has a dimmed `.noAudio`
    /// shape, and using it for "this is a photograph" would be saying something false about the medium.
    ///
    /// THE LIVE-PHOTO LONG-PRESS PEEK IS DELIBERATELY OUT (AN4, Carl's own decision): it plays unconditionally
    /// muted, so it has nothing for this to control and `centredPlayableVideoFrame` already excludes Live.
    ///
    /// Hoisted out of the overlay rather than built inline, for the reason the rest of this file's chrome is:
    /// `body` is at the SwiftUI type-checker's ceiling and a tuple literal in a `ViewBuilder` closure is exactly
    /// the kind of expression that pushes it over.
    private var stripBandSound: (state: PlaybackSoundState, onToggle: () -> Void)? {
        guard let frame = centredPlayableVideoFrame else { return nil }
        // AN4 A19 — the SAME currency test the plate's play tap uses. A surface still holding the previous
        // clip's asset knows that clip's audio, not this one's; `probeBelongsToThisClip` turns that into
        // `.unknown` (dimmed, inert) rather than a confident answer about the wrong movie.
        let state = PlaybackSoundState.resolve(
            hasAudio: stripVideoSurface.hasAudioTrack,
            userWantsSound: session.playbackSoundOn,
            probeBelongsToThisClip: stripVideoSurface.isCurrent(
                frameID: frame.id, revision: session.renderRevision(of: frame.id)))
        return (state: state, onToggle: { toggleStripPlaybackSound() })
    }

    /// The strip glyph's tap. Mirrors the loupe's `togglePlaybackSound(on:)` exactly — flip the app-wide
    /// preference FIRST, then hand it to the player, which raises the audio-session demand before it unmutes.
    /// One flag, every surface: the loupe's players re-read it on load, and so does this one.
    private func toggleStripPlaybackSound() {
        session.playbackSoundOn.toggle()
        stripVideoSurface.setSoundOn(session.playbackSoundOn)
    }

    /// The ONE key the strip's playback surfaces re-sync on, folding the two things that can invalidate what
    /// they hold: the set of frames on the table, and each frame's RENDER REVISION (AN4 A19 — a Retry or a
    /// Show-anyway re-render replaces a frame's obscured movie under an unchanged id, and nothing else here
    /// fires for that, so without the revision the strip sat on the superseded asset until the user paged away
    /// and back). Folded into a single hashed key, and hoisted out of `body`, because this body is at the
    /// type-checker's ceiling: adding a second `.onChange` for the revision failed the build outright. The
    /// syncs' own guards make a bump for an off-centre frame a cheap no-op.
    private var stripPlaybackSyncKey: Int {
        var h = Hasher()
        h.combine(session.negativeFrames.map(\.id))
        h.combine(session.renderRevisions)
        // A91 — a clip entering / leaving the re-developing set changes what the strip may play: accepting a
        // re-render must tear the old movie's autoplay down (it is the superseded render, playing under the
        // developing chrome), and a FAILED re-development must bring playback back (nothing else fires — the
        // clip keeps its version, so there is no revision bump). Folded into this key for the same
        // ceiling reason the revision was.
        h.combine(session.reDevelopingIDs)
        return h.finalize()
    }

    /// Load the centred plain video's obscured render into the film-strip aperture.
    /// AN35 / AN-T9 — autoplay when the focused plate's surface is ready; pause (via tearDown) when
    /// scrolled past / loupe / non-video. Live long-press play-once is unchanged (separate surface).
    private func syncStripEmbeddedVideo() {
        // A80 — keep the session's fallback audio answer warm for the CENTRED clip, whatever the playback
        // surfaces are doing. It is cheap after the first read (one decrypt per clip per render, cached and
        // de-duplicated) and it is what makes the publish-time sound line survive the states that tear the
        // players down — a destination lens being viewed, chiefly.
        if let centred = current, centred.isVideo { session.probeClipAudio(for: centred.id) }
        guard inspecting == nil, let frame = centredPlayableVideoFrame else {
            // Scroll-past / loupe / still: tearDown pauses + shreds the decrypt temp.
            applyStripVideoFocusAction(
                StripVideoFocusPlayback.focusAction(focusedIsPlayablePlainVideo: false,
                                                    surfaceReadyForFocusedFrame: false,
                                                    isPlaying: stripVideoSurface.isPlaying))
            stripVideoSurface.tearDown()
            return
        }
        // AN4 A19 — THE RELOAD GUARD, and it must ask about the RENDER, not just the frame. A matching frame id
        // with a bumped revision (a Retry or a Show-anyway re-render landed) means the asset in the player has
        // been superseded, so this must fall through and reload rather than early-return on the stale one.
        if stripVideoSurface.isCurrent(frameID: frame.id, revision: session.renderRevision(of: frame.id)) {
            applyStripVideoFocusAction(
                StripVideoFocusPlayback.focusAction(focusedIsPlayablePlainVideo: true,
                                                    surfaceReadyForFocusedFrame: true,
                                                    isPlaying: stripVideoSurface.isPlaying))
            return
        }
        let id = frame.id
        // Read the revision BEFORE the decrypt, never after: `writeRenderMovieTemp` copies whatever bytes are
        // sealed at that moment, so stamping the post-decrypt revision onto them could mark superseded bytes as
        // current. Reading it first is conservative in the safe direction — a render landing mid-decrypt costs
        // one extra reload, and can never leave a stale asset believing it is the newest.
        let revision = session.renderRevision(of: id)
        // X38 — decrypt the render movie OFF the main actor (same class of hang as pocket loadAll).
        Task { @MainActor in
            do {
                let url = try await session.renderMovieTempFileURLOffMain(for: id)
                guard inspecting == nil, centredPlayableVideoFrame?.id == id else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                stripVideoSurface.load(url: url, frameID: id, revision: revision)
                // AN4 Part 2 — re-apply the app-wide sound preference to the FRESH player. `load`
                // tears the old one down (dropping its audio demand and returning to the muted default), so
                // without this a remembered unmute would silently lapse on every page change.
                stripVideoSurface.setSoundOn(session.playbackSoundOn)
                applyStripVideoFocusAction(
                    StripVideoFocusPlayback.focusAction(focusedIsPlayablePlainVideo: true,
                                                        surfaceReadyForFocusedFrame: stripVideoSurface.isReady,
                                                        isPlaying: stripVideoSurface.isPlaying))
            } catch {
                stripVideoSurface.tearDown()
                session.lastError = "Couldn't open that video for playback."
                print("[LightTable] embedded video: could not decrypt render movie for \(id): \(error)")
            }
        }
    }

    /// THE SOUND TOGGLE IS BACK ON THE STRIP (A45) — in the control band's base row (`stripBandSound`), not in a
    /// transport row. AN4 Part 2 had put the three-state glyph inside the band's plain-video transport row and C5
    /// deleted that row hours later on another workline, so the merge left the strip autoplaying sound-bearing
    /// clips with nothing to mute them. The preference itself did not move for A45 — it is now app-wide (A79,
    /// `PlaybackSoundPreference`), settable from any surface that draws the glyph, and re-applied to each fresh
    /// strip player above so an autoplay honours the last choice.
    private func applyStripVideoFocusAction(_ action: StripVideoFocusPlayback.FocusAction) {
        switch action {
        case .autoplay:
            stripVideoSurface.play()
        case .pause:
            stripVideoSurface.pause()
        case .none:
            break
        }
    }

    /// THE STRIP PLATE'S FACE MARKERS — track boxes for the frame actually on screen while a render movie
    /// drives the plate, the static poster set otherwise. The strip's counterpart to the loupe's `displayFaces`,
    /// and the fix for "they don't track on the filmstrip level, but if I zoom in to the loupe level, they do
    /// track": every strip call site passed `frame.faces`, so a marker sat pinned to its poster box while the
    /// movie played underneath it.
    ///
    /// `drivenBy` is the caller's half of the loupe's `trackingSurface` ladder — the surface whose pixels are
    /// actually on the plate, or nil when the static poster is drawn. Live strip play-once (`PHLivePhotoView`)
    /// is deliberately NOT a tracking surface: it exposes no playback time, so there is no frame to track to.
    ///
    /// SINCE A36 THERE IS EXACTLY ONE CALLER, `plateFaces`, and that is the point rather than a detail: the
    /// picture branches used to choose a surface each, and the tap handler chose `frame.faces` instead. Call
    /// this directly from a view body and you have re-opened the divergence — go through `plateFaces`.
    ///
    /// The clock arrives for free. Both surfaces are `@StateObject`s on this view and publish `currentSeconds`
    /// from a periodic time observer, so the body already re-evaluates on every tick — only the face-set
    /// selection was missing. All geometry lives in `StripTrackMarkers` so it is provable without a device.
    private func stripFaces(for frame: LightTableFrame,
                            drivenBy surface: EmbeddedRenderMovieController?) -> [FaceRecord] {
        StripTrackMarkers.faces(
            posterFaces: frame.faces,
            timeline: frame.videoTracks,
            surface: surface.map {
                StripTrackMarkers.Surface(nativeVideoSize: $0.nativeVideoSize,
                                          preferredTransform: $0.preferredTransform,
                                          currentSeconds: $0.currentSeconds,
                                          durationSeconds: $0.durationSeconds,
                                          movieTiming: $0.movieTiming)
            },
            posterPixelSize: CGSize(width: frame.displayRender.width, height: frame.displayRender.height),
            // A92 — the smoother belongs to the SAME controller that supplied the clock above, so the
            // filter can never be advanced by one playhead while being reset by another. `drivenBy` nil
            // (a still, a Live Photo, a parked clip) carries nil through and draws the sealed boxes.
            smoother: surface?.markerSmoother)
    }

    /// Is the EMBEDDED RENDER MOVIE eligible to paint this plate's picture? Hoisted out of `plate`'s body so
    /// `plateFaces` reads the SAME predicate the picture branch does — the draw and the hit-test must not be
    /// able to disagree about whether a movie is on the plate (A36).
    private func showsStripVideo(_ frame: LightTableFrame, at index: Int) -> Bool {
        index == session.currentIndex
            && inspecting == nil
            && frame.isVideo
            && !frame.isLivePhoto
            && !frame.isRendering
            // AN4 A19 — draw the movie layer only while it IS this frame's current render. A superseded asset
            // falls back to the (already refreshed) obscured poster for the beat the reload takes, instead of
            // painting pixels from a render the table has moved past.
            && stripVideoSurface.isCurrent(frameID: frame.id,
                                           revision: session.renderRevision(of: frame.id))
    }

    /// THE ONE FACE SET A STRIP PLATE DRAWS **AND** HIT-TESTS (A36 — device build 2259: "tapping a face on the
    /// film strip starts playback instead of opening the menu").
    ///
    /// Every `StripPicture` on a plate is handed this, and so is the plate's tap handler. They used to be
    /// chosen separately — the picture from `stripFaces(drivenBy: stripVideoSurface)`, the tap from
    /// `frame.faces` — which agree only while a clip is PAUSED ON ITS POSTER FRAME. AN35 autoplays a focused
    /// clip, so by the time a finger landed the drawn marker had walked away from the box being searched, the
    /// tap matched nothing, and it fell through to the play/pause toggle. Carl saw the menu earlier the same day
    /// on a paused clip and the playback toggle on a moving one; both observations were true.
    ///
    /// THE BRANCH LAW IS `StripPlateTapTarget.isMovieDriven`, the same three terms `plate` picks its picture
    /// branch from. On a still, a Live Photo, or a parked clip the surface is nil and
    /// `StripTrackMarkers.faces` returns `frame.faces` VERBATIM — so those paths are byte-identical to what they
    /// drew and tapped before, and only a genuinely playing clip changes at all.
    private func plateFaces(for frame: LightTableFrame, at index: Int) -> [FaceRecord] {
        let movieDriven = StripPlateTapTarget.isMovieDriven(
            showsStripVideo: showsStripVideo(frame, at: index),
            motionPlaybackAllowed: localMotionPlaybackAllowed,
            hasPlayer: stripVideoSurface.player != nil)
        return stripFaces(for: frame, drivenBy: movieDriven ? stripVideoSurface : nil)
    }

    /// Prefetch paired Live resources for the centred Live plate (X5 / AN-T6 play-once). Torn down when paging /
    /// loupe / leave. No strip scrub AVPlayer — strip Live chrome was removed.
    private func syncStripLiveAperture() {
        guard inspecting == nil, let frame = centredLivePhotoFrame else {
            stripLiveAperture.tearDown()
            return
        }
        stripLiveAperture.prepare(frameID: frame.id, session: session,
                                  placeholderImage: frame.displayRender,
                                  keyPhotoTimeSeconds: frame.keyPhotoTimeSeconds,
                                  renderRevision: session.renderRevision(of: frame.id))
    }

    /// A80 — DOES THE CENTRED CLIP CARRY SOUND, for the publish-time honesty line.
    ///
    /// Asks the surface that already knows before spending anything: the strip's plain-video player and the
    /// strip's Live aperture each probe the pairing they hold, and `isCurrent` is what stops a surface still
    /// holding the PREVIOUS clip answering for this one. The session probe is the fallback, and it is not
    /// hypothetical — viewing a destination lens tears both surfaces down (a local render movie is not honest
    /// under a Click lens), which is precisely a moment someone is about to publish.
    ///
    /// `nil` is UNKNOWN and stays unknown: a still, a clip mid-render, or a probe that has not landed. Only a
    /// positive answer speaks — telling a parent who muted the microphone that their silent clip has sound is
    /// the fastest way to make the line worth ignoring.
    private func centredClipHasAudio(_ frame: LightTableFrame) -> Bool? {
        guard frame.isVideo else { return nil }
        let revision = session.renderRevision(of: frame.id)
        if stripVideoSurface.isCurrent(frameID: frame.id, revision: revision),
           let probed = stripVideoSurface.hasAudioTrack {
            return probed
        }
        if stripLiveAperture.isCurrent(frameID: frame.id, revision: revision),
           let probed = stripLiveAperture.hasAudioTrack {
            return probed
        }
        return session.clipHasAudio(frame.id)
    }

    /// A46 / A47 — what this tile SAYS it is doing, or nil for "say nothing". The decision is
    /// `RenderProgressChrome.caption`'s; this only reads the session facts it needs. Hoisted because it is
    /// wanted twice in the same builder (the drawn caption and the accessibility label) and this body is at the
    /// SwiftUI type-checker's ceiling — a second inline expression here has broken the build before.
    ///
    /// A72 — the whose-decision-was-it read is done HERE rather than passed in from the builder, for that same
    /// ceiling: the caller already computes `isPaused`, and one more `let` in that body is exactly the kind of
    /// addition that has broken this file's type-check before.
    private func renderCaption(for frame: LightTableFrame,
                               counts: (current: Int, total: Int)?,
                               isPaused: Bool) -> String? {
        RenderProgressChrome.caption(isPaused: isPaused,
                                     pausedForBackground: session.backgroundPausedRenders.contains(frame.id),
                                     isInFlight: session.renderInFlightID == frame.id,
                                     phase: session.renderPhases[frame.id],
                                     counts: counts)
    }

    /// A91 — does this tile wear the DEVELOPING treatment? First render (`.rendering`) or a developed clip
    /// whose re-development is owed (`session.reDevelopingIDs`). Hoisted per this file's type-checker-ceiling
    /// rule and delegating to the session's single predicate (`showsDevelopingChrome`), so this surface and
    /// the loupe cannot drift on when the treatment shows.
    private func showsDevelopingTreatment(for frame: LightTableFrame) -> Bool {
        session.showsDevelopingChrome(frame)
    }

    /// X46 — the IN-PLACE render-progress bar for a still-rendering capture, drawn ON the filmstrip tile (it
    /// REPLACES the retired top "finishing video" banner + its spinner). The bar is the affordance while a
    /// video / Live Photo finishes obscuring: no spinner, no refresh, no separate badge. It is driven by REAL
    /// frame-counted progress from `VideoRenderWorker` (`session.renderProgress`), so it tracks actual work —
    /// never a faked timer. Absent-until-first-tick shows an empty bar (honestly "nothing done yet"), never a
    /// fabricated fraction. `EmptyView` for a finished frame so `frameView`'s chain never churns.
    ///
    /// A13 — and when the render FAILS, the bar gives way to a message and a Retry. The bar used to be the only
    /// state this tile could ever be in, because nothing bound `VideoRenderWorker.setOnRenderFailed`: a failed
    /// render left the tile here forever with its bar frozen partway, which reads as "still working" and is the
    /// one thing it definitely is not. Carl's decision: show the error and let the USER decide to try again —
    /// never an automatic re-run against whatever broke it the first time.
    ///
    /// A-T91 — the failure arm is keyed on the FAILURE, not on `.rendering`: a DEVELOPED clip whose
    /// re-development failed (Render again, a #669 correction re-render) raises the same overlay in its second
    /// copy shape (`RenderFailureCopy` — the clip kept its current version, and there is a button that keeps
    /// it). It used to be gated on `frame.isRendering` too, which made a failed re-render invisible: old
    /// pixels, a re-enabled tile, and nothing that said why.
    ///
    /// A91 — and the PROGRESS arm is keyed the same way: `showsDevelopingTreatment` (the session predicate),
    /// not `.rendering` alone. A DEVELOPED clip re-rendering is `.undecided`, so the old keying drew nothing
    /// for the whole of a ~3-minute working re-render — Carl read it as a dead button (build 2410, A-T93
    /// Fail). The re-developing tile wears the identical treatment a first render does: the grey live
    /// picture, the dim, the ring, the phase caption, and pause.
    @ViewBuilder
    private func renderProgressOverlay(for frame: LightTableFrame) -> some View {
        if let reason = session.renderFailures[frame.id] {
            renderFailedOverlay(for: frame, reason: reason)
        } else if showsDevelopingTreatment(for: frame) {
            let progress = session.renderProgress[frame.id] ?? 0
            let clamped = min(max(progress, 0), 1)
            let counts = session.renderFrameCounts[frame.id]
            // A55 — THE CHROME BELONGS TO THE PICTURE, NOT THE PLATE. This overlay is mounted on a view framed
            // to `plateSize`, which is the whole film CELL: the photo plus the border carrying the sprocket
            // holes. Laying the chrome out in that space put every piece of it in the wrong place at once — the
            // live preview painted over the film edges (Carl's screenshot, build 2345), the ring traced the
            // cell's outer rectangle instead of going round the photo, and the controls sat 12pt above the
            // CELL's bottom, which is inside the border and on top of the Lens / Provenance band. One rect, three
            // symptoms. `pictureAperture` is the same rect the teleport geometry and the projection maths already
            // resolve, so this is the existing answer rather than a second opinion about where the photo is.
            let aperture = LightTableControlBandLayout.pictureAperture(
                plateSize: plateSize, gutter: plateGutter, rebate: plateRebate,
                isCentrePlate: true, bandVisible: centreBandVisible)
            let isPaused = session.pausedRenders.contains(frame.id)
            // The frame count when the worker could estimate a total, and — since A46/A47 — the same phrase the
            // caption prints, so VoiceOver hears "waiting" / "paused" / the sweep rather than only a percentage.
            let a11yLabel = RenderProgressChrome.accessibilityLabel(
                fraction: clamped, counts: counts,
                caption: renderCaption(for: frame, counts: counts, isPaused: isPaused))
            ZStack {
                // THE WORK ITSELF, when there is any to show. Replaces the grey placeholder with the newest
                // OBSCURED frame — the pixels being written into the sealed render, never the scene frame the
                // placeholder exists to keep off the strip. On a long clip this is the difference between a blank
                // rectangle for minutes and being able to see it is alive.
                if let live = session.latestRenderedFrame[frame.id] {
                    Image(decorative: live, scale: 1, orientation: .up)
                        .resizable()
                        .scaledToFill()
                        // THE FRAME IS LOAD-BEARING AND ITS ABSENCE WAS THE RING BUG. `scaledToFill` reports an
                        // ideal size larger than what it was offered — that is what filling means — and a ZStack
                        // sizes itself to its largest child. Without this frame the stack inflated to the image's
                        // overflowed size, and RenderProgressRing, being a flexible Shape, inflated with it. The
                        // outer `.frame(aperture)` + clip then cropped an oversized ring back to the picture, so
                        // only the parts that happened to cross the photo were ever drawn. That is exactly what
                        // Carl saw twice: "the line is only visible on the vertical edges", surviving a complete
                        // rewrite of the ring's own geometry — because the ring was never wrong.
                        //
                        // Reproduced in `-RenderChromeRepro`: identical chrome renders perfectly with no image
                        // under it and breaks the moment an unframed scaledToFill image is added. Pinning the
                        // image to the aperture takes it out of the stack's sizing, and `.clipped()` then means
                        // what it was always meant to mean.
                        .frame(width: aperture.width, height: aperture.height)
                        .clipped()
                        // STILL DEVELOPING, SO IT IS NOT IN COLOUR YET (Carl 2026-08-07). A live frame that looks
                        // exactly like the finished photo invites you to treat it as one. Draining the colour
                        // says "this is not done" without a word, and it is the darkroom's own language: the
                        // picture arrives, then it arrives in colour. The instant the render lands the tile flips
                        // to the real thing, and that flip IS the developed moment.
                        //
                        // IT ALSO EARNS ITS KEEP DURING PASS 1, which is the half worth stating. Those frames are
                        // RAW — the app has not decided who anyone is yet, so faces are not blurred (A50). A
                        // colour frame of unblurred people reads as a publishable photo; a grey one reads as work
                        // in progress, which is exactly what it is.
                        .grayscale(1)
                        .allowsHitTesting(false)
                }
                // Dim it so the tile still reads "not ready yet" — lighter over a real frame than over grey,
                // because there is now something worth seeing underneath.
                Color.black.opacity(session.latestRenderedFrame[frame.id] == nil ? 0.38 : 0.22)
                // THE LINE ROUND THE EDGE (Carl, 2026-07-31). Traces the picture rather than crossing it: a bar
                // over the middle competes with the subject, and this session already spent a build learning that
                // the hard way when the loupe's centre play disc turned out to sit on top of faces.
                RenderProgressRing(fraction: clamped)
                    .padding(RenderProgressChrome.lineWidth / 2)
                // THE CENTRE BAR IS GONE (Carl 2026-08-06). Two progress indicators said the same thing twice,
                // and the bar said it across the middle of the subject — the ring round the picture is the whole
                // statement of proportion now. The CAPTION stays, on his call: the ring shows how far along the
                // work is, never where, and a render runs half an hour on a long clip, so the frame numbers are
                // the only place the actual position appears.
                //
                // AT THE TOP, not the bottom. It went low first, and on build 2347 it vanished behind the
                // Lens / Provenance band and the frame counter, which are drawn over the bottom of the picture.
                // Pause owns the centre and the bottom is spoken for, so the top edge is the one place left.
                //
                // A46 / A47 — IT SAYS WHAT THE TILE IS DOING, not just how far along it is. Waiting its turn,
                // paused, finding faces, or obscuring: the string is resolved by `RenderProgressChrome.caption`
                // so this surface and the loupe cannot word the same state differently.
                if let caption = renderCaption(for: frame, counts: counts, isPaused: isPaused) {
                    RenderPhaseCaptionLabel(text: caption, pictureWidth: aperture.width)
                }
            }
            // Bound to the PICTURE and clipped to its rounding, so the preview stops at the photo's edge instead
            // of running out over the film border.
            .frame(width: aperture.width, height: aperture.height)
            .clipShape(RoundedRectangle(cornerRadius: RenderProgressChrome.cornerRadius, style: .continuous))
            .allowsHitTesting(false)
            .accessibilityIdentifier("lighttable.tile.renderProgress")
            .accessibilityLabel(a11yLabel)
            // THE CONTROLS SIT OUTSIDE THE NON-INTERACTIVE BLOCK, deliberately. Everything above is information
            // and must never eat a tap meant for the picture; these are the only things here a finger is
            // aiming at. Hoisted so this view body does not grow — it is at the SwiftUI type-checker ceiling.
            renderControlRow(for: frame, isPaused: isPaused, aperture: aperture)
        }
    }

    /// Pause-or-continue and discard, for a clip that is still rendering.
    ///
    /// PAUSE, CENTRED ON THE PICTURE (A57, Carl's call) like a player's play control. It is the ONLY control on a
    /// rendering tile.
    ///
    /// THE DISCARD BUTTON IS GONE (Carl 2026-08-06). It was kept for one build as an interim on the reasoning
    /// that removing it before the swipe-up shred exists would leave no way to throw a clip away mid-render. That
    /// reasoning was wrong, because the button never threw anything away: A54 proved it hides the tile and quietly
    /// keeps the clip in the encrypted pocket, so it returns on the next launch and re-renders. Keeping a control
    /// that lies is not safer than removing it. Destroying a rendering capture becomes the same swipe-up-through-
    /// the-layers shred every other capture uses (A56); until then pause still stops the work, so nothing real is
    /// lost. Placed against the PICTURE APERTURE, never the plate (A55).
    ///
    /// The old comment here argued for bottom-centre on the grounds that the middle is where faces are, citing
    /// A-T50. That was earned in the LOUPE, where faces are tapped to reveal or re-blur them; a RENDERING tile
    /// refuses to open and has no face interaction, so a centred control blocks nothing that exists.
    ///
    /// Suppressed on a picture too small to carry them — a far-end filmstrip thumbnail is a few dozen points
    /// across and a 44pt button on it would be absurd, so the ring goes on alone there.
    @ViewBuilder
    private func renderControlRow(for frame: LightTableFrame, isPaused: Bool, aperture: CGSize) -> some View {
        if RenderProgressChrome.pictureCanCarryControls(aperture) {
            RenderControlIcon(
                system: isPaused ? "play.fill" : "pause.fill",
                label: isPaused ? "Continue processing this clip" : "Pause processing this clip",
                action: {
                    if isPaused { session.resumeRender(id: frame.id) }
                    else { session.pauseRender(id: frame.id) }
                })
                .position(RenderProgressChrome.pauseCentre(in: aperture))
                .frame(width: aperture.width, height: aperture.height)
                .accessibilityIdentifier("lighttable.tile.renderControls")
        }
    }

    /// A13 — the FAILED render tile: what went wrong, in plain English, and one thing to press.
    ///
    /// The copy is deliberately about what is and is not true rather than about AVFoundation. The clip was NOT
    /// lost — its unobscured original is still sealed in the pocket, which is why a retry is a real offer — and
    /// nothing reached Photos, which is the sentence a photographer actually needs. The worker's own reason
    /// (`VideoRenderError`) rides in the accessibility label so a device tester can name the failure without the
    /// tile shouting it at a parent.
    ///
    /// A69/A13 — AND WHEN THE SAME FAILURE COMES BACK, THE OFFER GOES AWAY. Retry re-enqueues the same clip
    /// through the same two passes over the same bytes, so a DETERMINISTIC failure will never succeed no matter
    /// how many times it is pressed — and A69's throw (right: a lost render is recoverable and a leaked face is
    /// not) is precisely that kind of failure. A button that cannot work is the app pretending it has an answer.
    /// Past the second identical failure the copy says the clip cannot be finished and names the way out that
    /// does work: the swipe-up cut, which still destroys it exactly as it destroys any other capture.
    ///
    /// This is the one place in the render overlay that takes taps; the progress state stays `allowsHitTesting(false)`.
    ///
    /// A-T91 — TWO COPY SHAPES, ONE OVERLAY. A `.rendering` frame's failure is the classic A13 tile above.
    /// A DEVELOPED frame's failure is a failed RE-development: the clip kept its current version, so the copy
    /// says so, and beside Retry there is always "Keep this version" (`dismissReRenderFailure`) — without it a
    /// terminal re-development failure would cover a healthy clip forever with nothing to press. All four
    /// sentences and both button verdicts are resolved by `RenderFailureCopy` (pure, tested), so this body
    /// reads one value per slot and stays under the type-checker's ceiling.
    @ViewBuilder
    private func renderFailedOverlay(for frame: LightTableFrame, reason: String) -> some View {
        let copy = RenderFailureCopy.resolve(isFirstRender: frame.isRendering,
                                             terminal: session.terminalRenderFailures.contains(frame.id))
        ZStack {
            Color.black.opacity(0.55)
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text(copy.title)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                Text(copy.body)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                if copy.showsRetry {
                    renderFailureButton("Retry", identifier: "lighttable.tile.renderRetry") {
                        session.retryRender(id: frame.id)
                    }
                }
                if copy.showsKeepCurrent {
                    renderFailureButton("Keep this version", identifier: "lighttable.tile.renderKeepCurrent") {
                        session.dismissReRenderFailure(id: frame.id)
                    }
                }
            }
            .frame(maxWidth: plateSize.width * 0.86)
            .padding(.horizontal, 6)
        }
        .accessibilityIdentifier("lighttable.tile.renderFailed")
        .accessibilityLabel(copy.accessibilityLabel(reason: reason))
    }

    /// One failed-tile button (A13 Retry / A-T91 Keep this version). Hoisted so `renderFailedOverlay` carries
    /// two of them without growing its own body — this file is at the SwiftUI type-checker's ceiling.
    private func renderFailureButton(_ label: String, identifier: String,
                                     action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Capsule().stroke(.white.opacity(0.55), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func plate(_ frame: LightTableFrame, at index: Int) -> some View {
        let showStripVideo = showsStripVideo(frame, at: index)
        // A36 — THE ONE SET, drawn here and hit-tested by this plate's tap handler. See `plateFaces`.
        let drawnFaces = plateFaces(for: frame, at: index)
        // X65 — the on-photo media+counter chip is SUPPRESSED on ALL plates whenever the control band is visible,
        // not just the centred one. The count lives ONLY in the band's merged Status chip for the centred photo;
        // off-centre neighbours are hidden-until-focused (Carl approved: no counter on neighbours). "" draws no
        // chip (see NegativeTrimFrame). When the band is not up (loupe / import / dark strip) the chip returns.
        NegativeTrimFrame(frameNumber: centreBandVisible ? "" : positionTop(at: index),
                          positionLabel: positionBottom(at: index),
                          captureMode: CaptureMode.forLightTableMedia(
                            isVideo: frame.isVideo, isLivePhoto: frame.isLivePhoto)) {
            // The strip plate draws the frame's DISPLAY image (wave-lazy-render): the hydrated full render when
            // in-window, else the always-held thumbnail. A thumbnail on a ~320pt plate reads crisply; if the
            // frame hydrates while on screen the plate swaps to the full render with no layout change.
            //
            // AH27 — the FACE MARKERS + identity-name CAPTIONS ride the strip thumbnail too, not just the loupe.
            // `StripPicture` draws the frame's display image inside this content area — fit-or-fill by aspect
            // (item 9: portrait-ish FILLED/centre-cropped UNCHANGED; landscape FITTED/letterboxed so it cannot
            // overflow into the neighbouring frame) and CLIPPED to the aperture — and rides the face-marker layer
            // on the SAME aperture-sized container. `StripMarkerLayer` projects each face's image-pixel rect
            // through the identical fit-or-fill into picture space and draws a compact outline + the recognised
            // person's name. Gated on `session.showMarkers` (the Face Markers toggle), exactly like the loupe's
            // `markerLayer`; purely visual (never written into the saved photo).
            // The CENTRED negative is a DESTINATION LENS (Obscure Styles v2, Phase 2): when a destination chip
            // body is the active view, it re-renders to that Click's exact outgoing copy (consent re-blur in the
            // photo's style) via `LensedCentrePicture`. Non-centre plates, or when no publish model is mounted,
            // draw your copy directly — unchanged, and with zero extra render cost.
            let picture: AnyView = {
                if showStripVideo, localMotionPlaybackAllowed,
                   let player = stripVideoSurface.player {
                    return AnyView(
                        StripPicture(image: frame.displayRender,
                                     faces: drawnFaces,
                                     showMarkers: session.showMarkers,
                                     embeddedPlayer: player)
                    )
                }
                if frame.isLivePhoto, !frame.isRendering,
                   index == session.currentIndex, localMotionPlaybackAllowed {
                    // X37 — static poster by default (no idle muted auto-peek / auto-loop).
                    // AN-T6 — long-press play-once overlays PHLivePhotoView in-aperture; no strip slider/play.
                    // Key photo unchanged by strip play — loupe Make Key Photo is the only commit path.
                    // AN-T4 B: key the Live plate on CentrePlateRenderKey (incl. keyPhotoTime) — without `.id`,
                    // Make Key Photo updated `displayRender` but SwiftUI kept the shutter CGImage until leave.
                    return AnyView(
                        ZStack {
                            StripPicture(image: frame.displayRender,
                                         faces: drawnFaces,
                                         showMarkers: session.showMarkers)
                            LivePhotoAperturePressHost(controller: stripLiveAperture,
                                                       surface: .strip,
                                                       videoGravityFill: true)
                        }
                        .id(CentrePlateRenderKey(frame: frame,
                                                 style: session.effectiveStyle(for: frame.id),
                                                 dofBrushFingerprint: session.dofBrushFingerprint(for: frame.id)))
                    )
                }
                if index == session.currentIndex, let publishModel = publishHost.model {
                    return AnyView(
                        LensedCentrePicture(model: publishModel,
                                            engine: publishModel.lensEngine,
                                            frame: frame,
                                            markerFaces: drawnFaces,
                                            effectiveStyle: session.effectiveStyle(for: frame.id),
                                            showMarkers: session.showMarkers)
                            // THE DoF-REFRESH FIX (device bug 1559): key the centred picture on its render identity so a
                            // depth-of-field toggle — which rewrites `frame`'s persisted render but was not being detected
                            // by SwiftUI's value diff of the nested `CGImage` — REMOUNTS the plate and shows the fresh
                            // render immediately, with no pinch-to-refresh. `dofApplied` is folded in explicitly. See
                            // `CentrePlateRenderKey`.
                            .id(CentrePlateRenderKey(frame: frame, style: session.effectiveStyle(for: frame.id),
                                                     dofBrushFingerprint: session.dofBrushFingerprint(for: frame.id)))
                    )
                }
                return AnyView(
                    StripPicture(image: frame.displayRender,
                                 faces: drawnFaces,
                                 showMarkers: session.showMarkers)
                )
            }()
            // feat/lt-overlay-band: the floating on-photo provenance pill is RETIRED — provenance is now a
            // tap-to-popup label in the control band on the photo's bottom edge (see `controlBand`), so the rest
            // of the picture stays a clean canvas.
            let pictured: AnyView = picture
            // FILMSTRIP BRUSH (#676 / build 1570): mount PersonBrushOverlay on the CENTRE plate's picture
            // aperture when a DoF/removal brush is armed for THIS photo. The strip pan is already gated on
            // `editToolArmed`; without this overlay the drag was a silent no-op. Uses strip fit-or-fill
            // projection so portrait centre-crops map correctly (loupe is always aspect-fit).
            //
            // STILLS-ONLY REMOVAL (founder decision 2026-07-26). `removalAllowed` used to be missing entirely
            // and `editable` was hardcoded `true`, so the erase brush and its two-tap confirm mounted happily on
            // a Live Photo or a plain video plate — the loupe failed closed there, the strip did not. It now
            // reads the ONE predicate. Note this gates the REMOVAL arm only: a DoF refine brush on the same
            // plate is untouched, which is why the answer rides `removalAllowed` and not `editable`.
            let brushOn = LoupeBrushGesturePolicy.brushArmed(
                editable: true,
                dofBrushMode: session.dofBrushMode,
                dofOnThisPhoto: session.isDepthOfField(frame.id),
                removeMode: session.removeMode,
                removeBrushMode: session.removeBrushMode,
                removalAllowed: StillOnlyEditAvailability.allows(frame))
            // Hide the brush while a confirm / erase owns the strip (same as the loupe).
            // Do NOT gate on edit-stack depth — Applied edits must not disable the brush.
            let brushIdle = session.stripPendingRemoval == nil
                && !session.removalFlow.isRemoving
            let centreCanvas = Group {
                // X62 fail-closed — never mount the DoF / removal brush on a still-rendering centred tile (it has
                // only a placeholder, no reviewable render); the brush arms again once it flips to a negative.
                if index == session.currentIndex, !frame.isRendering, brushOn, brushIdle, inspecting == nil {
                    let img = frame.render ?? frame.displayRender
                    let imageSize = CGSize(width: img.width, height: img.height)
                    // ZStack (not `.overlay`) so the brush is a real sibling in the picture aperture and
                    // owns hit-testing; clip so fill-projection strokes don't paint into the rebates.
                    ZStack {
                        pictured
                        PersonBrushOverlay(imageSize: imageSize,
                                           radiusFraction: session.brushRadiusFraction,
                                           useStripProjection: true,
                                           mask: $stripBrush) { mask in
                            handleStripBrushStroke(mask, on: frame)
                        }
                        .contentShape(Rectangle())
                    }
                    .clipped()
                } else {
                    pictured
                }
            }
            // C3 — NO BAND RESERVE. Every plate fills its whole picture aperture, centred or not, band up or
            // band down. This used to be a `VStack { centreCanvas; Color.clear.frame(height: bandHeight) }` on
            // the CENTRE plate only, so a photo shrank by the band's height on becoming centred and grew back on
            // leaving — the pulse Carl filmed while scrolling the strip. The band is a pure root overlay now
            // (see `controlBand` / `LightTableControlBandLayout.bandCentreOffsetY`) and takes nothing from the
            // picture. It also makes the drawn picture equal `pictureAperture` again, which is the basis the
            // tap un-projection and the teleport photo rect were already assuming.
            centreCanvas
        }
        // While THIS frame is shredding, hide the WHOLE plate — the rebate bands, the perforations, AND the
        // photo — because the shred snapshot (`wholePlateRender`) tears the entire negative and its strips
        // stand in for ALL of it. Hiding only the inner image (the old behaviour) left the empty film frame
        // behind — exactly the "blank frame" bug (issue #153 item 2). Now nothing intact remains. The SAME
        // gate hides the returning frame while a TAKE-BACK is in flight (issue #153 item 2): the gap must open
        // into an actually-vacant slot while the `takeBackRiseOverlay` snapshot travels up into it, and the
        // real plate only appears at the pixel-aligned swap when `takeBackFlight` clears.
        .opacity(shred?.id == frame.id || takeBackFlight?.id == frame.id ? 0 : 1)
    }

    /// Stroke-end on the filmstrip centre-plate brush (#676 / build 1571). DoF Refine is preview-only
    /// (X25); removal erase strokes accumulate as preview until L2 Apply brush (X27).
    private func handleStripBrushStroke(_ brush: PersonBrushMask, on frame: LightTableFrame) {
        BrushGestureDiag.log("strip-drag.brush claimed=true")
        if session.dofBrushMode, session.isDepthOfField(frame.id) {
            session.dismissNotice()
            let img = frame.render ?? frame.displayRender
            let size = CGSize(width: img.width, height: img.height)
            if session.previewDoFBrush(brush, for: frame.id) {
                stripBrush = PersonBrushMask()
                Haptics.tap()
            } else {
                stripBrush = session.seedDoFBrush(for: frame.id, imageSize: size)
            }
            return
        }
        // Stills only (founder decision 2026-07-26) — the brush overlay is not even mounted on motion media, so
        // this is defence in depth rather than the gate itself. See `StillOnlyEditAvailability`.
        guard session.removeMode, session.removeBrushMode,
              StillOnlyEditAvailability.allows(frame) else { return }
        session.removalRejectionNotice = nil
        session.dismissNotice()
        session.previewRemoveBrushStroke(brush)
        stripBrush = brush
        // C42 — RESOLVE ON FINGER-LIFT, the loupe's timing, now on both surfaces (founder decision 2026-07-27).
        // The strip used to resolve inside `commitStripRemoveBrush`, i.e. AFTER the confirming tap. Two things
        // fell out of that: the confirm cue could not name the person (it read the generic "This paints them out
        // of the photo…" while the loupe said "Tap again to remove Alex"), and a stroke that hit nobody only said
        // so after you had already armed and confirmed. Resolving here fixes both, and is what lets one shared
        // tile carry one cue for both surfaces.
        resolveStripRemovalTarget(brush, on: frame)
        Haptics.tap()
    }

    /// Resolve a finished strip erase stroke to a target (C42). Mirrors the loupe's `resolveRemovalBrush`: same
    /// resolver, same three outcomes, same moment. Execution stays in `confirmStripRemoval`.
    private func resolveStripRemovalTarget(_ brush: PersonBrushMask, on frame: LightTableFrame) {
        let faces = frame.faces.map(FaceBridge.face)
        let imageSize = CGSize(width: (frame.render ?? frame.displayRender).width,
                               height: (frame.render ?? frame.displayRender).height)
        let candidates = session.removalCandidates(from: faces)
        switch RemovalBrushResolver.resolve(brush: brush, candidates: candidates, imageSize: imageSize) {
        case .targetFace(let id):
            session.stripPendingRemoval = .face(photoID: frame.id, faceID: id)
        case .traceRegion:
            session.stripPendingRemoval = .trace(photoID: frame.id, brush: brush)
        case .empty:
            // Say so NOW rather than after the user has armed and confirmed a target that was never there.
            stripBrush = PersonBrushMask()
            session.discardPendingRemoveBrush()
            session.stripPendingRemoval = nil
            session.removalRejectionNotice = "Brush over the person to remove"
        }
    }

    /// X27 Apply brush — commit the pending erase preview via the existing strip confirm path.
    private func commitStripRemoveBrush(_ brush: PersonBrushMask, on frame: LightTableFrame) {
        session.removalRejectionNotice = nil
        session.dismissNotice()
        let faces = frame.faces.map(FaceBridge.face)
        let imageSize = CGSize(width: (frame.render ?? frame.displayRender).width,
                               height: (frame.render ?? frame.displayRender).height)
        let candidates = session.removalCandidates(from: faces)
        switch RemovalBrushResolver.resolve(brush: brush, candidates: candidates, imageSize: imageSize) {
        case .targetFace(let id):
            stripBrush = PersonBrushMask()
            session.stripPendingRemoval = .face(photoID: frame.id, faceID: id)
        case .traceRegion:
            stripBrush = PersonBrushMask()
            session.stripPendingRemoval = .trace(photoID: frame.id, brush: brush)
        case .empty:
            stripBrush = PersonBrushMask()
            session.removalRejectionNotice = "Brush over the person to remove"
        }
    }

    /// Strip-native removal chrome: centre confirm + spinner — same choreography as the loupe,
    /// without leaving the filmstrip (build 1571). Undo is toolbar L1 only (X32).
    @ViewBuilder
    private func stripRemovalChrome(screen: CGSize, safeArea: EdgeInsets) -> some View {
        let flow = session.removalFlow
        let topY = safeArea.top + 56

        if session.removeBrushMode,
           session.stripPendingRemoval == nil,
           centredEditUndoDepth == 0,
           !flow.isRemoving,
           session.removalRejectionNotice != nil {
            Text(session.removalRejectionNotice ?? "")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(.black.opacity(0.62), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
                .position(x: screen.width / 2, y: topY)
                .transition(.opacity)
                .allowsHitTesting(false)
                .accessibilityIdentifier("remove.hint.strip")
        }

        // (No centre confirm card.) Apply brush is now gated by the pill's two-tap arm-confirm ring
        // (`requiresConfirm: true` on the applyBrush node), so the confirming tap erases directly via
        // `applyRemoveBrush` -> `confirmStripRemoval`. `stripPendingRemoval` is only a momentary hand-off
        // between resolve and erase and is never surfaced as a modal (Carl: never a modal confirm).

        if flow.isRemoving, inspecting == nil {
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.2)
                Text("Removing…")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 26).padding(.vertical, 22)
            .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: 1))
            .position(x: screen.width / 2, y: screen.height / 2)
            .transition(.opacity)
            .accessibilityIdentifier("remove.spinner.strip")
        }
    }

    // MARK: X60 — the strip removal ARM-CONFIRM ring (the SHARED ActionGate/ActionTile two-tap gate)

    /// The recognised person's name under the strip's pending removal, or nil (a stranger, an undetected trace, or
    /// nothing pending). Names the arm-confirm cue ("Tap again to remove Alex") — the same NAMED confirm the modal
    /// card carried, preserved through the ring that REPLACED it.
    private var stripRemovalTargetName: String? {
        guard case let .face(photoID, faceID)? = session.stripPendingRemoval else { return nil }
        let faces = (session.frames.first(where: { $0.id == photoID })?.faces ?? []).map(FaceBridge.face)
        return faces.first(where: { $0.id == faceID }).flatMap { face -> String? in
            let n = face.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return (!face.isHidden && face.isMatch && !n.isEmpty) ? n : nil
        }
    }

    /// The strip removal ARM-CONFIRM tile — a `PillTool` action fed to the SHARED `ActionTile` ring, the SAME
    /// two-tap arm→confirm affordance the loupe removal + the tool-card Develop / Shred actions use. It REPLACES
    /// the modal confirm card: no centre-screen dialog, just tap-to-arm then tap-to-remove. `activate` is empty on
    /// purpose — the host (`handleStripRemovalTileTap`) runs `confirmStripRemoval()` on the gate's FIRE transition,
    /// so the tile is a pure renderer. The confirm cue carries the named copy ("Tap again to remove Alex").
    private var stripRemovalActionTile: PillTool {
        PillTool(id: "strip.removePerson",
                 glyph: "person.slash.fill",
                 label: "Remove",
                 kind: .action,
                 requiresConfirm: true,
                 isEnabled: { true },
                 confirmCuePrefix: RemovalConfirmCopy.armedCue(personName: stripRemovalTargetName),
                 activate: {})
    }

    /// A tap on the strip removal arm-confirm tile. Routes through the SAME pure `ActionGate` the pill + loupe use:
    /// the first tap ARMS (starts the countdown ring), a second tap within the window FIRES `confirmStripRemoval()`.
    /// The tile is always enabled while pending (a resolved target is, by definition, actionable).
    private func handleStripRemovalTileTap() {
        switch ActionGate.tap(isArmed: stripRemovalArmed, isEnabled: true) {
        case .ignore:
            return
        case .arm:
            armStripRemoval()
        case .fire:
            disarmStripRemoval()
            Haptics.shutter()
            Task { @MainActor in await session.confirmStripRemoval() }
        }
    }

    /// ARM the strip removal tile: light haptic, race the ring over the ~3s window, auto-DISARM at the end (it
    /// NEVER removes on its own — only the confirm tap does). Reduce-motion pins the ring FULL (static). Mirrors
    /// the loupe's `armRemoval`; the host owns the timer BY DESIGN so `ActionGate` stays a pure, testable law.
    private func armStripRemoval() {
        disarmStripRemoval()
        stripRemovalArmed = true
        Haptics.tap()
        if reduceMotion {
            stripRemovalArmProgress = 1
            stripRemovalArmTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(ActionGate.armWindowSeconds))
                guard !Task.isCancelled else { return }
                disarmStripRemoval()
            }
            return
        }
        stripRemovalArmProgress = 0
        stripRemovalArmTask = Task { @MainActor in
            let steps = 60
            let total = ActionGate.armWindowSeconds
            let stepNanos = UInt64(total / Double(steps) * 1_000_000_000)
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: stepNanos)
                if Task.isCancelled { return }
                withAnimation(.linear(duration: total / Double(steps))) {
                    stripRemovalArmProgress = CGFloat(i) / CGFloat(steps)
                }
            }
            if !Task.isCancelled { disarmStripRemoval() }
        }
    }

    /// Tear down the armed state + its countdown (confirm / cancel / window elapsed / re-arm / pending-cleared).
    private func disarmStripRemoval() {
        stripRemovalArmTask?.cancel()
        stripRemovalArmTask = nil
        stripRemovalArmed = false
        stripRemovalArmProgress = 0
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
        // The FULL-RES image to tear (wave-lazy-render): the hydrated render when in-window (the cut frame is the
        // current centred one, so it normally is), else a synchronous on-demand decrypt of the persisted render,
        // and only if BOTH are unavailable the thumbnail placeholder — never the raw original (privacy /
        // fail-closed). The cut tears at full res so the flying strips carry the real picture.
        let source = frame.render ?? (try? session.render(of: frame.id)) ?? frame.thumbnail
        // The plate exactly as it sits on the table — same NegativeTrimFrame as `plate(_:at:)`, but the
        // image is ALWAYS intact here (no shred opacity gate): the snapshot is the source the strips replace.
        let plateView = NegativeTrimFrame(frameNumber: positionTop(at: index),
                                          positionLabel: positionBottom(at: index),
                                          captureMode: CaptureMode.forLightTableMedia(
                                            isVideo: frame.isVideo, isLivePhoto: frame.isLivePhoto)) {
            // Same fit-or-fill + clip as the resting plate (item 9) so the torn snapshot is pixel-identical to
            // what sat on the table — a landscape negative tears letterboxed, never spilling past the plate.
            StripPicture(image: source)
        }
        .frame(width: plateSize.width, height: plateSize.height)
        let renderer = ImageRenderer(content: plateView)
        renderer.isOpaque = false                         // keep the punched perforations transparent
        renderer.scale = UIScreen.main.scale
        if let cg = renderer.cgImage { return cg }
        // Snapshot failed (rare): tear the bare photo instead. The visual loses the frame for this one cut,
        // but the negative still disintegrates and nothing intact is left behind — never a blank frame.
        return source
    }

    /// The LASER CUT composition (issue #153 item 4) — a SIBLING of the strip, present only while a cut is
    /// mounted. It renders the geographic split against the FIXED beam: the part of the plate that has fed UP
    /// past the beam is 13 lifting shreds (12 beam channels), the part still below is the intact plate. Driven purely by the
    /// fed-through fraction (`shred.progress`), so it does NOT inherit the plate's finger-follow offset (that
    /// would double-count the upward motion). `beamYLocal` here is relative to the layer's centre (= the
    /// strip's centre, both at `centreOffset`), which is exactly how `beamYLocal` is defined. The plate is
    /// hidden beneath this the whole time (the shred gate in `plate`), so nothing intact is left behind.
    @ViewBuilder
    private var cutLayer: some View {
        if let shred {
            LaserCurtainCut(strips: shred.strips,
                            shredRects: shredRects,
                            render: shred.render,
                            plateSize: plateSize,
                            beamYLocal: beamYLocal,
                            progress: shred.progress,
                            rebate: plateRebate,
                            releasing: cutReleasing,
                            reduceMotion: reduceMotion)
        }
    }

    /// The TAKE-BACK RISE OVERLAY (issue #153 items 2/4) — the returning print travelling up off the drying line
    /// into the gap the strip opens. Present while a take-back is in flight, LIVE (`liveTakeBack`, hand-driven by
    /// the lift) OR committed (`takeBackFlight`, after release); the render is the same print pixels either way,
    /// so the hand-off across release shows no swap. It is a FULL plate — the `NegativeTrimFrame` wrapping the
    /// print's render with the returning frame's own labels — so at `takeBackRise == 1` it is pixel-identical to
    /// the real plate the gate then reveals (the swap is invisible). `takeBackRise` interpolates its position
    /// from the line slot (`takeBackStartYLocal`, scaled down to `takeBackStartScale`) up to dead-centre at full
    /// size; during the live phase `takeBackRise` IS the lift fraction, so the print rises with the finger. The
    /// real plate (once inserted, on commit) is held invisible beneath it (the take-back gate in `plate`) until
    /// the swap. Under Reduce Motion no live phase runs and the committed move lands instantly — this never mounts.
    @ViewBuilder
    private var takeBackRiseOverlay: some View {
        // The overlay render comes from the LIVE take-back while the finger is parting the strip (issue #153
        // item 4), or from the committed `takeBackFlight` once released — the same pixels either way, so the
        // hand-off across release shows no swap. Present whenever a take-back (live or committed) is in flight.
        if let render = liveTakeBack?.render ?? takeBackFlight?.render {
            // THE HAND-CARRY (issue #153 item 27). The print is CARRIED — it tracks the finger in x (the live
            // `takeBackCarryX`, clamped to one slot each way) as well as y (the lift-driven rise), like a
            // physical print lifted off the line. The labels read the splice slot the carry resolves to. On
            // commit `takeBackCarryX` is driven to 0 (the new-centre landing) so the print settles dead-centre
            // — pixel-identical to where `restX` then holds it.
            //
            // THE LANDING IS A SETTLE, NOT A SNAP — AND SYMMETRIC. The commit drives `takeBackCarryX` to 0 INSIDE
            // the insert `withAnimation` (see `takeBack`), so on EITHER direction the carried print slides home to
            // the new screen-centre over the same `dur` the gap closes — never an instant jump. A LEFT carry
            // splices at the centre slot and settles from its left hover to 0; a RIGHT carry splices one slot right,
            // becomes the new centre, and settles from `+pageStep` to 0 as the reel re-centres around it. Whether a
            // RIGHT carry should instead LEAVE the print seated one slot right (reel shifted by one step, the print
            // landing under the finger rather than re-centring) is an open DEVICE-FEEL call for Carl on the .right
            // direction specifically — it would re-choreograph the seamless full-open `restX` hand-off the carry
            // hand-off tests pin, so it is not changed speculatively here.
            let slot = takeBackSpliceSlot ?? session.currentIndex
            let carryX = TakeBackCarry.overlayX(carryX: takeBackCarryX, pageStep: pageStep, maxStep: carryMaxStep)
            let takeBackID = liveTakeBack?.id ?? takeBackFlight?.id
            let takeBackFrame = takeBackID.flatMap { id in session.frames.first(where: { $0.id == id }) }
            let takeBackMode = CaptureMode.forLightTableMedia(
                isVideo: takeBackFrame?.isVideo ?? false,
                isLivePhoto: takeBackFrame?.isLivePhoto ?? false)
            NegativeTrimFrame(frameNumber: positionTop(at: slot),
                              positionLabel: positionBottom(at: slot),
                              captureMode: takeBackMode) {
                // Same fit-or-fill + clip as the resting plate (item 9) so the returning print is pixel-identical
                // to the real plate revealed at the swap — a landscape print rises letterboxed, never overflowing.
                StripPicture(image: render)
            }
            .frame(width: plateSize.width, height: plateSize.height)
            // Grow from the line thumb's footprint to a full plate as it rises.
            .scaleEffect(takeBackStartScale + (1 - takeBackStartScale) * takeBackRise, anchor: .center)
            // Carry the print in BOTH axes: x tracks the finger (`carryX`), y rises from the drying-line slot
            // (`(1 - rise)` so rise == 1 lands at the strip row). At rise/carry settled the print sits where the
            // real plate will be revealed (the pixel-aligned swap).
            .offset(x: carryX, y: takeBackStartYLocal * (1 - takeBackRise))
            // Above the strip's plates (the parting neighbours read beneath the rising print).
            .zIndex(4)
        }
    }

    /// The full-screen LOUPE — inspect + manual face-fix. Presents `LightTableInspectEditor`, which owns
    /// the hand-driven zoom/pan/dismiss/slide gestures AND the face-fix model (mutable working faces, the
    /// on-demand decrypt of the original, the per-edit re-obscure, the interactive markers, persist-on-close
    /// via `session.applyFaceFix`). The editor takes the live frame for its OWN frosted backdrop (the same
    /// translucency the table floats over — never opaque black) and owns every touch while it is up, so the
    /// host stops mounting the strip's gesture (`inspecting == nil` gating below) and nothing leaks to the
    /// reel underneath. It is a self-contained subview so this file stays about the table.
    /// The safe-area insets the loupe should inset by (issue #153 items 12 + 14). Prefers the host-captured
    /// device-true `deviceSafeArea`; only when the host passed nothing (`.zero` — a preview / non-host caller)
    /// does it fall back to the nested reader's insets. On device the nested reader is zero, so without the
    /// threaded value the loupe chrome collapsed under the Dynamic Island; on the sim the nested reader is real,
    /// so the fallback still renders correctly there. "Has a real top inset" is the test (any device with a
    /// notch/Island has `top > 0`); a genuinely zero-inset context (none in the supported fleet) harmlessly
    /// falls back. Pure, so a future change can prove the preference order.
    private func effectiveSafeArea(_ nested: EdgeInsets) -> EdgeInsets {
        let chosen = LoupeFrame.loupeSafeArea(hostTop: deviceSafeArea.top, hostBottom: deviceSafeArea.bottom,
                                              nestedTop: nested.top, nestedBottom: nested.bottom)
        // Leading/trailing are not load-bearing for the loupe (its film is full-width); preserve the nested
        // values so any horizontal inset still flows through unchanged.
        return EdgeInsets(top: chosen.top, leading: nested.leading, bottom: chosen.bottom, trailing: nested.trailing)
    }

    @ViewBuilder
    private func inspectOverlay(_ frame: LightTableFrame, safeArea: EdgeInsets) -> some View {
        // The loupe pages between photos in focus mode (issue #153). It resolves the live frame from the
        // session index itself; `frame` here is just the one it opens on. The label builders read the live
        // frame's id (which the loupe-slide advances via `session.currentIndex`), so the `index / total`
        // chip stays correct as the user pages (wave-lt-count).
        //
        // SAFE-AREA THREADING (wave-4 item 13 — the overscan fix). The loupe is mounted HERE, one level below the
        // top surface inside this ZStack; a GeometryReader nested inside it reports `safeAreaInsets == .zero`. So
        // the loupe can't read the real insets itself — we pass in the MEASURED insets from the body's top-level
        // GeometryReader (the same `geo.safeAreaInsets` `centreOffset` is derived from), and the loupe insets its
        // film + chrome by THESE, so both perforation rows and the exit xmark clear the device safe edges.
        //
        // SIZE THREADING (item 22 — the horizontal-overflow fix). The same nested-reader lie that zeroes the safe
        // area on device ALSO inflates the width ~45%, so we ALSO pass the host-captured `deviceScreenSize`; the
        // loupe lays out against it (preferred over its own nested reader when they disagree) so the film + photo
        // centre on the real glass and the exit disc seats inside the real right edge.
        //
        // X2 redesign: provenance is presentation-only chrome over the loupe (not baked into zoomed pixels).
        // X30 — the pill mounts in `loupeProvenanceOverlay` (device-true basis), not here — phantom geo clipped it.
        LightTableInspectEditor(session: session,
                                initialFrame: frame,
                                frameNumberFor: { positionTop($0) },
                                positionLabelFor: { positionBottom($0) },
                                liveFrame: liveFrame,
                                safeArea: safeArea,
                                trueScreenSize: deviceScreenSize,
                                // Mirror the loupe's live zoom UP so the floating tool pill's surface flips
                                // between `.loupeAtFit` and `.loupeZoomed` (each its own persisted rest).
                                loupeZoomBinding: $loupeZoom,
                                // K33 — no `zoomToFitTrigger` any more: the bar's zoom-back-to-fit command is
                                // retired (double-tap toggles fit <-> zoom, K32; pinch does finer zoom).
                                initialSelection: loupeInitialSelection,   // AH16 — select a just-placed strip mask
                                onClose: { closeInspect() },
                                // C7 — no `onKeepCurrent` / `onCutCurrent` any more. The loupe's vertical
                                // decision swipe is switched off (the founder's set-vs-photo rule), so the host
                                // hands it NO shred/advance hooks: `closeInspect` is the only callback left.
                                // §13 / INV-5 (build 896). The loupe NEVER shows the STREAMS / publish rack, at
                                // ANY zoom: opening the loupe IS the level-1 zoom, an EDITING posture, not a place
                                // you publish from — publishing stays the strip's flick only. But the loupe DOES
                                // now carry the SAME control band the strip draws on its centred picture's
                                // bottom edge (Lens · Provenance · `index / total`), so the two review surfaces read
                                // identically and the loupe's counter is no longer stranded top-right. There is
                                // no playback argument to pass any more: since C5 the band NEVER carries a
                                // transport on either surface, and the loupe's own transport row is stacked
                                // directly ABOVE this band at the screen's bottom edge (`LoupeChromeStack`).
                                // The slot self-gates to fit.
                                //
                                // C3 — the 22pt inset is passed INTO the band rather than padded around it. The
                                // band's scrim has to span the full seated width so its vertical edges land on
                                // the PICTURE's edges (where they are invisible); a `.padding(.horizontal, 22)`
                                // here would have drawn two hard gradient edges 22pt inside the picture. The
                                // seat itself is the loupe's own — `LoupeChromeStack.Placement.bandMinX` /
                                // `.bandWidth`, the fitted picture's, not the screen's.
                                //
                                // THE SECOND CLOSURE ARGUMENT IS THE SCRIM'S PAINTED EXTENT, and it must be
                                // passed straight through. The loupe's band hangs off the SCREEN's floor now, so
                                // on most aspects it sits below the fitted picture entirely and the gradient has
                                // to draw nothing rather than wash the frosted backdrop. Only the loupe knows
                                // where its picture ends, so only the loupe can compute it.
                                // The LOUPE's band: a wider text inset, the taller A63 ramp, and NO sound glyph
                                // (its transport row carries one — feeding this too would draw two).
                                bottomBandRack: {
                                    AnyView(controlBand(for: $0,
                                                        contentInset: LoupeChromeStack.contentInset,
                                                        scrim: $1,
                                                        scrimRampHeight: LoupeChromeStack.scrimRampHeight))
                                })
    }

    /// Loupe provenance pill — fixed screen-space chrome that never zooms/pans with the photo (X2 + X30).
    ///
    /// Mounted as a `topLeading` overlay on the LT GeometryReader (same class as FloatingToolPill). Pads by
    /// `ProvenanceLoupeChrome.layout` which (a) shifts past phantom-width overhang so the pill rides the true
    /// glass leading edge, (b) uses only a small top gap when the host layout is already below the Island —
    /// never `.position`-centres a full-glass-tall frame inside the shorter safe-area geo (that was the 1598
    /// clip under the Dynamic Island).
    @ViewBuilder
    private func loupeProvenanceOverlay(inspectingFrame: LightTableFrame, geo: GeometryProxy,
                                        safeArea: EdgeInsets) -> some View {
        let layoutSize = geo.size
        let screen = pillLayoutSize(geo: geo)
        let live = session.currentNegativeFrame ?? inspectingFrame
        if let summary = loupeProvenance(for: live) {
            let chrome = ProvenanceLoupeChrome.layout(screen: screen, layout: layoutSize,
                                                      safeTop: safeArea.top,
                                                      safeLeading: safeArea.leading,
                                                      safeTrailing: safeArea.trailing)
            ProvenancePillView(summary: summary, maxWidth: chrome.maxWidth)
                .padding(.top, chrome.topInset)
                .padding(.leading, chrome.leadingInset)
                .frame(maxWidth: chrome.maxWidth, alignment: .leading)
                .allowsHitTesting(false)
        }
    }

    // C7 (2026-07-26) — `keepCurrentFromLoupe()` and `cutCurrentFromLoupe()` are DELETED with the loupe's
    // vertical decision swipe. Under the founder's standing rule the FILMSTRIP owns the SET of photos and the
    // LOUPE owns the PHOTO, so neither the north shred nor the south advance belongs on the inspect surface:
    //   - `cutCurrentFromLoupe` genuinely crypto-shredded the current frame behind the same 4s undo window the
    //     strip's per-photo cut uses. Set-level — the strip keeps ALL of it: `updateHandTear` /
    //     `completeHandTear` / `finishCut`, the `LaserCurtainCut` visual, its own sustained feed buzz
    //     (`updateCutBuzz` / `stopCutBuzz` over `cutHaptics`), and the bulk shred path are untouched here.
    //   - `keepCurrentFromLoupe` never published or stamped anything: it only advanced `session.currentIndex`
    //     (or closed the loupe on the last photo). The loupe's horizontal slide already pages, so nothing was
    //     lost by dropping it.
    // To bin the photo you are inspecting, return to the strip and cut it there — the rule's intended
    // consequence, not an oversight. Deliberately NOT compensated with a per-photo Shred on the loupe toolbar.

    private func openInspect(_ frame: LightTableFrame) {
        // X46 — a still-rendering tile can NEVER open the loupe (it has no reviewable render yet, only a
        // placeholder + progress bar). `frameView` already forces its `isCurrent` false so the tap/pinch
        // handlers won't call this; this is the belt-and-braces guard so no future caller can slip one through.
        guard !frame.isRendering else { return }
        // Entering the loupe via the plate's `MagnificationGesture` can PRE-EMPT the strip pan's `.onEnded`
        // (and the line pan's), so a cut/take-back caught mid-cut would otherwise re-render its stuck shred /
        // half-open gap when the loupe closes. Clear the in-flight gesture state before the inspect surface
        // takes over — same cancellation path as a background.
        resetInFlightGestures()
        // Finalize any deferred (undo-window) shred BEFORE the loupe takes over — same discipline as switch-off,
        // develop, and a new shred. Without this, a `pendingUndo` armed within the 4s window would survive into
        // inspect: the gated capsule (above) keeps it hidden, but `cancelShred` would still be re-insertable into
        // `negativeFrames` — which the live loupe resolves its frame from — the instant the loupe closed. Closing
        // it here means the torn frame is gone by the time the loupe is up, so the inspect surface stands over a
        // settled model.
        commitPendingShred()
        stripVideoSurface.tearDown()
        stripLiveAperture.tearDown()
        inspecting = frame
        // C49 — the notice surface follows the loupe. Set HERE and in `closeInspect`, the only two
        // writers of `inspecting`, and deliberately NOT in the loupe view's own `onAppear`/`onDisappear`:
        // the loupe is `.id`-reminted on every page, so its lifecycle hooks would toggle this mid-page.
        session.setNoticeSurface(.loupe)
    }

    private func closeInspect() {
        inspecting = nil
        // C49 — hand the notice back to the table. Synchronous with `inspecting = nil`, which is what
        // makes the ~0.2s close animation show exactly ONE banner. A live message keeps the dwell it was
        // raised with; the surface change re-points the owner, never the clock.
        session.setNoticeSurface(.table)
        loupeInitialSelection = nil   // AH16 — a later plain double-tap open carries no stale selection
        // Reset the mirrored loupe zoom to fit on close, so the floating-tool-pill surface settles back to its
        // resting (table) posture rather than holding a stale `.loupeZoomed` value (the loupe is unmounted now,
        // so its `.onChange(of: zoom)` can no longer drive the mirror down). The strip rack no longer reads
        // this (it gates purely on `inspecting == nil`), so this is now only the pill-surface reset. The depth
        // breadcrumb is derived purely from `currentPillSurface`, so it follows this reset for free.
        loupeZoom = 1
        syncStripEmbeddedVideo()
        syncStripLiveAperture()
    }

    /// AH34a — run the strip's "Who is this?" identify for the menu-selected face + member, then surface the SAME
    /// honest note the loupe does when the correction did not fully land. The session's `identifyDetectedFace`
    /// teaches + un-blurs (fail-closed) and returns the outcome; here we map ONLY the `.notConfirmed` refusal to
    /// the user note (the proximity guard refused, so the face also stayed blurred — spec §14). The taught /
    /// unblurred (including G10's `.unblurredOnlyTooSmall` — unreachable from this menu, which withholds the
    /// names for a sub-floor face, but the service refuses independently) / storage-failed outcomes need no
    /// extra note on the strip: the plate re-renders with the revealed face via the session publish, and a
    /// storage failure already set `session.lastError` (the shared error banner). Closes the menu either way.
    /// Identical refusal copy to the loupe so the two surfaces read as one.
    private func identifyStripFace(_ target: StripFaceMenuTarget, asPersonID personID: UUID) {
        let outcome = session.identifyDetectedFace(faceRect: target.faceRect, on: target.frameId, asPersonID: personID)
        if case .notConfirmed(let name) = outcome {
            let who = name.isEmpty ? "this person's" : "\(name)'s"
            stripCorrectionNote = (title: "Couldn't read that face",
                                   message: "Couldn't read that face — nothing was added to \(who) profile.")
        }
        stripFaceMenu = nil
    }

    // MARK: switch-on choreography (item 6) — beat 1 warm-up empty, beat 2 the reel rolls in

    /// SWITCH ON, two beats (issue #153 item 6). The room lights up EMPTY, then the film rolls in:
    ///   - BEAT 1 (`warmUpDuration`): the backlit glass + the always-on FIXTURES (washing line, placeholder,
    ///     the fixture layer, the power switch) warm into place — `roomLit = true`. NO film visible: the reel
    ///     is parked one screen-width off the right edge (`rollInOffsetX` with `filmIn == false`).
    ///   - BEAT 2: the negatives ROLL IN from off-screen right as ONE rigid film and settle — `filmIn = true`
    ///     on a momentum spring. The per-frame layout is already correct INSIDE the reel (the strip's own
    ///     geometry); the roll is a single container offset, so the whole reel arrives rigid, not staggered.
    /// The `.id(lightTableOpenCount)` remint hands us a fresh view with both flags false on every open, so
    /// this replays cleanly each time — we rely on that, not on resetting stale state. With Reduce Motion the
    /// two beats collapse into ONE quick cross-fade (room + film together), the model flow identical.
    private func playActivation() {
        // Belt-and-suspenders for the reopen-blank regression (the fresh `.id` in ViewfinderView is the
        // primary fix): if this surface ever IS reused with stale state, clearing `switchingOff` keeps the
        // warm-up un-gated. Done before the guard so it runs on every entry to activation.
        switchingOff = false
        guard !roomLit else { return }   // already lit: don't replay the warm-up

        if reduceMotion {
            // RM: no staged beats — light the room and bring the film in together, one quick cross-fade.
            withAnimation(.easeInOut(duration: reduceMotionCrossfade)) {
                roomLit = true
                filmIn = true
            }
            return
        }

        // BEAT 1 — warm the empty room up (backlight + fixtures), eased like the mockup's cubic-bezier.
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: warmUpDuration)) {
            roomLit = true
        }
        // BEAT 2 — once the room is warm, THROW the reel in from off-screen right as one rigid film (issue #153
        // item 18). Scheduled STRICTLY after beat 1 (the fresh-view remint means a late tick can't land on a
        // stale surface), so the empty glowing room is its own readable moment and the strip is absent — parked
        // a full screen-plus-plate off the right edge by `rollInOffsetX` alone (the offset is the whole absence;
        // the only `filmIn`-gated opacity is the film's own shadow, which has nothing to cast in beat 1) — until
        // this fires. The throw is the dramatic spring (snappier arrival, stronger overshoot-settle).
        DispatchQueue.main.asyncAfter(deadline: .now() + warmUpDuration) {
            guard !switchingOff else { return }   // a fast switch-off mid-warm-up: don't throw the film in
            withAnimation(.spring(response: throwInResponse, dampingFraction: throwInDamping)) {
                filmIn = true
            }
        }
    }

    /// Finalize ONE armed shred, surfacing a failure instead of swallowing it. Every discard path on this
    /// surface goes through here (loupe cut, strip cut, the pending-shred fence) so the fail-loud copy lives in
    /// one place. `session.confirmShred` is all-or-nothing: on a throw the original SURVIVED and the photo is
    /// already back on the strip, so the banner's job is simply to explain the reappearance — it is a
    /// fail-CLOSED outcome (the original stays sealed in the pocket, under the Light Table), never a leak.
    /// The bulk path reports its own aggregate message rather than calling this once per id.
    private func commitShredFailLoud(_ id: UUID) {
        do {
            try session.confirmShred(id)
        } catch {
            session.lastError = "Couldn't erase that photo, so it's back on the table. Nothing was lost — try discarding it again."
            print("[LightTable] shred failed for \(id): \(error)")
        }
    }

    /// Commit a deferred (undo-window) shred now — called before a new shred, switch-off, develop, or the
    /// app backgrounding — so the crypto-shred actually persists instead of being lost when the 4s window
    /// never fires (a quick app-kill, or a second shred overwriting the single undo slot).
    private func commitPendingShred() {
        // Finalize a pending BULK shred too (the pill's SHRED TABLE) on the same fence as the per-photo one —
        // open-inspect / switch-off / a fresh shred all flush in-flight shreds before proceeding.
        commitPendingBulkShred()
        undoTask?.cancel()
        guard let id = pendingUndo else { return }
        pendingUndo = nil
        undoRingTrim = 0     // the disc is gone with the pending shred; reset the ring so the next arming starts full
        commitShredFailLoud(id)
    }

    /// THE SHRED TABLE TOOL (pill finalizer). Table-wide version of the per-photo swipe-up cut: bulk crypto-shred
    /// the UNDECIDED negatives ONLY. THE DRYING LINE IS SACRED — this enumerates `session.negativeFrames`
    /// (undecided-only BY CONSTRUCTION; `keptFrames` is the disjoint stamped set), and there is NO `keptFrames`
    /// access anywhere in this tool, so a kept print CANNOT be shredded through it (structurally impossible, not
    /// a runtime check). Each id is armed via the unchanged `requestShred` (leaves the strip, not yet destroyed)
    /// and the SAME 4s undo window the per-photo cut uses backs the whole batch.
    private func shredTable() {
        // Finalize any single pending shred first so the two undo paths never overlap on one id.
        commitPendingShred()
        let ids = session.negativeFrames.map(\.id)   // undecided-only by construction — the drying line is untouched
        guard !ids.isEmpty else { return }
        for id in ids { session.requestShred(id) }
        // A91 / A56 — a RE-DEVELOPING clip in the batch frees the worker NOW, same rule as the per-photo cut
        // (`finishCut`). `.rendering` clips never appear here — `negativeFrames` is undecided-only — so the
        // developing-treatment test reaches exactly the re-developing set. An undo leaves the ask parked; the
        // journaled ones re-enqueue on the next launch, and the cut's shred deletes the journal with the sidecar.
        for id in ids {
            if let armed = session.frames.first(where: { $0.id == id }),
               showsDevelopingTreatment(for: armed) {
                session.stopRenderForCut(id: id)
            }
        }
        // The same sharp "film tear" cue the per-photo laser cut fires on commit (Haptics.cutTear) — this bulk
        // arm is itself a shred commit (behind the two-tap confirm gate) and had gone silent (regression: K20).
        Haptics.cutTear()
        pendingBulkShred = ids
        bulkUndoTask?.cancel()
        bulkUndoTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(undoWindowSeconds))
            guard !Task.isCancelled else { return }
            commitPendingBulkShred()
        }
    }

    /// The bulk window elapsed (or a fence flushed it): make every armed shred permanent. Each id is committed
    /// independently — one failure does NOT abandon the rest of the batch — but a failure is NOT tolerated
    /// silently. `session.confirmShred` is all-or-nothing per id: the ids that threw kept their originals and
    /// are already back on the strip, so we count them and raise ONE aggregate banner rather than a banner per
    /// id (a 40-photo SHRED TABLE must never fire 40 messages). Fail-CLOSED, not a leak — the survivors stay
    /// sealed in the pocket under the Light Table.
    ///
    /// Do NOT lean on "the next reload reconciles": `loadFromPocketAsync()` runs on the Light Table OPEN path
    /// only, so an unreported failure would sit there for the WHOLE session — the photo silently back on the
    /// strip until the table is closed and reopened. Telling the user now is the reconciliation.
    private func commitPendingBulkShred() {
        bulkUndoTask?.cancel()
        guard !pendingBulkShred.isEmpty else { return }
        let ids = pendingBulkShred
        pendingBulkShred = []
        var failed = 0
        for id in ids {
            do {
                try session.confirmShred(id)
            } catch {
                failed += 1
                print("[LightTable] bulk shred failed for \(id): \(error)")
            }
        }
        if failed > 0 {
            session.lastError = failed == 1
                ? "Couldn't erase one of those photos, so it's back on the table. Nothing was lost — try discarding it again."
                : "Couldn't erase \(failed) of those photos, so they're back on the table. Nothing was lost — try discarding them again."
        }
    }

    /// Undo a bulk shred within the window: every armed negative returns to the strip (`cancelShred`), nothing
    /// was destroyed. The drying line was never touched, so there is nothing to restore there.
    private func cancelPendingBulkShred() {
        bulkUndoTask?.cancel()
        let ids = pendingBulkShred
        pendingBulkShred = []
        for id in ids { session.cancelShred(id) }
    }

    // NO-BULK-PUBLISH (enforced, #20): the card's "Keep all" and "Develop" buttons are gone for good — the
    // per-photo downward FLICK (`session.saveToMyPhotos` via PublishBandRack) is the deliberate per-print
    // develop gate, and there is intentionally NO bulk-publish successor (publishing is the irreversible leak
    // boundary, so it is never a one-tap whole-table act). The previously-dead `keepTable()` / `developTable()`
    // shells and the now-orphaned `developing` flag have been DELETED so no future caller can resurrect a
    // bulk publish path by wiring them back up.

    // MARK: - floating tool pill (the 4 Light Table tools + the surface wiring)

    /// The current pill surface, derived purely from the host's live state (not inspecting -> the strip; at/under
    /// fit in the loupe -> `.loupeAtFit`; above fit -> `.loupeZoomed`). The pill is `.id`-reminted on this, so
    /// each surface restores its own persisted rest.
    private var currentPillSurface: PillSurface {
        PillSurface.lightTable(inspecting: inspecting != nil, zoom: loupeZoom, fitZoom: 1)
    }

    /// THE PHOTO THE PER-PHOTO EDIT TOOLS ACT ON — the one the surface is actually DRAWING. Resolved through
    /// `LightTableSession.editTargetFrame`, the single seam the loupe's own `frame` reads too, so the host and
    /// the loupe cannot disagree about what is on screen. In the loupe that means the frame the user has PAGED
    /// to (loupe-slide advances `session.currentIndex` and tells the host nothing, so a host that resolved this
    /// for itself froze on the frame inspect OPENED on and mutated the wrong photo); on the strip it means the
    /// centred PAGEABLE tile, including a still-rendering video / Live tile (which the old `negativeFrames`-only
    /// indexing replaced with an unrelated still — the state `focusNewestNegative()` leaves after a video or
    /// Live capture, and the reason the stills-only gate read `.available` there). nil on an empty table; every
    /// gate below fails closed on nil.
    private var styleTargetFrame: LightTableFrame? {
        session.editTargetFrame(inspectingID: inspecting?.id)
    }

    /// The id behind `styleTargetFrame`. DERIVED FROM THE FRAME, never resolved on its own — the frame is the
    /// thing on screen, and an id computed by a second, separate rule is exactly how the two drifted apart.
    private var styleTargetFrameID: UUID? { styleTargetFrame?.id }

    /// STILLS-ONLY EDITS (person removal, founder decision 2026-07-26; manual blur, 2026-07-27) for the tool's
    /// current target photo. The single place the Light Table host asks; the toolbar's Remove branch and Face
    /// blur toggle, the filmstrip brush mount and the loupe's removal overlay all read it, so the rule cannot
    /// drift between surfaces — or between the two tools. See `StillOnlyEditAvailability` for the leaks this
    /// closes (an edit on a Live Photo rewrites the still while develop ships the untreated render movie beside
    /// it; for manual blur the missed person has no track on that movie at all, so they are fully visible).
    private var stillOnlyEditVerdict: StillOnlyEditAvailability.Verdict {
        StillOnlyEditAvailability.verdict(for: styleTargetFrame)
    }

    /// A-T91 — may "Render again" be OFFERED for the toolbar's current target? Hidden-gate truth from the
    /// session (`canRenderAgain`: a developed clip / Live Photo whose sealed original AND sealed timeline
    /// are still in the pocket); false vends no tile at all. Hoisted per this file's type-checker-ceiling
    /// rule — the pill input references it as a bare identifier.
    private var renderAgainAvailableForTarget: Bool {
        styleTargetFrameID.map { session.canRenderAgain($0) } ?? false
    }

    /// A-T91 — is a render of the current target already owed? Busy-gate truth from the session
    /// (`isRenderAgainBusy`: photographer pause, published in-flight id, or the worker's own lock-guarded
    /// queue); true disables the vended tile. No target reads busy, which fails the action closed.
    private var renderAgainBusyForTarget: Bool {
        styleTargetFrameID.map { session.isRenderAgainBusy($0) } ?? true
    }

    /// A91 (repair 4b) — the "Render again" tap, with its outcome no longer discarded. Belt-and-braces behind
    /// the pill's own gates, exactly as Blur / Focus / Remove do it: the seam into the session refuses too
    /// (`renderAgain` re-checks both gates plus the worker binding), so a surface that ever forgets to consult
    /// them still cannot double-enqueue or act on a still. A false AFTER both pill gates passed means the ask
    /// did NOT enqueue — a race with the busy gate, or the seam's own refusal — and silence there is exactly
    /// the dead button Carl read on build 2410. Floats the cascade's refusal idiom (the session notice
    /// banner) instead. Hoisted per this file's type-checker-ceiling rule.
    private func performRenderAgain() {
        guard let id = styleTargetFrameID else { return }
        if !session.renderAgain(id: id) {
            session.lastError = "Couldn't start developing this clip again. Nothing was changed."
        }
    }

    /// THE DRILL-OUT HANDLE state for the bar (part 3). Built from the current surface: the depth lights the
    /// breadcrumb, the single-press steps back one rung via the pure `PillOutRoute` routing, and the long-press
    /// goes straight to the camera from any depth. This is the single consistent back control at the loupe rungs.
    ///
    /// Returns nil at the STRIP (F16): the old power out handle was removed outright — the left/right surface tabs
    /// are now the way in and out of the Light Table, so the strip mounts no nav cluster at all. `PillOutRoute`
    /// is the single source of truth for which surfaces carry an out handle, so we gate on it here.
    private func outHandleState(for surface: PillSurface) -> FloatingToolPill.OutHandle? {
        guard PillOutRoute.showsOutHandle(for: surface) else { return nil }
        return FloatingToolPill.OutHandle(
            depth: PillNavDepth.from(surface: surface),
            onSingle: { drillOut(from: surface) },
            onToCamera: { drillOutToCamera() })
    }

    /// SINGLE-press drill-out (K33 — one route now): the out handle is the whole-loupe DISMISS at any zoom —
    /// `.loupeToStrip` closes the loupe back to the strip (`closeInspect()`, the loupe's own close path). The
    /// old `.loupeZoomToFit` rung is retired: double-tap TOGGLES fit <-> zoom (K32) and pinch handles finer
    /// zoom, so the bar carries no zoom-out control any more. `.none` (viewfinder and, since F16, the strip)
    /// never reaches here — those surfaces mount no out handle. Leaving the table entirely is the surface tabs'
    /// job; the deliberate publish lives ONLY in the per-print downward flick (`PublishBandRack` →
    /// `flickPublish` / `session.saveToMyPhotos`). The loupe route is pure navigation and never develops.
    private func drillOut(from surface: PillSurface) {
        switch PillOutRoute.single(for: surface) {
        case .none:
            break
        case .loupeToStrip:
            closeInspect()
        }
    }

    /// LONG-press drill-out (part 3): go straight to the camera from ANY depth. Close the loupe first if it is
    /// open (so we never leave a stale inspect overlay behind), then DISMISS WITHOUT DEVELOPING
    /// (`dismissWithoutDevelop()` — the warm-down + power-off, NO `session.develop`). The long-press is pure
    /// navigation, exactly like the single-press out handle: leaving the table never writes to Photos. The
    /// deliberate publish lives ONLY in the per-print downward flick (`PublishBandRack` → `flickPublish` /
    /// `session.saveToMyPhotos`) now. The drill-in/out ladder collapses
    /// in one gesture; the pocket persists (kept + undecided frames stay on disk for next time).
    private func drillOutToCamera() {
        if inspecting != nil { closeInspect() }
        dismissWithoutDevelop()
    }

    /// Whether a take-back is available right now — a pending shred / bulk shred within its 4s window,
    /// OR Applied edits on the centred photo's undo stack (ADR-0035). Drives BOTH the bar's temporary
    /// undo chip AND the card's gated Undo action.
    private var undoAvailable: Bool {
        pendingUndo != nil || !pendingBulkShred.isEmpty || centredEditUndoDepth > 0
    }

    /// Photo-level edit-stack depth for the centred / inspected photo (ADR-0035 badge).
    private var centredEditUndoDepth: Int {
        guard let id = styleTargetFrameID else { return 0 }
        return session.editUndoDepth(for: id)
    }

    /// Take back whatever is currently undoable — photo-level edit Undo first (ADR-0035), then shred
    /// take-back. Edit undo is permanent while pre-burn; shred undo remains the short 4s window.
    private func performUndo() {
        // Photo-level edit stack (ADR-0035) — one Applied op per press. Distinct from shred-undo.
        if let id = styleTargetFrameID, session.editUndoDepth(for: id) > 0 {
            _ = session.undoEdit(on: id)
            return
        }
        if let id = pendingUndo {
            undoTask?.cancel()
            session.cancelShred(id)
            pendingUndo = nil
            undoRingTrim = 0
            return
        }
        if !pendingBulkShred.isEmpty {
            cancelPendingBulkShred()
        }
    }

    /// The Light Table tools — wired to EXISTING behaviours, presented in the TOOL CARD the pill opens. The
    /// card SPLITS them by kind: the three `.toggle`s (Mic, Manual obscure, Face Markers) fill the card's
    /// TOGGLES section, and the remaining `.action`s (Shred all, Undo, Import) its ACTIONS section. Every LT
    /// surface vends all of them; the viewfinder vends only its mic toggle (handled in `ViewfinderView`). The
    /// toggles read LIVE session truth via their `isOn` closures (shared across strip + loupe AND the status HUD),
    /// never a cached bool.
    ///
    /// NO BULK KEEP-ALL / DEVELOP (#20). There is intentionally no whole-table Keep all or Develop action: keeping
    /// is the per-photo swipe-down, and PUBLISHING (the irreversible leak boundary) is the deliberate per-print
    /// downward FLICK (`PublishBandRack` -> `session.saveToMyPhotos`), one considered print at a time — never a
    /// one-tap bulk publish. The old `keepTable()`/`developTable()` shells were DELETED, not just unwired.
    ///
    /// THE ACTIONS, by stakes:
    ///   - SHRED ALL — the destructive bulk cut (`shredTable()`), two-tap-gated. It discards the undecided
    ///     negatives only (the kept drying line is sacred and untouched); on-device data-loss, NOT a leak, so its
    ///     copy is about LOSING shots, not leaking them.
    ///   - UNDO — the SAFE, reversible take-back of a pending shred (one tap). A take-back RESTORES; it can never
    ///     reach a developed print (a publish is one-way), so it carries no leak risk.
    ///   - IMPORT — pull externally-taken photos onto the table (Mode B). It only ADDS undecided negatives to
    ///     review; it never publishes, so it is not a leak.
    private func lightTableTools(for surface: PillSurface) -> [PillTool] {
        switch surface {
        case .table, .loupeAtFit, .loupeZoomed:
            return [
                // MUTE — the SAME mic toggle the viewfinder has, surfaced here too (item 5). It is now CARD-ONLY
                // (`showsBarChip: false`, this wave): the bar's leading slot hosts the drill-OUT handle + depth
                // breadcrumb, so the mic chip would crowd it — but the card still shows the control. Flipping it
                // runs through the host's onChange (settings.micEnabled), which applies the audio session.
                // TODO: on the camera "mute" = don't claim the mic so other audio keeps playing; on review it
                // will mean mute the CLIP being played back — split capture-mute from playback-mute once video
                // playback exists. For now it is one shared mute control everywhere.
                PillTool.toggle(spec: .mic,
                                showsBarChip: false,
                                isOn: { micEnabled },
                                activate: { onMicToggle() }),
                // MANUAL OBSCURE — shared on/off toggle; while ON, touches place a manual mask (the mode gate).
                // STILLS ONLY (founder decision 2026-07-27): like the `.remove` vendor below, this legacy
                // tool-card entry is currently UNREFERENCED (the pill chrome tree in `lightTablePillChrome`
                // replaced it), but if it is ever re-wired it must not become a second, ungated way into manual
                // blur — so it consults the same predicate the live surfaces do. `PillTool.toggle` has no
                // `isEnabled` seam, hence the guard inside `activate`.
                PillTool.toggle(spec: .manualObscure,
                                isOn: { session.manualObscureMode },
                                activate: {
                                    guard StillOnlyEditAvailability.allows(styleTargetFrame) else { return }
                                    session.manualObscureMode.toggle()
                                }),
                // MARKERS — shared toggle showing the obscuring FOOTPRINT only (fail-closed; never reveals faces).
                // The glyph + name + state line all come from the single-source `ToggleSpec.markers` (the dashed
                // footprint), so the card and the HUD finally agree (item 8 — the old card "viewfinder" glyph is gone).
                PillTool.toggle(spec: .markers,
                                isOn: { session.showMarkers },
                                activate: { session.showMarkers.toggle() }),
                // STYLES (Obscure Styles v2) — opens the style rack grown from the pill. Icon-only on
                // the bar, blue when the rack is open (accentWhenOn: a panel-open state, not data).
                // Restyles the CURRENT photo's strangers live; develop stays the unchanged lock.
                PillTool.toggle(spec: .styles,
                                isOn: { stylesRackOpen },
                                activate: { stylesRackOpen.toggle() }),
                // DEPTH-OF-FIELD (Obscure Styles spec section 4.1) — a per-photo OPTION, never a
                // default, never cascaded: recognised people tack sharp, the rest melts to bokeh,
                // stranger heads keep the anonymity floor (PROTOCOL.md section 7.10). Acts on the
                // CURRENT photo (the same target the style rack edits); blue while that photo's
                // option is ON. A photo the segmenter cannot resolve REFUSES the toggle — the
                // session surfaces the honest banner and nothing changes (fail-closed).
                // DEPTH OF FIELD is now a MODE button (redesign 2026-07-08 — item 3): turning it on applies DoF
                // (auto) AND raises a contextual sub-menu under the pill holding the touch-up brush menu button
                // (see `activeCascade`). It is MUTUALLY EXCLUSIVE with Remove (item 2) — entering it tears Remove
                // down — enforced in `session.toggleDepthOfFieldMode`. The flat `refineFocus` chip is RETIRED: the
                // brush is no longer reachable as an always-visible flat pill button; it lives only in the sub-menu.
                // VIDEO ONLY (founder decision 2026-07-28): like the `.manualObscure` and `.remove` vendors either
                // side of it, this legacy tool-card entry is currently UNREFERENCED, but if it is ever re-wired it
                // must not become a second, ungated way into Focus — so it consults the same predicate the live
                // surfaces do. Asked as `.focus`, so a Live Photo still passes.
                PillTool.toggle(spec: .depthOfField,
                                isOn: { styleTargetFrameID.map { session.isDepthOfField($0) } ?? false },
                                activate: {
                                    guard StillOnlyEditAvailability.allows(styleTargetFrame, for: .focus) else { return }
                                    guard let id = styleTargetFrameID else { return }
                                    _ = session.toggleDepthOfFieldMode(for: id)
                                }),
                // REMOVE is a MODE button (redesign 2026-07-08 — item 3): turning it on opens the SAME-style
                // contextual sub-menu holding the touch-up brush menu button (for removal brushing). MUTUALLY
                // EXCLUSIVE with Depth of field (item 2) — entering it tears DoF down for the inspected photo —
                // enforced in `session.toggleRemoveMode`. Blue while the mode is on (accentWhenOn). The brush does
                // NOT auto-arm; the user taps the sub-menu's brush button to arm it.
                // STILLS ONLY (founder decision 2026-07-26): this legacy tool-card vendor is currently
                // UNREFERENCED (the pill chrome tree in `lightTablePillChrome` replaced it), but if it is ever
                // re-wired it must not become a second, ungated way into removal — so it consults the same
                // predicate the live surfaces do. `PillTool.toggle` has no `isEnabled` seam, hence the guard
                // inside `activate`.
                PillTool.toggle(spec: .remove,
                                isOn: { session.removeMode },
                                activate: {
                                    guard StillOnlyEditAvailability.allows(styleTargetFrame) else { return }
                                    session.toggleRemoveMode(currentPhotoID: styleTargetFrameID)
                                }),
                // KEEP ALL + DEVELOP were REMOVED (#20). There is intentionally NO bulk-publish successor: the
                // per-photo downward FLICK is the deliberate review gate — each print is developed one at a time,
                // by hand, so crossing the leak boundary is always a single, considered act. (Develop-to-Photos
                // still exists as that per-print flick — `PublishBandRack` -> `session.saveToMyPhotos(_:using:)`,
                // a SEPARATE path from the old bulk `developTable()`; only the card's bulk buttons are gone.)
                // Shred all / Undo / Import remain below — none of them publish.
                // SHRED ALL (item N, renamed from "Delete all") — table-wide cut of the UNDECIDED negatives only
                // (the drying line is sacred). On-device data-loss, NOT a leak, so its copy is about losing shots.
                // Keeps the two-tap arm-confirm gate (destructive). The laser-shred icon is item N. INERT with no
                // negatives.
                PillTool(id: "shred", glyph: "trash", label: "Shred all", kind: .action,
                         cardIcon: .shredAll,
                         isEnabled: { !session.negativeFrames.isEmpty },
                         confirmCuePrefix: "Tap again to shred all ",
                         confirmCueCount: { session.negativeFrames.count },
                         activate: { shredTable() }),
                // UNDO (part 4 — the gated card mirror of the bar's temporary undo chip). Takes back the pending
                // shred (single OR bulk) within the 4s window — the SAME undo state that used to back the
                // standalone top-right disc, now surfaced as a labelled card action alongside Keep all / Shred all.
                // It is the SAFE, reversible action of this set (a take-back RESTORES — nothing is destroyed and
                // nothing leaks), so it mirrors Keep all's gating: `requiresConfirm: false` (one tap, soft haptic).
                // INERT (dimmed, can't fire) when there is nothing to undo.
                PillTool(id: "undo", glyph: "arrow.uturn.backward", label: "Undo", kind: .action,
                         requiresConfirm: false,
                         isEnabled: { undoAvailable },
                         activate: { performUndo() }),
                // IMPORT (Mode B) — pull a batch of externally-taken photos (a DSLR shoot, an AirDrop / WeTransfer
                // delivery) ONTO this table to be recognised + obscured against the active Click. NON-DESTRUCTIVE
                // and never a leak — it only ADDS encrypted, already-obscured frames to the on-device pocket
                // (develop to Photos stays the separate, gated action) — so it fires on a SINGLE tap
                // (`requiresConfirm: false`), exactly like Keep all, NOT the arm-confirm gate Develop uses. The tap
                // opens the "Import from" source choice (Photos / Files); the chosen picker then runs the import.
                // Always enabled — import is how you put photos on an empty table in the first place.
                PillTool(id: "import", glyph: "tray.and.arrow.down", label: "Import", kind: .action,
                         requiresConfirm: false,
                         isEnabled: { true },
                         activate: { showingImportSource = true }),
            ]
        case .viewfinder, .stream:
            // Neither is a Light Table surface — the Light Table never serves the camera or Stream pill.
            return []
        }
    }

    /// The device-true safe FRAME the pill snaps inside, in the table's coordinate space. Built from the
    /// host-captured `deviceScreenSize` (falling back to `geo.size` for previews) and the effective safe-area
    /// insets. All surfaces use the full safe frame — the merged toolbar floats edge to edge (AH3; see the body).
    /// The DEVICE-TRUE layout size the pill's overlay frame + named coordinate space are sized to (Fix 2). One
    /// basis with `pillSafeFrame`. Uses the SAME tolerance-aware resolver the loupe uses
    /// (`LoupeFrame.loupeScreenSize`): the host-captured `deviceScreenSize` wins ONLY when it positively differs
    /// from the nested `geo.size` (the ~181pt device divergence — the phantom-inflated container), and the nested
    /// reader wins for non-host callers (previews / repro harnesses, where `deviceScreenSize == .zero`) and on the
    /// sim (where the two agree). On device the nested `geo.size` is the phantom width, so positioning the pill
    /// against it would diverge from the device-true safe frame — sizing the pill's container to THIS keeps the
    /// whole chain on one basis. DEVICE-VERIFY PENDING (same as `pillSafeFrame`): invisible on the sim, where the
    /// two sizes coincide.
    private func pillLayoutSize(geo: GeometryProxy) -> CGSize {
        LoupeFrame.loupeScreenSize(hostSize: deviceScreenSize, nestedSize: geo.size)
    }

    /// How much TALLER the pill's device-true layout frame is than the visible container it's anchored in
    /// (`pillLayoutSize.height − geo.height`). The pill frame is sized to the device-true screen
    /// (`pillLayoutSize`, which prefers `deviceScreenSize` over the nested-reader lie), but it is anchored at the
    /// host's topLeading inside the table's actual (smaller) visible area — so its BOTTOM hangs this many points
    /// below the visible bottom, dragging the bottom-anchored tool card's second row off-screen (AH15) and
    /// stopping the bar reaching the visible bottom (AH3). Shifting the pill overlay UP by this lands the frame
    /// bottom on the visible bottom. Reproduced + verified on the sim with `-FakeOverhang`. 0 when they agree (the
    /// natural sim), positive on device — the earlier `deviceSafeArea.top − geo.top` form wrongly computed 0,
    /// which is why build 470 didn't fix it.
    private func pillVerticalOverhang(geo: GeometryProxy) -> CGFloat {
        max(0, pillLayoutSize(geo: geo).height - geo.size.height)
    }

    private func pillSafeFrame(geo: GeometryProxy) -> CGRect {
        // AH3 — the merged toolbar floats across the FULL Light Table, edge to edge: no safe-area inset and no
        // power/undo or drying-line band insets. The only boundary is the screen, so the user can drop the bar
        // anywhere (over the power switch, the line, the chrome). The default spawn spot still clears the dynamic
        // island (PillRest.defaultRest). Sized to the device-true layout — the same basis the coordinate space
        // and restingCentre use.
        CGRect(origin: .zero, size: pillLayoutSize(geo: geo))
    }

    /// CLEAR EVERY IN-FLIGHT GESTURE / ANIMATION (the cancellation path the release-only handlers never cover).
    /// The keep/cut/take-back/page handlers all complete on `.onEnded`, but iOS CANCELS an in-flight
    /// `DragGesture` (an incoming call, Control Center, the app switcher) WITHOUT reliably delivering
    /// `.onEnded`, and entering the loupe via a competing `MagnificationGesture` can pre-empt the strip pan's
    /// `.onEnded` too. With no `.onEnded`, the live state strands a VISIBLE corruption: a half-open take-back
    /// gap (`takeBackOpen` keeps `takeBackOpenShift` applying because `liveTakeBack != nil`) with a rise overlay
    /// frozen mid-air, or a stuck shred re-rendering with the "Cut" hint still up (`dragActive` true) — and a
    /// later page/keep/cut does NOT clear it (only a fresh take-back overwrites `liveTakeBack`), so the open
    /// COMPOUNDS with normal paging into a wrecked layout. No model / biometric / obscuring state is ever wrong
    /// here (unkeep/keep/requestShred are all release-gated, and `commitPendingShred()` owns the undo flow) —
    /// this is purely the stuck VISUAL. Reset is harmless when nothing is in flight (every value is already at
    /// rest), so both interruption sites call it unconditionally. Bumping `gestureResetTick` is vestigial —
    /// nothing reads it since the DryingLine was retired.
    private func resetInFlightGestures() {
        // Live take-back (the wave-new surface, items 4/27): the open, the rise overlay, the snapshot/flight, the
        // splice slot (item 1), the hand-carry x (item 27).
        liveTakeBack = nil
        takeBackFlight = nil
        takeBackSpliceSlot = nil
        takeBackOpen = 0
        takeBackRise = 0
        takeBackCarryX = 0
        // Live cut: the in-flight shred + its snapshot + the release-leg heal boost + the empty-band cutoff arm
        // + the one-shot tear haptic.
        shred = nil
        tearSnapshot = nil
        tearHealBoost = 0
        cutReleasing = false
        tearHapticFired = false
        // The strip drag itself + the verdict hint's "finger is down" flag.
        drag = .zero
        dragAxis = .none
        dragActive = false
        // The laser-cut buzz (issue #153 item 29): a cancelled drag (background / inspect entry) gets no
        // `onEnded`, so stop the buzz here too — it must never sustain past the gesture.
        stopCutBuzz()
        // Vestigial gestureResetTick bump — nothing reads it since the DryingLine was retired.
        gestureResetTick &+= 1
    }

    // MARK: leaving the table — DISMISS (pure navigation, NO develop)
    //
    // THE LEAK BOUNDARY (Carl 2026-06-18, refined #20). Develop-to-Photos (`session.develop` === the store's
    // commit === the irreversible publish to Apple Photos) used to fire automatically when you LEFT the table at
    // the power switch. That conflated lightweight navigation (the back-chevron pops one level) with the
    // heaviest, irreversible action in the product. Leaving the table is now PURE NAVIGATION:
    //   - `dismissWithoutDevelop()` — the warm-down + power-off ONLY. Used by EVERY navigation/out path (the
    //     table-level drill-out, the long-press-out-to-camera). It NEVER calls `session.develop`. The encrypted
    //     pocket persists across the leave: kept (stamped) prints AND undecided negatives stay on disk for next
    //     time. Leaving the table is free of the leak.
    // The ONLY way to cross the leak boundary is the per-print downward FLICK (`session.saveToMyPhotos` via
    // PublishBandRack) — one considered print at a time. There is deliberately NO bulk develop path (the old
    // `developTable()` whole-table publish was deleted, not just unwired, so it can't be resurrected).

    /// DISMISS WITHOUT DEVELOPING — the warm-DOWN choreography (the strict reverse of the throw-in), then power
    /// off. This is PURE NAVIGATION: it writes NOTHING to Photos. Used by all out/navigation paths (`drillOut`
    /// from the table, `drillOutToCamera`). The pocket persists (keep already stamps to disk; nothing leaks).
    ///
    /// The choreography is the warm-up played in reverse (issue #153 items 19 / 21), MINUS develop:
    ///   - BEAT 1 — the FILM LEAVES. Any hung prints PLUCK off the line left-to-right (`switchingOff` drives the
    ///     DryingLine's staggered lift+fade) AND the reel is PULLED OFF to the right (`filmIn = false` →
    ///     `rollInOffsetX` slides the whole rigid strip off the right edge). This is the leave choreography — the
    ///     prints lifting off is the visual of the table closing, NOT of a develop landing (none happens here).
    ///   - BEAT 2 — only ONCE THE FILM IS GONE (after `peelOutSettle`) does the table slowly DE-GLOW over the
    ///     warm-up's own breath: the backlit glass dims, the frosted translucency clears, the viewfinder fades
    ///     through (`roomLit = false` over `deGlowDuration == warmUpDuration`).
    /// The DISMISS waits for the whole choreography (the peel + the de-glow) so the room has fully cooled before
    /// the surface tears down, then calls `onPowerOff()`. With Reduce Motion the beats collapse into one quick
    /// cross-fade. There is no error path here: nothing can fail (no develop), so the room never has to restore —
    /// the only outcome is a clean power-off.
    private func dismissWithoutDevelop() {
        guard !switchingOff else { return }
        commitPendingShred()         // persist a deferred shred before leaving the table (unchanged)

        // BEAT 1 — the film leaves: any hung prints pluck off the line AND the reel is pulled off to the right.
        if reduceMotion {
            // RM: no staged beats — pluck, peel, and de-glow together in one quick cross-fade.
            withAnimation(.easeInOut(duration: reduceMotionCrossfade)) {
                switchingOff = true
                filmIn = false
                roomLit = false
            }
        } else {
            // The pull-off carries the throw-in's beat IN REVERSE (issue #153 item 21): the SAME spring family
            // as the throw-in, played out to the right edge. The prints pluck off the line on the same beat
            // (DryingLine animates internally off `switchingOff`).
            withAnimation(.spring(response: peelOutResponse, dampingFraction: peelOutDamping)) {
                switchingOff = true      // the prints pluck off the line (DryingLine animates internally)
                filmIn = false           // the reel peels off to the right — the reverse of the throw-in
            }
            // BEAT 2 — once the film has peeled clear of the table, SLOWLY de-glow the room over the warm-up's
            // own breath. Scheduled strictly AFTER the peel SETTLES so the dissolve never overlaps the strip
            // still on the table; `deGlowDuration == warmUpDuration` makes it the warm-up reversed.
            DispatchQueue.main.asyncAfter(deadline: .now() + peelOutSettle) {
                guard self.switchingOff else { return }
                withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: self.deGlowDuration)) {
                    self.roomLit = false
                }
            }
        }

        // Hold for the visual choreography to finish (the peel SETTLING, then the slow de-glow), then power off.
        // No develop, no error path — leaving is pure navigation now.
        Task { @MainActor in
            let choreography = reduceMotion ? reduceMotionCrossfade : (peelOutSettle + deGlowDuration)
            try? await Task.sleep(for: .seconds(choreography + 0.02))
            onPowerOff()
        }
    }

    // MARK: 2-axis gesture (vertical: up = cut/shred, down = keep-toggle; horizontal: page)

    /// A84 — WHO OWNS THE STRIP PAN, hoisted out of the `.highPriorityGesture` call site. This body is at the
    /// SwiftUI type-checker's ceiling, so the mask is resolved by a bare identifier here rather than by a
    /// compound ternary inline. The law itself (and why in-flight Live playback is NOT one of its inputs) is
    /// `StripPanAvailability.mask`.
    private var stripPanGestureMask: GestureMask {
        StripPanAvailability.mask(overlayBlocksUnderlyingHits: overlayBlocksUnderlyingHits,
                                  editToolArmed: session.editToolArmed)
    }

    /// Axis-locked so the drag follows ONE straight line — never a diagonal. Once movement passes a small
    /// threshold the dominant direction wins and the off-axis component is zeroed for the rest of the drag,
    /// cleanly separating vertical (keep/shred) from horizontal (page).
    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                // A84 — CANCEL ON SWIPE (Carl 2026-08-12). A pan stops an in-flight Live play-once rather than
                // being blocked by it, which is what the AN-T6 freeze did. Idempotent and self-guarding: the
                // controller no-ops unless a play-once is actually pending, so it never touches a loupe hold.
                stripLiveAperture.cancelPlayThroughOnce()
                dragActive = true            // the hand is on the table — the verdict hint may show
                let t = value.translation
                // Lock the axis the first time the finger has moved enough to disambiguate.
                if dragAxis == .none, abs(t.width) > 6 || abs(t.height) > 6 {
                    dragAxis = abs(t.width) > abs(t.height) ? .horizontal : .vertical
                    // A56 — ON A STILL-RENDERING TILE THE VERTICAL AXIS IS NOW DIRECTIONAL, not blocked outright.
                    // UP (cut/shred) is allowed: Carl's call is that a clip is thrown away by swiping it up
                    // through the layers whatever state it is in, and that path is the only one that really
                    // crypto-shreds. DOWN (publish) stays blocked and must — there is no finished render to
                    // publish, so a downward flick could only send a half-made clip to a Click.
                    //
                    // The sign is read at the moment of the lock, where it is unambiguous. A drag that locks UP
                    // and then reverses is already vertical; the release branch decides, and `dy > commitTravel`
                    // publishing is separately guarded below.
                    if dragAxis == .vertical, isCurrentRendering, t.height > 0 { dragAxis = .none }
                }
                switch dragAxis {
                case .horizontal: drag = CGSize(width: t.width, height: 0)
                case .vertical:   drag = CGSize(width: 0, height: t.height)
                case .none:       drag = .zero
                }
                // HAND-DRIVEN LASER CUT (item 4): an UP drag FEEDS the plate up through the laser curtain, so
                // the picture is sliced into lifting strips above the beam WHILE swiping (not only on release).
                // No-op under Reduce Motion (the RM path is a release-time cross-fade) and for down/horizontal.
                if dragAxis == .vertical, !reduceMotion { updateHandTear(dy: drag.height) }
                // LASER-CUT BUZZ (issue #153 item 29) — driven from the FEED GEOGRAPHY, UNGATED by Reduce Motion
                // (haptics are an independent accessibility channel; the buzz plays regardless of the visual cut
                // path). Vertical drags only; `updateCutBuzz` itself reads `feedFraction` so it stays silent
                // below the beam and on down/short drags. On the OFF-axis (horizontal / none) the buzz can never
                // have started, so nothing to stop here.
                if dragAxis == .vertical { updateCutBuzz(dy: drag.height) }
            }
            .onEnded { value in
                // A84 — no play-once early-return here any more. `onChanged` has already cancelled any
                // in-flight play-once, so the release commits its page / verdict exactly as a normal pan does.
                dragActive = false           // the hand has let go — the hint vanishes immediately
                // LASER-CUT BUZZ STOPS THE INSTANT THE HAND LEAVES (issue #153 item 29 — "the moment I leave it…
                // stopped", never trailing). Stop here for EVERY release, before any commit branch: letting go is
                // letting the paper go, whether the cut commits, springs back, pages, or keeps.
                stopCutBuzz()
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
                    // completes feeding the plate through from its hand-driven fraction). Each path resets
                    // `drag`/`dragAxis`.
                    //
                    // CUT IS GEOGRAPHIC (item 4): release with the plate's top edge PAST the beam — ANY of it
                    // fed through (`feedFraction > 0`) — is a cut; the release leg feeds the rest up. Released
                    // before contact (or pulled back below the beam) springs back. KEEP (down) keeps its
                    // unchanged `commitTravel` threshold.
                    if dy < 0, feedFraction(dragY: dy) > 0 { completeHandTear() }
                    // A56 — publish stays fail-closed on a rendering clip even if a vertical lock was won going
                    // UP and then reversed past the threshold. The axis guard cannot catch that case, and a
                    // half-made clip must never reach a Click.
                    else if dy > commitTravel, !isCurrentRendering { publishCurrentFromStrip() }
                    else { springBackVertical() }                    // short → spring the plate back to rest
                case .none:
                    drag = .zero; dragAxis = .none
                }
            }
    }

    /// HAND-DRIVEN LASER CUT — the live half (item 4, build-361: "the room has a laser trimmer"). Called every
    /// up-drag tick. The plate is FED UP through the laser curtain; the cut progresses BY GEOGRAPHY, with NO
    /// progress-mapping constant — `shred.progress` IS the fed-through fraction (`feedFraction`). Stages:
    ///   1. Pre-warm: on the first up tick (well before the plate top reaches the beam) rasterise the
    ///      whole-plate snapshot + column crops ONCE, so first beam contact has no render hitch.
    ///   2. First beam contact (the plate top crosses up past `beamYLocal`, i.e. `feedFraction > 0`): MOUNT the
    ///      shred (the plate hides via its shred gate; the composition then draws the intact part BELOW the
    ///      beam + the lifting strips ABOVE it) and fire `Haptics.cutTear()` ONCE. Drive `shred.progress`
    ///      DIRECTLY off the fed-through fraction — the strips separate/lift exactly in step with how much of
    ///      the picture has passed through the beam; the final fly-off waits for release.
    ///   3. Pull back below the beam: the cut REVERSES with the finger — `feedFraction` falls back to 0, the
    ///      strips rejoin below the beam (magic-reversible), and the shred STAYS MOUNTED at 0 (pixel-identical
    ///      to the intact plate) until the gesture ends. NEVER unmount mid-gesture: the unmount used to
    ///      cross-fade half-faded strips with the reappearing plate, and two half-transparent copies of the
    ///      same image over the bright backdrop dip to ~25% — the ghost flash Carl filmed on build 360. The
    ///      swap happens at gesture end only (spring-back), at fraction 0, where it is invisible.
    /// Reversible until release; the contact haptic re-arms below the beam so a re-cross clicks again.
    private func updateHandTear(dy: CGFloat) {
        guard let f = current else { return }
        let up = -dy                                  // positive while dragging up
        // Pre-warm the snapshot before the plate reaches the beam so the mount is hitch-free. Once per drag.
        if up > 20, tearSnapshot?.id != f.id {
            let render = wholePlateRender(of: f)
            tearSnapshot = TearSnapshot(id: f.id, render: render,
                                        strips: ShredStrips.shreds(of: render, plateWidth: plateSize.width, rects: shredRects))
            // Warm the haptic engine while the plate is still travelling toward the beam, so first beam contact
            // has no spin-up latency (issue #153 item 29). Fail-silent where unsupported.
            cutHaptics.prepare()
        }
        guard let snap = tearSnapshot, snap.id == f.id else { return }
        // The fed-through fraction — the SAME geographic expression drives the cut apart as the plate feeds up
        // and rejoins it as the plate is pulled back below the beam. 1:1 with the finger, no animation, both ways.
        let fed = feedFraction(dragY: dy)
        if fed > 0, shred == nil {
            // First beam contact for THIS cut. Persist any prior deferred shred now (single undo slot — the old
            // `startShred` did this before mounting; the hand-driven flow keeps the discipline at mount time).
            commitPendingShred()
            shred = ShredState(id: f.id, render: snap.render, strips: snap.strips, progress: fed)
            if !tearHapticFired { Haptics.cutTear(); tearHapticFired = true }
        } else if shred != nil {
            shred?.progress = fed
            if fed <= 0 { tearHapticFired = false }   // back below the beam — re-arm for a re-cross
        }
    }

    /// Drive the continuous laser-cut buzz from this feed tick (issue #153 item 29). Reads the feed GEOGRAPHY
    /// (`feedFraction(dragY:)`, available regardless of Reduce Motion) and the up-feed velocity (pt/s, positive
    /// when feeding up) from the `dy` delta since `lastFeedSample`, asks the pure `CutHaptics.action` for the
    /// per-tick action, and dispatches it into the engine seam — tracking `cutHapticPlaying` so the next tick's
    /// decision is correct. The pure math owns the policy (contact-start, sustain, velocity bite, silent knit);
    /// this is the thin imperative shell that samples velocity and forwards the verdict. UNGATED by Reduce
    /// Motion: the buzz is an independent tactile channel and warms its own engine here (the RM-gated
    /// `updateHandTear` may not have pre-warmed it).
    private func updateCutBuzz(dy: CGFloat) {
        let feed = feedFraction(dragY: dy)
        let now = ProcessInfo.processInfo.systemUptime
        // Up-feed velocity: `dy` is negative when up, so feeding up means `dy` is DECREASING; the up-velocity is
        // the negated rate of change. The first tick (no prior sample) reads zero velocity — a just-contacted,
        // not-yet-moving feed — so the buzz starts at the base intensity and rises as the feed picks up speed.
        var velocity: CGFloat = 0
        if let last = lastFeedSample {
            let dt = now - last.time
            if dt > 0 { velocity = -(dy - last.dy) / CGFloat(dt) }
        }
        lastFeedSample = (dy: dy, time: now)

        // Warm the engine the moment the plate touches the beam under Reduce Motion too (the RM path skips
        // `updateHandTear`'s pre-warm). Cheap and idempotent; fail-silent where unsupported.
        if feed > 0, !cutHapticPlaying { cutHaptics.prepare() }

        let action = CutHaptics.action(feedFraction: feed, velocity: velocity, playing: cutHapticPlaying)
        switch action {
        case .start:  cutHapticPlaying = true
        case .stop:   cutHapticPlaying = false
        case .update, .none: break
        }
        cutHaptics.apply(action)
    }

    /// Stop the laser-cut buzz INSTANTLY and clear the velocity sampler (issue #153 item 29 — "the moment I
    /// leave it… stopped", never trailing). Called on finger release (commit or short let-go), spring-back, and
    /// gesture cancellation. Idempotent: a no-op when nothing is playing.
    private func stopCutBuzz() {
        if cutHapticPlaying { cutHaptics.stop(); cutHapticPlaying = false }
        lastFeedSample = nil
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
        let n = session.pageableFrames.count   // X62 — horizontal paging can reach the newest rendering tile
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

    /// §13 — the strip's downward-flick PUBLISH. Dispatches the centred photo to every armed band at once
    /// (Click bands publish through the relay; the My Photos band routes through the leak-boundary save).
    /// ARMED → the strip SLOT IS HELD OPEN and the teleport drain takes over the visual: the real plate is
    /// hidden (opacity 0) and the overlay draws the draining CLONE in place at the same slot rect, dissolving
    /// bottom-up over a transparent background. There is NO spring-back (an up-bounce against the downward drain
    /// reads as two opposite motions on the one photo — the "clone" look — so the armed path clears the gesture
    /// state instantly instead). A no-armed flick FAILS LOUD inside the model (it sets "Pick a stream to publish
    /// to", fires one rejection haptic, and pulses the tied bands); ONLY THEN do we bounce the plate back up so
    /// the spring-back reads as a rejection. The relay dispatch is fire-and-forget (instant landing).
    ///
    /// BUILD 907 — STRIP HEAL IS THE PROVEN ANIMATION-FREE SWAP, AT FLICK TIME. Build 906 held the flicked frame
    /// IN `negativeFrames` (slot open) and removed it only at drain-end via a BARE `requestShred` outside any
    /// transaction. On a REAL DEVICE that bare removal left `currentIndex` one slot off and stranded the clone.
    ///
    /// BUILD 908 — THE SYNTHESIS (in-place drain + heal-after, WITHOUT the collapse). Three proven halves:
    ///   1. HOLD THE SLOT NATURALLY. We do NOT remove the frame at flick and keep NO held-slot state machine — the
    ///      frame is simply STILL PRESENT in `negativeFrames`, so the cover-flow layout is unchanged and stays
    ///      centred for the whole drain. (This is what avoids 906's collapse: no removal-at-flick, no bare reflow.)
    ///   2. DRAIN IN PLACE AT THE LIVE RECT. We pass `photoRect: nil` so the drain reads the held cell's LIVE rect
    ///      (`geometry.stripPhotoRect`, emitted every layout pass by the still-current frame) — the dissolve plays
    ///      IN the slot where the photo sits, not over a frozen rect parked below. The cell's own photo is hidden
    ///      (`teleportingThisFrame` opacity 0) so there's no double.
    ///   3. HEAL ONLY AT DRAIN-END, VIA THE PROVEN SWAP. When the drain finishes the model fires `onTeleportEnd`
    ///      → `healStripAfterDrain`, which removes the frame with the EXACT centering-safe mechanism `finishCut`
    ///      uses (`requestShred` inside a `disablesAnimations` Transaction + zero `pageOffset`). The delta from
    ///      906: 906 removed at drain-end via a BARE `requestShred` (collapsed the strip); 908 uses the proven swap.
    /// The irreversible crypto-shred stays gated on the delivery outcome (`consumePublishedFrame`): success →
    /// `confirmShred`; failure → `cancelShred` (the frame returns). A no-armed flick bounces back (rejection).
    ///
    /// DEVICE-ONLY-TRUTH: the flick threshold, the spring-back feel, and the fail-loud bounce are first-pass —
    /// Carl tunes them on real glass. (The simulator cannot drive a real flick: a synthetic swipe emits no
    /// intermediate moves, the documented SwiftUI-drag gotcha — so this gesture is verifiable on device only.)
    private func publishCurrentFromStrip() {
        guard let f = current, let model = publishHost.model else { springBackVertical(); return }
        // INV-1: dispatch to the CURRENT sticky armed set; never re-derive arming at flick time (that bug
        // wiped the manual arm). The centred frame is already tracked via paging (onAppear / currentIndex).
        // ARMED (returns true) → the model starts the teleport (photoRect nil → the drain reads the LIVE cell rect
        // so it dissolves IN PLACE) + the relay/seal Tasks. UNARMED (false) → fail-loud; the photo stays put.
        let armed = model.flickPublish(f, photoRect: nil)
        if armed {
            consumingFrameIDs.insert(f.id)
            // ARMED → HOLD THE SLOT. The frame stays in `negativeFrames` (cover-flow unchanged + centred); the
            // drain dissolves in place at the held cell's live rect, the cell's photo hidden under it. NO removal
            // here (that is `healStripAfterDrain` at drain-end, via the proven swap). NO spring-back: clear the
            // gesture state instantly (no animation, no shred knit).
            drag = .zero
            dragAxis = .none
            shred = nil
            tearSnapshot = nil
            tearHapticFired = false
        } else {
            // UNARMED → fail-loud already fired inside the model; bounce the plate back UP so the spring-back
            // reads as a rejection ("drag down, springs up = nothing to publish to").
            springBackVertical()
        }
    }

    /// Build 908: the in-place DRAIN finished for a flicked frame (teleport p == 1). The slot was held + centred
    /// for the whole drain; NOW we HEAL the strip — via the PROVEN `disablesAnimations` swap (the same one
    /// `finishCut` uses: no reservoir fly-in, no stale-index jump), plus zero `pageOffset`. THIS is the centering-
    /// safe delta from build 906's bare drain-end `requestShred`. If a delivery outcome already resolved (a fast
    /// upload that beat the drain), apply it after the heal in the same step; otherwise `consumePublishedFrame`
    /// will confirm/cancel when delivery lands. The original is NOT destroyed by the heal (just hidden from
    /// `negativeFrames`) — the crypto-shred stays gated on confirmed delivery.
    private func healStripAfterDrain(_ frameID: UUID) {
        guard consumingFrameIDs.contains(frameID) else { return }
        drainedFrameIDs.insert(frameID)
        // THE PROVEN SWAP — geometry-neutral removal (centering-safe). The held frame leaves `negativeFrames`; the
        // strip re-centres cleanly inside the disabled-animation transaction (no fly-in). `pageOffset` is zeroed
        // defensively so no stranded horizontal translation can shift the reel off-centre.
        var swap = Transaction()
        swap.disablesAnimations = true
        withTransaction(swap) {
            pageOffset = 0
            session.requestShred(frameID)   // leaves the strip NOW; original NOT yet shredded
        }
        // If delivery already resolved during the drain, apply the terminal action now (success → crypto-shred;
        // failure → restore). Otherwise it lands via `consumePublishedFrame` once delivery confirms.
        if let success = pendingPublishOutcome.removeValue(forKey: frameID) {
            applyPublishOutcome(frameID, success: success)
        }
    }

    /// AN15 / UI2S-2 (2026-07-23): RE-ARM the publish handshake for a frame that is being RETRIED after a
    /// failure. The original flick inserted the id into `consumingFrameIDs` and the failure's
    /// `applyPublishOutcome` evicted it — so without this re-arm the retry's success outcome is dropped by the
    /// `consumePublishedFrame` guard and the sealed original is never shredded (the frame never leaves the LT).
    ///
    /// Re-stages the SAME visual drain state the flick path used: re-insert into `consumingFrameIDs`, mark the
    /// frame drained (the photo already left the strip on the original flick — it stays hidden), and re-stage
    /// `requestShred` (idempotent if still staged). The retry's success then flows
    /// `onPublishOutcome → consumePublishedFrame` (guard now passes) → `applyPublishOutcome` → `confirmShred`.
    private func rearmPublishHandshake(_ frameID: UUID) {
        consumingFrameIDs.insert(frameID)
        drainedFrameIDs.insert(frameID)
        session.requestShred(frameID)
    }

    /// Build 901/902/908: the per-frame publish OUTCOME landed (ALL armed destinations resolved). Build 908 ties
    /// the terminal action to the DRAIN: if the drain has already finished (strip healed via the proven swap),
    /// apply it now; if the drain is still running, STASH the outcome and let `healStripAfterDrain` apply it at
    /// drain-end — so a fast upload can never disturb the held slot mid-drain. On SUCCESS the original is
    /// CRYPTO-SHRED + the frame dropped permanently (`confirmShred`). On FAILURE the frame is RESTORED to the
    /// strip (`cancelShred` — the original was never destroyed). HARD INVARIANT: the irreversible shred happens
    /// ONLY after confirmed delivery to every armed destination.
    private func consumePublishedFrame(_ frameID: UUID, success: Bool) {
        guard consumingFrameIDs.contains(frameID) else { return }
        if drainedFrameIDs.contains(frameID) {
            applyPublishOutcome(frameID, success: success)   // drain already done → act now
        } else {
            pendingPublishOutcome[frameID] = success          // drain still running → apply at drain-end
        }
    }

    /// Build 908: apply the terminal publish action once BOTH the drain finished (strip healed) and delivery
    /// resolved. Success → crypto-shred the original + drop the frame permanently. Failure → bring the frame back
    /// into the strip (the original was never destroyed). Clears all per-frame tracking.
    private func applyPublishOutcome(_ frameID: UUID, success: Bool) {
        consumingFrameIDs.remove(frameID)
        drainedFrameIDs.remove(frameID)
        pendingPublishOutcome.removeValue(forKey: frameID)
        if success {
            // Delivered → now safe to crypto-shred the original (ADR-0008: published originals are unrecoverable
            // once delivery confirms). The shred MUST fail loud, NOT be swallowed: a publish that "succeeds"
            // delivery but leaves the sealed original on disk (disk full, protection class change, file gone)
            // must not read as a clean success — the user believes the photo left, so a shred error is surfaced
            // here rather than dropped with `try?`. We do NOT crash: delivery is done and cannot be taken back.
            //
            // The frame's fate on a shred throw is `confirmShred`'s all-or-nothing rule, not a decision made
            // here: the original SURVIVED, so the photo STAYS on the table (back on the strip) where the user can
            // retry the erase. That is the honest outcome — an original still sealed in the pocket belongs on the
            // surface that governs it. It is also what has always actually happened; the comment here used to
            // claim the frame was not restored, which was never true (the old `confirmShred` released the
            // pending-shred arm before the store write, so a throw put the photo back silently, with no banner).
            // "A published item must leave the LT" (Carl) governs the SUCCESS path, which is unchanged.
            do {
                try session.confirmShred(frameID)
            } catch {
                session.lastError = "Published — but the original on this phone couldn't be erased, so the photo is still on the table. It's safe here; try discarding it again."
                print("[LightTable] publish shred failed for \(frameID): \(error)")
            }
        } else {
            session.cancelShred(frameID)          // failed → the photo RETURNS to the strip; original intact
        }
    }

    /// Reduce Motion is a quick cross-fade with no physics; either way the model move is identical.
    private func keepAndHang() {
        guard let f = current else { return }
        let id = f.id
        let duration: Double = reduceMotion ? reduceMotionCrossfade : keepFlyDuration
        let ease: Animation = reduceMotion ? .easeInOut(duration: duration)
                                           : .timingCurve(0.22, 0.61, 0.36, 1, duration: duration)
        // Mark THIS frame as the one in flight to the line (issue #153 item 1) BEFORE the move transaction, so
        // its strip plate is a live `.flight` source on the very tick `session.keep` removes it from the window
        // — that paired source-on-exit is exactly what makes matched geometry interpolate the plate down to its
        // thumbnail. Every other plate stays a parked (unpaired-by-construction) source, so none can snap in.
        lineFlightID = id
        // A keep that throws means the stamp didn't persist; the next load reconciles it, so a view-layer
        // try? is acceptable here as elsewhere on this surface. Resetting the drag in the SAME transaction is
        // what makes the fly start from the released position and the remaining frames slide from their healed
        // positions, all in one continuous settle — instead of snapping home first.
        //
        // KEPT AS ONE ANIMATED TRANSACTION (issue #153 item 1, the flying-plate fix trace). A keep DOES shrink
        // `negativeFrames` like a cut, so it CAN pull a reservoir frame into the window — but UNLIKE `finishCut`
        // the keep's destruction IS a matched-geometry fly: the kept plate's `.flight` source (its view leaving
        // the strip here) must interpolate down to its drying-line thumbnail, and that fly is driven by the
        // DESTINATION (the line thumbnail) appearing in THIS animated transaction. Splitting the model move into
        // a `disablesAnimations` transaction (as `finishCut` safely does, because the cut has no fly) would make
        // the thumbnail appear un-animated and KILL the approved keep fly — the very thing the trace must not
        // break. So `session.keep` stays inside `withAnimation` and the keep fly is byte-unchanged; the cut's
        // animation-free swap is the one place the flying-plate fix lands (where it is provably fly-free).
        withAnimation(ease) {
            try? session.keep(id)
            drag = .zero
            dragAxis = .none
        }
        // Soft impact when the print lands on the line, timed to the end of the fly. Clear the flight marker at
        // the same moment so no plate carries a live source past the fly (a stale live source is precisely what
        // re-introduces the unpaired-source risk on the next commit).
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            if lineFlightID == id { lineFlightID = nil }
            Haptics.keepLanded()
        }
    }

    /// TAKE-BACK BEGAN (issue #153 items 1/4 — Carl: "it must continuously work, not just when I release it";
    /// and "it should be sensitive to where I am… right now it resets the filmstrip to some predetermined point
    /// which is weird"). The FIRST upward tick of a drag off the drying line. We set the gesture up so the rest
    /// of the drag can OPEN the strip with the hand — SPLICING WHERE YOU ARE, never repositioning the reel:
    ///   - NO FAR-JUMP PRE-ROLL. The reel stays exactly where it is; the returning print splices adjacent to
    ///     the CURRENT centre. The splice slot defaults to the current centre (insert before it — the print
    ///     becomes the new centre) and `takeBackProgress` re-steers it left/right by the finger's drift.
    ///   - SET UP THE LIVE FLIGHT — snapshot the print's render (the same pixels the real plate will show) into
    ///     `liveTakeBack`, and zero `takeBackOpen`/`takeBackRise`. Nothing moves yet; `takeBackProgress` drives
    ///     it from here. Under Reduce Motion we do NOTHING (no live state) — the RM fallback is the release-only
    ///     model move in `takeBack`.
    /// An up-drag on a hung print NEVER shreds (this is the drying line's own gesture, not the strip's vertical
    /// verdict).
    private func takeBackBegan(_ id: UUID) {
        guard !reduceMotion else { return }          // RM: no live phase — the release does the whole move
        guard let kept = session.keptFrames.first(where: { $0.id == id }) else { return }
        // The rise overlay shows this kept print full-res (wave-lazy-render). Kept (drying-line) frames are
        // out-of-window, so normally dehydrated — decrypt the render on demand, falling back to the thumbnail if
        // that fails (never the raw original). The print rises and then becomes a strip plate, where it re-reads
        // its `displayRender`, so a thumbnail here is at worst a brief lower-res moment, never a privacy leak.
        let printRender = kept.render ?? (try? session.render(of: id)) ?? kept.thumbnail
        liveTakeBack = LiveTakeBack(id: id, render: printRender)
        // The carry starts dead-centre (a straight-up lift); `takeBackProgress` carries it left/right with the
        // finger (issue #153 item 27). The reel does not move — splice-where-you-are.
        takeBackCarryX = 0
        takeBackSpliceSlot = TakeBackCarry.spliceSlot(currentIndex: session.currentIndex, carryX: 0,
                                                      deadband: carryDeadband)
        takeBackOpen = 0
        takeBackRise = 0
    }

    /// TAKE-BACK PROGRESS (issue #153 items 1/4/27) — the live, hand-driven half. Called every tick with the
    /// lift fraction 0…1 toward the commit threshold AND the finger's horizontal drift (the carry position).
    /// THE FULL HAND-CARRY (item 27): the print is CARRIED in x with the finger (`takeBackCarryX = driftX`), so
    /// the rise overlay tracks the hand horizontally; the carry position steers which way the strip parts
    /// (`takeBackOpenShift` reads `takeBackCarryX` through the carryX-keyed `gapOpenShift`) and resolves the splice
    /// slot; and the gap parts proportionally with the lift (`takeBackOpen`). Crossing the centre line mid-carry
    /// swaps the part side SMOOTHLY — the gap blends continuously across the `carryTransition` band as `driftX`
    /// crosses, so the strip never teleports beneath the print (no snap). Set DIRECTLY (no `withAnimation`) so it
    /// all tracks the finger 1:1; dropping the finger drives the fraction back down and the gap closes with the
    /// hand (reversible — item 9 preserved). No-op if the live flight isn't set (RM, or a stale id).
    private func takeBackProgress(_ id: UUID, _ fraction: CGFloat, _ driftX: CGFloat) {
        guard liveTakeBack?.id == id else { return }
        // Carry the print with the finger; the carry position re-resolves the splice slot (the reel never moves).
        takeBackCarryX = driftX
        takeBackSpliceSlot = TakeBackCarry.spliceSlot(currentIndex: session.currentIndex, carryX: driftX,
                                                      deadband: carryDeadband)
        let f = min(max(fraction, 0), 1)
        takeBackOpen = f
        takeBackRise = f
    }

    /// TAKE IT BACK — RELEASED PAST THE THRESHOLD (issue #153 item 4). COMPLETE the hand-driven open from
    /// wherever the finger left it — no restart, no second beat:
    ///   - finish the gap open + the print's rise to full (`takeBackOpen`/`takeBackRise` → 1) over the remaining
    ///     travel, while
    ///   - in the SAME transaction running the model move: `unkeep` re-inserts the frame at the centre slot and
    ///     `restX` takes over the open the live `takeBackOpenShift` was carrying — and because at full open the
    ///     two are pixel-identical (the tail sits one step out either way), clearing `liveTakeBack`/`takeBackOpen`
    ///     as `restX` picks it up is a seamless swap. `takeBackFlight` is set so the freshly-inserted real plate
    ///     stays invisible behind the rising overlay until the landing.
    ///   - at the landing, the pixel-aligned swap reveals the real plate and a soft haptic lands it.
    /// Reduce Motion (no live phase ran): the instant model move — `unkeepSplice` at the current centre + a
    /// re-centre, no overlay.
    private func takeBack(_ id: UUID) {
        // The splice slot the hand parted (live phase), or the current centre (RM / belt-and-braces). This is
        // the insertion slot in the PRE-insert `negativeFrames`; its neighbours give the spliced order.
        let slot = takeBackSpliceSlot ?? session.currentIndex
        let spliceOrder = spliceOrder(forSlot: slot)
        if reduceMotion {
            withAnimation(.easeInOut(duration: reduceMotionCrossfade)) {
                if let landed = try? session.unkeepSplice(id, order: spliceOrder) {
                    session.currentIndex = landed     // the spliced print becomes the centre
                }
            }
            // No overlay under RM — the gate stays clear, the real plate shows at once.
            liveTakeBack = nil
            takeBackFlight = nil
            takeBackSpliceSlot = nil
            takeBackOpen = 0
            takeBackRise = 0
            takeBackCarryX = 0
            return
        }
        // The hand-driven open is in flight. Hold the print render so the overlay keeps its pixels across the
        // hand-off, and hide the real plate the model move is about to insert.
        let render: CGImage?
        if let live = liveTakeBack?.render {
            render = live
        } else if let kept = session.keptFrames.first(where: { $0.id == id }) {
            // Kept frames are out-of-window (dehydrated): decrypt the render on demand, falling back to the
            // thumbnail (never the raw original).
            render = kept.render ?? (try? session.render(of: id)) ?? kept.thumbnail
        } else {
            render = nil
        }
        // Unexpected-nil insurance (a race where the print already left the line): if there is no render to
        // fly, the model move can't run — but we must NOT strand the live open. Close it down before bailing,
        // or the strip keeps `takeBackOpenShift` applying (a half-open gap) the same way the cancellation path
        // would have. Cheap belt-and-braces; never hits in the normal focused-print take-back.
        guard let render else {
            liveTakeBack = nil
            takeBackFlight = nil
            takeBackSpliceSlot = nil
            takeBackOpen = 0
            takeBackRise = 0
            takeBackCarryX = 0
            return
        }
        takeBackFlight = TakeBackFlight(id: id, render: render)
        // Complete the open + rise from the hand's fraction to 1, AND run the model move, in ONE transaction.
        // `unkeepSplice` re-inserts the frame at the SPLICE slot and returns the slot it landed in, which
        // becomes the new centre; `restX` then carries the (now full) open that `takeBackOpenShift` was
        // carrying. Clearing the live flight in the same transaction hands the open from `takeBackOpenShift` to
        // `restX` with no jump (both place the tail one step out at full open).
        let remaining = Double(1 - takeBackOpen)
        let dur = max(takeBackInsertDuration * remaining, 0.12)   // finish proportional to what's left, with a floor
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: dur)) {
            if let landed = try? session.unkeepSplice(id, order: spliceOrder) {
                session.currentIndex = landed
            }
            liveTakeBack = nil       // hand the open over to restX (pixel-identical at full open)
            takeBackSpliceSlot = nil // the model now holds the splice position; the live slot is done
            takeBackOpen = 0         // restX now carries it; this drops the live shift in the same beat
            takeBackRise = 1         // the overlay completes its rise to dead-centre / full size
            takeBackCarryX = 0       // the carried print slides home to the new centre (carry hands to restX 0)
        }
        // Landing: pixel-aligned swap to the real plate + soft haptic, scheduled to the completion.
        DispatchQueue.main.asyncAfter(deadline: .now() + dur) {
            guard takeBackFlight?.id == id else { return }   // a fresh take-back would have replaced it
            takeBackFlight = nil     // reveal the real plate (pixel-aligned with the landed overlay)
            takeBackRise = 0         // reset for the next take-back
            Haptics.keepLanded()     // soft impact as the print settles into the strip
        }
    }

    /// The spliced `displayOrder` for a returning print inserted at `slot` in the PRE-insert `negativeFrames`
    /// (issue #153 item 1). Reads the two negatives whose strip-order keys straddle the slot and takes the
    /// midpoint (or steps off the present side at an end), so the print lands between them and the curated
    /// order persists.
    private func spliceOrder(forSlot slot: Int) -> Double {
        let (lower, upper) = session.spliceNeighbourOrders(at: slot)
        return PocketOrder.spliceOrder(between: lower, and: upper,
                                       fallback: lower ?? upper ?? Date().timeIntervalSince1970)
    }

    /// TAKE-BACK CANCELLED (issue #153 item 4) — released SHORT of the threshold. Close the opened gap back down
    /// and lower the rising print back toward the line, then drop the live flight. Nothing was committed (the
    /// model never changed; the print is still on the line), so this is a pure reverse of the live open. Under
    /// Reduce Motion there was no live phase, so this is a no-op (the live state is already clear).
    private func takeBackCancelled(_ id: UUID) {
        guard liveTakeBack?.id == id else { return }
        let dur = reduceMotionCrossfade
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: 0.26)) {
            takeBackOpen = 0
            takeBackRise = 0
            takeBackCarryX = 0       // the carried print drifts back to dead-centre as the gap closes (item 27)
        }
        takeBackSpliceSlot = nil
        // Drop the live flight once the close settles, so the overlay unmounts at the line (rise 0), where it is
        // the line-thumb's footprint and the unmount is invisible. Guard on the id so a fresh take-back wins.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26 + dur) {
            if liveTakeBack?.id == id { liveTakeBack = nil }
        }
    }

    /// CUT — COMPLETE the hand-driven laser cut on release (items 1/4). The hand already fed the negative UP
    /// through the laser curtain and sliced the picture part-way (`updateHandTear` mounted the shred at the
    /// fed-through fraction, tracking the finger). On release with the plate top past the beam we FEED THE
    /// REST through — complete the fraction to 1 over `tearReleaseDuration` (SLOWER than the old self-playing
    /// shred — Carl: too fast) so the strips flying off the screen top read — WHILE the item-1 heal boost
    /// closes the strip beneath (`driveTearCompletion`), THEN run the existing undo-window flow byte-for-byte:
    /// the deferred `requestShred` → 4s → `confirmShred`, the `pendingUndo`/`undoTask` wiring, `cancelShred`
    /// on undo. The plate stays hidden behind the in-flight strips the whole time (the shred gate in `plate`).
    ///
    /// Continuity: we DON'T zero `drag`/`dragAxis` up front — the plate (and thus the strips sitting on it)
    /// hold their hand-driven feed while the cut finishes. Only AFTER it completes do we run the model move:
    /// `requestShred` removes the torn frame from `negativeFrames` so its VIEW leaves; because the strip was
    /// already closed by the heal boost, `finishCut`'s re-index is a pixel-equal no-op (the successor is its
    /// own identity, already dead-centre, and inherits nothing).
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
            let strips = tearSnapshot?.strips ?? ShredStrips.shreds(of: render, plateWidth: plateSize.width, rects: shredRects)
            Haptics.cutTear()
            shred = ShredState(id: id, render: render, strips: strips, progress: 0)
            cutReleasing = true          // release leg (RM): arm the empty-band cutoff (issue #153 item 2)
            startTearHealClose()         // close the strip alongside the cross-fade (item 1; RM snaps the boost)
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
            let strips = tearSnapshot?.strips ?? ShredStrips.shreds(of: render, plateWidth: plateSize.width, rects: shredRects)
            if !tearHapticFired { Haptics.cutTear(); tearHapticFired = true }
            shred = ShredState(id: id, render: render, strips: strips, progress: 0)
            DispatchQueue.main.async { driveTearCompletion(id: id) }
            return
        }
        driveTearCompletion(id: id)
    }

    /// The release leg of the cut: feed the rest of the plate up through the beam — animate the mounted cut
    /// from its hand-driven fed-through fraction -> 1 over the (slower) `tearReleaseDuration` — AND close the
    /// strip beneath it at the same time (the item-1 heal boost), then tear down. Factored out so the flick
    /// fallback can defer it one runloop tick after a fresh mount (see `completeHandTear`).
    private func driveTearCompletion(id: UUID) {
        // The release leg has begun: arm the empty-band cutoff so the pictureless rebate sliver clears once the
        // aperture feeds past the beam (issue #153 item 2). Only the release leg sets this; the live drag never
        // does, so the below-beam render stays byte-identical while the hand is feeding the plate up.
        cutReleasing = true
        // Close the strip DURING the destruction (issue #153 item 1): the heal boost drives the successor to
        // dead-centre over the SHORTER `tearHealCloseDur`, so by the time the strips have flown off the top the
        // gap is already gone and `finishCut`'s re-index has nothing left to move.
        startTearHealClose()
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: tearReleaseDuration)) {
            shred?.progress = 1
        }
        // Teardown scheduled relative to the completion animation's START, so it can't fire a tick early.
        DispatchQueue.main.asyncAfter(deadline: .now() + tearReleaseDuration) {
            finishCut(id: id, slideClose: true)
        }
    }

    /// Start the release-leg HEAL close (issue #153 item 1): animate `tearHealBoost` 0 -> 1 so `effectiveHeal`
    /// drives the successor's tail to dead-centre WHILE the laser feeds the plate through. Reduce Motion snaps
    /// it (no physics path during the cross-fade). `finishCut` resets it to 0 in the same transaction that
    /// re-indexes the model, so the full-heal end state is pixel-identical to the post-removal `restX`.
    private func startTearHealClose() {
        if reduceMotion { tearHealBoost = 1; return }
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: tearHealCloseDur)) {
            tearHealBoost = 1
        }
    }

    /// Shared CUT teardown — runs once the tear has flown off the top (hand-driven release OR Reduce Motion
    /// cross-fade). Drops the shred overlay, then removes the torn frame from the strip (`requestShred`) and
    /// resets the drag/heal. By tear end the strip is ALREADY closed (`tearHealBoost == 1`), so this teardown
    /// has no motion left to play — it is a pixel-equal STATE swap, run animation-free (see below). Finally
    /// arms the unchanged 4s undo window (`pendingUndo`/`undoTask` → `confirmShred`).
    private func finishCut(id: UUID, slideClose: Bool) {
        shred = nil
        tearSnapshot = nil
        tearHapticFired = false
        cutReleasing = false             // the release leg is over — disarm the empty-band cutoff
        // A56 — CUTTING A CLIP THAT IS STILL RENDERING FREES THE WORKER FIRST. Everything below is the ordinary
        // cut, which is the point: the shred, the undo window and the background safety net are inherited rather
        // than re-implemented. The one thing a rendering clip needs on top is that the work stops NOW, not when
        // the undo window closes — somebody destroying a clip wants the worker back for the next one. An undo
        // re-enqueues it, the same way `retryRender` does.
        //
        // A91 — keyed on the DEVELOPING TREATMENT (`showsDevelopingTreatment`), never `.isRendering` alone: a
        // developed clip mid-RE-development is `.undecided`, so the old keying let the worker render a clip
        // being destroyed to completion — the A56 rule broken for exactly the set `stopRenderForCut` clears
        // (its `reDevelopingIDs` removal was unreachable from production for that shape). A re-developing
        // clip's journaled ask needs no separate clear here: the cut's shred deletes the whole sidecar.
        if let cutFrame = session.frames.first(where: { $0.id == id }),
           showsDevelopingTreatment(for: cutFrame) {
            session.stopRenderForCut(id: id)
        }
        // ANIMATION-FREE MODEL SWAP (issue #153 item 1, the flying-plate fix). By now `tearHealBoost == 1`, so
        // every MOUNTED frame already sits at its final position: the successor's tail is dead-centre via
        // `healShift` (a full `-pageStep`), and removing the torn frame (`requestShred`) drops the successor's
        // array index by one so its `restX` becomes dead-centre on its own — resetting the boost to 0 in the
        // SAME transaction cancels the heal shift by exactly that step. The strip is geometry-neutral across the
        // swap. The HAZARD the old `withAnimation` introduced: `requestShred` shrinks `negativeFrames`, which
        // pulls a RESERVOIR frame (old `currentIndex+3`, outside the ±windowRadius window and so UNMOUNTED) INTO
        // the window. Mounted while the transaction is live, that fresh view's `.offset(x:)`/`.offset(y:)`
        // animate from SwiftUI's default ZStack baseline (the top-left corner) into its rest slot — a diagonal
        // fly-in (`.transition(.identity)` kills only the FADE, never entry-geometry interpolation). Running the
        // swap inside a `Transaction` with `disablesAnimations = true` makes that freshly-windowed frame mount
        // STATICALLY at its final `restX`, and the already-mounted frames (already at rest) don't move either —
        // so NOTHING flies in and nothing lurches. `slideClose` no longer maps to an animation (the close already
        // happened during the tear); it is kept in the signature for call-site clarity (RM vs hand-driven).
        _ = slideClose
        var swap = Transaction()
        swap.disablesAnimations = true
        withTransaction(swap) {
            drag = .zero
            dragAxis = .none
            tearHealBoost = 0
            session.requestShred(id)
        }
        pendingUndo = id
        // ARM THE DRAINING RING (issue #153 item 32). Snap the ring to FULL with no animation NOW, then start the
        // 1 → 0 linear drain on the NEXT runloop tick. The two writes must NOT share a transaction: setting 1 then
        // animating to 0 in the same synchronous scope collapses (SwiftUI renders the last write and animates from
        // the previously rendered value — 0 at rest — so 0 → 0, no drain). Deferring the drive lets the full ring
        // RENDER first, so the animation interpolates the visible 1 → 0. The drain is an EXPLICIT `withAnimation`
        // (not a `.animation` modifier) so Reduce Motion still empties the ring — it is progress, not decoration.
        // Its duration is `undoWindowSeconds`, the same span the auto-confirm task below waits, so the stroke
        // reaching empty and the window elapsing are the same instant (the pure mapping is
        // `RoomStaging.undoWindowRemaining`).
        var armRing = Transaction()
        armRing.disablesAnimations = true
        withTransaction(armRing) { undoRingTrim = 1 }
        DispatchQueue.main.async {
            // Only drain if THIS shred is still the pending one (a second cut, a cancel, or a commit may have
            // landed on the tick between the snap and this drive — don't animate a ring that no longer belongs to id).
            guard pendingUndo == id else { return }
            withAnimation(.linear(duration: undoWindowSeconds)) { undoRingTrim = 0 }
        }
        undoTask?.cancel()
        undoTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(undoWindowSeconds))
            guard !Task.isCancelled, pendingUndo == id else { return }
            // The window elapsed: make the crypto-shred permanent. A throw means the erase did NOT land and the
            // original survived, so `confirmShred` puts the photo back on the strip — fail-closed, not a leak.
            // That return must be EXPLAINED, not left to a later reload: `loadFromPocketAsync()` only runs when
            // the Light Table is opened, so an unreported failure would look like a photo that undeleted itself
            // for the rest of the session. `commitShredFailLoud` raises the banner.
            commitShredFailLoud(id)
            pendingUndo = nil
            undoRingTrim = 0
        }
    }

    // THE STANDALONE UNDO DISCS (`undoBar` / `bulkUndoDisc`) ARE GONE (this wave, part 4). Their take-back logic
    // lives on in `performUndo()` (single + bulk), surfaced now as the bar's temporary undo chip and the card's
    // gated Undo action. The `finishCut` draining-ring writes (`undoRingTrim`) are retained but no longer painted —
    // they cost nothing and keep the cut path unchanged; the visible take-back affordance is the bar chip.

    // MARK: Mode B — running a picked import batch

    /// Run a picked batch through the host's import handler and surface the result honestly (no silent failure):
    /// a gate `.blocked` raises an alert with the plain reason; a successful import shows the gate's "everyone
    /// obscured" note when recognition was degraded, else a short "Imported N photos" confirmation. The imported
    /// frames are appended to the open session by the importer itself, so the strip refreshes in place. Called from
    /// the picker's `onPicked` (an empty pick is a no-op — the user cancelled / chose nothing).
    private func runImport(_ batch: ModeBImportBatch) {
        importSource = nil
        guard !batch.isEmpty else { return }
        // Seed the pre-progress warm-up immediately so the user sees stage text while roster / model /
        // pipeline compile run — before the attended grid appears. `batch.count` is known up front.
        importBaseFrameCount = session.onTableFrames.count
        importProgress = ModeBImporter.ProgressTick(
            done: 0, total: batch.count, failed: 0, etaSeconds: nil,
            activeFraction: 0, phase: .warmingUp(.roster), warmUpFraction: 0)
        importCancelling = false
        Task {
            let result = await onImport(batch, { _, _ in
                // The legacy count callback is unused here — the richer `onTick` below drives the surface.
            }, { tick in
                // Fired on the main actor by the importer after each warm-up stage and each image.
                importProgress = tick
            })
            // The batch is done — drop the spinner, then surface the honest result (no silent failure).
            importProgress = nil
            importCancelling = false
            switch result {
            case .blocked(let reason):
                importBlockedReason = reason
            case .imported(let count, let banner):
                importBanner = banner ?? "Imported \(count) photo\(count == 1 ? "" : "s")."
            case .cancelled(let count, let failed):
                // A cancel is not an error — say plainly what was kept (everything sealed stays). Warm-up
                // cancel seals nothing; mid-batch cancel keeps what finished. Mention error cells if any.
                if count == 0 && failed == 0 {
                    importBanner = "Stopped before import started."
                } else {
                    var note = "Stopped — kept \(count) photo\(count == 1 ? "" : "s")."
                    if failed > 0 { note += " \(failed) couldn't be processed." }
                    importBanner = note
                }
            }
        }
    }

    // MARK: empty state (nothing left to decide)

    private var emptyState: some View {
        VStack(spacing: 16) {
            // Grey, not white: the empty state sits directly on the frosted viewfinder backdrop (a
            // transparent surface, no solid panel) — grey-on-frosted / white-on-solid.
            Image(systemName: "checkmark.seal.fill").font(.largeTitle).foregroundStyle(.secondary)
            Text("Nothing left on the table").foregroundStyle(.secondary)
            // MODE B — the on-glass IMPORT CTA. An empty table is exactly when a school wants to pull in a batch
            // of externally-taken photos, so the import affordance lives right on the empty surface (the SAME
            // action the card's Import tool runs — both set `showingImportSource`). Monochrome / single-accent:
            // a hollow grey-stroked capsule with an SF Symbol + label, no colour-coding (the app-UI rule).
            Button {
                Haptics.tap()
                showingImportSource = true
            } label: {
                Label("Import photos", systemImage: "tray.and.arrow.down")
                    .font(.subheadline.weight(.medium))
                    // Grey, not white: hollow capsule over the frosted backdrop — grey-on-frosted /
                    // white-on-solid. Stroke toned to match so the affordance reads as one grey unit.
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .overlay(Capsule().stroke(.secondary.opacity(0.9), lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("lighttable.empty.import")
        }
        // Warms in with the room (beat 1): it stands in for the film when there are no negatives to roll in.
        .opacity(roomLit ? 1 : 0)
    }

    // MARK: frame labels (the single visible chip is now a plain "index / total")
    //
    // The `3B · NN` film-code label was REMOVED (wave-lt-count): it was a non-unique decorative code. Every
    // plate now shows ONE chip, a plain `index / total`. `positionTop` (the value fed to `NegativeTrimFrame`'s
    // rendered `frameNumber` chip at every call site) carries that string; `positionBottom` (the unrendered
    // `positionLabel` slot) returns "" so nothing else draws. The chip rides where `frameNumber` always did.

    /// The SHARED on-table total — the persistent on-table frames (`session.onTableCount`) PLUS any captured-
    /// but-still-processing shots not yet in the pocket (`processingCount`). This is the EXACT number the
    /// viewfinder review badge shows (`ViewfinderModel.onTableCount`), so the table's `/ total` and the badge
    /// always agree (wave-lt-count). It decrements on shred OR develop, never on a keep.
    private func onTableTotal() -> Int { session.onTableCount + processingCount }

    /// The single visible label: `index / total`. `index` is the frame's 1-based position in CAPTURE ORDER
    /// among the photos still on the table (`onTableIndex1Based`). The index-based overload (used by the
    /// strip's prev/current/next plates, which page off the negatives strip) maps the negatives slot to its
    /// on-table position so each plate carries its OWN correct number; the frame-based wrapper resolves the
    /// index from the frame's id.
    private func positionTop(at index: Int) -> String {
        let negs = session.pageableFrames   // A53 — `index` is a paged position
        let onTableIdx: Int
        if index >= 0, index < negs.count, let i = session.onTableIndex1Based(of: negs[index].id) {
            onTableIdx = i
        } else {
            onTableIdx = index + 1   // fallback: the slot's own 1-based position
        }
        return LightTableSession.onTableLabel(index: onTableIdx, total: onTableTotal())
    }
    private func positionTop(_ f: LightTableFrame) -> String {
        let idx = session.onTableIndex1Based(of: f.id)
            ?? ((session.negativeFrames.firstIndex(where: { $0.id == f.id }) ?? session.currentIndex) + 1)
        return LightTableSession.onTableLabel(index: idx, total: onTableTotal())
    }

    // `positionBottom` feeds the unrendered `positionLabel` slot; "" so nothing extra draws (the one chip is
    // `positionTop`'s `index / total`). Kept so the existing call sites compile with no argument reshuffle.
    private func positionBottom(at index: Int) -> String { "" }
    private func positionBottom(_ f: LightTableFrame) -> String { "" }

    // MARK: AH34a / A35 — the strip "Who is this?" menu actions (a clip offers less than a photo, and says so)

    /// The menu's action set, hoisted out of the view body (which is at the type-checker's ceiling). Every
    /// conditional here reads the SAME `target.offer` — the one value derived from the frame at hit-test time —
    /// so the names, the toggle, and the message can never describe different kinds of thing. The copy itself
    /// lives on `StripFaceMenuOffer`, not here.
    ///
    /// A LEGACY clip (`.clipWithoutTracks`) therefore leaves ONLY Cancel standing, with the message carrying the
    /// reason. That is the intended shape, not an oversight: neither naming nor revealing can work without a
    /// track timeline, and a visibly broken control is worse than not offering one.
    @ViewBuilder
    private func stripFaceMenuActions(_ target: StripFaceMenuTarget) -> some View {
        // The EXISTING roster members — PHOTOS ONLY (`offersRosterNames`), and NEVER for a face under the G10
        // identification floor (ruling R4: the pipeline refused to score it, so a name here is a control that
        // cannot work — the teach service refuses independently with `.tooSmallToLearn`). Naming a person in a
        // clip is separate, unbuilt work, and the session refuses it independently; this is why the names are
        // not there to tap.
        if target.offer.offersRosterNames(belowSizeFloor: target.belowSizeFloor) {
            ForEach(session.rosterMembers(), id: \.id) { member in
                // The member the face is CURRENTLY identified as is MARKED ("(identified)"), so the menu
                // shows its current identity, not just the bare list — exactly as the loupe does (AH21).
                let isCurrent = (target.currentName == member.name)
                Button(isCurrent ? "\(member.name)  (identified)" : member.name) {
                    identifyStripFace(target, asPersonID: member.id)
                }
                .accessibilityIdentifier("strip-who-is-this-member-\(member.id.uuidString)")
            }
        }
        // Blur / Unblur — a deliberate menu action, so a stray tap never flips the blur: Unblur reveals a hidden
        // face, Blur re-hides a revealed one (mirrors the loupe). A CLIP words it narrowly on purpose, and a
        // LEGACY clip does not draw it at all — see `StripFaceMenuOffer.offersBlurToggle` / `toggleLabel`.
        //
        // THE STILLS-ONLY GATE IS THE SESSION'S, NOT THIS BUTTON'S (founder decision 2026-07-27, restated for
        // A35). This action used to run `StillOnlyEditAvailability` here and refuse every clip; a clip now has a
        // real whole-track path, so a gate here would refuse the one thing the toggle is for. What the gate still
        // catches on a STILL — a frame whose render has not finished — is caught by `allowManualBlur` inside
        // `setDetectedFaceHidden`, which raises the same founder-voice refusal into the same table banner. One
        // gate, at the model, so the two surfaces cannot word the same rule differently.
        if target.offer.offersBlurToggle {
            Button(target.offer.toggleLabel(isHidden: target.isHidden)) {
                session.setDetectedFaceHidden(!target.isHidden, faceRect: target.faceRect,
                                              faceID: target.faceID, on: target.frameId)
                stripFaceMenu = nil
            }
            .accessibilityIdentifier("strip-who-is-this-blur-toggle")
        }
        Button("Cancel", role: .cancel) { stripFaceMenu = nil }
            .accessibilityIdentifier("strip-who-is-this-cancel")
    }

    // MARK: AH34a — the strip "Who is this?" menu target (the detected face a strip tap opened the menu over)

    /// What the strip's in-place "Who is this?" menu needs to act on a detected face WITHOUT zooming into the
    /// loupe (AH34a). A single tap on a detected-face marker sets one of these (instead of `openInspect`); the
    /// `confirmationDialog` then calls the session's `identifyDetectedFace` / `setDetectedFaceHidden` against this
    /// target — whichever of them the frame's `offer` actually lets it show.
    ///
    /// A STILL face is matched by RECT — the same full-res rect the strip hit-test read. A VIDEO face is matched
    /// by `faceID` instead: a clip's blur decisions are whole-track, and the poster face id IS the track id, so
    /// the rect alone cannot address one. Both are carried; the session picks by frame kind.
    ///
    /// A35 — it also carries `offer`, the ONE value that decides what the menu may show. Computed once from the
    /// frame at hit-test time so no part of the dialog re-derives the frame's kind from a different field.
    private struct StripFaceMenuTarget: Identifiable {
        let id = UUID()
        /// The frame the tapped face lives on (the strip plate's id).
        let frameId: UUID
        /// The detected face's full-res image rect — the key the session matches a STILL face by (CGRect equality).
        let faceRect: CGRect
        /// The tapped face record's own id — on a VIDEO frame this is the TRACK id the session resolves the whole
        /// clip's blur decision against. Nil for a legacy sidecar face written before `FaceRecord.id` existed; the
        /// session's video branch then fails loud rather than guessing which track was meant.
        let faceID: UUID?
        /// What this frame's menu can honestly OFFER — photo, clip, or legacy clip with no track timeline. The
        /// single predicate behind the roster names, the toggle's presence, its wording, and the message; see
        /// `StripFaceMenuOffer`. Replaces the old `isVideo` flag, which was set from `videoTracks != nil` and so
        /// answered "does it have a timeline" while being read as "is it a video" — two different questions, and
        /// a legacy clip is exactly where they part company.
        let offer: StripFaceMenuOffer
        /// Whether the face is currently hidden (obscured), so the menu labels its toggle Unblur (hidden) vs
        /// Blur (shown), exactly as the loupe does.
        let isHidden: Bool
        /// The name the face is CURRENTLY identified as (a recognised match), or nil if it isn't identified yet —
        /// drives the menu's "(identified)" mark + message, mirroring the loupe.
        let currentName: String?
        /// G10 — whether the tapped face was refused by the identification floor, taken from the RESOLVED
        /// `FaceRecord` at hit-test time (the poster entry or the whole-track mint — for a video that is the
        /// track-level answer, `VideoTrack.belowSizeFloor`). Drives the withheld roster names and the "Too far
        /// away to recognise" message line; the blur toggle ignores it.
        let belowSizeFloor: Bool
    }
}

// MARK: - Mode B attended import grid cells

private struct ModeBImportGridCell: View {
    let state: ModeBImportGrid.CellState
    let frame: LightTableFrame?
    let label: String
    /// K19 — the ACTIVE tile's own honest lifecycle progress, 0…1 (decode -> recognise/obscure -> seal). Ignored
    /// for non-active cells. This is the fraction the perimeter ring fills to; it advances in real beats as the
    /// importer works THIS one photo, then the next tile becomes active and starts at 0 — the grid of rings reads
    /// as one progress bar sweeping across the tiles (Carl's intent). Defaulted for the queued/ready/failed cells.
    var activeFraction: Double = 0

    @ViewBuilder
    var body: some View {
        switch state {
        case .active:
            // The ring reflects the photo's real progress, not a cosmetic spin. Animate the fill so the three
            // honest stage steps (decode/seal/done) read as a smooth sweep rather than a jump, using only
            // SwiftUI's implicit animation on the passed fraction.
            cell(edgeProgress: min(max(activeFraction, 0), 1))
                .animation(.easeInOut(duration: 0.3), value: activeFraction)
        case .ready:
            cell(edgeProgress: 1)
        case .failed:
            cell(edgeProgress: 1)
        case .queued:
            cell(edgeProgress: 0)
        }
    }

    private func cell(edgeProgress: Double) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(fill)
            content
            edgeStroke(progress: edgeProgress)
            Text(label)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(state == .queued ? 0.45 : 0.85))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(7)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(border, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("lighttable.import.cell.\(label)")
    }

    @ViewBuilder
    private var content: some View {
        if state == .ready, let frame {
            StripPicture(image: frame.displayRender, faces: frame.faces, showMarkers: false)
        } else if state == .failed {
            VStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 20, weight: .semibold))
                Text("Couldn't process")
                    .font(.caption2.weight(.medium))
            }
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(8)
        } else {
            Circle()
                .stroke(state == .active ? Color.white.opacity(0.75) : Color.secondary.opacity(0.35),
                        lineWidth: state == .active ? 2 : 1.5)
                .frame(width: 34, height: 34)
        }
    }

    private var fill: Color {
        switch state {
        case .ready: return Color(white: 0.06)
        case .active: return Color.white.opacity(0.08)
        case .failed: return Color.white.opacity(0.06)
        case .queued: return Color.white.opacity(0.025)
        }
    }

    private var border: Color {
        switch state {
        case .ready, .active: return .white.opacity(0.7)
        case .failed: return .secondary.opacity(0.8)
        case .queued: return .secondary.opacity(0.25)
        }
    }

    private var accessibilityLabel: String {
        switch state {
        case .ready: return "Imported photo \(label)"
        case .active: return "Importing photo \(label)"
        case .failed: return "Photo \(label) could not be processed"
        case .queued: return "Photo \(label) queued"
        }
    }

    private func edgeStroke(progress: Double) -> some View {
        GeometryReader { geo in
            let s = ModeBImportGrid.edgeFractions(progress: progress)
            let w = geo.size.width
            let h = geo.size.height
            let line: CGFloat = 3
            let color = state == .failed ? Color.secondary.opacity(0.9) : Color.white.opacity(0.9)
            ZStack {
                Rectangle()
                    .fill(color)
                    .frame(width: w * CGFloat(s.top), height: line)
                    .position(x: (w * CGFloat(s.top)) / 2, y: line / 2)
                Rectangle()
                    .fill(color)
                    .frame(width: line, height: h * CGFloat(s.right))
                    .position(x: w - line / 2, y: (h * CGFloat(s.right)) / 2)
                Rectangle()
                    .fill(color)
                    .frame(width: w * CGFloat(s.bottom), height: line)
                    .position(x: w - (w * CGFloat(s.bottom)) / 2, y: h - line / 2)
                Rectangle()
                    .fill(color)
                    .frame(width: line, height: h * CGFloat(s.left))
                    .position(x: line / 2, y: h - (h * CGFloat(s.left)) / 2)
            }
        }
        .allowsHitTesting(false)
    }
}

/// AI4 — the PICTURE-space hit region for a strip face's score caption (the pill `StripMarkerLayer` draws just
/// below the marker). Kept next to the marker so the band and the draw move together: `StripMarkerLayer` offsets
/// the caption by `r.height + 3` under the marker box and centres it on `r.midX`, so the band starts just under
/// the projected box, centres on the face, and is a touch wider than the box (min width) + a caption-tall slab so
/// the small 8pt pill is still an easy target. Consumed by the plate's tap handler to open the score explanation.
enum StripScoreCaptionBand {
    static func band(forFace imageRect: CGRect, imageSize: CGSize, picture: CGSize) -> CGRect {
        let r = StripFaceProjection.projectedRect(imageRect: imageRect, imageSize: imageSize, picture: picture)
        let halfW = max(r.width / 2, 26)          // min ~52pt wide so a short name's pill is still tappable
        return CGRect(x: r.midX - halfW, y: r.maxY + 2, width: halfW * 2, height: 14)
    }
}

// MARK: - strip face markers (AH27 — markers + identity names on the strip thumbnail, not just the loupe)

/// The face-marker overlay for a STRIP plate's photo (AH27). The loupe already draws markers + recognised-name
/// captions in `LightTableInspectEditor.markerLayer`; this brings the SAME information to the small strip
/// thumbnail so the strip shows the face outlines and who is who at a glance, including on the peeking
/// neighbours. Mounted as an `.overlay` on the plate's photo `Image`, so its bounds ARE the picture area.
///
/// THE PHOTO ON THE STRIP IS FIT-OR-FILL BY ASPECT (wave-lighttable item 9). A portrait / near-square image is
/// aspect-FILLED (centre-cropped to the picture area); a LANDSCAPE image is aspect-FITTED (letterboxed) so it
/// stays inside its own cell instead of spilling into the neighbour. `StripFaceProjection.projectedRect` makes
/// that SAME decision, so a marker always lands where the photo is actually drawn. A face rect that lands outside
/// the visible window (cropped under fill) is clipped by the plate, which is correct — it isn't on the strip.
///
/// Gated by the caller on `session.showMarkers`; purely visual (`.allowsHitTesting(false)` at the call site) and
/// never written into the saved photo. The marker colour follows the obscured/kept STATE (white when obscured,
/// green when kept), matching the loupe and the review screen — never a colour-coded verdict on a gesture.
private struct StripMarkerLayer: View {
    let faces: [FaceRecord]
    /// The photo's full-resolution pixel size — the space `FaceRecord.rect` lives in.
    let imagePixelSize: CGSize

    var body: some View {
        GeometryReader { geo in
            let picture = geo.size
            // Erased faces stay in the face list for re-render but draw nothing — the hole is the photo itself.
            ForEach(Array(faces.enumerated()), id: \.offset) { _, face in
                if face.isRemoved != true {
                    let r = StripFaceProjection.projectedRect(imageRect: face.rect,
                                                              imageSize: imagePixelSize,
                                                              picture: picture)
                    marker(for: face, at: r)
                }
            }
        }
        .clipped()   // a face cropped out of the fill window doesn't show on the strip either
    }

    @ViewBuilder
    private func marker(for face: FaceRecord, at r: CGRect) -> some View {
        let isManual = (face.source == "manual")
        let name = face.name ?? ""
        // Only a recognised (detected + matched) face is captioned — never a stranger, an obscure, or a manual
        // blur (a caption is a positive signal of a known person), mirroring the loupe's `caption(for:)`.
        let baseCaption = (!isManual && face.isMatch && !name.isEmpty) ? name : ""
        // AI4: the caption now also carries the cosine match score + strength word after the name (e.g.
        // "mary anne (0.46) · likely") via the shared composer, in ALL build configs. A trailing info glyph
        // marks the score as tappable — the tap itself is routed by the plate's tap handler (below), which
        // hit-tests the caption band, so the glyph stays purely visual here (the whole layer is
        // `.allowsHitTesting(false)`). Shown only when a score is actually present (a match with a name).
        // G12: a backfilled video frame carries no score — the dev-build caption reads `bf` instead, and
        // the info glyph (a score explainer) stays off because there is no score to explain.
        let caption = RecognitionMarkerCaption.compose(name: baseCaption, score: face.similarity,
                                                       backfilled: face.backfilled == true)
        let showsScore = !caption.isEmpty && face.similarity != nil
        ZStack(alignment: .top) {
            if isManual {
                Ellipse()
                    .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: r.width, height: r.height)
            } else {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(lineWidth: 1.5)
                    .foregroundStyle(face.isHidden ? Color.white.opacity(0.7) : Color.green)
                    .frame(width: r.width, height: r.height)
            }
            if !caption.isEmpty {
                HStack(spacing: 2) {
                    Text(caption)
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.white)
                    if showsScore {
                        Image(systemName: "info.circle")
                            .font(.system(size: 7, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(.black.opacity(0.5), in: Capsule())
                .fixedSize()
                .offset(y: r.height + 3)
            }
        }
        .frame(width: r.width, height: r.height, alignment: .top)
        .position(x: r.midX, y: r.midY)
    }
}

/// The photo as it sits inside ONE strip plate's picture aperture (wave-lighttable item 9). It owns the
/// fit-or-fill choice AND the CLIP that keeps the picture inside its own cell.
///
/// THE OVERFLOW BUG IT FIXES. The plate previously drew the bare image with `.scaledToFill()` and NO clip.
/// `NegativeTrimFrame` insets the content to the aperture via padding, but `.scaledToFill()` over-scales to
/// COVER that aperture and, with nothing clipping it, a LANDSCAPE (wide) image spilled horizontally past the
/// plate and overlapped the neighbouring frame. `StripPicture` reads its own laid-out size (the aperture the
/// padding hands it) via a `GeometryReader`, picks fill for portrait-ish content (UNCHANGED) or fit for
/// landscape content (letterboxed with black top/bottom bands), and `.clipped()`s to the aperture so nothing
/// ever crosses into the neighbour. The black letterbox bands come from the plate's own film black showing
/// through — the picture simply doesn't paint there.
///
/// The marker overlay rides the SAME aperture-sized container, so `StripMarkerLayer`'s `geo.size` is the true
/// picture aperture (not the over-scaled image extent) and `StripFaceProjection.projectedRect` — which makes the
/// identical fit-or-fill decision — lands every marker exactly on the drawn photo.
// MARK: - CentrePlateRenderKey — the DoF-refresh fix: the centred plate's render identity, folded into `.id(...)`
//
// THE DoF-REFRESH BUG (device-reported, build 1559). Toggling depth-of-field on the centred photo rewrites the
// frame's PERSISTED render (`LightTableSession.setDepthOfField` -> `applyFaceFix` rewrites `render`/`thumbnail`
// and flips `dofApplied`), but the centred plate kept the PRE-DoF pixels on screen until an UNRELATED gesture (a
// pinch, a page nudge) forced a SwiftUI body re-evaluation — the "pinch-zoom in/out to make the blur appear"
// symptom. The nested `CGImage` swap buried inside the by-value `LightTableFrame` was not being detected as a
// change by SwiftUI's structural diff of `LensedCentrePicture`, so its body was not re-invoked.
//
// The fix keys the centred picture on THIS identity via `.id(...)`: any change that yields new pixels — a DoF
// toggle, a restyle, a face edit, a hydration swap — changes the identity, so SwiftUI REMOUNTS the plate and the
// fresh render is shown immediately, with no pinch-to-refresh. `dofApplied` is folded in EXPLICITLY (the same
// covenant as `DestinationLensEngine.Key.dofApplied`): even though a DoF re-render already mints a new source
// `CGImage`, a pre-DoF plate must be structurally unaddressable for a DoF selection. The destination-LENS path
// was already correct — `DestinationLensEngine.Key` fingerprints `dofApplied` (build 1521) so the cached lens
// render invalidates on toggle; this closes the SAME hole on the BASE ("As Taken") centred plate.
struct CentrePlateRenderKey: Hashable {
    /// The frame the plate is showing (a page change is already a new plate identity, but this pins it).
    let frameID: UUID
    /// The identity of the displayed pixels — `frame.displayRender` mints a new `CGImage` on every re-render
    /// (DoF toggle, restyle, face edit) and on a thumbnail->full-render hydration.
    let source: ObjectIdentifier
    /// Whether the shown render carries the depth-of-field option — folded in EXPLICITLY so a DoF toggle changes
    /// the identity even if a future change makes the source identity stable.
    let dofApplied: Bool
    /// The obscure style the render is in — a restyle changes both this and the source; kept explicit.
    let styleToken: String
    /// The depth-of-field "auto-first-then-brush" refine fingerprint (`LightTableSession.dofBrush`). A
    /// brush correction re-renders the frame (mints a new source), but this is folded in EXPLICITLY — the
    /// same covenant `dofApplied` follows — so a brush change invalidates the plate even if a future change
    /// makes the source identity stable. 0 when no brush is engaged.
    let dofBrushFingerprint: Int
    /// How many people this frame has ERASED (person-removal v2, spec section 4.2 — the count of `isRemoved`
    /// faces). Folded in EXPLICITLY, the same covenant as `dofApplied`: an erase rewrites the persisted render
    /// (and the persisted faces), so the centred plate must re-render immediately to show the person gone — never
    /// wait for an unrelated pinch. Changes on both the erase and its undo (the count drops back).
    let removedCount: Int
    /// Live Photo committed key time (nil = full-res shutter). Folded in so Make Key Photo remounts the
    /// filmstrip Live plate even if SwiftUI's nested-CGImage diff misses the new still (AN-T4 B / 2082).
    let keyPhotoTimeMilliseconds: Int?

    /// Memberwise init (tests build a key from a controlled source identity to isolate a single axis).
    init(frameID: UUID, source: ObjectIdentifier, dofApplied: Bool, styleToken: String,
         dofBrushFingerprint: Int = 0, removedCount: Int = 0,
         keyPhotoTimeSeconds: Double? = nil) {
        self.frameID = frameID
        self.source = source
        self.dofApplied = dofApplied
        self.styleToken = styleToken
        self.dofBrushFingerprint = dofBrushFingerprint
        self.removedCount = removedCount
        self.keyPhotoTimeMilliseconds = keyPhotoTimeSeconds.map { Int(($0 * 1000).rounded()) }
    }

    /// The call-site init: the centred plate's current render identity.
    init(frame: LightTableFrame, style: ObscureStyle, dofBrushFingerprint: Int = 0) {
        self.init(frameID: frame.id, source: ObjectIdentifier(frame.displayRender),
                  dofApplied: frame.dofApplied, styleToken: style.token,
                  dofBrushFingerprint: dofBrushFingerprint,
                  removedCount: frame.faces.filter { $0.isRemoved == true }.count,
                  keyPhotoTimeSeconds: frame.keyPhotoTimeSeconds)
    }
}

// MARK: - LensedCentrePicture — the CENTRED negative as a DESTINATION LENS (Obscure Styles v2, Phase 2)
//
// The centred strip photo is normally "your copy" (`frame.displayRender`). When a destination chip's BODY is
// tapped, `LightTablePublishModel.viewingDestinationID` names the destination being VIEWED, and this view
// re-renders the centred photo to THAT destination's exact outgoing copy: its consent set re-blurred (the
// per-Click Layer-2 re-blur, fail-closed) in the photo's effective STYLE, via `DestinationRender` — the SAME
// resolver the seal path delegates to, so the on-screen lens and the sealed bytes agree. This makes the
// consent layer visible BEFORE sending (spec section 7.3 trust bonus).
//
// It `@ObservedObject`s the model so a chip tap (which mutates `viewingDestinationID`) reactively flips the
// centred photo — the top-level table body does not itself observe the nested publish model. Your-copy (no
// lens, or the My Photos identity lens) is the cheap path: it draws `frame.displayRender` untouched and
// computes nothing.
//
// FAIL-CLOSED, AND FAIL-VISIBLE (A71a): if the destination render can't be produced, the plate has nothing but
// your copy to draw — so it draws it UNDER A STANDING VEIL that says so (`LensUnavailableVeil`), for as long as
// that destination stays selected. It used to fall back to your copy bare, on the strength of a one-shot 2.4s
// caption the engine fires at failure time; a re-select of the same failed destination is a known-failed cache
// hit that fires nothing, so your copy sat there silently posing as the recipient's. Nothing published on that
// path (the seal path resolves independently and throws), but this is the one surface whose whole job is to
// show what they get, and it must never answer that question with your own copy and no caveat. The state is
// decided by `LensPlatePresentation`, a pure function, so it is testable and cannot quietly regrow.
//
// BUILD-1512 STALENESS FIX: the resolve now runs through `DestinationLensEngine` — off the main actor,
// generation-correct (a completed render is presented ONLY under the exact (photo, destination, style,
// faces, distribute, source) key it was computed for — a stale result is structurally unaddressable, never
// painted as another selection), and cached (bounded LRU, so toggling A<->B<->A is instant after each
// side's first compute). The engine key fingerprints the distribute map too, so the lens recomputes when
// the async consent read lands (pre-fix it stayed stuck on the cold over-blurred render). While a render is
// in flight past a short flicker threshold, the plate shows a FAIL-CLOSED VEIL (the photo dimmed + a small
// progress hint) instead of ever presenting another selection's pixels as the chosen lens.
//
// LIQUID GLASS (founder pivot, build 1526 device review): while a destination lens is ACTIVE, the DISPLAYED
// lens render is treated to look like it sits under rippling liquid glass — a rippling refraction + a
// brightness/saturation lift (`LensLookTreatment`), topped by a slow diagonal SPECULAR SHEEN that sweeps
// across the plate (`LensSheenOverlay`, animated; real `glassEffect` on the streak on iOS 26). There is NO
// border/rim (the old white glass-rim read as generic UI and was cut). PREVIEW-ONLY: the pixel treatment is
// computed HERE, at presentation time, from the engine's completed render, and lives only in this view's
// state. The engine cache stays untreated, and the sealed/published bytes (SupabaseStreamRelayApiClient →
// `sealableReviewedCopy` → `StreamSharedCopy`) never pass through this view at all. The base view ("As
// Taken", no lens) draws `frame.displayRender` with NO treatment and NO sheen.
private struct LensedCentrePicture: View {
    @ObservedObject var model: LightTablePublishModel
    @ObservedObject var engine: DestinationLensEngine
    let frame: LightTableFrame
    /// THE SET THE PLATE DRAWS — `LightTableView.plateFaces`, the same value its tap handler hit-tests (A36).
    /// MARKER DRAW ONLY. Everything below that decides PIXELS — the lens key, the engine request, the dev
    /// decision overlay — stays on `frame.faces`, the persisted set, because a consent re-blur must be computed
    /// from the photo's own face records and never from a per-frame projection of a playing clip.
    let markerFaces: [FaceRecord]
    let effectiveStyle: ObscureStyle
    let showMarkers: Bool

    /// The veil only appears once a pending render has outlived this threshold, so a cache-warm or trivially
    /// fast resolve never flickers the veil in and out.
    private static let veilThreshold: Duration = .milliseconds(120)

    /// The key currently veiled (pending past the threshold). Compared against the live key so a landed
    /// render (or a selection change) drops the veil immediately.
    @State private var veiledKey: DestinationLensEngine.Key?

    /// The lens-look TREATED copy of the engine's completed render, keyed to the exact source `CGImage` it
    /// was computed from (identity), so a landed render for another selection can never wear this one's
    /// treatment. PREVIEW-ONLY state: nothing outside this view — not the engine cache, not the seal
    /// path — can ever read it.
    @State private var treatedLens: (source: ObjectIdentifier, image: CGImage)?

    /// The destination currently VIEWED, excluding your copy and the My Photos identity lens (whose outgoing
    /// copy IS your copy — nothing to re-render).
    private var activeDestination: UUID? {
        guard let viewing = model.viewingDestinationID, viewing != model.myPhotosID else { return nil }
        return viewing
    }

    /// The FULL identity of the lens render this plate wants right now — photo, destination, style, face
    /// set, the destination's distribute map, and the source image identity. Any axis changing produces a
    /// new key: `.task(id:)` retriggers AND the by-key cache read stops addressing the old pixels.
    private var lensKey: DestinationLensEngine.Key? {
        guard let destination = activeDestination else { return nil }
        return DestinationLensEngine.Key(photoID: frame.id, destinationID: destination,
                                         style: effectiveStyle, faces: frame.faces,
                                         distribute: model.distributeCache[destination] ?? [:],
                                         reviewed: frame.displayRender,
                                         dofApplied: frame.dofApplied)
    }

    var body: some View {
        let key = lensKey
        // BY-KEY presentation: pixels are shown ONLY if they were computed for exactly this selection +
        // inputs. A stale render (other lens, other photo, colder distribute map) can never appear here.
        let lensImage = key.flatMap { engine.image(for: $0) }
        // Awaiting = a lens is selected, its render hasn't landed, and it hasn't failed (failure is its own
        // standing state below, not a wait).
        let awaiting = key.map { engine.image(for: $0) == nil && !engine.hasFailed($0) } ?? false
        // A71a — WHAT THIS PLATE IS ACTUALLY SHOWING. `.unavailable` is the honest name for "a destination is
        // selected, its render failed, and the pixels underneath are your copy": it draws the standing veil
        // rather than letting your copy pose as the recipient's.
        let plate = LensPlatePresentation.resolve(lensSelected: key != nil,
                                                  hasLensImage: lensImage != nil,
                                                  hasFailed: key.map { engine.hasFailed($0) } ?? false)
        // The DISPLAYED image: while a lens render is presented, prefer its treated ("under glass") copy —
        // identity-keyed, so a treatment computed for another render can never be worn by this one. Until
        // (or if ever) the treatment lands, the UNTREATED lens render shows — the consent pixels are what
        // matter; the look is garnish (cosmetic fail-soft, see LensLookTreatment).
        let presented: CGImage? = lensImage.map { lens in
            if let treatedLens, treatedLens.source == ObjectIdentifier(lens) { return treatedLens.image }
            return lens
        }
        ZStack {
            StripPicture(image: presented ?? frame.displayRender, faces: markerFaces,
                         showMarkers: showMarkers, lensActive: lensImage != nil)
            #if MYCLICK_DEVELOPER
            // Lens decision overlay (dev-only; Settings > Developer > "Lens decision overlay"): badge each
            // face with its LIVE verdict, computed from the CURRENT inputs by the same pure function the
            // pixels come from. If a badge disagrees with the visible render, the presented pixels were
            // computed from different inputs than the current ones — the exact signature being hunted.
            if let destination = activeDestination, AppSettings.storedLensDecisionOverlay() {
                let displayed = lensImage ?? frame.displayRender
                LensDecisionOverlayLayer(
                    faces: frame.faces,
                    distribute: model.distributeCache[destination] ?? [:],
                    distributeSource: model.distributeDiagnosticSource(for: destination),
                    imagePixelSize: CGSize(width: displayed.width, height: displayed.height))
            }
            #endif
            if awaiting, let key, veiledKey == key {
                LensPendingVeil()
            }
            if plate == .unavailable {
                LensUnavailableVeil()
            }
        }
        // feat/lt-overlay-band: the corner "Lens: As Taken" label is RETIRED from the photo's corner — the Lens
        // control is now a tap-to-popup label in the control band on the photo's bottom edge (see `controlBand`),
        // built from the same `model.activeLensName` + `frame.contributingClickIDs`. The rest of the picture
        // stays a clean canvas.
        .task(id: key) { await drive(key) }
        // Treat the CURRENT lens render (id = its image identity) off the main actor. Cancellation on the
        // next change means a superseded treatment is never applied; the identity key means it could not be
        // mispresented even if it were.
        .task(id: lensImage.map(ObjectIdentifier.init)) { await treat(lensImage) }
    }

    /// Compute the lens-look treated copy of `lens` (nil = no lens → drop any held treatment). A treatment
    /// failure keeps the untreated render on screen — the fail-closed re-blur pixels are already correct.
    private func treat(_ lens: CGImage?) async {
        guard let lens else {
            treatedLens = nil
            return
        }
        if let treatedLens, treatedLens.source == ObjectIdentifier(lens) { return }   // already treated
        let treated = await Task.detached(priority: .userInitiated) {
            LensLookTreatment.treatment(for: lens)
        }.value
        guard !Task.isCancelled, let treated else { return }
        treatedLens = (ObjectIdentifier(lens), treated)
    }

    /// Runs on every key change (photo, lens, style, face set, distribute map, source hydration — BOTH axes
    /// retrigger): requests the render (cache hit is a sync no-op) and raises the veil if it is still
    /// pending past the flicker threshold. `.task(id:)` cancels this on the next change, so a superseded
    /// veil timer never fires.
    private func drive(_ key: DestinationLensEngine.Key?) async {
        veiledKey = nil
        guard let key else {
            engine.clearSelection()   // your copy — nothing pending to present
            return
        }
        guard let destination = activeDestination else { return }
        engine.request(key, reviewed: frame.displayRender, faces: frame.faces,
                       distribute: model.distributeCache[destination] ?? [:], style: effectiveStyle,
                       // Diagnostic label only (the decision ledger's distSource) — never a decision input.
                       distributeSource: model.distributeDiagnosticSource(for: destination))
        guard engine.isPending(key) else { return }   // cache hit / known-failed — no veil
        try? await Task.sleep(for: Self.veilThreshold)
        guard !Task.isCancelled, engine.isPending(key) else { return }
        veiledKey = key
    }
}

/// The fail-closed in-progress state for a destination lens render: the photo dimmed hard under a small
/// progress hint — clearly "working", never another selection's frame presented as the chosen lens.
/// Monochrome, minimal chrome.
private struct LensPendingVeil: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.75)
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
        .accessibilityIdentifier("lens.pendingVeil")
    }
}

/// A71a — THE STANDING "this is not their copy" VEIL. Its sibling above says "working"; this one says the
/// render is not coming. It dims to exactly the same degree on purpose: the pixels underneath are YOUR copy,
/// in which a sharing-off subject is still clear, and a light scrim under a small caption would leave them
/// legible enough to be read as the recipient's. It has NO dwell — it stands for as long as the failed
/// destination stays selected, because the misreading it prevents lasts that long too.
private struct LensUnavailableVeil: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.75)
            Text(LensPlatePresentation.unavailableMessage)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
        .accessibilityIdentifier("lens.unavailableVeil")
    }
}

#if MYCLICK_DEVELOPER
/// The LENS DECISION OVERLAY (dev-only; build-1513 verdict-nondeterminism root-cause). While a destination
/// lens is active, badges each face region with its compact live verdict — the person's initial, the reason
/// enum, and the keep/obscure decision (e.g. "L: no-mem -> obscure") — computed by
/// `DestinationRender.verdicts` over the CURRENT (faces, distribute) inputs: the same pure function, same
/// inputs, as the lens render key. A footer line shows the destination's consent-map status ("map:
/// cached(2)+refreshing"). Monochrome (white on black), tiny, non-interactive. Projection matches
/// `StripMarkerLayer` exactly (same `StripFaceProjection`), so a badge sits on its face.
private struct LensDecisionOverlayLayer: View {
    let faces: [FaceRecord]
    let distribute: [PersonID: Bool]
    let distributeSource: String
    /// The DISPLAYED image's pixel size — the space `FaceRecord.rect` lives in.
    let imagePixelSize: CGSize

    var body: some View {
        let verdicts = DestinationRender.verdicts(faces: faces, distributeByPerson: distribute)
        GeometryReader { geo in
            let picture = geo.size
            ForEach(verdicts, id: \.faceIndex) { verdict in
                let r = StripFaceProjection.projectedRect(imageRect: faces[verdict.faceIndex].rect,
                                                          imageSize: imagePixelSize,
                                                          picture: picture)
                Text(tag(for: verdict))
                    .font(.system(size: 8, weight: .semibold).monospaced())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(.black.opacity(0.75), in: Capsule())
                    .fixedSize()
                    .position(x: r.midX, y: max(6, r.minY - 6))
            }
            Text("map: \(distributeSource)")
                .font(.system(size: 8, weight: .semibold).monospaced())
                .foregroundStyle(.white)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(.black.opacity(0.75), in: Capsule())
                .fixedSize()
                .position(x: picture.width / 2, y: picture.height - 10)
        }
        .clipped()
        .allowsHitTesting(false)
    }

    /// "L: member -> keep" / "L: no-mem -> obscure" / "?: id? -> obscure" — initial, reason, decision.
    private func tag(for verdict: DestinationRender.FaceVerdict) -> String {
        let name = faces[verdict.faceIndex].name ?? ""
        let initial = name.isEmpty ? "?" : String(name.prefix(1))
        return "\(initial): \(verdict.reason.rawValue) -> \(verdict.decision.rawValue)"
    }
}
#endif

private struct StripPicture: View {
    let image: CGImage
    var faces: [FaceRecord] = []
    var showMarkers: Bool = false
    /// True while a destination lens is presented on this plate — draws the animated liquid-glass specular
    /// SHEEN sweeping across the DRAWN photo (the "under glass" cue). Base view: false, no sheen.
    var lensActive: Bool = false
    /// Plain-video playback layer for the centred plate. nil preserves the still path byte-for-byte.
    var embeddedPlayer: AVPlayer? = nil

    var body: some View {
        GeometryReader { geo in
            let picture = geo.size
            let imageSize = CGSize(width: image.width, height: image.height)
            // ONE decision, shared with the marker projection: landscape (wider than the portrait-ish aperture)
            // letterboxes via aspect-fit; everything else keeps the prior aspect-fill centre-crop.
            let fit = StripFaceProjection.usesFit(imageSize: imageSize, picture: picture)
            ZStack {
                Group {
                    if fit {
                        Image(decorative: image, scale: 1, orientation: .up)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Image(decorative: image, scale: 1, orientation: .up)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .frame(width: picture.width, height: picture.height)
                .clipped()   // the picture never crosses its cell — the overflow/overlap fix (item 9)
                .opacity(embeddedPlayer == nil ? 1 : 0)
                if let embeddedPlayer {
                    EmbeddedRenderMovieLayer(
                        player: embeddedPlayer,
                        videoGravity: fit ? .resizeAspect : .resizeAspectFill)
                        .frame(width: picture.width, height: picture.height)
                        .clipped()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if showMarkers {
                    StripMarkerLayer(faces: faces, imagePixelSize: imageSize)
                        .frame(width: picture.width, height: picture.height)
                        .allowsHitTesting(false)   // markers are purely visual on the strip
                }
                if lensActive {
                    // The sheen rides the VISIBLE photo rect: the projection of the full image, clipped to
                    // the aperture (fill-mode overflow is cropped away; fit-mode letterboxing insets it).
                    let drawn = StripFaceProjection.projectedRect(
                        imageRect: CGRect(origin: .zero, size: imageSize),
                        imageSize: imageSize, picture: picture)
                    LensSheenOverlay(photoRect: drawn.intersection(CGRect(origin: .zero, size: picture)))
                        .frame(width: picture.width, height: picture.height)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: picture.width, height: picture.height)
        }
    }
}

/// The animated LIQUID-GLASS SPECULAR SHEEN over an active lens's photo — the signature "the glass is alive"
/// cue (founder pivot, build 1526). A slow diagonal bright streak sweeps top-left → bottom-right across the
/// drawn photo on a ~3.4s loop (`TimelineView(.animation)`), brightening the photo where it passes
/// (`.plusLighter`). On iOS 26 the SAME moving streak additionally carries the real SwiftUI `glassEffect`,
/// masked to the streak so the refraction stays confined to the highlight and faces elsewhere read clean.
/// No border/rim — the old white frame was cut. Purely decorative; never hit-testable. A still screenshot
/// cannot show the motion; the sweep is the point.
private struct LensSheenOverlay: View {
    /// The drawn photo's rect within the plate aperture (already clipped to the aperture).
    let photoRect: CGRect

    /// Peak opacity of the specular white at the streak's centre — present but non-distracting.
    private static let peak: Double = 0.5

    var body: some View {
        guard photoRect.width > 1, photoRect.height > 1 else { return AnyView(EmptyView()) }
        return AnyView(
            TimelineView(.animation) { timeline in
                let phase = LensSheen.phase(at: timeline.date)
                let gradient = LinearGradient(gradient: LensSheen.gradient(phase: phase, peak: Self.peak),
                                              startPoint: .topLeading, endPoint: .bottomTrailing)
                ZStack {
                    // The bright specular streak — brightens the photo where it passes.
                    Rectangle().fill(gradient).blendMode(.plusLighter)
                    // iOS 26: real glass refraction, confined to the moving streak by masking with the
                    // same gradient — the photo has real content under the highlight to refract.
                    if #available(iOS 26.0, *) {
                        Rectangle().fill(.clear)
                            .glassEffect(.regular, in: Rectangle())
                            .mask(Rectangle().fill(gradient))
                    }
                }
                .frame(width: photoRect.width, height: photoRect.height)
                .position(x: photoRect.midX, y: photoRect.midY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        )
    }
}

/// Projection of an image-pixel rect onto the strip plate's picture area (AH27). Factored out of the view so the
/// math is one regression-checkable function shared by the strip marker layer, the strip-tap inverse, AND the
/// plate image rendering (`StripPicture`). A degenerate image/picture size returns `.zero` (nothing to draw).
///
/// FIT-OR-FILL BY ASPECT (wave-lighttable item 9). The strip aperture is PORTRAIT-ish (the plate is taller than
/// wide). A portrait or near-square image is aspect-FILLED (centre-cropped) exactly as before — unchanged. A
/// LANDSCAPE image (wider, relative to the aperture) would, under aspect-fill, over-scale horizontally and spill
/// past the plate into the neighbouring frame; instead it is aspect-FITTED (letterboxed with black top/bottom
/// bands) so it is contained within its own cell. `usesFit` is the SINGLE source of that decision — the renderer
/// and BOTH projection directions consult it, so markers and the strip-tap inverse always match what is drawn.
enum StripFaceProjection {
    /// True when the image should be aspect-FITTED (letterboxed) rather than aspect-FILLED: when the image is
    /// WIDER (more landscape) than the portrait-ish picture aperture, so a fill would overflow horizontally.
    /// Portrait / near-square / taller-than-the-cell images return false (unchanged aspect-fill behaviour).
    static func usesFit(imageSize: CGSize, picture: CGSize) -> Bool {
        guard imageSize.width > 0, imageSize.height > 0, picture.width > 0, picture.height > 0 else { return false }
        let imageAspect = imageSize.width / imageSize.height
        let pictureAspect = picture.width / picture.height
        return imageAspect > pictureAspect
    }

    /// The on-screen frame of the WHOLE photo inside the strip picture aperture (fit-or-fill). Used by the
    /// filmstrip brush overlay (#676) so stroke mapping matches `StripPicture` / markers — not loupe aspect-fit.
    static func photoFrame(imageSize: CGSize, picture: CGSize) -> CGRect {
        projectedRect(imageRect: CGRect(origin: .zero, size: imageSize),
                      imageSize: imageSize, picture: picture)
    }

    /// Project an image-pixel rect into the strip plate's PICTURE space, honouring `usesFit`. For fill: scale by
    /// the larger axis ratio, then subtract the centre-crop offset. For fit: scale by the SMALLER axis ratio, then
    /// ADD the centre letterbox offset (the image is centred inside the larger aperture). Replaces the old
    /// fill-only `fillRect`.
    static func projectedRect(imageRect: CGRect, imageSize: CGSize, picture: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, picture.width > 0, picture.height > 0 else { return .zero }
        if usesFit(imageSize: imageSize, picture: picture) {
            // Aspect-FIT: the smaller ratio scales the image to be contained; the slack on the other axis is the
            // centred letterbox. (`.scaledToFit()` centres the under-scaled image in its frame.)
            let scale = min(picture.width / imageSize.width, picture.height / imageSize.height)
            let scaledW = imageSize.width * scale
            let scaledH = imageSize.height * scale
            let padX = (picture.width - scaledW) / 2      // letterbox bars added each horizontal side
            let padY = (picture.height - scaledH) / 2     // (for a landscape image in a portrait cell: top/bottom)
            return CGRect(x: imageRect.minX * scale + padX,
                          y: imageRect.minY * scale + padY,
                          width: imageRect.width * scale,
                          height: imageRect.height * scale)
        }
        // Aspect-FILL: the larger ratio scales the image to cover the picture; the excess on the other axis is
        // cropped, centred. (`.scaledToFill()` centres the over-scaled image in its frame.)
        let scale = max(picture.width / imageSize.width, picture.height / imageSize.height)
        let scaledW = imageSize.width * scale
        let scaledH = imageSize.height * scale
        let cropX = (scaledW - picture.width) / 2     // pixels trimmed off each horizontal side
        let cropY = (scaledH - picture.height) / 2
        return CGRect(x: imageRect.minX * scale - cropX,
                      y: imageRect.minY * scale - cropY,
                      width: imageRect.width * scale,
                      height: imageRect.height * scale)
    }

    /// The EXACT INVERSE of `projectedRect`'s origin transform: un-project a point in the strip plate's PICTURE
    /// space back to an image-pixel point (AH32 — a strip single-tap places the mask WHERE you tapped). Honours the
    /// same `usesFit` decision so the inverse matches the forward projection exactly. The result is clamped to the
    /// image bounds so a tap on the picture edge — or in a fit-mode letterbox band — maps to a valid pixel.
    /// A degenerate image/picture size returns `.zero`.
    static func imagePoint(fromPicturePoint p: CGPoint, imageSize: CGSize, picture: CGSize) -> CGPoint {
        guard imageSize.width > 0, imageSize.height > 0, picture.width > 0, picture.height > 0 else { return .zero }
        if usesFit(imageSize: imageSize, picture: picture) {
            let scale = min(picture.width / imageSize.width, picture.height / imageSize.height)
            let padX = (picture.width - imageSize.width * scale) / 2
            let padY = (picture.height - imageSize.height * scale) / 2
            let x = (p.x - padX) / scale
            let y = (p.y - padY) / scale
            return CGPoint(x: min(max(x, 0), imageSize.width),
                           y: min(max(y, 0), imageSize.height))
        }
        let scale = max(picture.width / imageSize.width, picture.height / imageSize.height)
        let cropX = (imageSize.width * scale - picture.width) / 2
        let cropY = (imageSize.height * scale - picture.height) / 2
        let x = (p.x + cropX) / scale
        let y = (p.y + cropY) / scale
        return CGPoint(x: min(max(x, 0), imageSize.width),
                       y: min(max(y, 0), imageSize.height))
    }
}

// MARK: - Teleport geometry plumbing (build 899) — the REAL strip-photo rect + the lane middles
//
// The teleport DRAIN must sit exactly over the REAL centred strip negative (same size + position), and the
// CHANNEL must pour from that photo's actual bottom edge down to each armed lane's middle. The strip photo and
// the lanes live in different view subtrees, so we capture both into ONE root coordinate space
// (`LightTableView.teleportSpace`) via this preference key and consume them in a single root-level overlay.

/// The captured geometry the root teleport overlay needs, all in `teleportSpace`.
struct TeleportGeometry: Equatable {
    /// The centred strip negative's PICTURE rect (the photo area inside the rebate), at its on-screen position.
    var stripPhotoRect: CGRect?
    /// Each publish lane's MIDDLE point (where a glyph reconstitutes), keyed by band id.
    var laneMiddles: [UUID: CGPoint] = [:]

    static func == (l: TeleportGeometry, r: TeleportGeometry) -> Bool {
        l.stripPhotoRect == r.stripPhotoRect && l.laneMiddles == r.laneMiddles
    }
}

/// Reduce-merges the strip rect (last writer wins; only the current negative reports one) + the lane middles.
struct TeleportGeometryKey: PreferenceKey {
    static var defaultValue = TeleportGeometry()
    static func reduce(value: inout TeleportGeometry, nextValue: () -> TeleportGeometry) {
        let next = nextValue()
        if let r = next.stripPhotoRect { value.stripPhotoRect = r }
        value.laneMiddles.merge(next.laneMiddles) { _, new in new }
    }
}

// MARK: - TeleportRootOverlay — the build-898/899 publish "teleporter", drawn at ROOT level
//
// One `p:0→1` (the model's `teleport.p`) drives BOTH fronts in LOCK STEP (conservation of matter):
//   - DRAIN (GRAVITY-FED, build 909): the REAL strip photo (its captured on-screen rect, build 899) pours out
//     its OWN BOTTOM under gravity — the BOTTOM edge stays FIXED at the slot bottom (the drain outlet) and the
//     image slides DOWNWARD, clipped at that fixed line so its content vanishes as it passes below; the photo's
//     TOP edge descends toward the fixed bottom, collapsing to nothing at the bottom edge, a bright scan line at
//     the descending surface. The real strip negative is hidden for this frame, so the drain IS the photo
//     pouring out in place (no separate copy).
//   - CHANNEL: a vertical "gravitational" Matrix rain falls from the photo's FIXED bottom edge (the drain
//     outlet) toward each target lane, FUNNELLING horizontally to that lane's MIDDLE as it descends. So it
//     visibly pours out of the strip down into the lane.
//   - RECONSTITUTE: the destination glyph reconstitutes BOTTOM-UP at each target lane's captured MIDDLE,
//     revealed to fraction p in LOCK STEP with the drain, scan line + faint forming glyphs above.
// Drawn full-screen in `LightTableView.teleportSpace`; a single TimelineView(.animation) Canvas, glyphs
// pre-resolved per frame for 60fps. At p==1 the model flips the glyphs non-teleporting; they take over.
struct TeleportRootOverlay: View {
    let teleport: LightTableTeleport
    let geometry: TeleportGeometry
    let thumbnail: (UUID) -> CGImage?

    // TUNABLE FEEL (Carl tunes on glass).
    /// The reconstituting destination glyph size (matches the lane glyph, 28).
    private static let glyph: CGFloat = 28
    /// Channel rain density (vertical streams) + fall speed (pt/s) + horizontal funnel strength (0…1) + scan
    /// brightness + cell pitch.
    private static let rainStreams = 9
    /// Base fall speed (pt/s). Build 903: ÷`publishSlowmo` for the temporary screenshot slow-mo (base 150).
    private static let rainSpeed: Double = 150 / LightTablePublishModel.publishSlowmo
    private static let funnelStrength: Double = 0.95
    private static let scanBright: Double = 0.95
    private static let cell: CGFloat = 13
    private static let alphabet = Array("01ｱｲｳｴｵｶｷｸﾊﾋﾌ7F3A")

    var body: some View {
        let img = thumbnail(teleport.frameID)
        // Build 908: the DRAIN reads the held cell's LIVE rect (`geometry.stripPhotoRect`, emitted every layout
        // pass by the still-current frame) so the dissolve plays IN PLACE in the photo's strip slot — NOT over a
        // frozen rect parked below (the "stranded copy below" bug). The flicked frame STAYS in `negativeFrames`
        // for the whole drain (slot held, centred), so its live rect is always current. `frozenPhotoRect` is now
        // only a fallback for a non-flick teleport entry that didn't pass a live cell. Lane middles come live.
        let photo = teleport.frozenPhotoRect ?? geometry.stripPhotoRect
        let targets: [CGPoint] = teleport.targetBandIDs.compactMap { geometry.laneMiddles[$0] }

        TimelineView(.animation) { timeline in
            Canvas { ctx, size in
                guard let photo, !targets.isEmpty else { return }
                // `timeline.date.timeIntervalSinceReferenceDate` IS CFAbsoluteTime — the same clock
                // `teleport.startedAt` is stamped in, so this drives both `now` (the channel rain) and `p`.
                let now = timeline.date.timeIntervalSinceReferenceDate
                // Build 901: `p` is LIVE — off the TimelineView clock INSIDE the Canvas, so the DRAIN +
                // RECONSTITUTE advance every frame (the sim proved the outer-scope captured `p` was FROZEN).
                let p = min(max((now - teleport.startedAt) / teleport.duration, 0), 1)

                // (1) DRAIN — GRAVITY-FED (build 909). The photo pours out its OWN BOTTOM under gravity: the
                // BOTTOM edge stays FIXED at the slot's bottom (`photo.maxY`, the drain outlet) and the image
                // slides DOWNWARD, its content vanishing as it passes below that fixed line — so the photo's TOP
                // edge descends toward the fixed bottom and the image collapses to nothing at the bottom edge.
                // (Inverse of the old bottom-up dissolve, which fixed the top + rose the front upward.) We clip to
                // the FIXED `photo` rect and draw the image OFFSET DOWN by `p * height`: at p=0 the image fills the
                // slot; as p→1 it has slid fully below `photo.maxY` and is gone. The drain front — where the
                // Matrix-rain channel emanates — is the FIXED bottom edge `photo.maxY`.
                let dropY = photo.height * CGFloat(p)                 // how far the image has slid down (out the bottom)
                let drainFrontY = photo.maxY                          // the FIXED bottom drain outlet
                if let img, p < 1 {
                    ctx.drawLayer { layer in
                        layer.clip(to: Path(photo))                   // fixed window: anything past the bottom is cut
                        let slid = photo.offsetBy(dx: 0, dy: dropY)   // the image, translated DOWN under gravity
                        layer.draw(Image(decorative: img, scale: 1, orientation: .up), in: slid)
                    }
                    // The bright scan line sits at the descending TOP edge of the still-visible image (the surface
                    // dropping toward the fixed outlet), clamped to the slot so it never draws below the bottom.
                    let surfaceY = min(photo.minY + dropY, photo.maxY)
                    var scan = Path()
                    scan.move(to: CGPoint(x: photo.minX, y: surfaceY))
                    scan.addLine(to: CGPoint(x: photo.maxX, y: surfaceY))
                    ctx.stroke(scan, with: .color(.white.opacity(Self.scanBright)), lineWidth: 1.5)
                }

                // Pre-resolve the channel glyphs ONCE per frame; per-cell brightness via ctx.opacity (60fps).
                let resolved: [GraphicsContext.ResolvedText] = Self.alphabet.map {
                    ctx.resolve(Text(String($0)).font(.system(size: 11, design: .monospaced)).foregroundColor(.white))
                }

                // (2) CHANNEL — from the photo's FIXED bottom edge (`drainFrontY == photo.maxY`, the gravity drain
                //     outlet) down to each target lane middle, funnelling horizontally toward the lane as it falls.
                for target in targets {
                    let topY = drainFrontY
                    let botY = target.y - Self.glyph / 2
                    if botY > topY {
                        let span = botY - topY
                        for s in 0..<Self.rainStreams {
                            // Streams start spread across the REAL photo width at the top and converge to the lane.
                            let f = Self.rainStreams > 1 ? Double(s) / Double(Self.rainStreams - 1) : 0.5
                            let startX = photo.minX + CGFloat(f) * photo.width
                            let phase = Double(s) * 0.37
                            let headFrac = ((now * Self.rainSpeed / Double(span)) + phase).truncatingRemainder(dividingBy: 1)
                            for k in 0..<6 {
                                let gf = headFrac - Double(k) * (Double(Self.cell) / Double(span))
                                guard gf >= 0, gf <= 1 else { continue }
                                let x = startX + (target.x - startX) * CGFloat(gf * Self.funnelStrength)
                                let y = topY + CGFloat(gf) * span
                                let alpha = max(0, (0.9 - Double(k) * 0.15)) * Double(0.4 + 0.6 * p)
                                if alpha <= 0.02 { continue }
                                let mut = Int(now * 7) + s * 13 + k * 5
                                ctx.opacity = alpha
                                ctx.draw(resolved[abs(mut) % resolved.count], at: CGPoint(x: x, y: y), anchor: .center)
                            }
                        }
                        ctx.opacity = 1
                    }
                    // Build 902: the RECONSTITUTION is NO LONGER drawn here. The in-lane glyph (PublishBand's
                    // `ReconstitutingGlyph`) is the SINGLE render of the destination glyph — it rebuilds
                    // bottom-up at this exact lane center (where the channel above pours to), lock-synced off
                    // the same teleport clock, in EVERY armed lane simultaneously. Removing the overlay copy
                    // kills the second clone, the post-teleport pop-in, and the vertical-snap-on-handoff.
                }
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - PublishBandRackMount — measures the overlay's global top, then bounds the Streams band at the glass bottom
//
// The band reaches from the strip's rendered bottom (+ b1) down to the TRUE glass bottom. The true glass bottom in
// global screen-y is exactly `refH` (the full glass height, `deviceScreenSize`), so that span is
// `refH − (boxMinY + streamsTopLocal)` where `boxMinY` is this overlay's measured global top. Measuring `boxMinY`
// (rather than trusting a threaded bottom inset the sim reports as zero) is what makes the fill correct on BOTH the
// sim and the device — the device-vs-sim safe-area divergence issue #153 documents. The `.ignoresSafeArea(.bottom)`
// lets the panel background draw into the bottom safe inset so it reaches the glass edge cleanly (spec).
//
// THAT SPAN IS NOW A CEILING, NOT A HEIGHT (spec: light-table-streams-panel-fit-to-content-spec.md §16). The rack
// fits itself to its content and is usually much shorter; it is passed this number as `bandCeiling` — the
// expanded stop, and the most the fit-to-content small stop is ever allowed to be — and composes its own height
// inside. So the box below is sized to the ceiling but the rack is placed at its BOTTOM: the panel stays anchored
// to the glass bottom and its TOP edge is the one that moves, which is where its handle lives.
//
// NOTE FOR ANYONE FOLLOWING THE SPEC'S ORIGINAL CODE-SITES TABLE: `LightTableBands.streamsTop` and
// `.streamsHeight` are dead code — declared, never read — so the ceiling does NOT come from them. It is the
// expression below, and nothing else.
private struct PublishBandRackMount: View {
    @ObservedObject var model: LightTablePublishModel
    let frame: LightTableFrame?
    let refH: CGFloat
    let boxH: CGFloat
    let streamsTopLocal: CGFloat
    let gapPx: CGFloat            // b1 (2%) — the gap below the strip
    let gapAbovePx: CGFloat      // B1 (7%) — the gap above the strip, for the diagnostic's No Man's Land reconstruction
    let plateHeight: CGFloat
    let roomLit: Bool
    let width: CGFloat
    let frameLookup: (UUID) -> LightTableFrame?
    let thumbnail: (UUID) -> CGImage?
    /// AF47 — GLAZE the STREAMS band while the floating toolbar is expanded (threaded to `PublishBandRack.dimmed`).
    var dimmed: Bool = false
    /// The RESIZE FREEZE's publish-drag term — true while the hand is dragging the centred photo down toward the
    /// streams. Threaded to `PublishBandRack.publishDragging`; one Bool, for the type-checker reason recorded on
    /// that property.
    var publishDragging: Bool = false

    var body: some View {
        // Fill the host `.overlay(alignment: .top)` region (the whole overlay box) with a top-leading GeometryReader
        // so `probe.frame(in: .global).minY` reports this overlay's GLOBAL top (the content-rect origin, below the
        // Dynamic Island). The rack's box is then placed at that origin + `streamsTopLocal` and sized to reach the
        // true glass bottom (`refH` in global-y). Top-leading so the rack's own `.frame(width:)` starts at the left
        // edge (not screen-centre — the reason we don't lean on the host overlay's centring for a full-width child).
        GeometryReader { probe in
            let boxMinY = probe.frame(in: .global).minY
            // Box top in GLOBAL-y = boxMinY + streamsTopLocal; glass bottom = refH; so the box spans to the edge.
            // This span is the rack's CEILING; the rack renders at or below it, pinned to the box's BOTTOM.
            let rackHeight = max(0, refH - (boxMinY + streamsTopLocal))
            // The bottom safe inset, MEASURED the same way the top is: the overlay's content rect ends at
            // `boxMinY + boxH`, the true glass ends at `refH`, and the difference is the home indicator's
            // clearance (34pt on an iPhone 17 Pro). Derived here rather than read from `geo.safeAreaInsets`
            // for the reason the top is measured — this overlay's reported insets do not agree between the sim
            // and the device. The rack spends it on its CONTENT only; the band's ground still reaches the edge.
            let bottomInset = max(0, refH - (boxMinY + boxH))
            PublishBandRack(model: model,
                            frame: frame,
                            bandCeiling: rackHeight,
                            frameLookup: frameLookup,
                            thumbnail: thumbnail,
                            dimmed: dimmed,
                            publishDragging: publishDragging,
                            bottomInset: bottomInset)
                // BOTTOM-aligned: the panel is anchored at the glass bottom, so a rack shorter than the ceiling
                // gives its space back at the TOP — the edge that carries the handle and the whole read of the
                // change. Top-aligning it would leave a strip of dead glass along the bottom edge instead.
                .frame(width: width, height: rackHeight, alignment: .bottom)
                // Drop the rack from the overlay's content-rect top down to the b1 point below the strip.
                .offset(y: streamsTopLocal)
                // Let the panel background reach the true glass bottom (the height already spans into the bottom
                // safe inset), so there is no dead strip of glass below the rack.
                .ignoresSafeArea(.container, edges: .bottom)
                .opacity(roomLit ? 1 : 0)
                .accessibilityIdentifier("lt-publish-band-rack")
                // RENDERED-BAND DIAGNOSTIC (`-LTBandDiag`, DEBUG + launch-arg only). Dump the ACTUAL rendered band
                // heights + their % of the full glass, so the render is verified against the spec rather than
                // trusting the abstract math (the whole point of this pass).
                .modifier(LTBandDiagnostic(refH: refH, boxH: boxH, boxMinY: boxMinY,
                                           streamsTopLocal: streamsTopLocal, gapPx: gapPx, gapAbovePx: gapAbovePx,
                                           rackHeight: rackHeight, plateHeight: plateHeight))
        }
        // Fill the host overlay region so the GeometryReader measures the whole box, and pin to the top-leading so
        // the rack's left edge sits at the glass left edge.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - LTBandDiagnostic — the RENDERED-band verification probe (spec: light-table-layout-spec.md)
//
// The prior band pass verified only the ABSTRACT math (bands off the full glass) and never confirmed the RENDERED
// result, so a safe-area mapping bug shipped: the Streams band rendered a few points shy of its spec share, the
// internal halves were unequal, and a dead gap sat at the bottom. This probe closes that gap. Under `-LTBandDiag` (DEBUG + launch-arg,
// dormant in every normal run) it dumps the ACTUAL rendered band heights (derived from the SAME measured global
// geometry the layout uses) and each band's % of the FULL GLASS, so the render can be read against the spec.
//
// It writes NUMBERS ONLY (band heights + percentages) — never any image content — and prints once per distinct
// geometry (deduped on a rounded signature) so it doesn't spam the render loop.
private struct LTBandDiagnostic: ViewModifier {
    let refH: CGFloat            // the full-glass reference height the spec percentages are shares of
    let boxH: CGFloat            // the overlay's content-rect (safe-area-reduced) height
    let boxMinY: CGFloat         // the overlay's measured global top (content-rect origin, below the DI)
    let streamsTopLocal: CGFloat // the rack top in box-local y (strip bottom + b1)
    let gapPx: CGFloat           // b1 (2%) — the gap below the strip, a share of the full glass
    let gapAbovePx: CGFloat      // B1 (7%) — the gap above the strip, a share of the full glass
    let rackHeight: CGFloat      // the rack's actual rendered height
    let plateHeight: CGFloat

    func body(content: Content) -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LTBandDiag") {
            content.onAppear { dump() }
        } else {
            content
        }
        #else
        content
        #endif
    }

    #if DEBUG
    /// Print the rendered band breakdown once per rounded geometry signature (dedupe the per-frame churn). All
    /// values are expressed in GLOBAL screen-y against the full glass (`refH`) — the spec's basis.
    private func dump() {
        guard refH > 0 else { return }
        let sig = "\(Int(refH))-\(Int(boxMinY))-\(Int(streamsTopLocal))-\(Int(rackHeight))"
        if LTBandDiagnostic.lastSignature == sig { return }
        LTBandDiagnostic.lastSignature = sig

        // Reconstruct each band in GLOBAL screen-y (glass top = 0, glass bottom = refH):
        let rackTopGlobal = boxMinY + streamsTopLocal                 // Streams UI top edge
        let stripBottomGlobal = rackTopGlobal - gapPx                 // strip bottom = rack top − b1
        let stripTopGlobal = stripBottomGlobal - plateHeight          // strip top edge
        let b1AboveGlobal = stripTopGlobal                            // No Man's Land + B1 span (glass top → strip top)
        let noMansLand = max(0, b1AboveGlobal - gapAbovePx)         // No Man's Land = (glass top → strip top) − B1 (7%)
        let b1Below = rackTopGlobal - stripBottomGlobal              // strip bottom → rack top (== gapPx by construction)
        func pct(_ v: CGFloat) -> String { String(format: "%.1f%%", Double(v / refH) * 100) }

        print("""
        [LTBandDiag] === RENDERED bands (share of full glass \(Int(refH))pt; overlay box \(Int(boxH))pt at global-y \(Int(boxMinY))) ===
        [LTBandDiag] No Man's Land: \(Int(noMansLand))pt  \(pct(noMansLand))   (spec 7%)
        [LTBandDiag] B1 (gap above): \(Int(gapAbovePx))pt  \(pct(gapAbovePx))   (spec 7%, == No Man's Land)
        [LTBandDiag] Film strip:    \(Int(plateHeight))pt  \(pct(plateHeight))   (spec 51%)
        [LTBandDiag] b1 (gap below): \(Int(b1Below))pt  \(pct(b1Below))   (spec 2%)
        [LTBandDiag] Streams CEILING: \(Int(rackHeight))pt  \(pct(rackHeight))   (spec 33%; the EXPANDED stop)
        [LTBandDiag] strip top global=\(Int(stripTopGlobal)) bottom=\(Int(stripBottomGlobal)); rack box top global=\(Int(rackTopGlobal)) bottom=\(Int(rackTopGlobal + rackHeight)) (glass \(Int(refH)))
        [LTBandDiag] --- Streams internals: handle + header + note + lanes + chips, composed by StreamsPanelHeight ---
        [LTBandDiag] handle: \(Int(StreamsPanelMetrics.handleHeight))pt  |  header: \(Int(StreamsPanelMetrics.headerHeight))pt (FIXED points, not a share)
        [LTBandDiag] NOTE: the rendered panel is usually SHORTER than the ceiling above — it fits its content and is pinned to the glass bottom.
        """)
    }
    /// Dedupe key so the dump prints once per distinct rounded geometry, not every render tick.
    nonisolated(unsafe) private static var lastSignature: String = ""
    #endif
}
