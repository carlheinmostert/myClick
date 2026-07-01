import SwiftUI
import UIKit
import RecognitionKit

/// Continuous-harvest enrolment screen. After a deliberate camera choice + Start, the camera runs the
/// whole time; the coverage-grid cells fill themselves with real cropped-face thumbnails as the subject
/// moves naturally (the model gates each on RecognitionKit's `CaptureQualityScorer`). The cells are pinned
/// in a SPATIAL CONSTELLATION around the live face — each look at its true angle, empty cells as dashed
/// placeholders — so a hole in the ring is a visible coverage gap. When all cells are filled the view
/// switches to a review grid: each cell shows a WIDER context snapshot with a dashed marker for the matcher
/// crop and the capture's score, tap a cell to redo just that one.
///
/// Enrolment is IMMEDIATELY PERSISTENT — there is no Confirm button. A single `commit()` (model ->
/// `currentPerson()` -> `onSave` -> `RosterStore.upsert`) fires on every save trigger: leaving the screen
/// (back button or left-edge back-swipe, via `.onDisappear`, BEFORE the model zeroes its snapshots),
/// reaching/returning-to review (`.onChange(of: phase)`), and tapping "Next" in the app bar. All three are
/// idempotent — they upsert the same stable id — so committing a session repeatedly yields ONE roster
/// record. Partials are saved; a zero-capture person is never saved (`currentPerson()` returns nil).
struct EnrolmentView: View {
    @StateObject private var model: EnrolmentModel
    private let onSave: (EnrolledPerson) -> Void
    /// Whether `name` clashes with a DIFFERENT person already on the roster. The second argument is the
    /// session's own person id, which the check MUST exclude — otherwise, once a base set auto-saves under
    /// id X with name "Charlie", a later commit of the same session (e.g. after an eyewear-variant pass) sees
    /// "Charlie" already on the roster, reads its own record as a clash, and silently refuses to persist the
    /// added captures. That self-collision is exactly the bug where a base + glasses person stuck at 10 poses
    /// instead of 20: the variant pass's 10 templates never landed because the second commit short-circuited.
    private let isNameTaken: (String, UUID) -> Bool

    /// Whether this is the ADD-A-LOOK journey (item 53): a recapture scoped to a brand-NEW variant whose minted
    /// default name the journey's first screen surfaces editably (inline rename under a dashed underline). False
    /// for a plain whole-set recapture (read-only person name in the app bar) and for a new enrolment (the
    /// person-name field). Set only by the recapture init; the new-enrolment init leaves it false.
    private var addingNewLook: Bool = false
    /// SINGLE-POSE RE-TAKE (item 3): the one look this session was entered to redo, when it was opened via a
    /// person-card tile-tap / contested-cell Re-take (`targetingPose` -> `seedSingleLookRecapture`). Non-nil
    /// here means the live grid DIMS + LOCKS every other cell so only this one look is live (it pulses via
    /// item 2). nil for a normal full sweep and a whole-set recapture — those grey nothing. Captured at init
    /// and held for the view's life because the lock applies to the WHOLE single-look session, not just the
    /// transient `.recapturing` phase.
    private let singleLookRetakeTarget: EnrolmentPose?
    /// The minted default LOOK name the add-a-look journey was SCOPED to — the `scopedTo` string handed to the
    /// recapture init (item 53). Captured at init and held SYNCHRONOUSLY so `.onAppear` can seed the inline name
    /// field from it directly, NOT from `model.activeVariant` (whose published assignment is deferred a runloop by
    /// `scopeRecapture`'s `DispatchQueue.main.async`, so it still reads nil at onAppear — the root cause of the
    /// blank field). Empty for the non-add-a-look inits (unused there).
    private let scopedLookName: String
    /// The inline-editable LOOK name shown on the add-a-look journey's first screen (item 53). Seeded from the
    /// minted default the journey was scoped to (`scopedLookName`, in hand at init); committed (renaming the
    /// active variant) when the field loses focus or on submit — no Save button (house rule). Only used when
    /// `addingNewLook` is true.
    @State private var editedLookName = ""
    @FocusState private var lookNameFocused: Bool
    /// #5 — focus the PERSON-name field (a new enrolment mints a fresh person). Distinct from
    /// `lookNameFocused` so the two create paths never share focus state.
    @FocusState private var personNameFocused: Bool
    /// #5 — one-shot latches so each create-transition auto-focus + select-all fires EXACTLY once, never on
    /// a re-render / re-appear. Separate latches for the two mutually-exclusive create paths (the new
    /// enrolment's person name, and the add-a-look journey's look name) so neither can swallow the other.
    @State private var didAutoFocusPersonName = false
    @State private var didAutoFocusLookName = false

    /// Whether the "add an eyewear variant" picker is expanded on the review screen (Refs #92). Collapsed by
    /// default so the review screen stays quiet; expands to the quick-picks + custom-name field on tap.
    @State private var addingVariant = false
    /// The custom eyewear-variant name being typed in the review picker's free-text field (Refs #92). Lets
    /// the user name any eyewear ("NASA sunglasses", "reading glasses") beyond the quick-picks. Cleared once
    /// a variant pass starts.
    @State private var customVariantName = ""
    /// Whether the eyewear being added COVERS THE EYES (sunglasses, ski goggles; spec §13, the sunglasses
    /// trust tier). The user's explicit one-bit declaration — there is no glasses detector and the name is
    /// open-ended, so the operator tells us. A `true` here holds every capture in that pass to the matcher's
    /// stricter bar so it can never wave a stranger through. This single toggle governs EVERY pass — both
    /// quick-picks and the custom free-text name. A quick-pick pre-sets it to a sensible default (Sunglasses
    /// -> on, Reading glasses -> off) but the operator can still flip it before the pass starts (tinted
    /// reading glasses, clear "sunglasses" frames). Whatever it reads the instant the pass starts is what we
    /// pass to `beginVariant`. Reset to `false` whenever the picker is dismissed or a pass starts.
    @State private var variantOccludesEyes = false
    /// The quick-pick name the operator has tapped but not yet started (Refs #92). Holds the selection so the
    /// shared eyes-occluded toggle is visible and overridable before the pass begins, instead of a quick-pick
    /// firing on the first tap with a hard-coded answer. `nil` when no quick-pick is selected (the custom
    /// free-text field is the active intent). Cleared once a pass starts or the picker is dismissed.
    @State private var selectedQuickPick: String?
    /// App settings, injected at the app root. Read only by the gated developer readout (compiled out of
    /// release via MYCLICK_DEVELOPER), so the dependency is inert in a public build.
    @EnvironmentObject private var settings: AppSettings
    /// Dismisses the enrolment screen. Backs the leading "Done" toolbar button, which is exactly the
    /// same exit as the back chevron / interactive-swipe — leaving auto-saves the current person via the
    /// `commit()` path, so "Done" just needs to pop. Added because the bare back chevron was the only way
    /// to FINISH, which read as ambiguous next to the trailing "Next person" action.
    @Environment(\.dismiss) private var dismiss

    /// Which set the REVIEW grid is showing (the set selector, feedback item 4), as a set token:
    /// nil = follow the ACTIVE pass (the default whenever review is entered), otherwise the token of an
    /// explicitly chosen set (`Self.baseSetToken` for the bare base set, the variant name for an eyewear
    /// set). A token rather than a bare `String?` so "no explicit choice" and "the base set" stay distinct.
    @State private var selectedSetToken: String?
    /// The slot expanded to a larger look on the review screen (tap-to-expand), or nil when none is.
    /// The Retake action lives on this expanded view and applies to the SELECTED set.
    @State private var expandedPose: EnrolmentPose?

    /// The on-device voice that reads each guided-capture prompt aloud (pose nudge, "Find <name> again",
    /// the get-ready countdown), so the instruction lands by ear when the operator can't see the screen —
    /// especially front-camera self-enrolment. Held for the view's life; activated on appear, fed every
    /// prompt-stream change, deactivated on disappear. Inert when the `spokenPosePrompts` setting is off or
    /// VoiceOver is running. `@State` because it is a reference type that is not an `ObservableObject` (it
    /// publishes nothing the view needs to observe — it only consumes the model's published stream).
    @State private var voice = EnrolmentVoice()

    /// The selector token for the bare base set (its variant is `nil`, which the token must not be).
    private static let baseSetToken = "\u{0000}base"

    /// The width of the frontal smile's dedicated row-4-centre tile under the compass grid — roughly one
    /// grid column so the tenth, frontal, look reads at the same scale as the nine compass cells above it.
    private static let smileCompanionWidth: CGFloat = 104

    /// New-enrolment initialiser. The name starts as a "Member XXXX" default the user can rename inline.
    /// There is no Confirm step — the person is auto-saved on every trigger (see `commit()`); "Next" in the
    /// app bar saves the current person and begins a fresh one without leaving the screen.
    /// `sidecars` is the encrypted face-crop sidecar store each committed capture's aligned matcher crop
    /// is sealed into (ADR-0007); nil disables sidecar persistence (previews/tests).
    init(pipeline: RecognitionPipeline,
         sidecars: CaptureSidecarStoring? = nil,
         isNameTaken: @escaping (String, UUID) -> Bool = { _, _ in false },
         onSave: @escaping (EnrolledPerson) -> Void) {
        _model = StateObject(wrappedValue: EnrolmentModel(pipeline: pipeline, sidecars: sidecars))
        self.isNameTaken = isNameTaken
        self.scopedLookName = ""   // new enrolment has no add-a-look scope; the field below is unused here
        self.singleLookRetakeTarget = nil   // a fresh full sweep greys nothing
        self.onSave = onSave
    }

    /// Recapture initialiser: re-run guided enrolment for an existing person and overwrite their captures.
    /// The id and name are fixed (no rename here — rename lives on the person screen). No "Next" here;
    /// leaving auto-saves the updated captures in place via the existing id (upsert).
    ///
    /// `scopedTo` selects WHICH set to re-record (feedback item 3): `nil` (the default) re-records the bare
    /// base set; a variant name re-records just that eyewear set. Either way every OTHER set is preserved
    /// untouched and merged back, so a recapture replaces only the chosen set — never the old full-overwrite.
    ///
    /// `targetingPose` is the person-card pose-tile tap (item 53): the SINGLE look the operator tapped to redo.
    /// When set, the session redoes EXACTLY that one look and keeps every other look in the set AND every
    /// other set — the identical outcome of a review-grid cell tap — via `seedSingleLookRecapture`, which
    /// seeds the scoped set's existing sweeps back into the grid (so `recapture(pose)` is honoured, not the
    /// empty-harvest no-op) and preserves everything else aside to merge back with NO data loss. When nil the
    /// init runs the WHOLE-SET `scopeRecapture` instead (the "Recapture bare looks" row's redo-them-all).
    /// `addingNewLook` distinguishes the ADD-A-LOOK journey (item 53) from a plain whole-set recapture. When
    /// true the session was scoped to a brand-NEW variant minted with a default name, so the journey's first
    /// screen surfaces that LOOK name under a dashed underline for inline rename (house rule: mint-with-default,
    /// rename inline, no blank form) — committing the edit renames the active variant via the model. A plain
    /// recapture (false) keeps the read-only person name in the app bar, exactly as before.
    init(pipeline: RecognitionPipeline,
         recapturing person: EnrolledPerson,
         scopedTo variant: String? = nil,
         targetingPose: EnrolmentPose? = nil,
         addingNewLook: Bool = false,
         sidecars: CaptureSidecarStoring? = nil,
         onSave: @escaping (EnrolledPerson) -> Void) {
        let m = EnrolmentModel(pipeline: pipeline, existingID: person.id, name: person.name,
                               sidecars: sidecars)
        if let targetingPose {
            // SINGLE-LOOK redo (a card pose-tile tap): seed the scoped set complete + preserve everything
            // else, then drop+hunt just this look. Reuses the review-grid single-slot machinery — no whole-set
            // overwrite, no data loss.
            m.seedSingleLookRecapture(existing: person.captures, variant: variant, pose: targetingPose)
        } else {
            // WHOLE-SET redo (the "Recapture <set> looks" row): re-record every look in the scoped set, keep
            // every OTHER set untouched. The fresh empty-grid harvest, where the finding-10 guard stays intact.
            m.scopeRecapture(existing: person.captures, variant: variant)
        }
        _model = StateObject(wrappedValue: m)
        self.isNameTaken = { _, _ in false }   // same person; their own name is not a clash
        self.addingNewLook = addingNewLook
        // SINGLE-POSE RE-TAKE (item 3): a card tile-tap / contested Re-take passes the one look to redo. When
        // set, the live grid dims + locks every other cell. A whole-set recapture passes nil (greys nothing).
        self.singleLookRetakeTarget = targetingPose
        // Hold the minted scoped name SYNCHRONOUSLY (item 53): `.onAppear` seeds the inline look-name field from
        // THIS, not from the deferred `model.activeVariant`, so the add-a-look first screen shows the minted "New
        // look" ready to edit instead of a blank form. Empty when no variant was scoped (a plain whole-set or
        // base-set recapture), which never reads the field (`addingNewLook` is false there).
        self.scopedLookName = variant ?? ""
        self.onSave = onSave
    }

    private var nameTaken: Bool {
        // Exclude the session's own person id so a re-commit of the same person (after an eyewear-variant
        // pass, on leave, or on Next) never reads its own just-saved record as a name clash and refuses.
        isNameTaken(model.name.trimmingCharacters(in: .whitespacesAndNewlines), model.personID)
    }

    var body: some View {
        VStack(spacing: 0) {
            // TOP: the camera feed (or loud denied / no-input states) in a fixed 3:4 area so framing stays
            // stable across states. During capture the LIVE capture grid overlays the preview here — the same
            // fixed compass the review grid uses (3x3 of head angles + the frontal smile's row-4-centre tile),
            // a filled cell showing its banked thumbnail and an empty cell a dashed target, the active target
            // cell pulsing in lockstep with the spoken cue.
            viewportArea
                .frame(maxWidth: .infinity)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .background(Color.black)
                .clipped()

            // BELOW: the white panel. Everything the operator reads or taps is here, off the face.
            ScrollView {
                controlPanel
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
            }
            .background(Color(.systemBackground))
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { nameField }
            // "Done": finish enrolment and leave the screen. The same exit as the back chevron / swipe-back
            // (leaving auto-saves the current person via `commit()`), surfaced as an explicit, obvious word so
            // FINISHING no longer hides behind the bare back arrow. Always available — there is always a way out.
            ToolbarItem(placement: .navigationBarLeading) {
                Button("Done") { dismiss() }
            }
            // "Next person": save the current person and begin a fresh one, keeping capture armed. Shown only
            // for a NEW enrolment (never recapture) and only once at least one slot is filled — there must be
            // something to save before we move on. Labelled "Next person" (not bare "Next") so it reads as
            // "enrol another", not a wizard step. Compact app-bar action; no bottom buttons.
            if !model.isRecapture && model.thumbnails.count >= 1 {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Next person") { startNextPerson() }
                }
            }
        }
        // DONE-TO-ROOT (#4): when enrolment is reached as a drill-through inside the Clicks flow (hub → My
        // Family → enrolment), an express "Done" pops the whole stack back to the hub in one tap — distinct
        // from the leading "Done" (a one-hop dismiss back to My Family, like the back chevron). Self-hides
        // where no flow host installed the action (the viewfinder's own People → enrolment push, rigs).
        .doneToFlowRoot()
        // Camera powers on for PREVIEW ONLY when the screen appears, with an explicit permission check.
        // Biometric processing stays gated behind the Start button (model.start -> isCapturing).
        .task { await model.powerOnCamera() }
        // Seed the harvest loop's live capture threshold from the persisted setting on appear, then mirror
        // every change so dragging the Settings > Developer slider takes effect immediately — the camera
        // queue reads the model's lock-guarded value each frame, so there is no re-arm.
        .onAppear {
            model.setCaptureThreshold(settings.captureThreshold)
            // Seed the inline LOOK-name field from the minted default the journey was SCOPED to — the
            // `scopedTo` string passed into this view at init (item 53). It MUST seed from this synchronous,
            // in-hand value, NOT from `model.activeVariant`: `scopeRecapture` sets the working variant under the
            // lock synchronously but assigns the published `activeVariant` on a deferred `DispatchQueue.main.async`
            // hop, so at this `.onAppear` that published mirror has NOT landed yet and reads nil — which seeded the
            // field to "" and surfaced the blank form Carl saw (the house-rule violation this fixes). The minted
            // default name is already in hand here (it was passed into `EnrolmentView(scopedTo:)`), so we seed from
            // it directly; `model.activeVariant` then catches up to the same value a runloop later. A later inline
            // rename still commits through `renameActiveVariant` (no Save button).
            if addingNewLook, editedLookName.isEmpty { editedLookName = scopedLookName }
            // Spoken pose prompts (whole guided sweep — initial enrolment and recapture, both cameras).
            // Honour the persisted toggle, then begin a fresh speaking session: `activate` forgets any prior
            // prompt so the first one always speaks, and lazily claims the audio session.
            voice.setEnabled(settings.spokenPosePrompts)
            voice.activate()
            speakCurrentPrompt()
        }
        // Commit the inline LOOK name when its field loses focus (no Save button — house rule).
        .onChange(of: lookNameFocused) { _, focused in
            if addingNewLook, !focused { commitLookName() }
        }
        .onChange(of: settings.captureThreshold) { _, newValue in
            model.setCaptureThreshold(newValue)
        }
        // Spoken pose prompts: mute/unmute live when the Settings toggle flips, without leaving enrolment.
        .onChange(of: settings.spokenPosePrompts) { _, on in
            voice.setEnabled(on)
            if on { voice.activate(); speakCurrentPrompt() }
        }
        // Feed the voice every change in the model's published prompt stream. A prompt is spoken ONCE per
        // distinct change (the pure `SpeechGate` dedupes), with a new pose cancelling/replacing the prior
        // utterance — no per-frame babble. Driving it from `onChange` (not the camera queue) means it only
        // fires when a published value actually changes.
        .onChange(of: model.nudge) { _, _ in speakCurrentPrompt() }
        .onChange(of: model.subjectLockLost) { _, _ in speakCurrentPrompt() }
        .onChange(of: model.countdown) { _, _ in speakCurrentPrompt() }
        .onChange(of: model.name) { _, _ in speakCurrentPrompt() }
        // Auto-save trigger #1 (completion / retake-return): when the flow reaches review — all cells
        // filled, or a re-taken cell refilled — commit the person immediately. Idempotent upsert.
        // Any phase change also resets the review set selector to follow the ACTIVE set and closes an
        // expanded look, so review always opens on the set that just finished.
        .onChange(of: model.phase) { _, newPhase in
            if newPhase == .review { commit() }
            selectedSetToken = nil
            expandedPose = nil
        }
        // Auto-save trigger #2 (leave): the core fix. The back button AND the left-edge back-swipe both end
        // in .onDisappear; commit BEFORE model.stop() zeroes the snapshots, so leaving SAVES the captured
        // person (partials included) instead of discarding it. stop() then zeroes all in-memory snapshots.
        .onDisappear {
            commit()
            model.stop()
            // Stop any in-flight utterance and release the (ducking) audio session as the sweep is left.
            voice.deactivate()
        }
    }

    /// Push the model's CURRENT published prompt signals into the voice coordinator, which resolves them to
    /// a single prompt and speaks it only if it CHANGED from the last spoken one (the `SpeechGate` dedupe).
    /// Called from every prompt-stream `onChange` and once on appear, so the spoken line always tracks the
    /// on-screen one without per-frame chatter.
    private func speakCurrentPrompt() {
        voice.update(countdown: model.countdown,
                     subjectLockLost: model.subjectLockLost,
                     name: model.name,
                     nudge: model.nudge)
    }

    // MARK: - Auto-save (no Confirm button)

    /// The single commit chokepoint every save trigger funnels through. Builds the person from whatever is
    /// currently captured and, if savable, persists it via `onSave` -> `RosterStore.upsert`. Idempotent:
    /// every commit carries the session's stable id, so committing the same person on completion, on Next,
    /// and on leave produces a single roster record (no duplicates).
    ///
    /// New enrolment: PARTIALS are saved (Carl confirmed) — one or more captures is enough; a zero-capture
    /// person yields nil and is never saved. Recapture: the existing person ALREADY has a full template set
    /// on disk and the recapture session starts empty, so a partial commit would overwrite a complete set
    /// with fewer looks — data loss. So recapture commits ONLY when complete (every cell filled), matching
    /// today's behaviour where overwriting was gated on a full set. A part-way recapture that is left keeps
    /// the person's existing captures untouched.
    private func commit() {
        guard !nameTaken else { return }
        let person: EnrolledPerson?
        if model.isRecapture {
            person = model.finishedPerson()   // complete-only: never clobber a full set with a partial
        } else {
            person = model.currentPerson()    // partials allowed for a new enrolment
        }
        guard let person else { return }
        onSave(person)
        model.markSaved()
    }

    /// The "Next" action: save the current person, then begin a fresh one with capture STILL armed (the
    /// camera keeps running, a new stable id + default name are minted, slots clear, phase -> harvesting,
    /// `isCapturing` stays true — no re-Start, no camera re-pick). A light haptic marks the hand-off.
    private func startNextPerson() {
        commit()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        model.beginNextPerson()
    }

    // MARK: - Viewport

    /// The top viewport area, kept deliberately CLEAN. Shows the live feed (or, in review, the picked
    /// slot's wider snapshot would belong on the grid below — the viewport stays the live feed). Loud
    /// denied / no-input states render here too; never a forever-spinner.
    @ViewBuilder
    private var viewportArea: some View {
        ZStack {
            Color.black
            viewport
            // The LIVE capture GRID (replacing the old spatial constellation): the SAME fixed compass the
            // review + person-card grids use — Front dead-centre, every angular look in its 3x3 cell, the
            // frontal smile in its dedicated row-4-centre tile — so capture and review read identically.
            // A filled cell shows its banked thumbnail; an empty cell is a dashed target; the directed
            // ACTIVE target cell pulses (motion-only) in lockstep with the spoken cue. Shown while capturing
            // OR during the get-ready beat (so the dashed grid is already in place when the harvest arms),
            // but never in review (the review grid takes over below) or pre-arm.
            //
            // MIRROR CONVENTION: this live grid lines up with the MIRRORED selfie preview, so it draws the
            // UN-flipped `CompassGrid.orderedCellPoses` ordering (the raw ordering the old constellation used)
            // — NOT the stored-crop grids' `mirroredSlot` flip (#287). The smile tile is centre-column and so
            // flip-invariant either way.
            if showConstellation {
                LiveCaptureGrid(thumbnails: model.thumbnails,
                                windowingPose: model.windowingPose,
                                activeRecaptureSlot: activeRecaptureSlot,
                                activeTargetPose: model.activeTargetPose,
                                lockedTarget: singleLookRetakeTarget,
                                onTapFilled: { model.recapture($0) })
                    .allowsHitTesting(model.isCapturing)
                    .padding(16)
            }
            // One-time get-ready countdown, drawn LARGE and centred over the live preview. Neutral colour,
            // a subtle per-number scale+fade (motion, not colour). No biometric processing runs while this
            // shows — it is a pure framing beat before the harvest arms.
            if let count = model.countdown {
                countdownOverlay(count)
            }
            // Flip-camera affordance during capture (not in review / pre-arm).
            if model.isCapturing && model.phase != .review {
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            Haptics.tap()   // light tap on the camera flip (issue #100)
                            model.flipCamera()
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath.camera")
                                .font(.title3).foregroundStyle(.white).padding(10)
                                .background(.black.opacity(0.35), in: Circle())
                        }
                        .accessibilityLabel("Flip camera")
                        .padding(8)
                    }
                    Spacer()
                }
            }
        }
    }

    /// Whether the live capture grid should overlay the preview right now. Shown while capturing or during
    /// the get-ready beat (the dashed grid is already in place when the harvest arms), and only when the
    /// camera is actually feeding frames — never in review (the review grid takes over) or pre-arm.
    private var showConstellation: Bool {
        guard model.phase != .review else { return false }
        guard model.cameraState == .running || model.cameraState == .starting else { return false }
        return model.isCapturing || model.countdown != nil
    }

    @ViewBuilder
    private var viewport: some View {
        switch model.cameraState {
        case .denied:
            cameraDeniedState
        case .noInput:
            cameraUnavailableState
        case .starting, .running:
            if let img = model.previewImage {
                Image(decorative: img, scale: 1, orientation: .up).resizable().scaledToFill()
            } else {
                startingPlaceholder
            }
        }
    }

    /// The large centred get-ready number over the preview. A small "Get ready" caption sits above it. Each
    /// number scales+fades in (`.id(count)` re-triggers the transition per tick) so the count feels alive —
    /// motion only, a single neutral colour, no colour-coding.
    private func countdownOverlay(_ count: Int) -> some View {
        VStack(spacing: 8) {
            Text("Get ready")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.9))
            Text("\(count)")
                .font(.system(size: 96, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .id(count)   // a fresh identity per number so the transition replays each tick
                .transition(.scale.combined(with: .opacity))
        }
        .shadow(radius: 8)
        .animation(.easeOut(duration: 0.35), value: count)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Get ready, capture starts in \(count)")
    }

    // MARK: - Control panel routing

    @ViewBuilder
    private var controlPanel: some View {
        if model.phase == .review {
            reviewPanel
        } else if model.isCapturing {
            capturePanel
        } else if model.countdown != nil {
            // Get-ready beat: a count is running but biometric processing has NOT started. Show a minimal
            // "Get ready" panel rather than falling back to the camera-choice panel (the camera is already
            // chosen) or the live nudge (no harvest is running yet).
            getReadyPanel
        } else if model.cameraState != .denied && model.cameraState != .noInput {
            chooseCameraPanel
        } else {
            EmptyView()   // the loud message already fills the viewport above
        }
    }

    /// The minimal control-panel state shown WHILE the get-ready countdown runs (after Start, before the
    /// harvest arms). The big number itself is drawn over the preview; this keeps the panel quiet and stops
    /// it flashing the camera-choice panel mid-count. Neutral, no colour.
    private var getReadyPanel: some View {
        VStack(spacing: 14) {
            Text("Get ready...")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(minHeight: 26)
            // The empty capture grid is already overlaid on the preview above, so the panel stays quiet
            // here — no duplicate strip. Just the progress line for the cells still to fill.
            Text(progressText)
                .font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Pre-arm camera choice

    /// Pre-Start gate: pick which camera, then Start. Start is disabled until a camera is chosen. No
    /// colour-coding for selected/unselected — selection reads via fill/weight.
    private var chooseCameraPanel: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                cameraSelector(.myself, title: "Myself", subtitle: "selfie")
                cameraSelector(.inFront, title: "In front of me", subtitle: "rear")
            }

            Button(model.isRecapture ? "Start recapture" : "Start capture") {
                Haptics.shutter()   // firmer "you took the shot" tap as the harvest begins (issue #100);
                                    // #129's continuous harvest replaced the old per-frame shutter button,
                                    // so this Start press is the capture-initiating action the shutter feel
                                    // belongs to now.
                model.start()
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.selectedCamera == nil)
            .opacity(model.selectedCamera == nil ? 0.5 : 1)

            Text(startGuidance)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)

            // Glasses-aware enrolment (Refs #92): make the no-glasses instruction LOUD and UP FRONT for the
            // base set. There is no glasses detector, so this is the only guard against someone defaulting
            // into glasses for their whole base set and silently mislabelling it. For a named eyewear pass
            // we instead tell them to put that eyewear ON and add glare guidance.
            if !model.isRecapture {
                eyewearStartGuidance
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The pre-arm one-liner about what the pass will do. Base set, named variant, and recapture each read
    /// differently so the operator knows exactly what this pass records.
    private var startGuidance: String {
        if addingNewLook {
            // The add-a-look journey RECORDS a new set; it doesn't replace anything (item 53). Honest copy.
            return "We'll catch a few quick looks for this new set — just move naturally."
        }
        if model.isRecapture {
            return "We'll catch a few quick looks and replace the old ones — just move naturally."
        }
        if let variant = model.activeVariant {
            return "We'll catch a few quick looks with \(variant) on — just move naturally."
        }
        return "We'll catch a few quick looks from every angle to learn this face — just move naturally."
    }

    /// The loud, up-front eyewear instruction shown on the pre-arm screen for a NEW enrolment. For the base
    /// set it insists on NO glasses (the canonical recall path); for a named variant it says to put that
    /// eyewear on and tilt to kill lens glare. Neutral, no colour — emphasis carries by weight + an icon.
    @ViewBuilder
    private var eyewearStartGuidance: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "eyeglasses")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if model.isRecordingBaseSet {
                Text("Take this first set with **no glasses on**. You can add glasses or sunglasses as extra looks afterwards.")
                    .font(.footnote)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.secondary)
            } else if let variant = model.activeVariant {
                Text("Put your **\(variant)** on for this set. Tilt your head slightly to keep glare off the lenses.")
                    .font(.footnote)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
    }

    /// One camera-choice chip. Selection is shown by a heavier fill + weight, not by colour.
    private func cameraSelector(_ facing: Facing, title: String, subtitle: String) -> some View {
        let selected = (model.selectedCamera == facing)
        return Button {
            model.selectCamera(facing)
        } label: {
            VStack(spacing: 2) {
                Text(title).font(.subheadline.weight(selected ? .bold : .regular))
                Text("(\(subtitle))").font(.caption2)
            }
            .foregroundStyle(.primary)
            .padding(.vertical, 10).padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemBackground)
                .opacity(selected ? 1.0 : 0.5), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.primary.opacity(selected ? 0.7 : 0.2), lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Capture (harvest + targeted recapture)

    private var capturePanel: some View {
        VStack(spacing: 14) {
            // A single, calm hint — or a blank line to keep the layout height stable so the screen is quiet.
            // While the subject lock is lost past its grace (the trigger is silent until the sustained
            // re-acquisition streak), the line asks for the subject back by name — text only, no colour
            // (house rule: motion/shape/text carry state), taking precedence over any pose nudge.
            Text(model.subjectLockLost ? "Find \(model.name) again…" : (model.nudge ?? " "))
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
                .frame(minHeight: 26)

            // The captured/empty cells live in the capture grid over the preview above (off the panel),
            // so the panel keeps only the running count + the dev readout.
            Text(progressText)
                .font(.footnote).foregroundStyle(.secondary)

            // Developer-only live score readout. Gated behind the EXISTING "Capture quality readout" toggle
            // (settings.showCaptureDebug) AND the MYCLICK_DEVELOPER compile flag, so it is off by default
            // and absent from release builds. Shows the per-frame composite score the harvest loop just
            // computed against the matching slot, beside the live threshold, so Carl can see frames
            // approaching the bar while aiming. Small, neutral, no colour scale; lives in the control panel
            // (off the face). "score --" when no needed slot matches the current pose this frame.
            #if MYCLICK_DEVELOPER
            if settings.showCaptureDebug {
                Text(liveScoreReadout)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            #endif
        }
        .frame(maxWidth: .infinity)
    }

    #if MYCLICK_DEVELOPER
    /// The dev live-score line, e.g. "score 62 / cutoff 50 / blur 3.4ms". The score is the harvest
    /// loop's per-frame composite for the slot the current pose matches (nil -> "--"); the cutoff is
    /// the live capture threshold the slider sets; the blur figure is the last armed frame's
    /// subject-only blur composite cost (absent until the first armed frame). 0...1 values rendered as
    /// 0-100 integers. Neutral, no colour.
    private var liveScoreReadout: String {
        let scoreText = model.liveScore.map { String(Int(($0 * 100).rounded())) } ?? "--"
        let cutoffText = String(Int((settings.captureThreshold * 100).rounded()))
        let blurText = model.blurMillis.map { String(format: " / blur %.1fms", $0) } ?? ""
        return "score \(scoreText) / cutoff \(cutoffText)\(blurText)"
    }
    #endif

    private var activeRecaptureSlot: EnrolmentPose? {
        if case .recapturing(let pose) = model.phase { return pose }
        return nil
    }

    private var progressText: String {
        if case .recapturing(let pose) = model.phase {
            return "Re-taking \(pose.label.lowercased())"
        }
        let count = "\(model.thumbnails.count) of \(EnrolmentModel.allPoses.count) looks"
        // During an eyewear-variant pass, name the variant so the operator knows these looks are the
        // eyewear set (Refs #92). The base set reads plainly.
        if let variant = model.activeVariant {
            return "\(variant.capitalized) — \(count)"
        }
        return count
    }

    // MARK: - Review

    /// The review grid: each filled slot's WIDER context snapshot, with a dashed marker for the matcher
    /// crop and the capture score. Tap a slot to redo just that one. No bottom buttons — the person is
    /// already saved (auto-save on reaching review), and leaving or "Next" (app bar) re-commit idempotently.
    /// Just the grid, so the review screen fits without scrolling.
    private var reviewPanel: some View {
        VStack(spacing: 18) {
            Text(reviewHeading)
                .font(.footnote).foregroundStyle(.secondary)

            // The set selector (feedback item 4): one chip per set recorded this session — "Bare" plus
            // each eyewear variant — switching which set's grid is shown below. Hidden while the session
            // has only one set (nothing to switch). Selection reads via fill/weight, never colour.
            if model.reviewSets.count > 1 {
                setSelectorRow
            }

            // The review grid adopts the SHARED compass ordering (Carl item 54): Front dead-centre, every
            // other look in its geometric 3x3 cell (`CompassGrid.orderedCellPoses`), no shuffle — the
            // IDENTICAL law the person card's pose-grid uses, so a look sits in the same place on both
            // surfaces. (Before this, the grid iterated raw pose order, which put Front top-left and
            // scattered the rest.) The frontal `smile` gets its own dedicated row-4-centre tile below the
            // compass, since a 3x3 holds only the nine angular cells and the smile is the tenth, frontal, look.
            // The review grid renders STORED true-orientation snapshots, so it adopts the L/R-MIRRORED ordering
            // (#287): each crop lands in the cell matching its real gaze (an up-right look sits top-LEFT), the
            // same flip the person card uses, so the two stored-crop surfaces agree. The crop, its stored pose
            // label, and the tap-to-expand/retake binding are unchanged — only the cell position is flipped, and
            // only on this stored-crop surface; the live capture overlay keeps its un-flipped mirror-matched ring.
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                      spacing: 14) {
                ForEach(CompassGrid.orderedCellPosesMirrored) { pose in
                    ReviewThumb(pose: pose,
                                review: reviewSnapshot(for: pose),
                                devStat: selectedSetIsActive ? devWindowStat(for: pose) : nil) {
                        expandedPose = pose   // tap-to-expand; Retake lives on the expanded look
                    }
                }
            }
            // The frontal smile's DEDICATED tile, row 4 centre — directly beneath the 3x3 (the tenth look,
            // its own tile per CompassGrid, never co-resident with the centre — see above).
            HStack {
                Spacer()
                ReviewThumb(pose: CompassGrid.smilePose,
                            review: reviewSnapshot(for: CompassGrid.smilePose),
                            devStat: selectedSetIsActive ? devWindowStat(for: CompassGrid.smilePose) : nil) {
                    expandedPose = CompassGrid.smilePose
                }
                .frame(width: Self.smileCompanionWidth)
                Spacer()
            }
            // The expanded look: the chosen slot's wider snapshot, larger, with its score and the
            // per-pose Retake for the SELECTED set (a non-active set's redo swaps that set active and
            // re-enters capture scoped to it).
            .sheet(item: $expandedPose) { pose in
                expandedLookSheet(pose)
            }

            // Glasses-aware enrolment (Refs #92): after the base set, offer to ADD named eyewear variants —
            // each one re-runs the same six looks wearing that eyewear and APPENDS its templates (recall for
            // free, since the matcher takes the max cosine over the whole set). Not offered for recapture
            // (which overwrites an existing person's full set in place).
            if !model.isRecapture {
                eyewearVariantSection
            }

            // DEV-ONLY per-person window summary, behind the SAME gate as the live score readout
            // (MYCLICK_DEVELOPER + the "Capture quality readout" toggle). Off by default and absent from
            // release builds; when off the review screen is unchanged. Neutral caption, no colour.
            #if MYCLICK_DEVELOPER
            if settings.showCaptureDebug, let summary = windowSummary {
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            // PER-LOOK set-cohesion readout (#282, Signal A) — behind the SAME gate as the capture-quality
            // readout (MYCLICK_DEVELOPER + the "Capture quality readout" toggle). One line per look ("Cohesion
            // — base 0.612"), plus a pooled cross-look number as a secondary "how different are the looks"
            // diagnostic. No gate, no threshold, no blocking — a display-only number off the model's already-
            // computed per-look readout. Off by default and absent from release; the review screen is unchanged
            // when off.
            if settings.showCaptureDebug, let cohesion = cohesionReadout {
                Text(cohesion)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            #endif

            if nameTaken {
                Text("Name already in use").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The review-grid heading, naming the SELECTED set when it isn't the plain bare one so the operator
    /// always knows which set's looks the grid is showing.
    private var reviewHeading: String {
        if let variant = selectedSetVariant {
            return "\(variant.capitalized) — tap a look to see it up close"
        }
        return "Tap a look to see it up close"
    }

    // MARK: - Review set selector (feedback item 4)

    /// The variant of the set the review grid is showing: the explicit chip choice when one was made,
    /// otherwise the ACTIVE pass (the default whenever review is entered). `nil` = the bare base set.
    private var selectedSetVariant: String? {
        guard let token = selectedSetToken else { return model.activeVariant }
        return token == Self.baseSetToken ? nil : token
    }

    /// Whether the selected set IS the active pass (whose snapshots live in the model's live stores; a
    /// banked set's snapshots come from the banked mirrors instead).
    private var selectedSetIsActive: Bool { selectedSetVariant == model.activeVariant }

    /// The selected set's review snapshot for one slot: the live store for the active pass, the banked
    /// mirror for any other recorded set.
    private func reviewSnapshot(for pose: EnrolmentPose) -> SlotReview? {
        selectedSetIsActive ? model.review(for: pose)
                            : model.bankedReview(for: pose, variant: selectedSetVariant)
    }

    /// The display name of a set: "Bare" for the base set, the user-given variant name (first letter
    /// uppercased, the rest as typed) otherwise. Delegates to the SHARED chip component so the wording
    /// can never drift between the review selector and the person card (item 8's unification).
    private static func setDisplayName(_ variant: String?) -> String {
        SetChipRow.displayName(variant)
    }

    /// One chip per set recorded this session — the SHARED `SetChipRow` (also the person card's set
    /// switcher). Selection reads via fill/weight (house rule: no colour-coding); tapping switches the
    /// grid to that set.
    private var setSelectorRow: some View {
        SetChipRow(variants: model.reviewSets, selected: selectedSetVariant) { variant in
            selectedSetToken = variant ?? Self.baseSetToken
        }
    }

    /// The expanded look (tap-to-expand on the review grid): the slot's wider context snapshot drawn
    /// large, its score, and the per-pose Retake applying to the SELECTED set. Retaking a non-active
    /// set's pose swaps that set back in as the active pass and re-enters capture scoped to it (the
    /// model's existing recapture machinery); the selector then follows the active set again.
    private func expandedLookSheet(_ pose: EnrolmentPose) -> some View {
        let snapshot = reviewSnapshot(for: pose)
        return VStack(spacing: 16) {
            Text("\(Self.setDisplayName(selectedSetVariant)) — \(pose.label.lowercased())")
                .font(.headline)
                .padding(.top, 20)

            if let snapshot {
                Image(decorative: snapshot.image, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 24)
                if snapshot.score >= 0 {
                    Text("Quality \(Int((snapshot.score * 100).rounded()))")
                        .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
            } else {
                Text("No snapshot for this look.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Button {
                let variant = selectedSetVariant
                expandedPose = nil
                selectedSetToken = nil   // follow the active set into (and back out of) the redo
                model.retake(pose, inSet: variant)
            } label: {
                Label("Re-take this look", systemImage: "arrow.triangle.2.circlepath.camera")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 24)

            Button("Close") { expandedPose = nil }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
        }
        .presentationDetents([.medium])
    }

    // MARK: - Eyewear variants (review screen, Refs #92)

    /// The review-screen affordance to add named eyewear variants. Collapsed it's a single "Add glasses or
    /// sunglasses" button; expanded it shows quick-pick chips for the common cases plus a free-text field so
    /// any eyewear can be named (Carl's ask: reading glasses AND "NASA sunglasses" are separate variants).
    /// Choosing one starts an additive six-look pass wearing that eyewear — the base set stays untouched.
    @ViewBuilder
    private var eyewearVariantSection: some View {
        VStack(spacing: 10) {
            // Variants already recorded this session, so the operator sees what's banked (base is implicit).
            if !model.completedVariants.isEmpty {
                Text("Added: " + model.completedVariants.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if addingVariant {
                eyewearVariantPicker
            } else {
                Button {
                    Haptics.tap()
                    variantOccludesEyes = false   // start each entry from the safe default (eyes visible)
                    selectedQuickPick = nil       // nothing pre-selected; the operator picks or types next
                    addingVariant = true
                } label: {
                    Label(model.completedVariants.isEmpty ? "Add glasses or sunglasses"
                                                           : "Add another eyewear look",
                          systemImage: "eyeglasses")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
            }

            Text("Wears glasses sometimes? Add each pair as an extra set of looks — recognition then works whether they have them on or not.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .padding(.top, 4)
    }

    /// The expanded picker: quick-pick chips for the two common variants plus a free-text field for any custom
    /// eyewear name. A quick-pick is hidden once that name is already recorded. Tapping a quick-pick SELECTS it
    /// (pre-setting the shared eyes-occluded toggle to that pick's sensible default) rather than firing the
    /// pass outright, so the operator can see and override the toggle first; "Start" then begins the pass with
    /// whatever the toggle currently reads. Starting a variant collapses the picker and clears the field.
    private var eyewearVariantPicker: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(Self.quickVariantNames, id: \.self) { suggestion in
                    if !model.isVariantNameTaken(suggestion) {
                        let isSelected = selectedQuickPick == suggestion
                        Button {
                            selectQuickPick(suggestion)
                        } label: {
                            Text(suggestion)
                                .font(.subheadline)
                                .fontWeight(isSelected ? .semibold : .regular)
                                .padding(.vertical, 8).padding(.horizontal, 12)
                                .frame(maxWidth: .infinity)
                                .background(Color(.secondarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(isSelected ? Color.accentColor : .clear,
                                                      lineWidth: isSelected ? 2 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("Name another (e.g. ski goggles)", text: $customVariantName)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.done)
                    // Typing a custom name is its own intent — drop any quick-pick selection so the toggle
                    // and "Add" govern the custom pass.
                    .onChange(of: customVariantName) { _, newValue in
                        if !newValue.isEmpty { selectedQuickPick = nil }
                    }
                    .onSubmit { startVariant(customVariantName, occludesEyes: variantOccludesEyes) }
                Button("Add") { startVariant(customVariantName, occludesEyes: variantOccludesEyes) }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedQuickPick != nil || !canAddCustomVariant)
            }

            // The eyes-occluded declaration — one toggle for EVERY pass (quick-pick or custom name). No glasses
            // detector + an open-ended name ("ski goggles", "NASA sunglasses") means the operator tells us. A
            // quick-pick pre-sets it (Sunglasses on, Reading glasses off) but it stays overridable. ON holds
            // this pass to the matcher's stricter bar so a sunglasses template can't wave a stranger through
            // (spec §13).
            Toggle(isOn: $variantOccludesEyes) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("These cover the eyes (sunglasses)").font(.subheadline)
                    Text("Held to a stricter match so they never recognise the wrong person.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }

            if isCustomVariantDuplicate {
                Text("That eyewear is already added").font(.caption).foregroundStyle(.secondary)
            }

            // The start button for a selected quick-pick — begins the pass with whatever the toggle reads now.
            if let quickPick = selectedQuickPick {
                Button("Start \(quickPick)") {
                    startVariant(quickPick, occludesEyes: variantOccludesEyes)
                }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
            }

            Button("Cancel") {
                addingVariant = false
                customVariantName = ""
                variantOccludesEyes = false
                selectedQuickPick = nil
            }
            .font(.footnote)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }

    /// Select a quick-pick (or deselect it if already selected) and pre-set the shared eyes-occluded toggle to
    /// that pick's sensible default — Sunglasses on, Reading glasses off (spec §13) — leaving it overridable.
    /// Selecting clears any half-typed custom name so the two intents don't conflict.
    private func selectQuickPick(_ name: String) {
        Haptics.tap()
        if selectedQuickPick == name {
            selectedQuickPick = nil
            return
        }
        selectedQuickPick = name
        customVariantName = ""
        variantOccludesEyes = Self.quickPickOccludesEyes(name)
    }

    /// The common eyewear quick-picks offered first. Free text covers everything else.
    private static let quickVariantNames = ["Reading glasses", "Sunglasses"]

    /// Whether a quick-pick name covers the eyes (spec §13, the sunglasses trust tier). "Sunglasses"
    /// does; "Reading glasses" (eyes still visible) does not. Only the two built-in quick-picks pass
    /// through here — any custom name uses the explicit `variantOccludesEyes` toggle instead, never a
    /// name-sniff, because the free-text name is open-ended.
    private static func quickPickOccludesEyes(_ name: String) -> Bool {
        name.caseInsensitiveCompare("Sunglasses") == .orderedSame
    }

    private var trimmedCustomVariant: String {
        customVariantName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var isCustomVariantDuplicate: Bool {
        !trimmedCustomVariant.isEmpty && model.isVariantNameTaken(trimmedCustomVariant)
    }
    private var canAddCustomVariant: Bool {
        !trimmedCustomVariant.isEmpty && !isCustomVariantDuplicate
    }

    /// Start an additive eyewear-variant pass under `name`: commit the just-finished pass first (so its
    /// templates are banked to disk before the slots clear), then hand off to the model, collapse the picker,
    /// and clear the field. `occludesEyes` is the user's explicit eyes-covered declaration (spec §13, the
    /// sunglasses trust tier) — `true` holds every capture in this pass to the matcher's stricter bar. A
    /// no-op on a blank/duplicate name (the model guards too).
    private func startVariant(_ name: String, occludesEyes: Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !model.isVariantNameTaken(trimmed) else { return }
        commit()   // persist the base/previous pass before its slots are cleared for the new variant
        Haptics.tap()
        model.beginVariant(named: trimmed, occludesEyes: occludesEyes)
        addingVariant = false
        customVariantName = ""
        variantOccludesEyes = false
        selectedQuickPick = nil
    }

    /// The DEV per-slot window stat to hand a `ReviewThumb`, or nil when the readout is off / not a dev build.
    /// Returning nil keeps the thumbnail's existing committed-score badge unchanged for end users.
    private func devWindowStat(for pose: EnrolmentPose) -> WindowStat? {
        #if MYCLICK_DEVELOPER
        return settings.showCaptureDebug ? model.windowStat(for: pose) : nil
        #else
        return nil
        #endif
    }

    #if MYCLICK_DEVELOPER
    /// A one-line per-person summary across the filled slots' window stats, e.g.
    /// "4 of 6 better than first frame - avg +12, best +23" (avg/best of the uplifts as 0-100 points; count
    /// of slots whose window beat its seed). nil when no slot has a stat yet. Dev display only — neutral
    /// caption, no colour. Uplifts are the in-memory seed-vs-best deltas; nothing here is persisted.
    private var windowSummary: String? {
        let stats = EnrolmentModel.allPoses.compactMap { model.windowStat(for: $0) }
        guard !stats.isEmpty else { return nil }
        let improvedCount = stats.filter(\.improved).count
        let uplifts = stats.map { Int(($0.uplift * 100).rounded()) }
        let avgUplift = uplifts.reduce(0, +) / uplifts.count   // integer-point average
        let bestUplift = uplifts.max() ?? 0
        return "\(improvedCount) of \(stats.count) better than first frame - avg +\(avgUplift), best +\(bestUplift)"
    }

    /// The DEV per-look set-cohesion readout (#282, Signal A): the model's per-look numbers as a headline
    /// ("Cohesion — base 0.612 · reading glasses 0.588"), with the POOLED cross-look number appended as a
    /// secondary "how different are the looks" diagnostic when more than one look is on file. nil before review
    /// is entered (no numbers yet). A look with fewer than two captures reads "n/a". Display-only; the value is
    /// computed once by the model at review entry and only ever shown behind the dev gate.
    private var cohesionReadout: String? {
        let perLook = model.setCohesionPerLook
        guard !perLook.isEmpty else { return nil }
        let headline = "Cohesion — " + perLook.map(\.line).joined(separator: " · ")
        guard perLook.count > 1 else { return headline }
        let pooled = SetCohesionReadout.fmt(model.pooledCohesion)
        return headline + "\nAcross looks \(pooled)"
    }
    #endif

    // MARK: - Shared pieces

    /// The measured rendered width of the editable name text, so the dashed underline below it HUGS the name
    /// (item 3) instead of spanning a fixed 150pt that overshoots a short name. Seeded to a small non-zero
    /// width so the dash never collapses to nothing on the first frame before the measurement lands; it then
    /// tracks the live text width as the name is typed. Both the inline-name fields write into this via a
    /// width-reading background (`NameWidthKey`); the underline reads it back.
    @State private var nameUnderlineWidth: CGFloat = 80

    private var nameField: some View {
        VStack(spacing: 1) {
            if addingNewLook {
                // ADD-A-LOOK journey (item 53): the FIRST screen surfaces the minted default LOOK name under a
                // dashed underline so it is renamable inline — never a blank form, never a Save button (house
                // rule). Committing renames the active variant in the model, so every capture this pass goes on
                // to record is tagged with the chosen name. The person's name lives on the person card, not here.
                TextField("", text: $editedLookName)
                    .multilineTextAlignment(.center)
                    .font(.headline)
                    .textFieldStyle(.plain)
                    .fixedSize()
                    .focused($lookNameFocused)
                    .submitLabel(.done)
                    .onSubmit { commitLookName() }
                    .accessibilityIdentifier("look-name-field")
                    .background(nameWidthReader)
                // The dash hugs the name TEXT's width (item 3): pinned to the measured name width and, sitting in
                // the centre-aligned VStack with the centred text above it, left-aligns to the name's first
                // character. Only the dash WIDTH changes — the layout column is untouched.
                DashedUnderline().frame(width: nameUnderlineWidth)
            } else if model.isRecapture {
                Text(model.name).font(.headline)
            } else {
                TextField("", text: $model.name)
                    .multilineTextAlignment(.center)
                    .font(.headline)
                    .textFieldStyle(.plain)
                    .fixedSize()
                    .focused($personNameFocused)
                    .background(nameWidthReader)
                DashedUnderline().frame(width: nameUnderlineWidth)
            }
        }
        .onPreferenceChange(NameWidthKey.self) { width in
            // Track the live text width as the name is typed; clamp to a small floor so the dash never vanishes.
            nameUnderlineWidth = max(width, 24)
        }
        // #5 — AUTO-FOCUS ON CREATE. Two mutually-exclusive create paths, each one-shot:
        //   • ADD-A-LOOK journey — focus + select-all the minted look name ("New look") so the operator
        //     types straight over it.
        //   • NEW ENROLMENT — focus + select-all the minted person name ("Member XXXX") for the same reason.
        // A plain recapture shows a read-only name and gets neither. Never re-fires (separate latches).
        .autoFocusSelectAllOnCreate(addingNewLook,
                                    focus: $lookNameFocused, didRun: $didAutoFocusLookName)
        .autoFocusSelectAllOnCreate(!addingNewLook && !model.isRecapture,
                                    focus: $personNameFocused, didRun: $didAutoFocusPersonName)
    }

    /// A transparent overlay that publishes the rendered name text's width up to `nameField` via `NameWidthKey`,
    /// so the dashed underline can match it. Because the `TextField` carries `.fixedSize()`, this background is
    /// exactly the text's rendered width — measuring it gives the dash the same hug-the-text width.
    private var nameWidthReader: some View {
        GeometryReader { geo in
            Color.clear.preference(key: NameWidthKey.self, value: geo.size.width)
        }
    }

    /// Commit the edited LOOK name on the add-a-look journey (item 53): rename the active variant in the model
    /// (so the pass tags its captures with the chosen name), reverting a blank/unchanged edit. The model
    /// refuses a name that already names another of this person's sets, so a clash silently keeps the prior
    /// name and the field reverts to it — no blank form, no silent merge.
    private func commitLookName() {
        let trimmed = editedLookName.trimmingCharacters(in: .whitespacesAndNewlines)
        // A blank/whitespace edit reverts to the name the pass is actually recording under — `model.activeVariant`
        // once its deferred assignment has landed, else the synchronous minted `scopedLookName` (never to empty, so
        // the field can never fall back to a blank form even if a clear happens before the async hop lands).
        guard !trimmed.isEmpty else { editedLookName = model.activeVariant ?? scopedLookName; return }
        model.renameActiveVariant(to: trimmed)
        // Follow whatever the model accepted (a refused clash leaves the prior name) so the field never shows a
        // name the pass isn't actually recording under.
        editedLookName = model.activeVariant ?? trimmed
    }

    private var startingPlaceholder: some View {
        VStack(spacing: 12) {
            ProgressView().tint(.white)
            Text("Starting camera...")
                .font(.subheadline).foregroundStyle(.white.opacity(0.85))
        }
    }

    /// Loud "camera access needed" state with an open-Settings button. Fail loud — no silent fallbacks.
    private var cameraDeniedState: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill")
                .font(.system(size: 40)).foregroundStyle(.white.opacity(0.85))
            Text("Camera access needed")
                .font(.headline).foregroundStyle(.white)
            Text("myClick needs the camera to learn a face. Turn it on in Settings to enrol.")
                .font(.subheadline).multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.85)).padding(.horizontal, 28)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
        }
    }

    /// Loud "no camera" state — same fail-loud posture as denied, different cause.
    private var cameraUnavailableState: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40)).foregroundStyle(.white.opacity(0.85))
            Text("Camera unavailable")
                .font(.headline).foregroundStyle(.white)
            Text("myClick couldn't start the camera on this device, so enrolment can't run here.")
                .font(.subheadline).multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.85)).padding(.horizontal, 28)
        }
    }
}

// MARK: - Live capture grid

/// The LIVE capture grid over the preview during capture (replacing the old angular constellation). It is
/// the SAME fixed compass the review + person-card grids use — a rigid 3x3 of head angles (Front dead-centre,
/// `CompassGrid.orderedCellPoses` row-major) with the frontal smile in its DEDICATED row-4-centre tile — so
/// what the operator fills here lands in the same place they review it. A FILLED cell shows its banked
/// thumbnail; an EMPTY cell is a dashed target; the directed ACTIVE target cell pulses (motion-only). The
/// grid NEVER re-flows: a hole is a visible coverage gap that keeps its slot.
///
/// MIRROR CONVENTION (item 1): this grid lines up with the MIRRORED selfie preview, so it draws the
/// UN-flipped `orderedCellPoses` ordering — the raw ordering the old constellation used, NOT the stored-crop
/// grids' `mirroredSlot` flip (#287). The smile tile is centre-column and so flip-invariant regardless.
///
/// PULSE (item 2): the active target cell — and the smile tile when smile is the target — pulses off the
/// SAME `activeTargetPose` the model publishes to drive the voice cue (and, on a redo, off the recapture
/// slot / windowing pose). Flash and spoken cue move in lockstep because they read one model signal.
///
/// GREY-OUT (item 3): when `lockedTarget` is set (a single-pose re-take entered via a card tile-tap /
/// contested Re-take), every cell EXCEPT that one look dims + locks (reduced opacity, monochrome), with the
/// pulse on the live one. The smile tile obeys the same rule. A normal full sweep passes nil — nothing greys.
///
/// No colour anywhere: filled vs dashed, the pulse motion, and the dim all carry state. Works identically in
/// both orientations — it is a plain grid (no edge-anchored geometry) and the pulse is a `scaleEffect`.
private struct LiveCaptureGrid: View {
    let thumbnails: [EnrolmentPose: CGImage]
    let windowingPose: EnrolmentPose?
    let activeRecaptureSlot: EnrolmentPose?
    /// DIRECTED CAPTURE (item C): the single active target the sweep is currently asking for. Its cell pulses
    /// (motion-only) as the voice-off cue the operator follows; nil during review/recapture (the recapture
    /// pulse comes from `activeRecaptureSlot`).
    let activeTargetPose: EnrolmentPose?
    /// SINGLE-POSE RE-TAKE (item 3): the one look this session is locked to, or nil for a full sweep. When
    /// set, every OTHER cell (incl. the smile tile) dims + locks; only this one is live.
    let lockedTarget: EnrolmentPose?
    let onTapFilled: (EnrolmentPose) -> Void

    /// Three flexible columns — the SAME shape the review + person-card grids use.
    private static let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]
    /// The smile tile's width under the grid — roughly one column so the tenth, frontal, look reads at the
    /// same scale as the nine cells above it.
    private static let smileTileWidth: CGFloat = 96

    var body: some View {
        VStack(spacing: 10) {
            // The 3x3 of head angles, un-flipped (live mirror convention). Each cell at its fixed slot.
            LazyVGrid(columns: Self.columns, spacing: 10) {
                ForEach(CompassGrid.orderedCellPoses) { pose in
                    cell(for: pose)
                }
            }
            // The smile's dedicated tile, row 4 centre — directly below the 3x3 (centre-column, flip-invariant).
            HStack {
                Spacer()
                cell(for: CompassGrid.smilePose)
                    .frame(width: Self.smileTileWidth)
                Spacer()
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: thumbnails.count)
    }

    /// Whether `pose` is the one look the sweep is asking for right now — the cell that pulses. The directed
    /// active target, the open best-of-window's slot, and the active recapture slot all map to the same single
    /// cue (when on-angle, the active target IS the windowing pose, so the same cell keeps pulsing seamlessly).
    private func isActive(_ pose: EnrolmentPose) -> Bool {
        windowingPose == pose || activeRecaptureSlot == pose || activeTargetPose == pose
    }

    /// Whether `pose` is dimmed + locked (item 3): a single-pose re-take greys every cell except its target.
    /// nil `lockedTarget` (a full sweep) greys nothing.
    private func isLocked(_ pose: EnrolmentPose) -> Bool {
        guard let lockedTarget else { return false }
        return pose != lockedTarget
    }

    private func cell(for pose: EnrolmentPose) -> some View {
        LiveCaptureCell(pose: pose,
                        image: thumbnails[pose],
                        isPulsing: isActive(pose) && !isLocked(pose),
                        isLocked: isLocked(pose),
                        onTap: { onTapFilled(pose) })
    }
}

/// One cell of the live capture grid. Empty = a faint dashed rounded square labelling the look it wants
/// (icon + label); filled = the captured thumbnail (appears with a subtle scale/fade, not a colour change),
/// tappable to re-take just that cell. The cell pulses quietly while it is the active target / locking in /
/// being re-taken. When `isLocked` (a single-pose re-take's non-target cell), it dims and stops responding to
/// taps. Filled/empty/active/locked are carried by thumbnail presence, dash, motion, and opacity — never
/// colour. A dark scrim behind each cell keeps it legible over a bright preview without adding colour.
private struct LiveCaptureCell: View {
    let pose: EnrolmentPose
    let image: CGImage?
    /// Quiet pulse driver (motion-only, no colour): true while this cell is the look that matters right now —
    /// the directed active target, the active recapture target, or the open best-of-window's slot.
    let isPulsing: Bool
    /// Item 3 dim+lock: true for every non-target cell during a single-pose re-take. Dims the cell and
    /// disables its tap so only the one live look can be acted on.
    let isLocked: Bool
    let onTap: () -> Void

    private let side: CGFloat = 64
    /// The opacity a locked (single-pose re-take non-target) cell dims to — visible but plainly inert.
    private static let lockedOpacity: Double = 0.18

    var body: some View {
        Group {
            if let image {
                // Filled: the captured thumbnail. Tappable to re-take this one cell (unless locked).
                Button(action: onTap) {
                    Image(decorative: image, scale: 1, orientation: .up)
                        .resizable()
                        .scaledToFill()
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(.white.opacity(0.85), lineWidth: 1.5)
                        )
                        .transition(.scale.combined(with: .opacity))
                }
                .buttonStyle(.plain)
                .disabled(isLocked)
                .accessibilityLabel("\(pose.label) captured. Tap to re-take.")
            } else {
                // Empty: a dashed placeholder — the house "to-be-filled" affordance.
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.black.opacity(0.28))
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .foregroundStyle(.white.opacity(0.9))
                    VStack(spacing: 2) {
                        Image(systemName: pose.iconName).font(.footnote)
                        Text(pose.label).font(.system(size: 8))
                    }
                    .foregroundStyle(.white.opacity(0.9))
                }
                .frame(width: side, height: side)
                .accessibilityLabel("\(pose.label) not captured yet")
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: .infinity)
        // Item 3: a single-pose re-take dims every non-target cell (opacity, monochrome — no colour).
        .opacity(isLocked ? Self.lockedOpacity : 1.0)
        .animation(.easeInOut(duration: 0.25), value: isLocked)
        // A quiet pulsing scale marks the active target / re-take / locking-in look. Motion (not colour),
        // orientation-agnostic. Driven by the SAME model signal as the voice cue, so flash + spoken cue move
        // together (item 2).
        .scaleEffect(isPulsing ? 1.1 : 1.0)
        .animation(isPulsing
                   ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true)
                   : .default,
                   value: isPulsing)
    }
}

// MARK: - Review thumbnail

/// One look on the review grid. Shows the WIDER context snapshot with a DASHED rectangle marking where
/// the matcher crop sits, and a small neutral score badge (the stored capture score, 0-100). Tappable to
/// re-take that look. Score is a live tuning readout — small, no colour scale.
///
/// `devStat` is the DEV-ONLY best-of-window instrumentation. It is non-nil ONLY when the MYCLICK_DEVELOPER
/// build flag AND the "Capture quality readout" toggle are both on (set at the call site); otherwise the
/// thumbnail shows exactly the existing committed-score badge. When present it REPLACES that badge with a
/// compact "seed -> best" readout so we can see how often the window beat the first frame. Display-only.
private struct ReviewThumb: View {
    let pose: EnrolmentPose
    let review: SlotReview?
    /// DEV display state only (see type doc). nil in release / when the readout toggle is off.
    let devStat: WindowStat?
    let onRetake: () -> Void

    var body: some View {
        Button(action: onRetake) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(style: StrokeStyle(lineWidth: 1.5, dash: review == nil ? [4, 3] : []))
                        .foregroundStyle(.secondary)

                    if let review {
                        GeometryReader { geo in
                            ZStack(alignment: .topLeading) {
                                Image(decorative: review.image, scale: 1, orientation: .up)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .clipped()

                                // Dashed marker for the matcher crop, mapped from snapshot pixel space into
                                // the displayed (scaledToFill) frame. A faithful approximation of the
                                // aligned-crop extent (eye-alignment may rotate/scale it slightly).
                                matcherMarker(in: geo.size, review: review)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        Image(systemName: pose.iconName).font(.title3).foregroundStyle(.secondary)
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    if let devStat {
                        // DEV readout: the half-second window's seed -> best, e.g. "62 -> 78" (or "62 -> 62"
                        // when the first frame stayed the winner). Replaces the committed-score badge while
                        // the readout toggle is on. Small, neutral, no colour.
                        Text("\(Self.score100(devStat.seed)) -> \(Self.score100(devStat.best))")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(5)
                    } else if let review {
                        Text("\(Self.score100(review.score))")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(5)
                    }
                }

                Text(pose.label).font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    /// Draw the matcher-crop rectangle via the SHARED marker (`MatcherCropMarker`), so the in-session
    /// review and the roster gallery can never drift. `review.matcherRect` is in the snapshot's pixel
    /// coordinates; the snapshot is shown `scaledToFill`, so the marker maps with the fill transform.
    private func matcherMarker(in displaySize: CGSize, review: SlotReview) -> some View {
        MatcherCropMarker(rect: review.matcherRect,
                          imageSize: CGSize(width: review.image.width, height: review.image.height),
                          displaySize: displaySize,
                          fill: true)
    }

    /// A 0...1 score rendered as a 0-100 integer; "--" for the -1 unknown sentinel.
    private static func score100(_ s: Double) -> String {
        guard s >= 0 else { return "--" }
        return String(Int((s * 100).rounded()))
    }
}

/// Carries the rendered name-text width up from the name field's width-reading background to `nameField`, so
/// the dashed underline can be sized to HUG the name (item 3) rather than spanning a fixed width. `max` keeps
/// the largest reported width when more than one reader is present.
private struct NameWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A thin dashed horizontal line — the inline-edit affordance under the name.
struct DashedUnderline: View {
    var body: some View {
        GeometryReader { geo in
            Path { p in
                p.move(to: CGPoint(x: 0, y: geo.size.height / 2))
                p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height / 2))
            }
            .stroke(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            .foregroundStyle(.secondary)
        }
        .frame(height: 1)
    }
}

// MARK: - Inline-name dash hug (item 3, shared)

/// Carries the rendered width of an inline-editable name's TEXT up to its container, so the dashed
/// underline below it can HUG the name (item 3) instead of spanning a hard-coded width that overshoots
/// a short name. The SHARED key behind `EnrolmentView`'s own `NameWidthKey` pattern — the Click /
/// Roster / Premises inline-rename fields all read it back the same way. `max` keeps the largest
/// reported width when more than one reader is present.
struct InlineNameWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension View {
    /// Publish this view's rendered width up via `InlineNameWidthKey`. Apply to a name `TextField`
    /// carrying `.fixedSize()` so the measured width is exactly the text's rendered width — then pin a
    /// `DashedUnderline` to the value read back through `.onPreferenceChange(InlineNameWidthKey.self)`,
    /// and the dash hugs the name. A transparent background, so it changes nothing the field draws.
    func measuresInlineNameWidth() -> some View {
        background(
            GeometryReader { geo in
                Color.clear.preference(key: InlineNameWidthKey.self, value: geo.size.width)
            }
        )
    }
}
