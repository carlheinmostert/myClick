import SwiftUI
import AVFoundation
import CoreGraphics
import QuartzCore
import UIKit
import RecognitionKit
#if MYCLICK_DEVELOPER
import os
#endif

/// Continuous-harvest enrolment.
///
/// The camera runs the whole time. Every live frame is checked (on the camera queue) for a single
/// face; the composite capture-quality score (RecognitionKit's `CaptureQualityScorer`:
/// `poseQuality * imageQuality * smileFactor`) is computed against the candidate slot's target angles.
///
/// Capture is BEST-OF-WINDOW, not first-fit. When a still-empty slot's pose is satisfied AND the score
/// clears the capture threshold (with a light stability streak so one fluke frame can't START a window),
/// the qualifying frame does NOT lock the slot — it opens a short, bounded capture WINDOW
/// (`captureWindow` seconds) for that slot. While the window is open every further qualifying frame is
/// scored with the same cheap composite and the BEST-scoring frame's pixels are kept in memory (replacing
/// the previous best only when strictly better). When the window elapses the winner is committed ONCE: the
/// expensive `FaceAlignment.alignedCrop` + `pipeline.embed` runs for the winner only, a `QualityCapture` is
/// built (the matcher crop, unchanged, plus the winner's score and raw yaw/pitch), a wider in-memory review
/// snapshot is kept, the slot thumbnail animates in, and a light haptic fires. The user is never asked to
/// hold a pose. When all grid cells are filled we go to review. From review the user can redo any one cell
/// (targeted recapture) or confirm.
///
/// Embeddings are computed for the WINNING frame only, never per live frame — during a window only the cheap
/// composite score (already computed for the dev readout) decides "better". The in-flight best frame is the
/// only pixel buffer the window holds; it is replaced as better frames arrive and zeroed the instant the
/// window commits or is cleared.
///
/// Capture is additionally SUBJECT-LOCKED (spec §10's capture-trigger contract; PROTOCOL §4.1). When the
/// harvest arms, the first face that is the clear dominance winner AND stands over the dominance floor
/// becomes the LOCKED subject, tracked frame-to-frame by geometric continuity ONLY (face-box IoU against the
/// last track box — never embeddings; bystanders are never embedded, not even to be rejected). A frame with
/// no overlapping clear subject is a lock loss: any open best-of-window is CANCELLED (discard, no commit, no
/// haptic) and the trigger goes silent. The track survives brief detection dropouts for a short grace —
/// within it, a face overlapping the last track box re-attaches instantly. Once the grace lapses the lock is
/// dead, and re-acquisition requires a SUSTAINED clear streak (the parent re-aiming at their kid) before any
/// face can become the new locked subject.
///
/// In-memory only: every frame, crop, snapshot, and the in-flight best window frame lives only in this
/// object's lock-guarded state and is zeroed on confirm, reset, stop (leave), recapture (per slot), and via
/// `zeroAllSnapshots()` on teardown. No frame/crop/snapshot is ever written to disk (the load-bearing
/// privacy invariant; enrolment is protocol Flow A — memory-only).
///
/// Not @MainActor; @Published mutations are dispatched to main. Canonical capture state is guarded by
/// `lock` because it is touched from both the camera background queue and the UI.
final class EnrolmentModel: NSObject, ObservableObject {
    @Published var name: String = ""
    /// #813 — the person's SURNAME, captured at the FAMILY alongside the first name (migration 0079) and
    /// inherited by every Click they later join. Empty is the ordinary resting state: the surname is
    /// OPTIONAL here and required only where it is earned (a verification-required school Click — a later
    /// slice), so nothing gates completion, the shutter, or the spoken prompts on it.
    ///
    /// Empty string rather than `nil` because it backs a `TextField` binding; it is normalised to `nil` at
    /// the `EnrolledPerson` boundary so "no surname" is stored as an absent value, not a blank one.
    @Published var surname: String = ""
    @Published var previewImage: CGImage?
    @Published private(set) var phase: EnrolmentPhase = .harvesting
    @Published private(set) var cameraIsFront: Bool = true
    /// Has the user armed capture? Until this flips true via `start()`, the camera runs and feeds the
    /// live preview but NO biometric processing happens — frames are display-only. Arming is the
    /// deliberate, consented step that begins face detection / cropping / embedding.
    @Published private(set) var isCapturing: Bool = false
    /// The live "get ready" countdown shown ONCE before harvesting begins: 3, then 2, then 1, then nil.
    /// nil whenever no countdown is running. While non-nil the camera preview runs but `isCapturing`
    /// stays false, so the harvest loop's `guard isCapturing` blocks ALL detection / cropping / embedding —
    /// the countdown is a pure get-ready beat with no biometric processing. Only `start()` (entering
    /// capture) triggers it; "Next" (`beginNextPerson()`) re-arms instantly with NO countdown.
    @Published private(set) var countdown: Int?
    /// Backwards-compatible alias the view (and tests) switch on for the armed UI. Mirrors `isCapturing`.
    var hasStarted: Bool { isCapturing }
    /// The camera the user picked. nil until they choose, which keeps Start disabled. The live preview
    /// defaults to the front camera regardless, so the backdrop is live before a choice is made.
    @Published private(set) var selectedCamera: Facing?
    /// Camera lifecycle for the viewport (preview / starting / denied / no-input). Drives a loud error
    /// state instead of a forever-spinner when access is denied or no input attaches.
    @Published private(set) var cameraState: CameraAccessState = .starting

    /// The captured face thumbnails, by slot. Presence drives the filled/empty slot UI (no colour);
    /// these are the WIDER context crops (the review snapshots), shown both on the capture strip and the
    /// review grid. IN-MEMORY ONLY, zeroed on confirm/reset/stop/recapture. The view reads via this dict
    /// (mirrored to a revision counter for SwiftUI re-render).
    @Published private(set) var thumbnails: [EnrolmentPose: CGImage] = [:]
    /// Thumbnails for passes already COMPLETED this session, keyed by variant (`nil` = base set), mirroring
    /// `completedReviews` for the UI (feedback item 4). The review screen's set selector reads this to draw a
    /// non-active set's constellation. In-memory ONLY (CGImages), zeroed on every teardown path exactly like
    /// `thumbnails`. The active pass's thumbnails stay in `thumbnails`; this holds only the banked passes.
    @Published private(set) var completedThumbnails: [String?: [EnrolmentPose: CGImage]] = [:]
    /// A single, calm hint ("Slowly turn your head to the left"), or nil for a quiet screen. One at a time. Surfaced
    /// only when a real face is present but matches no still-needed slot — never into an empty room.
    @Published private(set) var nudge: String?

    /// Developer-only live readout: the composite capture score (0...1) the harvest loop just computed for
    /// the still-needed slot the current head pose matches. nil when no face is present, or the face matches
    /// no still-needed slot (review, or pointed at an already-filled angle). Set on the camera queue in
    /// `offer(...)` and mirrored to main here. Display-only — it never feeds the capture decision, and the
    /// UI that reads it is gated behind the existing "Capture quality readout" toggle.
    @Published private(set) var liveScore: Double?

    /// The slot whose best-of-window capture is currently open, or nil when no window is active. Drives a
    /// quiet "locking in" pulse on that slot in the capture strip (motion, not colour) so the user sees the
    /// camera settling on a look before the thumbnail pops in at window-end. Set on the camera queue when a
    /// window opens/commits/clears and mirrored to main here; display-only.
    @Published private(set) var windowingPose: EnrolmentPose?

    /// DIRECTED CAPTURE (item C): the SINGLE active target pose the sweep is currently hunting — the one
    /// empty cell that pulses (motion-only, the voice-off cue) and the one the voice announces on advance.
    /// nil during review/teardown and during a `.recapturing` redo (there the pulse comes from
    /// `windowingPose`/the recapture slot, not a doubled active target). Set on the camera queue whenever
    /// the directed cursor moves and mirrored to main here; display-only — the canonical cursor under the
    /// lock (`activeTargetIndex` over `directedSequence`) is what the capture decision reads.
    @Published private(set) var activeTargetPose: EnrolmentPose?

    #if MYCLICK_DEVELOPER
    /// DEV-ONLY: milliseconds the last armed frame spent in the subject-only blur composite (graph build
    /// + render). Shown on the gated Developer readout line so the per-frame blur cost is measurable on
    /// device; display-only. Gated on MYCLICK_DEVELOPER, which ships in Release (ADR-0047), so it is present in
    /// the public build but hidden at runtime behind the triple-tap reveal like the rest of the readout — not
    /// compiled out.
    @Published private(set) var blurMillis: Double?
    #endif

    /// True while the SUBJECT LOCK has been lost past its grace and not yet re-acquired (the trigger is
    /// silent; re-acquisition needs the sustained clear streak). The view shows a plain-text "Find <name>
    /// again..." line off this — text only, no colour (house rule: motion/shape/text carry state). False at
    /// fresh arm (never-locked is not "lost" — no message into an empty room) and whenever the lock holds.
    /// Mirrored to main from the camera queue; display-only, never part of the capture decision.
    @Published private(set) var subjectLockLost: Bool = false

    /// PER-LOOK set cohesion (#282, Signal A), computed once at `enterReview` over the banked embeddings and
    /// published for the review screen's DEV-GATED readout — one entry per variant cluster (base + each
    /// eyewear look), each with its capture count and mean pairwise cosine ("n/a" for a look with <2 captures).
    /// Display/instrumentation only: no gate, no threshold, nothing here steers capture or matching. The view
    /// only renders it behind MYCLICK_DEVELOPER + the "Capture quality readout" toggle (the same gate as the
    /// existing capture-quality readout, which ships in Release per ADR-0047 but stays hidden at runtime), so a
    /// public build never shows it unless a developer unlocks that readout. Empty until review is entered.
    @Published private(set) var setCohesionPerLook: [SetCohesionReadout] = []

    /// POOLED cross-look set cohesion (#282, Signal A): the mean pairwise cosine over EVERY banked capture
    /// regardless of look — the secondary "how different are the looks" diagnostic that sits beneath the
    /// per-look headline. nil for fewer than two banked captures. Computed once at `enterReview` from the same
    /// banked embeddings as `setCohesionPerLook`; pooling is deliberately a SEPARATE number (it is NOT a mean
    /// of the per-look means). Dev-gated display only, like its per-look companion.
    @Published private(set) var pooledCohesion: Double?

    /// When recapturing an existing person, the id and name are fixed up front and the finished person
    /// reuses this id so the roster overwrites in place rather than creating a duplicate. nil for a
    /// brand-new enrolment.
    let existingID: UUID?
    var isRecapture: Bool { existingID != nil }

    /// The stable id used when persisting a NEW enrolment. Minted once per fresh person and reused by every
    /// auto-save (leave / completion / Next) so repeated upserts update ONE roster record instead of
    /// creating duplicates. Regenerated only when `beginNextPerson()` starts a fresh person. Recapture
    /// ignores this and uses `existingID` instead.
    private var newPersonID = UUID()

    /// The id the persisted person must carry: the existing person's id in recapture mode, otherwise this
    /// session's stable new-person id. Both the completion path and the leave path read this, so a person
    /// committed three times lands as a single record.
    var personID: UUID { existingID ?? newPersonID }

    /// True once this session's person has been persisted (Confirm / Confirm & Next). Guards a second
    /// save and is reset when a fresh person begins.
    private(set) var wasSaved = false

    // MARK: - Glasses-aware enrolment (eyewear variants, Refs #92)

    /// The variant the CURRENT capture pass is recording. `nil` is the mandatory no-glasses BASE set
    /// (always recorded first; the canonical recall path). A non-nil value is the user-named eyewear
    /// variant ("reading glasses", "sunglasses", ...) — an ADDITIVE pose set whose captures are tagged
    /// with this name and appended to the person's set, never replacing the base. There is no glasses
    /// detector, so the variant is the user's explicit choice, set when they start the pass — it is never
    /// inferred from the frame. Published so the view can title the pass ("Reading glasses pass") and show
    /// the up-front glare guidance. Mirrored to main; the canonical value is `workingVariant` under the lock.
    @Published private(set) var activeVariant: String?

    /// The names of eyewear variants already completed this session, in capture order (e.g.
    /// ["reading glasses"]). Drives the review screen's "variants recorded so far" line and prevents a
    /// duplicate name. Display state; the captures themselves live in `completedCaptures`.
    @Published private(set) var completedVariants: [String] = []

    /// True while the BASE no-glasses set is still being recorded (the very first pass). The view reads
    /// this to show the loud up-front "take these with NO glasses on" instruction — because there is no
    /// glasses detector, the only guard against someone defaulting into glasses for the base set is making
    /// the instruction unmistakable before they start. Flips false once the base set reaches review and the
    /// user begins adding variants. Mirrors `activeVariant == nil && completedVariants.isEmpty`.
    var isRecordingBaseSet: Bool { activeVariant == nil && completedVariants.isEmpty }

    let camera: CameraSession
    /// The detect + embed seams (ISP, Refs #263). Enrolment detects faces in the sweep frames and embeds
    /// the winning crop; it never matches against a roster (enrolment builds the roster, it doesn't query
    /// it), so it depends on `FaceDetecting & FaceEmbedding`, not the full `RecognitionPipeline`.
    private let pipeline: any FaceDetecting & FaceEmbedding
    /// The encrypted face-crop sidecar store (ADR-0007 / PROTOCOL §4.8), or nil to disable sidecar
    /// persistence (tests). At each best-of-window COMMIT — the moment the aligned matcher crop exists in
    /// memory and its embedding has just been extracted — the crop's JPEG is sealed into the sidecar under
    /// the new capture's id, then the plaintext buffer is zeroed. The model itself NEVER shreds: captures
    /// dropped in-session (a retake, reset, an abandoned sitting) reach the roster store as upsert diffs
    /// (which shred 1:1) or are caught as orphans by the §4.8 launch reconciliation — shred-after-save
    /// ordering lives in one place, `RosterStore`.
    private let sidecars: CaptureSidecarStoring?
    /// Image-derived capture-quality scorer (shared RecognitionKit type, so the app and the bench compute
    /// the identical number). Scores the full captured frame; recognition is unaffected.
    /// `internal` (not `private`) so the `+FrameQuality` extension file can read it; the value is an
    /// immutable collaborator with no mutable state, so widening its visibility within the module is inert.
    let scorer = CaptureQualityScorer()
    /// The subject-only blur compositor (spec §10's b2 contract): the SAME mask for the armed live
    /// preview, the retained review snapshots, and the persisted sidecar context crops. Used on the
    /// camera queue only; its cached feathered mask is built once in init.
    private let subjectBlur = SubjectBlurCompositor()
    private let haptic = UINotificationFeedbackGenerator()
    /// The ALWAYS-AUDIBLE shutter click fired on each banked pose (alongside the haptic), so the operator
    /// gets an unmistakable "that one's in" confirmation by ear even with the phone on silent. Built lazily on
    /// FIRST use from the main queue (the commit's main hop), and only ever touched there. See
    /// `EnrolmentShutter` for why it ignores the ringer switch.
    private var shutter: EnrolmentShutter?

    /// Always-on logger for enrolment engine failures (detect / embed). Errors from Vision / CoreML are
    /// engine-state errors (request failed, model unavailable) and carry no pixel or face-vector content, so
    /// their `.public` descriptions are safe to log; we NEVER interpolate a frame, crop, or embedding here.
    /// Unlike `windowLog` (which is dev-gated), this channel is always on in every build: a stuck enrolment in
    /// the field reads as "the user isn't holding the pose", so the failure has to be visible in device logs to
    /// be diagnosable.
    private let log = Logger(subsystem: "camera.myclick", category: "enrolment")

    #if MYCLICK_DEVELOPER
    /// DEV-ONLY structured logger for best-of-window instrumentation. One line per committed window records
    /// the seed-vs-best uplift, so the half-second window's value can be measured from device logs. Composite
    /// scores are not PII, but the whole channel is gated on MYCLICK_DEVELOPER, which ships in Release (ADR-0047),
    /// so it is present in the public build yet only exercised under the runtime-hidden Developer surface — a
    /// clean public build never emits it unless a developer unlocks the readout. Not compiled out.
    private let windowLog = Logger(subsystem: "camera.myclick.ios", category: "enrolment")
    #endif

    // MARK: - Tunables (calibrate on device against the dev score readout)

    /// The DEFAULT composite capture threshold on the 0...1 `poseQuality * imageQuality * smileFactor`
    /// score. A frame whose composite clears the live threshold (with its pose satisfied) is eligible to
    /// fill a slot. 0.5 is the working starting point — too high never captures off-axis looks, too low
    /// captures soft frames. The LIVE value (see `captureThreshold` below) is what the loop actually reads
    /// each frame; this constant only seeds it and is the fallback when no settings value is supplied.
    /// THE SINGLE DEFINITION SITE of the 0.5 quality gate (DUPC-5): `AppSettings.captureThresholdDefault`
    /// forwards to this constant, and `RosterStore.correctionQualityGate` (deliberately declared there, not
    /// imported — layering) is held in lockstep by `AppSettingsTests`. Change the number here only.
    static let defaultCaptureThreshold: Double = 0.5

    /// Three-quarter turn threshold for the left/right slots. The harvest wants a clearly off-axis view
    /// so left/right templates are genuinely turned. Start at 0.32 and tune on device.
    // TODO(tune-on-device): three-quarter turn threshold; tuned with Carl on a real device.
    static let turnThreshold: Double = 0.32

    /// The TARGET yaw magnitude the diagonal cells aim for (the `(yaw, pitch)` target's yaw component;
    /// `target(for:)` applies the left/right sign). Diagonals are a genuinely turned-AND-nodded look, but a
    /// touch shy of a full cardinal profile so a diagonal is comfortably reachable while still distinct from
    /// the pure left/right cells. Grid density / target placement is an explicit open dial in the spec
    /// (set on-device later), so this lives here as a tunable.
    // TODO(tune-on-device): diagonal yaw target magnitude; tune with Carl against the live readout.
    static let diagonalYawTarget: Double = 0.34

    /// The TARGET pitch magnitude the diagonal cells aim for (the `(yaw, pitch)` target's pitch component;
    /// `target(for:)` applies the up/down sign). Mirrors `diagonalYawTarget` on the nod axis — a real chin
    /// lift/drop, slightly shy of the pure up/down cells.
    // TODO(tune-on-device): diagonal pitch target magnitude; tune with Carl against the live readout.
    static let diagonalPitchTarget: Double = 0.26

    /// The per-axis magnitude a diagonal pose must clear on BOTH yaw and pitch to be accepted (the gate, as
    /// distinct from the score target above). A diagonal is a combined turn-and-nod, so a level profile (no
    /// pitch) or a pure nod (no yaw) must NOT satisfy it — `matches()` ANDs the two axis tests. Set a notch
    /// below the cardinal thresholds (turn 0.32 / nod 0.16) so a comfortable diagonal qualifies without
    /// needing a full cardinal turn on either axis.
    // TODO(tune-on-device): diagonal acceptance magnitudes; tune with Carl on a real device.
    static let diagonalYawGate: Double = 0.20
    static let diagonalPitchGate: Double = 0.12

    /// The minimum mouth-derived smile signal (RecognitionKit's `FaceBox.smile`, a 0...1 corner-lift /
    /// mouth-aspect blend from the `outerLips` landmarks) a frame must clear for the `.smile` slot to accept
    /// it. The smile pose targets the SAME frontal angles as `.straight`, so without this gate the two slots
    /// are interchangeable and a neutral frontal face banks as a "smile" — the slot then adds no pose
    /// diversity to the enrolment set (Refs #88). Requiring a real smile here makes the captured frame
    /// genuinely differ from the neutral looks. 0.35 is a deliberate starting point: high enough to reject a
    /// relaxed/neutral mouth, low enough to accept a natural (not exaggerated) smile. The smile signal is a
    /// FIRST-GUESS metric (see `FaceDetector.smileLiftRef` et al.), so calibrate this against the gated
    /// developer smile readout on a real device before trusting the exact number.
    // TODO(tune-on-device): smile-acceptance threshold; tune with Carl against the live smile readout.
    static let smileThreshold: Double = 0.35

    /// Subject-isolation dominance margin (PROTOCOL.md §4.1). When more than one face is in the enrolment
    /// frame we may process ONLY the single DOMINANT face — the one clearly larger and more central than any
    /// other — and we do so only if its prominence leads the runner-up's by this multiplicative margin. If no
    /// face clears the margin (two faces of similar size/position) we skip the frame, fail-closed. 1.6 means
    /// the subject must read ~60% more prominent than the next face: a strict first guess, deliberately set so
    /// a bystander never accidentally banks. The dominance decision is GEOMETRY ONLY — it never embeds or runs
    /// identity on the non-subject faces (§4.1's "never detected-for-identity" guarantee); only the chosen
    /// subject is ever scored/embedded downstream.
    // TODO(tune-on-device): strict by default per Carl; loosen if a comfortable close-up subject won't bank.
    static let defaultDominanceMargin: CGFloat = 1.6

    /// Centrality modulation weight for the prominence metric used in subject isolation. Prominence is
    /// SIZE-LED and centrality only nudges it: `prominence = size * (1 + centralityWeight * centrality)`,
    /// where `size` = box area / frame area and `centrality` (0...1) = 1 - the box centre's normalised
    /// distance from the frame centre. Making centrality a multiplier ON size — rather than an additive term —
    /// keeps size strictly DOMINANT: a much smaller face can NEVER out-prominence a much larger one on
    /// position alone (a tiny dead-centre bystander must not beat the framed-up subject), while between
    /// similar-sized faces the centred one still leads. At 0.25, a perfectly centred face reads at most 25%
    /// more prominent than the same-size face at the frame's edge — a tie-breaker, not a size override.
    // TODO(tune-on-device): prominence centrality modulation; strict size-led by default per Carl.
    static let prominenceCentralityWeight: CGFloat = 0.25

    /// DOMINANCE FLOOR (spec §10 rule 3). The minimum face-box height, as a fraction of the FRAME height, a
    /// face must stand before it is a subject candidate AT ALL — below it there is no window, no streak, no
    /// lock, no matter how relatively dominant the face is. This makes background faces structurally
    /// ineligible. 0.12 is a deliberately PERMISSIVE first guess so the 1-2m rear-camera parent-orbit still
    /// banks; it will be tuned UP on device. Intent: this becomes a person-MASK fraction once the b2 person
    /// segmentation lands (face-box fraction is the stand-in until then).
    // TODO(tune-on-device): dominance floor; tune UP with Carl on device.
    static let dominanceFloor: CGFloat = 0.12

    /// SUBJECT-TRACK continuity gate (spec §10 rule 1). The minimum IoU between this frame's candidate
    /// subject box and the LAST track box for the candidate to read as the same physical face — a face
    /// cannot teleport between frames. Tracking is GEOMETRY ONLY: bystanders are never embedded, not even to
    /// be rejected.
    // TODO(tune-on-device): subject-track IoU overlap.
    static let subjectTrackIoU: CGFloat = 0.3

    /// How long the subject TRACK survives without an accepted frame (brief detection dropouts, a hand
    /// passing the lens). Within this grace a face overlapping the last track box re-attaches instantly;
    /// once it lapses the lock is dead — anyone could be standing in that box now — and re-acquisition
    /// requires the sustained clear streak below, even for an overlapping face.
    // TODO(tune-on-device): subject-track grace duration.
    static let subjectTrackGraceSeconds: Double = 1.5

    /// After the grace lapses, how many CONSECUTIVE frames a face must be the clear winner AND over the
    /// floor before it becomes the NEW locked subject (in practice: the parent re-aiming at their kid).
    /// Any frame without such a face resets the count — the streak must be unbroken.
    // TODO(tune-on-device): re-acquisition streak length.
    static let subjectReacquireStreak: Int = 6

    /// How far (each side) the face box is expanded to make the WIDER review snapshot, as a fraction of
    /// the box size, before clamping to the frame. ~0.9 gives real context around the face so the shot is
    /// judgeable. Does NOT affect the embedding (that is the unchanged `FaceAlignment.alignedCrop`).
    // TODO(tune-on-device): review-context margin; purely a review-readability knob.
    static let reviewContextMargin: CGFloat = 0.9

    // Subject-only blur dials (spec §10's b2 contract — slice 1, #193). ONE mask, three surfaces: the
    // live preview while the harvest is armed, the retained review snapshots (finding 12), and the
    // persisted sidecar context crops (stack item 10-B; PROTOCOL §4.8). All three are DEVICE-TUNED —
    // the on-device feel-loop sets them; these are first guesses only.

    /// Gaussian blur radius (pixels, at preview/frame resolution) for the full-frame blur every
    /// non-subject pixel gets. Strong enough that a bystander at preview scale is unreadable; the same
    /// radius blurs the snapshot/sidecar context crops (smaller images, so it reads even stronger there).
    // TODO(tune-on-device): subject-only blur radius; tune with Carl against the live preview.
    static let subjectBlurRadius: Double = 24

    /// How far (each side) the locked subject's face box is expanded to form the SHARP region, as a
    /// fraction of the box size. Wide enough to keep the subject's hair/chin sharp, narrow enough that a
    /// shoulder-to-shoulder bystander stays inside the blur. (The persisted mask additionally unions the
    /// matcher rect so the §4.8 re-embedding crop is structurally never blurred, whatever this dial does.)
    // TODO(tune-on-device): subject sharp-region margin.
    static let subjectRegionMargin: CGFloat = 0.35

    /// The feathered edge between sharp and blurred, as a fraction of the sharp region's larger side.
    /// The ramp runs INWARD from the region's edge (fail-closed: nothing outside the region is ever
    /// sharper than the blur), so larger values soften the subject's own margin, never reveal more.
    // TODO(tune-on-device): mask edge feather.
    static let subjectEdgeFeather: CGFloat = 0.12

    /// A frame must clear the pose + score gate this many times in a row before it OPENS a best-of-window. A
    /// light stability check so a single fluke qualifying frame mid-motion does not start a window.
    private let qualityStreakRequired = 2

    /// How long a per-slot best-of-window stays open once the first qualifying frame starts it. The window
    /// keeps the best-scoring qualifying frame seen during this span, then commits it. Short enough to feel
    /// instant, long enough to skim a few frames and pick the sharpest.
    // TODO(tune-on-device): best-of-window duration
    static let captureWindow: Double = 0.5

    /// The monotonic clock the harvest loop reads for the best-of-window timing. Injectable so tests can
    /// substitute a controllable clock and advance time deterministically; production uses CACurrentMediaTime
    /// (a monotonic, unaffected-by-wall-clock-changes timebase).
    var now: () -> Double = { CACurrentMediaTime() }

    /// The starting count for the one-time "get ready" countdown that plays when the user taps Start (3 ->
    /// 2 -> 1 -> harvest). A pre-harvest beat so the operator can frame the person before any capture; no
    /// biometric processing happens during it.
    static let countdownStart = 3

    /// Seconds between countdown ticks. An instance var (not a constant) so tests can shrink it to keep the
    /// suite fast and non-flaky; production uses one second per number.
    // TODO(tune-on-device): countdown tick duration / overall get-ready feel — tune with Carl on device.
    var countdownTickSeconds: Double = 1.0

    /// After this many consecutive frames with a usable face that matches NO still-needed slot, surface a
    /// single calm nudge toward the next empty slot. Keeps the live screen quiet most of the time.
    private let nudgeAfterFrames = 12

    // MARK: - Re-centre beat between poses ("snap -> confirm -> re-centre -> next")

    /// The per-axis frontal tolerance (in `matches()`'s transformed yaw/pitch space) for the re-centre beat:
    /// after a pose banks, the subject is asked to "Look straight at the camera", and a face inside this
    /// tolerance on BOTH axes reads as re-centred. A touch wider than the `.straight` capture gate's 0.12
    /// because re-centring is a transient settle, not a precise capture pose. Tuned on device.
    // TODO(tune-on-device): re-centre frontal tolerance — too tight and a relaxed return won't pass; too
    // loose and the next pose is announced while the head is still half-turned. Tune with Carl on device.
    static let recentreTolerance: Double = 0.16

    /// How long a continuous frontal hold must last (seconds) during the re-centre beat before the NEXT pose
    /// is announced. A short, calm beat: long enough that a frame passing through frontal mid-turn never
    /// advances the sweep, short enough that a settled subject is not kept waiting. Tuned on device.
    // TODO(tune-on-device): re-centre hold duration — the core "feel" dial for the new cadence; Carl will
    // fine-tune on device (too long feels sluggish, too short fires on a fly-through frame).
    static let recentreHoldSeconds: Double = 0.35

    /// If the subject has NOT re-centred within this long after a pose banked, GENTLY re-prompt the
    /// "Look straight at the camera" line (the voice's speak-once gate suppresses repeats, so a re-prompt
    /// only re-speaks after this beat). A nudge, never a skip — the beat waits indefinitely for frontal; this
    /// just re-asks if the subject drifted off without returning. Tuned on device.
    // TODO(tune-on-device): re-centre re-prompt interval — how long before we re-ask for a straight look.
    static let recentreRepromptSeconds: Double = 3.0

    /// The exact on-screen + spoken prompt for the re-centre beat. Written into `nudge` while
    /// `awaitingRecentre`, so the existing `.onChange(of: nudge)` -> `SpeechGate` seam speaks it once (and the
    /// phrasing map in `EnrolmentSpeech` softens it for the ear). Distinct from `EnrolmentPose.straight.nudge`
    /// ("Look straight at me") so the beat reads clearly as "re-centre" rather than "capture a straight look".
    static let recentrePrompt = "Look straight at the camera"

    // MARK: - Canonical state (guarded by `lock`)

    /// The mutual-exclusion lock guarding the canonical capture state below, which is touched from BOTH the
    /// camera background queue (frame callbacks) and the UI/main thread.
    ///
    /// #236 — manual `lock()`/`unlock()` is error-prone: a future `guard`/early-`return` inside a critical
    /// section that forgets to unlock first leaves the lock held (a hard-to-reproduce deadlock), and the
    /// compiler gives no warning. Where a critical section is a SINGLE self-contained scope (a read accessor,
    /// a simple setter), it is expressed via `NSLock.withLock { ... }` (Foundation, iOS 16+), which releases
    /// on EVERY exit path — including an early return or a throw — through its own `defer`, so that class of
    /// bug is structurally impossible at those sites. The COMPLEX sections that deliberately unlock partway
    /// through to compute-then-`DispatchQueue.main.async` OUTSIDE the lock (e.g. `trackSubject`,
    /// `scopeRecapture`, `commitWindow`) keep explicit `lock()`/`unlock()`: wrapping them would change the
    /// lock-hold window (holding across a main-dispatch), so they are left exactly as proven. (A full
    /// actor-isolation migration — the finding's larger option — is deferred: `EnrolmentModel` is an
    /// `ObservableObject` + synchronous `CameraSessionDelegate` touched by SwiftUI, so actor conversion would
    /// ripple `async` across many call sites outside this file. Tracked separately as #428.)
    private let lock = NSLock()
    /// The committed captures, one per filled slot (pose, embedding, score, raw yaw, raw pitch). The
    /// embedding is already extracted at capture time via the matcher crop, so confirm needs no camera.
    /// These belong to the CURRENT pass only (base or the active variant); completed earlier passes are
    /// banked in `completedCaptures` (Refs #92).
    private var captures: [EnrolmentPose: QualityCapture] = [:]
    /// Captures from passes already completed this session — the base set plus any finished eyewear
    /// variants — in capture order (Refs #92). The current pass's slots live in `captures`; the person
    /// persisted at any moment is `completedCaptures` + the current pass's filled slots. Cleared on the
    /// same teardown paths as `captures` (reset / stop / beginNextPerson / zeroAllSnapshots). Carries
    /// embeddings (the biometric) but NO pixels, so it is zeroed wherever the snapshots are.
    private var completedCaptures: [QualityCapture] = []
    /// Captures from the existing person's OTHER sets that a TARGETED RECAPTURE must keep untouched while a
    /// single chosen set (base or a named variant) is re-recorded (feedback item 3). Seeded once from the
    /// existing person in `scopeRecapture(...)`, never harvested or shown, and merged ahead of the freshly
    /// recaptured pass when the person is persisted — so redoing the glasses set keeps the bare set, and vice
    /// versa, instead of the old full-overwrite. Empty for a brand-new enrolment and for a full (unscoped)
    /// recapture. Carries embeddings but NO pixels; it is deliberately NOT cleared by `reset()` /
    /// `beginNextPerson()` because a scoped recapture session never starts a fresh person.
    private var preservedCaptures: [QualityCapture] = []
    /// The variant the current pass records (lock-guarded mirror of `activeVariant`): nil = base set, a
    /// name = the active eyewear variant tagged onto every capture this pass commits. Read on the camera
    /// queue at commit time so the tag is applied without hopping to main.
    private var workingVariant: String?
    /// Whether the CURRENT pass's eyewear occludes the eyes (sunglasses / goggles; spec §13, the
    /// sunglasses trust tier). Lock-guarded alongside `workingVariant` and read on the camera queue at
    /// commit time so every capture this pass commits is stamped with the right `occludesEyes` bit. The
    /// base no-glasses set is ALWAYS `false` (eyes visible); a named variant carries the user's explicit
    /// one-bit declaration set when the pass started. Never inferred from the variant name or the pixels.
    private var workingOccludesEyes = false
    /// The wider in-memory review snapshots, one per filled slot (context crop + matcher-rect + score).
    /// Held ONLY here until confirm/cancel/dismiss/recapture, then zeroed. NEVER written to disk.
    private var reviews: [EnrolmentPose: SlotReview] = [:]
    /// Review snapshots for passes already COMPLETED this session, keyed by variant (`nil` = base set), so the
    /// review screen's set selector (feedback item 4) can show every recorded set's constellation, not only the
    /// active pass. Banked from `reviews` when a variant pass starts (`beginVariant`). Same lifecycle and
    /// privacy invariant as `reviews`: in-memory ONLY, never written to disk, zeroed on every teardown path
    /// (`zeroAllSnapshots` / `reset` / `beginNextPerson`). Holds context-crop pixels, so it is a load-bearing
    /// part of the ADR-0004 / Flow A memory-only guarantee and is cleared everywhere `reviews` is.
    private var completedReviews: [String?: [EnrolmentPose: SlotReview]] = [:]
    /// DEV-ONLY transient instrumentation, one per filled slot: the seed-vs-best comparison of that slot's
    /// committed best-of-window (see `WindowStat`). Populated in `commitWindow`, read by the dev review UI to
    /// show how often the window beat the first frame. Carries NO pixels and NO embedding; it is pure display
    /// state and is zeroed on the EXACT same exit paths as `reviews` (zeroAllSnapshots/reset/beginNextPerson/
    /// recapture). Never persisted, never written to disk, never part of `QualityCapture` or the roster.
    private var windowStats: [EnrolmentPose: WindowStat] = [:]
    /// Canonical phase read by the camera background queue (the @Published `phase` mirrors it for the UI).
    private var workingPhase: EnrolmentPhase = .harvesting
    private var qualityStreak = 0
    private var framesSinceProgress = 0

    // MARK: Directed-capture cursor (item C; guarded by `lock`)

    /// The ordered sweep the directed cursor walks (a copy of `directedOrder`, reset on every fresh sweep so
    /// it is always the canonical sequence). Held as instance state — rather than reading the static
    /// directly — so the cursor logic is self-contained and the field reads consistently under the lock.
    private var directedSequence: [EnrolmentPose] = EnrolmentModel.directedOrder
    /// The cursor into `directedSequence`: the index from which `activeTarget(filled:)` scans forward for the
    /// first still-empty, not-skipped-this-sweep pose. Advances past a just-filled (or skipped) target.
    private var activeTargetIndex = 0
    /// When (per the injected monotonic `now`) the current active target last CHANGED, for the skip clock.
    /// The skip timeout is measured from here; reset whenever the active target moves or the lock is lost (so
    /// a child stepping out of frame and back resumes on the same target rather than finding it skipped).
    private var activeTargetEnteredAt: Double = 0
    /// Poses skipped on the CURRENT sweep (the skip-after-timeout backstop). A skipped pose is not
    /// re-selected as the active target on the same sweep — it surfaces as a review gap instead. Cleared on
    /// every fresh-sweep reset alongside the cursor.
    private var skippedThisSweep: Set<EnrolmentPose> = []
    /// The last active-target pose pushed to main, so the per-frame directed maintenance only hops to main
    /// (publishing `activeTargetPose` + the announce nudge) on a real change. Guarded by `lock`.
    private var lastPublishedActiveTarget: EnrolmentPose?

    // MARK: Re-centre beat state (guarded by `lock`)

    /// While set, the sweep is in the RE-CENTRE beat: a pose just banked and we are asking the subject to
    /// "Look straight at the camera" before announcing the NEXT pose. nil at all other times. The harvest
    /// loop, while this holds, does NOT arm/pulse/announce the next directed target — it instead prompts for
    /// frontal and watches `recentreGate` until the subject has held centre, then clears this and arms the
    /// real next target. The FIRST pose of a sweep is never gated (no re-centre before the very first look).
    private var awaitingRecentre = false
    /// The held-frontal decision for the re-centre beat. Reset when the beat begins and ends. Only meaningful
    /// while `awaitingRecentre` is true.
    private var recentreGate = RecentreGate(holdSeconds: EnrolmentModel.recentreHoldSeconds)
    /// When the current re-centre beat began (injected `now`), for the gentle re-prompt timeout — if the
    /// subject hasn't re-centred within `recentreRepromptSeconds`, the "look straight" line is re-asked.
    private var recentreEnteredAt: Double = 0
    /// Whether the "look straight" re-prompt has already been re-issued this beat, so it re-asks at most once
    /// per beat rather than every frame past the timeout.
    private var recentreReprompted = false
    /// The live composite capture threshold the harvest loop reads each frame. Lock-guarded because it is
    /// written from the UI (the Settings slider, mirrored via `setCaptureThreshold`) and read on the camera
    /// background queue. Seeds to the 0.5 default; the enrolment view pushes the persisted AppSettings value
    /// on appear and on every live drag, so dragging the slider takes effect immediately without re-arming.
    private var liveCaptureThreshold: Double = EnrolmentModel.defaultCaptureThreshold

    /// The active best-of-window, or nil when no window is open. While set, the harvest loop is in
    /// "windowing" mode for `slot`: it ignores other slots, keeps the best-scoring qualifying frame, and
    /// commits the winner when `now() - startedAt >= captureWindow`. The `bestFrame` CGImage is the only
    /// pixel buffer the window holds; it is in memory ONLY and is released the moment the window commits or
    /// is cleared (ADR-0004 / Flow A — no frame ever hits disk).
    private struct CaptureWindow {
        let slot: EnrolmentPose
        let startedAt: Double
        /// DEV instrumentation: the composite score of the FIRST qualifying frame that opened this window,
        /// fixed once at open. Compared against `bestScore` at commit to measure window uplift. Transient
        /// display state only — never persisted, never enters `QualityCapture`.
        let seedScore: Double
        /// DEV instrumentation: how many times `bestScore` was strictly improved over the seed during this
        /// window (0 = the seed frame stayed the winner). Transient display state only.
        var improvementCount: Int
        /// The best qualifying frame seen so far in this window, held in memory only.
        var bestFrame: CGImage
        var bestFace: FaceBox
        var bestScore: Double
        var bestYaw: Double
        var bestPitch: Double
    }
    private var captureWindow: CaptureWindow?

    // MARK: Subject-lock state (spec §10 capture-trigger contract; guarded by `lock`)

    /// The locked subject's last accepted face box, in frame pixel coordinates, or nil when no subject is
    /// locked (fresh arm, or lost past grace). GEOMETRY ONLY — the track never carries an embedding, so a
    /// bystander is never biometrically represented anywhere in the lock machinery.
    private var subjectTrackBox: CGRect?
    /// When (per the injected monotonic `now`) the track box was last updated by an accepted frame. The
    /// track survives until `subjectTrackGraceSeconds` past this instant.
    private var subjectLastSeenAt: Double = 0
    /// True once a lock has been LOST past its grace: the next lock must be re-EARNED via the sustained
    /// clear streak. False at fresh arm — initial acquisition is instant (first clear face over the floor).
    private var subjectReacquisitionRequired = false
    /// The running count of consecutive clear-winner-over-floor frames toward re-acquisition. Reset by any
    /// frame without such a face (the streak must be unbroken).
    private var subjectReacquisitionCount = 0
    /// The last `subjectLockLost` value pushed to main, so the per-frame lock maintenance only hops to main
    /// on a real change. Guarded by `lock` like the rest of the subject state.
    private var lastPublishedLockLost = false
    /// Whether the in-flight targeted recapture was started FROM the review screen (review finding 10).
    /// Decides where its commit returns to: review-born recaptures return to review; any other origin
    /// resumes harvesting while cells remain unfilled. Only meaningful while `workingPhase == .recapturing`.
    private var recaptureCameFromReview = false

    /// The in-flight one-time get-ready countdown, or nil when none is running. Stored so every teardown
    /// (`stop()`, `reset()`, `beginNextPerson()`, `start()` re-entry) can CANCEL it, guaranteeing a count
    /// that was abandoned mid-flight can never later flip `isCapturing` true after the user has left.
    private var countdownTask: Task<Void, Never>?

    /// - Parameters:
    ///   - existingID: pass an existing person's id to run enrolment in *recapture* mode — the finished
    ///     person keeps this id (and the supplied `name`) so the roster replaces their captures in place.
    ///   - name: a fixed starting name. nil mints a fresh "Member XXXX" default (new enrolment).
    ///   - surname: #813 — an existing person's SURNAME, carried into a RECAPTURE so the finished person
    ///     keeps it. This matters: `currentPerson()` / `finishedPerson()` rebuild the whole `EnrolledPerson`
    ///     and the roster replaces the record in place, so a recapture that started with an empty surname
    ///     field would silently drop a surname the family had already captured. nil for a new enrolment
    ///     (nothing captured yet) — and still optional throughout.
    ///   - sidecars: the encrypted face-crop sidecar store each committed capture's aligned matcher crop
    ///     is sealed into (ADR-0007). nil disables sidecar persistence (tests).
    init(pipeline: RecognitionPipeline, existingID: UUID? = nil, name: String? = nil,
         surname: String? = nil, sidecars: CaptureSidecarStoring? = nil) {
        self.pipeline = pipeline
        self.existingID = existingID
        self.sidecars = sidecars
        self.camera = CameraSession(position: .front)   // selfie by default; flip for others
        super.init()
        camera.delegate = self
        self.name = name ?? Self.defaultName()
        self.surname = surname ?? ""
    }

    /// A unique-ish default label so a just-created, un-renamed person is still distinguishable.
    /// The roster keys on a UUID, not the name, so this is for clarity, not key uniqueness.
    static func defaultName() -> String {
        "Member " + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(4).uppercased()
    }

    /// Configure a TARGETED RECAPTURE scoped to one of an existing person's sets (feedback item 3): re-record
    /// just the `variant` set (nil = the bare base set, a name = an eyewear variant) while keeping every OTHER
    /// set untouched. Call once, before arming, on a recapture model. It preserves the person's other-set
    /// captures aside (`preservedCaptures`) so they survive into the saved person, and points the fresh pass
    /// at the scoped set's eyewear context so the re-recorded captures are tagged identically to the ones they
    /// replace. The scoped set's old SWEEP captures are dropped — the fresh pass replaces them — but the
    /// scoped set's deliberate CORRECTIONS (`isCorrection`; PROTOCOL §4.7) always SURVIVE (review finding 8):
    /// a correction is an explicit user act, not a sweep artefact, so a bare-set redo must not silently
    /// destroy it. Surviving corrections then compete for their CORRECTION seats as normal (the §4.7
    /// two-seat budget: a cell holds the best sweep capture AND the best correction; the fresh sweep can
    /// never displace a seated correction). The contract the people card promises is: replace this set's
    /// sweep, keep everything else.
    ///
    /// - Parameters:
    ///   - existing: the existing person's full capture set (every set), read once to split.
    ///   - variant: which set to re-record — `nil` for the mandatory no-glasses base set, or the named
    ///     eyewear variant. A variant not present on the person re-records an EMPTY scoped set (it simply
    ///     adds that named set), which is harmless; the people card only ever offers sets the person has.
    func scopeRecapture(existing: [QualityCapture], variant: String?) {
        // Everything that is NOT the scoped set survives untouched, and so does every deliberate correction
        // — even inside the scoped set (corrections always carry variant=nil, so a bare-set recapture would
        // otherwise silently destroy them all; finding 8). Only the scoped set's sweep captures are dropped,
        // because the fresh pass re-records them.
        let preserved = existing.filter { $0.variant != variant || $0.isCorrection }
        // The eyes-occluded bit of the set being re-recorded, taken from one of its captures so the fresh
        // pass stamps the replacement captures the same way (a sunglasses set stays eyes-occluded). The base
        // set is always eyes-visible. Defaults false when the set has no captures yet.
        let occludes = existing.first { $0.variant == variant }?.occludesEyes ?? false
        lock.lock()
        preservedCaptures = preserved
        completedCaptures.removeAll()   // a scoped recapture banks nothing — preserved sets ride alongside
        captures.removeAll()
        reviews.removeAll()
        completedReviews.removeAll()   // no banked passes in a scoped recapture: keep the snapshot store clean
        windowStats.removeAll()
        captureWindow = nil
        workingVariant = variant
        workingOccludesEyes = occludes
        workingPhase = .harvesting
        qualityStreak = 0
        framesSinceProgress = 0
        resetDirectedCursorLocked()     // a fresh sweep: directed cursor back to the top of the sequence
        clearSubjectLockStateLocked()   // scoped recapture re-arms: a fresh subject acquisition (spec §10)
        recaptureCameFromReview = false
        lock.unlock()
        DispatchQueue.main.async {
            self.activeVariant = variant
            self.completedVariants = []
            self.thumbnails = [:]
            self.completedThumbnails = [:]   // mirror the snapshot store: no banked-pass thumbnails to start
            self.subjectLockLost = false
            self.activeTargetPose = nil      // republished by the first armed harvest frame
        }
    }

    /// Seed a SINGLE-LOOK recapture from the person card (item 53, the data-loss fix). A card pose-tile tap
    /// must redo EXACTLY that one look and keep every other look in the set AND every other set — the
    /// identical outcome a review-grid cell tap gives. Plain `scopeRecapture` cannot do this: it drops the
    /// scoped set's sweeps and re-arms an EMPTY grid, where `recapture(pose)` is the mid-harvest stray-tap
    /// no-op (finding 10), so a tile tap there forced a whole-set redo.
    ///
    /// The fix reuses the EXISTING single-slot machinery instead of inventing a new state machine: we SEED
    /// the scoped set's sweep captures back into the per-slot grid so it reads COMPLETE, put the model at
    /// `.review` (where `recapture(pose)` is honoured AND its commit returns to review — the review-grid
    /// contract), preserve every OTHER capture aside (other sets + this set's deliberate corrections) so they
    /// ride untouched into the saved person, then drop+hunt just `pose`. The seeded grid means the
    /// finding-10 guard stays intact for the genuine empty-harvest stray-tap case — this path simply isn't
    /// empty.
    ///
    /// - Parameters:
    ///   - existing: the existing person's full capture set (every set), read once to split.
    ///   - variant: which set the tapped tile belongs to (`nil` = the bare base set).
    ///   - pose: the look the operator tapped to redo.
    func seedSingleLookRecapture(existing: [QualityCapture], variant: String?, pose: EnrolmentPose) {
        // The scoped set's SWEEP captures seed the grid (one per pose; the best wins a slot if a set ever
        // carried duplicates). Everything else — other sets, and this set's deliberate corrections (which
        // always carry variant=nil; finding 8) — is preserved aside and merged back at save time, exactly
        // like `scopeRecapture`'s preserved pool. The eyes-occluded bit rides from the scoped set so the
        // one re-recorded look is tagged identically to the looks it sits beside.
        var seeded: [EnrolmentPose: QualityCapture] = [:]
        for capture in existing where capture.variant == variant && !capture.isCorrection {
            guard let slot = EnrolmentPose.allCases.first(where: { $0.name == capture.pose }) else { continue }
            // Keep the best (highest score) if a set somehow carried two sweeps for one pose.
            if let held = seeded[slot], held.score >= capture.score { continue }
            seeded[slot] = capture
        }
        let preserved = existing.filter { $0.variant != variant || $0.isCorrection }
        let occludes = existing.first { $0.variant == variant }?.occludesEyes ?? false
        lock.lock()
        preservedCaptures = preserved
        completedCaptures.removeAll()   // preserved sets ride alongside; nothing is banked
        captures = seeded               // the grid reads COMPLETE, so `recapture(pose)` is honoured
        reviews.removeAll()             // seeded captures carry no in-session snapshot (they came from disk)
        completedReviews.removeAll()
        windowStats.removeAll()
        captureWindow = nil
        workingVariant = variant
        workingOccludesEyes = occludes
        workingPhase = .review          // at review: `recapture(pose)` is honoured and its commit returns here
        qualityStreak = 0
        framesSinceProgress = 0
        clearSubjectLockStateLocked()
        recaptureCameFromReview = false
        lock.unlock()
        DispatchQueue.main.async {
            self.activeVariant = variant
            self.completedVariants = []
            self.thumbnails = [:]
            self.completedThumbnails = [:]
            self.phase = .review
            self.subjectLockLost = false
            self.activeTargetPose = nil   // single-look redo pulses via the recapture slot, not the cursor
        }
        // Now drop + hunt just the tapped look. From `.review` this is honoured (not the empty-harvest
        // no-op), records `recaptureCameFromReview = true`, and on commit returns to review with the one
        // fresh capture in place and every seeded + preserved capture intact. The directed cursor is NOT
        // reset here — single-look redo rides the `.recapturing` branch, which never consults it.
        recapture(pose)
    }

    /// Rename the ACTIVE variant pass in place (item 53 — the add-a-look journey's inline look-name edit). The
    /// add-a-look journey scopes a recapture to a NEW variant minted with a default name ("New look"); the
    /// journey's first screen surfaces that name under a dashed underline, and committing the edit calls here so
    /// every capture this pass goes on to commit is tagged with the chosen name. It renames ONLY the live
    /// working/active variant — no captures exist for it yet on this fresh scoped pass — so the bare set and any
    /// other variants ride untouched. A blank or unchanged name is a no-op (the field reverts); a name that
    /// already names another of this person's sets is refused via `isVariantNameTaken` (no silent merge). Only
    /// meaningful while recording a named variant (the base set has no name to rename).
    func renameActiveVariant(to rawName: String) {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        let current = workingVariant
        lock.unlock()
        guard let current, !trimmed.isEmpty, trimmed != current, !isVariantNameTaken(trimmed) else { return }
        lock.lock()
        workingVariant = trimmed
        lock.unlock()
        DispatchQueue.main.async { self.activeVariant = trimmed }
    }

    static let allPoses = EnrolmentPose.allCases

    /// The DIRECTED sweep order (item C): the order the voice-led director walks the cells, chosen so the
    /// subject moves smoothly rather than jumping across the face — start frontal (straight, then smile),
    /// drop to the chin (down, down-right), sweep right and up (right, up-right, up), then across the top
    /// and down the left side (up-left, left, down-left). This is PRESENTATION ONLY: it sets which slot is
    /// the active target when, never how a capture is stored. The persisted/save order is the unchanged
    /// canonical `allPoses` (rawValue order, read by `currentPerson()`/`finishedPerson()`), so the directed
    /// sweep never reorders the stored template set. Must contain every pose exactly once.
    static let directedOrder: [EnrolmentPose] = [
        .straight, .smile, .down, .downRight, .right, .upRight, .up, .upLeft, .left, .downLeft
    ]

    /// SKIP-AFTER-TIMEOUT backstop (item C): a directed target nobody can hit must never trap the sweep. If
    /// the active target stays unfilled this long while no best-of-window is open, the cursor skips past it
    /// (the slot stays empty and surfaces as a retakeable review gap). Long enough that a parent re-aiming a
    /// wriggly toddler isn't skipped, short enough the flow never deadlocks.
    // TODO(tune-on-device): directed skip timeout; tune with Carl — too short skips a re-aiming parent, too
    // long feels stuck.
    static let directedSkipSeconds: Double = 12.0

    // MARK: - Subject lock (spec §10 capture-trigger contract)

    /// Per-frame subject-lock maintenance, on the camera queue. Feed it this frame's candidate subject (the
    /// clear dominance winner that also clears the floor, or nil when the frame has none) and it returns the
    /// face the harvest may process this frame — the LOCKED subject — or nil when the trigger must stay
    /// silent. Tracking is geometric continuity ONLY (IoU against the last track box); no embedding is ever
    /// computed here, so a bystander is never biometrically represented even transiently in lock state.
    ///
    /// State machine:
    /// - No lock + fresh arm -> the first candidate locks instantly (the operator framed their subject).
    /// - Locked + overlapping candidate within grace -> accept; the track box and timestamp update.
    /// - Locked + NON-overlapping candidate (a swap), or no candidate -> lock loss this frame: any open
    ///   best-of-window is CANCELLED (discard, no commit, no haptic) and nothing is accepted. Within grace
    ///   the track survives, so the real subject re-attaches instantly when it overlaps again.
    /// - Grace lapsed -> the track is dropped (anyone could be standing in that box now) and re-acquisition
    ///   requires `subjectReacquireStreak` CONSECUTIVE clear-winner-over-floor frames; until the streak
    ///   completes the trigger stays silent.
    private func trackSubject(_ candidate: FaceBox?, at time: Double) -> FaceBox? {
        lock.lock()
        var accepted: FaceBox?
        var lockLostThisFrame = false

        if let c = candidate {
            if let trackBox = subjectTrackBox {
                if time - subjectLastSeenAt > Self.subjectTrackGraceSeconds {
                    // The track outlived its grace: geometric continuity is broken, so even a perfectly
                    // overlapping face must re-earn the lock. This frame is the first of that streak.
                    subjectTrackBox = nil
                    subjectReacquisitionRequired = true
                    subjectReacquisitionCount = 1
                    lockLostThisFrame = true
                } else if Self.iou(c.rect, trackBox) >= Self.subjectTrackIoU {
                    // Continuity holds: this is the locked subject. Update the track.
                    subjectTrackBox = c.rect
                    subjectLastSeenAt = time
                    accepted = c
                } else {
                    // A clear subject that does NOT overlap the track is a DIFFERENT face (a swap). The
                    // trigger goes silent; the track survives within grace so the real subject can re-attach.
                    lockLostThisFrame = true
                }
            } else if subjectReacquisitionRequired {
                // Post-grace: only a sustained clear streak re-establishes the lock.
                subjectReacquisitionCount += 1
                if subjectReacquisitionCount >= Self.subjectReacquireStreak {
                    subjectTrackBox = c.rect
                    subjectLastSeenAt = time
                    subjectReacquisitionRequired = false
                    subjectReacquisitionCount = 0
                    accepted = c
                }
            } else {
                // Fresh arm: the first clear-winner face over the floor becomes the locked subject.
                subjectTrackBox = c.rect
                subjectLastSeenAt = time
                accepted = c
            }
        } else {
            // No clear subject candidate this frame (no face, ambiguous pair, or sub-floor only).
            subjectReacquisitionCount = 0   // a re-acquisition streak must be consecutive
            if subjectTrackBox != nil {
                lockLostThisFrame = true
                if time - subjectLastSeenAt > Self.subjectTrackGraceSeconds {
                    subjectTrackBox = nil
                    subjectReacquisitionRequired = true
                }
            }
        }

        // Lock loss cancels any open best-of-window: discard, no commit, no haptic (spec §10 rule 1).
        var cancelledSlot: EnrolmentPose?
        if lockLostThisFrame, let w = captureWindow {
            captureWindow = nil
            cancelledSlot = w.slot
            qualityStreak = 0
        }
        // DIRECTED skip-clock guard (item C): a lock-lost frame is not the subject's fault, so it must not
        // count toward the skip-after-timeout. Restamp the directed skip clock on every lock-lost frame so a
        // child who steps out of frame and returns resumes on the SAME active target rather than finding it
        // skipped (mirrors how `framesSinceProgress` resets on a no-progress frame).
        if lockLostThisFrame { activeTargetEnteredAt = time }
        let lostForUI = subjectReacquisitionRequired
        let publishLost = (lastPublishedLockLost != lostForUI)
        if publishLost { lastPublishedLockLost = lostForUI }
        lock.unlock()

        if let slot = cancelledSlot {
            DispatchQueue.main.async { if self.windowingPose == slot { self.windowingPose = nil } }
        }
        if publishLost {
            DispatchQueue.main.async { self.subjectLockLost = lostForUI }
        }
        return accepted
    }

    /// Re-arm the subject lock for a fresh acquisition: the next clear-winner face over the floor locks
    /// instantly (no streak). Called wherever the harvest (re-)arms — Start's countdown completing,
    /// beginVariant, beginNextPerson, scopeRecapture — and on teardown (stop/reset). Must NOT be called
    /// while `lock` is held (NSLock is not reentrant); the in-lock paths clear the same fields inline.
    private func rearmSubjectLock() {
        lock.lock()
        clearSubjectLockStateLocked()
        lock.unlock()
        DispatchQueue.main.async { if self.subjectLockLost { self.subjectLockLost = false } }
    }

    /// Clear the subject-lock fields. MUST be called with `lock` already held (the re-arm paths that are
    /// already inside a critical section use this directly; their main-dispatch blocks clear the published
    /// `subjectLockLost` mirror themselves).
    private func clearSubjectLockStateLocked() {
        subjectTrackBox = nil
        subjectReacquisitionRequired = false
        subjectReacquisitionCount = 0
        lastPublishedLockLost = false
    }

    // MARK: - Snapshot accessors + zeroing

    /// The wider review snapshot for a slot (context image + matcher-rect + score) for the dashed-crop
    /// review overlay. nil for an unfilled slot. The image is read-only and never copied to disk.
    func review(for pose: EnrolmentPose) -> SlotReview? {
        lock.withLock { reviews[pose] }   // #236: single-scope read, released on every exit path
    }

    /// The stored headline score (0...1) of a slot's committed capture, for the review badge. nil if the
    /// slot isn't filled.
    func captureScore(for pose: EnrolmentPose) -> Double? {
        lock.withLock { captures[pose]?.score }   // #236
    }

    /// A BANKED pass's review snapshot for one slot (the review set selector, feedback item 4): the wider
    /// context crop + matcher-rect + score retained when that pass finished, keyed by its variant (`nil` =
    /// the base set). nil when that set/slot has no banked snapshot. Same privacy posture as `review(for:)`:
    /// in-memory only, never written, zeroed on every teardown path.
    func bankedReview(for pose: EnrolmentPose, variant: String?) -> SlotReview? {
        lock.withLock { completedReviews[variant]?[pose] }   // #236
    }

    /// The sets recorded THIS SESSION, for the review screen's set selector (feedback item 4): the base
    /// set first (always), then each banked eyewear variant in recorded order, then the active variant if
    /// it is not banked yet. Main-thread display aggregate (reads the @Published mirrors).
    var reviewSets: [String?] {
        var sets: [String?] = [nil]
        for v in completedVariants where !sets.contains(v) { sets.append(v) }
        if let active = activeVariant, !sets.contains(active) { sets.append(active) }
        return sets
    }

    /// DEV-ONLY: the transient seed-vs-best stat (`WindowStat`) for a slot's committed best-of-window, for the
    /// developer review readout. nil for an unfilled slot. Display-only — never persisted; carries no pixels.
    func windowStat(for pose: EnrolmentPose) -> WindowStat? {
        lock.withLock { windowStats[pose] }   // #236
    }

    /// Push the live capture threshold the harvest loop should use from now on. Called from the enrolment
    /// view on appear and on every change of the Settings > Developer slider, so the camera-queue loop —
    /// which reads `liveCaptureThreshold` under the lock each frame — picks up a drag immediately, with no
    /// re-arm. Lock-guarded to cross the UI -> camera-queue boundary safely.
    func setCaptureThreshold(_ value: Double) {
        lock.withLock { liveCaptureThreshold = value }   // #236
    }

    /// Zero EVERY in-memory captured frame, crop, and snapshot. The single chokepoint the privacy
    /// invariant relies on: call it on confirm, reset, stop, and any teardown (ADR-0004 / Flow A). The
    /// only references to the CoreGraphics backing buffers are here, so clearing releases them.
    func zeroAllSnapshots() {
        lock.lock()
        reviews.removeAll()
        completedReviews.removeAll()   // banked-pass review snapshots: same memory-only privacy invariant
        windowStats.removeAll()   // dev display state: cleared alongside the review snapshots
        captureWindow = nil   // release the in-flight best frame held by an open window
        lock.unlock()
        DispatchQueue.main.async {
            self.thumbnails = [:]
            self.completedThumbnails = [:]   // banked-pass thumbnails (CGImages): cleared with the snapshots
            self.windowingPose = nil
        }
    }

    // MARK: - Lifecycle

    /// Power the camera on for PREVIEW ONLY, with an explicit permission check. Call this from the
    /// enrolment screen's `.task`. The session runs and feeds `previewImage`, but no biometric processing
    /// happens until `start()` arms it. Fails loud on denial (no silent spinner).
    @MainActor
    func powerOnCamera() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            beginPreview()
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            if granted { beginPreview() } else { cameraState = .denied }
        case .denied, .restricted:
            cameraState = .denied
        @unknown default:
            cameraState = .denied
        }
    }

    /// Configure + start the session for live preview. Assumes permission is granted. Idempotent at the
    /// CameraSession layer; the configure call seeds orientation + inputs.
    @MainActor
    private func beginPreview() {
        cameraState = .starting
        haptic.prepare()
        camera.configure()
        camera.start()
        if !camera.hasInput { cameraState = .noInput }
    }

    /// Arm capture: the Start button action. The camera is ALREADY running (from powerOnCamera); this only
    /// flips on biometric processing in the harvest loop — but ONLY after a one-time "get ready" 3-2-1
    /// countdown so the operator can frame the person first. Throughout the count `isCapturing` stays false,
    /// so the harvest loop's `guard isCapturing` blocks every detection / crop / embed; the preview still
    /// updates (above that guard). The countdown is CANCELLABLE: every teardown cancels it (see
    /// `cancelCountdown`), and the task honours `Task.isCancelled` between ticks, so a count abandoned by
    /// leaving the screen can never arm capture after the fact. Idempotent: a no-op if already capturing or
    /// already counting, and gated on a camera choice. "Next" (`beginNextPerson()`) does NOT use this path —
    /// it re-arms instantly with no countdown. Called on the main thread (the Start button action / tests);
    /// the countdown itself runs as a `@MainActor` task so its `@Published` mutations stay on main.
    func start() {
        guard !isCapturing, countdown == nil, selectedCamera != nil else { return }
        let ticks = Self.countdownStart
        let tick = countdownTickSeconds
        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.countdown = ticks
            var current = ticks
            while current > 0 {
                try? await Task.sleep(nanoseconds: UInt64(tick * 1_000_000_000))
                if Task.isCancelled { return }   // left mid-count: do NOT arm, leave countdown cleared by teardown
                current -= 1
                self.countdown = current > 0 ? current : nil
            }
            // Reached zero without cancellation: clear the task handle, re-arm the subject lock for a
            // fresh acquisition (the first clear face over the floor will lock; spec §10), reset the directed
            // cursor to the top of the sequence for this fresh sweep (item C), and ONLY NOW arm biometric
            // processing.
            self.rearmSubjectLock()
            self.resetDirectedCursor()
            self.countdownTask = nil
            self.isCapturing = true
            self.armDirectedTarget()   // surface the first directed target's pulse + voice the instant we arm
        }
    }

    /// Reset the directed cursor for a fresh sweep WITHOUT holding the lock (the start-countdown completion
    /// path, which runs on the main actor outside any critical section). Clears the published active-target
    /// mirror too so the first armed frame republishes it cleanly. The in-lock reset paths use
    /// `resetDirectedCursorLocked` directly.
    private func resetDirectedCursor() {
        lock.lock()
        resetDirectedCursorLocked()
        lock.unlock()
        DispatchQueue.main.async { if self.activeTargetPose != nil { self.activeTargetPose = nil } }
    }

    /// Publish the FIRST directed active target the instant capture arms (item C), so the pulse + voice cue
    /// appear immediately rather than waiting on the first camera frame. Called from the armed-start paths
    /// (start-countdown completion, beginNextPerson, beginVariant) AFTER the cursor has been reset for the
    /// fresh sweep. Reads the current filled set so it points at the first still-empty pose (`.straight` for
    /// an empty grid). A no-op effect when there is nothing to harvest (every slot already filled).
    private func armDirectedTarget() {
        lock.lock()
        // Only the directed HARVEST has an active target. A sweep armed (or re-armed via Start) while a
        // single-look redo is in flight (`.recapturing`) must leave `activeTargetPose` nil — its pulse comes
        // from the recapture slot, not the directed cursor.
        guard workingPhase == .harvesting else { lock.unlock(); return }
        let target = activeTargetLocked(filled: Set(captures.keys))
        reconcileActiveTargetLocked(target)
        lock.unlock()
    }

    /// Cancel any in-flight get-ready countdown and clear its display state, so a count abandoned mid-flight
    /// can never later flip `isCapturing` true. Safe to call when no countdown is running. `countdown` is
    /// @Published, so this hops to main to clear it; the cancelled task's `Task.isCancelled` check then
    /// prevents it arming even if it had already passed a tick.
    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        DispatchQueue.main.async { self.countdown = nil }
    }

    func stop() {
        camera.stop()
        // Cancel any in-flight get-ready countdown FIRST, so leaving mid-count can never arm capture after
        // the screen is gone (the task's cancellation check blocks the post-tick `isCapturing = true`).
        cancelCountdown()
        // Privacy invariant (ADR-0004 / Flow A): leaving the screen must not leave any captured crop or
        // snapshot in memory. Confirmation is an explicit action on the review screen; an un-confirmed
        // session is dropped here.
        zeroAllSnapshots()   // also clears any open best-of-window (the in-flight best frame)
        rearmSubjectLock()   // drop the subject track: a later session acquires fresh (geometry-only state)
        resetDirectedCursor()   // drop the directed active target: a later sweep restarts the sequence
        DispatchQueue.main.async {
            self.nudge = nil
            self.liveScore = nil
            self.isCapturing = false   // ensure leaving ends disarmed even if a count was mid-flight
        }
    }

    /// Belt-and-braces teardown (Refs #183): if the model is deallocated without a preceding `stop()` —
    /// the view's `onDisappear`/`.task`-cancellation never ran — the owned `AVCaptureSession` (and the
    /// camera's orientation observer) would otherwise leak, the session running on indefinitely. Stop the
    /// camera here so the session is always torn down with its owner. This is idempotent with `stop()`:
    /// `CameraSession.stop()` is guarded (`if self.session.isRunning`) and its observer removal is a safe
    /// no-op when already removed, so a deinit after a normal `stop()` does nothing. We deliberately do NOT
    /// replay the full `stop()` here — the lock-guarded capture state and snapshots are released with the
    /// object, the `[weak self]` countdown task cannot be retaining us by the time deinit runs, and the
    /// `@Published` UI-state clears are pointless on a half-deallocated object. The leak is the live session;
    /// stopping it is the whole job.
    deinit {
        camera.stop()
    }

    /// Point the live preview at a specific camera (the selector taps), and record the choice so Start
    /// can enable. Switches only if the requested side differs from the current one.
    func selectCamera(_ facing: Facing) {
        selectedCamera = facing
        camera.select(position: facing.position)
        DispatchQueue.main.async { self.cameraIsFront = (facing.position == .front) }
    }

    func flipCamera() {
        camera.switchCamera()
        DispatchQueue.main.async {
            self.cameraIsFront = (self.camera.position == .front)
            self.selectedCamera = self.cameraIsFront ? .myself : .inFront
        }
    }

    /// Clear all slots and start a fresh person with a new default name. Camera keeps running, but capture
    /// is disarmed so beginning biometric capture for the new person is again a deliberate, consented act.
    /// In recapture mode the name is fixed, so it is preserved, not regenerated. Zeroes all snapshots.
    func reset() {
        cancelCountdown()   // reset disarms: abandon any in-flight get-ready countdown so it can't arm later
        lock.lock()
        captures.removeAll()
        completedCaptures.removeAll()   // drop every banked pass (base + variants) for the fresh start
        // preservedCaptures is deliberately NOT cleared: a scoped recapture's other-set captures must survive a
        // mid-session "clear" so completing still merges them back (clearing would resurrect the full-overwrite
        // bug item 3 fixes). It carries embeddings but NO pixels, so it is outside the Flow A snapshot invariant.
        workingVariant = nil            // back to the mandatory no-glasses base pass
        workingOccludesEyes = false     // the base pass never occludes the eyes (spec §13)
        reviews.removeAll()
        completedReviews.removeAll()   // banked-pass review snapshots (context pixels): same memory-only invariant
        windowStats.removeAll()   // dev display state: cleared alongside the review snapshots
        captureWindow = nil   // drop any in-flight best frame
        workingPhase = .harvesting
        qualityStreak = 0
        framesSinceProgress = 0
        resetDirectedCursorLocked()     // fresh sweep: directed cursor back to the top of the sequence
        clearSubjectLockStateLocked()   // a fresh start acquires a fresh subject (spec §10)
        recaptureCameFromReview = false
        lock.unlock()
        DispatchQueue.main.async {
            self.thumbnails = [:]
            self.completedThumbnails = [:]   // banked-pass thumbnails (CGImages): zeroed with the snapshots
            self.nudge = nil
            self.liveScore = nil
            self.windowingPose = nil
            self.activeTargetPose = nil      // republished by the first armed harvest frame
            self.phase = .harvesting
            self.wasSaved = false
            self.isCapturing = false
            self.activeVariant = nil
            self.completedVariants = []
            self.subjectLockLost = false
            // #813 — clear the surname alongside the name, so a fresh person never inherits the previous
            // one's surname. A recapture keeps both (it is still the same person).
            if !self.isRecapture {
                self.name = Self.defaultName()
                self.surname = ""
            }
        }
    }

    /// Begin a FRESH person while KEEPING capture armed and the camera running. The "Next" action: the
    /// current person has already been committed (auto-saved), so this only clears the slots + snapshots,
    /// mints a NEW stable id (so the next person upserts to its own record, not the previous one), resets a
    /// fresh "Member XXXX" default name, and returns to harvesting — WITHOUT disarming. `isCapturing` stays
    /// true, so the harvest loop keeps running with no re-Start and no camera re-pick. Distinct from
    /// `reset()`, which disarms (a fresh person there must re-arm via Start). Zeroes all snapshots first
    /// (ADR-0004 / Flow A: no captured crop or snapshot may survive into the next person).
    func beginNextPerson() {
        // "Next" re-arms INSTANTLY (no countdown). Defensively cancel any stray in-flight count so a leftover
        // one cannot resolve and disturb the still-armed fresh person; `isCapturing` stays true (set below).
        cancelCountdown()
        lock.lock()
        captures.removeAll()
        completedCaptures.removeAll()   // the next person starts with no banked passes
        preservedCaptures.removeAll()   // "Next" begins a genuinely new person: no prior set may bleed across
        workingVariant = nil            // the next person starts on the mandatory no-glasses base pass
        workingOccludesEyes = false     // the base pass never occludes the eyes (spec §13)
        reviews.removeAll()
        completedReviews.removeAll()   // banked-pass review snapshots (context pixels): zeroed for the new person
        windowStats.removeAll()   // dev display state: cleared for the fresh person
        captureWindow = nil   // drop any in-flight best frame from the previous person
        workingPhase = .harvesting
        qualityStreak = 0
        framesSinceProgress = 0
        resetDirectedCursorLocked()     // fresh sweep for the new person: directed cursor to the top
        clearSubjectLockStateLocked()   // "Next" re-arms: the NEW person is a fresh subject acquisition
        recaptureCameFromReview = false
        lock.unlock()
        DispatchQueue.main.async {
            self.thumbnails = [:]
            self.completedThumbnails = [:]   // banked-pass thumbnails (CGImages): zeroed for the new person
            self.nudge = nil
            self.liveScore = nil
            self.windowingPose = nil
            self.activeTargetPose = nil      // republished by the first armed harvest frame of the new sweep
            self.phase = .harvesting
            self.wasSaved = false
            self.activeVariant = nil
            self.completedVariants = []
            self.subjectLockLost = false
            self.newPersonID = UUID()          // a fresh record for the next person
            self.name = Self.defaultName()
            self.surname = ""                  // #813 — a fresh person starts with no surname captured
            // isCapturing deliberately stays true: capture remains armed for the next person.
        }
        // Capture stays armed across "Next", so surface the new sweep's first directed target immediately
        // (dispatched after the reset above, so it lands last and the pulse + voice are ready at once).
        armDirectedTarget()
    }

    /// Mark this session's person as persisted (Confirm / Confirm & Next), so a stray teardown does not
    /// re-handle the same person.
    func markSaved() { wasSaved = true }

    // MARK: - Eyewear variants (glasses-aware enrolment, Refs #92)

    /// The user-facing title for the current pass: "Reading glasses pass" for a named eyewear variant, or
    /// the plain base-set instruction otherwise. Display-only.
    var passTitle: String {
        if let v = activeVariant { return "\(v.capitalizingFirstLetter()) pass" }
        return "No-glasses set"
    }

    /// Whether `name` clashes with an eyewear variant already recorded OR currently being recorded this
    /// session (case/space-insensitive), so the view can block a duplicate. Covers both the banked variants
    /// (`completedVariants`) and the active pass (`activeVariant`) — the active variant isn't banked until the
    /// NEXT pass starts, so without it a user could re-add the very variant they're recording. The base set
    /// has no name to clash with.
    func isVariantNameTaken(_ name: String) -> Bool {
        let needle = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return false }
        if activeVariant?.lowercased() == needle { return true }
        return completedVariants.contains { $0.lowercased() == needle }
    }

    /// Begin an ADDITIVE eyewear-variant pass (Refs #92): bank the just-finished pass's captures, then
    /// re-run the SAME grid harvest with every capture tagged `variant`. Called from the review screen
    /// after the base set (and any earlier variants) are done — never before the base set, so the canonical
    /// no-glasses recall path is always recorded first. Keeps capture ARMED (like "Next"), reuses the SAME
    /// person id (these captures append to the same person), and does NOT touch the name. Idempotent-safe:
    /// a blank or duplicate name is rejected (no-op) so the loud-up-front-instruction invariant holds and we
    /// never bank a pass under an unnamed/duplicate variant.
    ///
    /// The banked pass's captures already carry their own variant tag (nil for the base set, the prior
    /// variant's name for an earlier variant) and `occludesEyes` bit, so appending them to
    /// `completedCaptures` preserves the full labelled history. The new pass's cells start empty and
    /// will commit tagged with `variant` and the supplied `occludesEyes`.
    ///
    /// - Parameter occludesEyes: whether this eyewear COVERS the eyes (sunglasses / goggles; spec §13, the
    ///   sunglasses trust tier). The user's explicit one-bit declaration — never inferred from the free-text
    ///   name or the pixels. `true` holds every capture this pass commits to the matcher's stricter bar so a
    ///   sunglasses template can never wave a stranger through. Defaults to `false` (eyes visible — bare or
    ///   clear/reading glasses). The base no-glasses set is never started via this path, so it is always
    ///   `false`.
    func beginVariant(named rawName: String, occludesEyes: Bool = false) {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isVariantNameTaken(trimmed) else { return }
        // "Add variant" re-arms instantly (no countdown), exactly like "Next"; defensively cancel any stray
        // in-flight count so it can't resolve and disturb the armed variant pass.
        cancelCountdown()
        lock.lock()
        // Bank the pass that just finished (its captures carry their own correct tags) before clearing.
        let finishingVariant = workingVariant
        let banked = Self.allPoses.compactMap { captures[$0] }
        completedCaptures.append(contentsOf: banked)
        // Retain the finished pass's review snapshots, keyed by its variant, so the review set selector
        // (item 4) can still draw that set's constellation after the new pass starts. In-memory only.
        completedReviews[finishingVariant] = reviews
        let finishedThumbnails = thumbnailsSnapshot()
        captures.removeAll()
        reviews.removeAll()
        windowStats.removeAll()
        captureWindow = nil
        workingVariant = trimmed              // every capture this pass commits is tagged with the new variant
        workingOccludesEyes = occludesEyes    // ...and stamped with the eyes-occluded bit for the trust tier
        workingPhase = .harvesting
        qualityStreak = 0
        framesSinceProgress = 0
        resetDirectedCursorLocked()     // a variant pass is a fresh sweep: directed cursor to the top
        clearSubjectLockStateLocked()   // a variant pass re-arms: acquire the subject fresh (spec §10)
        recaptureCameFromReview = false
        lock.unlock()
        DispatchQueue.main.async {
            // The just-banked pass, if it was itself an eyewear variant, joins the recorded list (the base
            // set carries no name, so a nil finishingVariant adds nothing).
            if let finishingVariant, !self.completedVariants.contains(finishingVariant) {
                self.completedVariants.append(finishingVariant)
            }
            // Retain the finished pass's published thumbnails for its set's constellation in review.
            self.completedThumbnails[finishingVariant] = finishedThumbnails
            self.activeVariant = trimmed
            self.thumbnails = [:]
            self.nudge = nil
            self.liveScore = nil
            self.windowingPose = nil
            self.activeTargetPose = nil      // republished by the first armed frame of the variant sweep
            self.phase = .harvesting
            self.subjectLockLost = false
            // isCapturing stays true: the variant pass harvests with no re-Start.
        }
        // The variant pass stays armed, so surface its first directed target immediately (dispatched after
        // the reset above, so the pulse + voice are ready at once).
        armDirectedTarget()
    }

    /// A main-thread-consistent copy of the active pass's published thumbnails, read on the camera queue when
    /// banking a finished pass. `thumbnails` is only mutated on main, and `beginVariant` is called from main
    /// (the review screen's "Add variant" action), so this read sees the pass's full set.
    private func thumbnailsSnapshot() -> [EnrolmentPose: CGImage] { thumbnails }

    // MARK: - Review / recapture / confirm

    /// Move to review (all cells are filled, or — DIRECTED, item C — the sweep ran the sequence out with
    /// some slots skipped). Called from the harvest loop. Clears the directed active-target pulse + its
    /// publish memory so review opens with no stale active target.
    private func enterReview() {
        lock.lock()
        workingPhase = .review
        lastPublishedActiveTarget = nil   // directed: no active target while reviewing
        // Snapshot the banked embeddings (this pass's filled slots + every completed pass) under the lock for
        // the end-of-sweep cohesion readout (Signal A, #282). These are the SAME embeddings already in memory;
        // we never re-embed. Carries the biometric vectors but NO pixels.
        let banked = completedCaptures + Array(captures.values)
        lock.unlock()
        logSetCohesion(banked)
        let cohesion = Self.perLookCohesion(banked)
        let pooled = SetQuality.cohesion(banked)
        DispatchQueue.main.async {
            self.nudge = nil
            self.activeTargetPose = nil
            self.setCohesionPerLook = cohesion
            self.pooledCohesion = pooled
            self.phase = .review
        }
    }

    /// DEV instrumentation (Signal A, #282): log the end-of-sweep set cohesion — mean pairwise cosine over the
    /// banked embeddings — broken down PER LOOK/variant cluster AND the pooled cross-look number. The pooled
    /// number alone hides a cohesive second LOOK (its captures dilute against the base set), so both are
    /// reported. A LOOK with fewer than two captures has no pair and reports "n/a" rather than a fabricated
    /// value. No banner, no gate, no blocking — developer readout only. Embeddings are not pixels; the whole
    /// channel is gated on MYCLICK_DEVELOPER, which ships in Release (ADR-0047), so it is present in the public
    /// build but only exercised under the runtime-hidden Developer surface — not compiled out. Reuses
    /// RecognitionKit's `SetQuality.cohesion`, so the bench and the app compute the identical number.
    private func logSetCohesion(_ captures: [QualityCapture]) {
        #if MYCLICK_DEVELOPER
        guard !captures.isEmpty else { return }

        let perLook = Self.perLookCohesion(captures)
            .map { "\($0.name)(n=\($0.count)):\(SetCohesionReadout.fmt($0.cohesion))" }
            .joined(separator: " ")

        // Pooled cross-look number over every banked capture.
        let pooled = SetCohesionReadout.fmt(SetQuality.cohesion(captures))

        windowLog.info(
            "enrol-cohesion pooled(n=\(captures.count, privacy: .public)):\(pooled, privacy: .public) \(perLook, privacy: .public)"
        )
        #endif
    }

    /// Group a capture set into PER-LOOK cohesion readouts (#282, Signal A) — one entry per `variant` cluster
    /// (nil == the base no-glasses look), each carrying its capture count and `SetQuality.cohesion` (nil for a
    /// look with fewer than two captures, so the UI shows "n/a" rather than a fabricated number). Stable order:
    /// base first, then named variants alphabetically, so successive readouts line up. Pure (no pixels, no I/O)
    /// — shared by the dev log line and the dev-gated on-screen readout so the two never drift.
    static func perLookCohesion(_ captures: [QualityCapture]) -> [SetCohesionReadout] {
        let byLook = Dictionary(grouping: captures, by: { $0.variant })
        let orderedKeys = byLook.keys.sorted { (a, b) in
            switch (a, b) {
            case (nil, nil): return false
            case (nil, _):   return true            // base set leads
            case (_, nil):   return false
            case let (l?, r?): return l < r
            }
        }
        return orderedKeys.map { key in
            let group = byLook[key] ?? []
            return SetCohesionReadout(name: key ?? "base",
                                      count: group.count,
                                      cohesion: SetQuality.cohesion(group))
        }
    }

    /// DIRECTED terminal-via-exhaustion (item C): the harvest sweep has no active target left — every pose is
    /// filled OR was skipped-this-sweep — so review is entered even though the grid is not complete, carrying
    /// the skipped slots as retakeable dashed gaps. Distinct from the all-filled path only in intent; the
    /// transition is identical, so it funnels through `enterReview`.
    private func enterReviewFromExhaustedSweep() {
        enterReview()
    }

    /// Return a finished recapture to OPEN HARVESTING (review finding 10): cells remain unfilled and the
    /// redo did not come from review, so the sweep continues hunting the empties instead of forcing review
    /// (and the auto-commit of a partial person that used to come with it).
    private func resumeHarvesting() {
        lock.lock()
        workingPhase = .harvesting
        recaptureCameFromReview = false
        qualityStreak = 0
        framesSinceProgress = 0
        // DIRECTED (item C): a retargeted redo resumed harvesting with cells still empty (e.g. another look
        // was dropped mid-redo). The directed cursor may have run the sequence out on the original sweep, so
        // REWIND it to re-scan from the top for whatever remains empty — otherwise `activeTargetLocked`
        // returns nil (cursor past end) and the terminal rule would wrongly bounce a half-filled grid into
        // review. Clearing `skippedThisSweep` lets a previously-skipped-then-emptied pose be revisited too.
        directedSequence = Self.directedOrder
        activeTargetIndex = 0
        skippedThisSweep.removeAll()
        activeTargetEnteredAt = now()
        lastPublishedActiveTarget = nil   // republished by the next harvest frame
        lock.unlock()
        DispatchQueue.main.async {
            self.nudge = nil
            self.phase = .harvesting
        }
    }

    /// Redo exactly one slot: drop its capture + snapshot and hunt for ONLY that look, ignoring all other
    /// angles. Privacy invariant: the redone slot's crop/snapshot is zeroed immediately (its old frame is
    /// invalidated); the other slots are untouched.
    ///
    /// GUARD (review finding 10): a recapture is honoured only from REVIEW, while RETARGETING an in-flight
    /// recapture (the existing tap-another-cell behaviour), or when the grid is complete. A stray tap on a
    /// filled constellation cell MID-HARVEST is a NO-OP — it can no longer abort the sweep and auto-commit
    /// a partial person. Where the recapture came from is recorded so its commit returns there: a
    /// review-born recapture returns to review; any other origin resumes harvesting while cells remain
    /// (see `captureSlot`).
    func recapture(_ pose: EnrolmentPose) {
        lock.lock()
        let phaseNow = workingPhase
        let gridComplete = Self.isComplete(filledCount: captures.count)
        let allowed: Bool = {
            switch phaseNow {
            case .review: return true
            case .recapturing: return true   // retarget an in-flight redo
            case .harvesting: return gridComplete
            }
        }()
        guard allowed else {
            lock.unlock()
            return   // mid-harvest tap: NO-OP (finding 10)
        }
        recaptureCameFromReview = (phaseNow == .review)
        captures[pose] = nil
        reviews[pose] = nil
        windowStats[pose] = nil   // dev display state: drop just this slot's stat (the others stand)
        captureWindow = nil   // abandon any open window before hunting the redone look
        workingPhase = .recapturing(pose)
        qualityStreak = 0
        framesSinceProgress = 0
        // DIRECTED (item C): a single-look redo rides the `.recapturing` branch, NOT the directed cursor, so
        // its pulse must come from `activeRecaptureSlot`, never a doubled `activeTargetPose`. Clear the
        // directed publish memory so no stale active-target pulse lingers under the recapture pulse.
        lastPublishedActiveTarget = nil
        // A redo is its own one-target flow — never gated behind a re-centre. Drop any in-progress beat.
        awaitingRecentre = false
        recentreGate.reset()
        recentreReprompted = false
        lock.unlock()
        DispatchQueue.main.async {
            self.thumbnails[pose] = nil
            // The redo's pose nudge drives BOTH the on-screen line and (now) the voice via the shipped
            // `.onChange(of: nudge)` -> SpeechGate path — the director announces the redone look once.
            self.nudge = pose.nudge
            self.windowingPose = nil
            self.activeTargetPose = nil   // recapture pulse is the recapture slot, not the directed cursor
            self.phase = .recapturing(pose)
        }
    }

    /// Redo one slot OF A CHOSEN SET from the review screen (the set selector, feedback item 4). For the
    /// ACTIVE set this is exactly `recapture(pose)`. For a BANKED set it first swaps that set back in as
    /// the active pass — banking the current pass in its place, the mirror image of `beginVariant`'s
    /// banking step, using the same in-memory stores — and then runs the SAME single-slot recapture
    /// machinery, so the redo returns to review when it commits (it always starts from review). No new
    /// state machine: a swap is two moves over `captures`/`completedCaptures` and their snapshot mirrors,
    /// and everything stays inside the existing session-memory-only privacy invariant (ADR-0004).
    /// No-op unless the model is at review, or for a set this session never recorded.
    func retake(_ pose: EnrolmentPose, inSet variant: String?) {
        lock.lock()
        let active = workingVariant
        lock.unlock()
        if variant != active {
            guard activateBankedSet(variant) else { return }
        }
        recapture(pose)
    }

    /// Swap a BANKED set in as the active pass (the review set selector's cross-set retake). Banks the
    /// current pass exactly as `beginVariant` does (captures into `completedCaptures`, snapshots into
    /// `completedReviews`/`completedThumbnails`, the variant name into `completedVariants`), then restores
    /// the chosen set's captures into the per-slot `captures` dict and its snapshots into
    /// `reviews`/`thumbnails`, and points `workingVariant`/`workingOccludesEyes` at the restored set so a
    /// subsequent recapture commits with the right tags. Returns false (touching nothing) unless at
    /// review and the set was actually recorded this session.
    private func activateBankedSet(_ variant: String?) -> Bool {
        lock.lock()
        guard workingPhase == .review,
              completedReviews[variant] != nil
                || completedCaptures.contains(where: { $0.variant == variant }) else {
            lock.unlock()
            return false
        }
        // 1. Bank the active pass (mirror of `beginVariant`'s banking step).
        let finishingVariant = workingVariant
        let banked = Self.allPoses.compactMap { captures[$0] }
        completedCaptures.append(contentsOf: banked)
        completedReviews[finishingVariant] = reviews
        // 2. Restore the chosen set: pull its captures OUT of the banked pool into the per-slot dict
        //    (first capture per slot wins; a banked pass holds at most one per slot by construction).
        var restored: [EnrolmentPose: QualityCapture] = [:]
        var remaining: [QualityCapture] = []
        for capture in completedCaptures {
            if capture.variant == variant,
               let slot = EnrolmentPose.allCases.first(where: { $0.name == capture.pose }),
               restored[slot] == nil {
                restored[slot] = capture
            } else {
                remaining.append(capture)
            }
        }
        completedCaptures = remaining
        captures = restored
        reviews = completedReviews.removeValue(forKey: variant) ?? [:]
        windowStats.removeAll()   // dev display state belongs to the pass that recorded it; drop on swap
        captureWindow = nil
        workingVariant = variant
        // The restored set's eyewear context rides along so the redo's commit is tagged identically
        // (a sunglasses set stays eyes-occluded). The base set is always eyes-visible.
        workingOccludesEyes = restored.values.first?.occludesEyes ?? false
        lock.unlock()
        DispatchQueue.main.async {
            // The same dance on the published mirrors: the finishing pass's thumbnails bank under its
            // variant; the restored set's banked thumbnails become the active ones.
            self.completedThumbnails[finishingVariant] = self.thumbnails
            self.thumbnails = self.completedThumbnails.removeValue(forKey: variant) ?? [:]
            if let finishingVariant, !self.completedVariants.contains(finishingVariant) {
                self.completedVariants.append(finishingVariant)
            }
            if let variant { self.completedVariants.removeAll { $0 == variant } }
            self.activeVariant = variant
            self.windowingPose = nil
        }
        return true
    }

    /// The person to persist from WHATEVER is currently captured, for the auto-save commit path (leave,
    /// completion, Next). Built from the already-committed captures (embeddings extracted at capture time),
    /// in canonical pose order, carrying the stable `personID` and the current trimmed name. PARTIALS are
    /// allowed — one or more captures is enough (Carl confirmed). Returns nil only when there is nothing to
    /// save: zero captures, or a blank name. Because it always uses `personID`, committing the same session
    /// repeatedly upserts a single roster record (no duplicates).
    func currentPerson() -> EnrolledPerson? {
        lock.lock()
        let c = captures
        let banked = completedCaptures
        let preserved = preservedCaptures
        lock.unlock()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Preserved other-set captures (a targeted recapture) lead, then this session's banked passes, then
        // the current pass's filled slots — all in capture order.
        let ordered = preserved + banked + Self.allPoses.compactMap { c[$0] }
        guard !ordered.isEmpty, !trimmed.isEmpty else { return nil }
        // #813 — carry the captured surname (nil when none was typed; it is optional and never gates a save).
        return EnrolledPerson(id: personID, name: trimmed, captures: ordered, surname: trimmedSurname())
    }

    /// #813 — the captured surname, normalised for the `EnrolledPerson` boundary: a blank/whitespace field
    /// becomes `nil` ("no surname captured") rather than an empty string, so nothing downstream seals or
    /// stores an encrypted "". The surname is optional at family capture by design.
    private func trimmedSurname() -> String? {
        let trimmed = surname.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The COMPLETE person (every grid cell). Built from the already-committed captures (embeddings extracted
    /// at capture time), in canonical pose order, carrying the stable `personID`. nil until every cell is
    /// filled or the name is blank — the stricter completeness gate over `currentPerson()`, used by tests
    /// that assert on a fully-filled set.
    func finishedPerson() -> EnrolledPerson? {
        lock.lock()
        let c = captures
        let banked = completedCaptures
        let preserved = preservedCaptures
        lock.unlock()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isComplete(filledCount: c.count), !trimmed.isEmpty else { return nil }
        // Preserved other-set captures (a targeted recapture) first, then every pass banked earlier this
        // session (base + finished eyewear variants — Refs #92), then this pass's complete cells.
        let ordered = preserved + banked + Self.allPoses.compactMap { c[$0] }
        // #813 — carry the captured surname (nil when none was typed; optional by design).
        return EnrolledPerson(id: personID, name: trimmed, captures: ordered, surname: trimmedSurname())
    }

    // MARK: - Harvest loop

    /// Called per live frame on the camera background queue. Publishes the preview and (once armed) runs
    /// the best-of-window harvest. The preview is SUBJECT-ONLY BLURRED while the harvest is armed (spec
    /// §10's b2 contract): the harvest body runs FIRST so this frame's subject-lock state is current, then
    /// the published preview composites a full-frame blur with the locked subject's region sharp. Pre-arm
    /// and during the get-ready countdown the preview is the plain frame — no biometric processing runs
    /// there and the operator needs to frame the person.
    private func offer(frame: CGImage, cameraIsFront: Bool) {
        guard isCapturing else {
            // Pre-arm / countdown: plain preview, mark the camera running on the first frame.
            DispatchQueue.main.async {
                self.previewImage = frame
                if self.cameraState != .running { self.cameraState = .running }
            }
            return
        }
        harvest(frame: frame, cameraIsFront: cameraIsFront)
        publishMaskedPreview(frame)
    }

    /// Publish the armed-state preview: full-frame blur composited with the SHARP subject region while a
    /// subject lock is current (within its grace, so a momentary dropout keeps the last region); the whole
    /// frame blurred otherwise — never locked yet, or lost past grace (fail-closed; the capture trigger is
    /// silent then anyway). A failed composite publishes NOTHING: the preview holds its previous (already
    /// safe) image rather than ever showing the sharp frame while armed.
    private func publishMaskedPreview(_ frame: CGImage) {
        let nowTime = now()
        lock.lock()
        let inReview = (workingPhase == .review)
        let trackBox: CGRect? = {
            guard let box = subjectTrackBox,
                  nowTime - subjectLastSeenAt <= Self.subjectTrackGraceSeconds else { return nil }
            return box
        }()
        lock.unlock()
        // Review shows the grid, not the live preview: skip the per-frame composite (the last published
        // image — already masked — simply stands). Returning to capture resumes publishing immediately.
        guard !inReview else { return }

        let bounds = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
        let region = trackBox.map {
            SubjectMaskGeometry.subjectRegion(faceBox: $0, margin: Self.subjectRegionMargin,
                                              within: bounds)
        }
        #if MYCLICK_DEVELOPER
        let renderStart = CACurrentMediaTime()
        #endif
        guard let composited = subjectBlur.composite(frame: frame, sharpRegion: region) else {
            log.error("enrolment preview blur render failed; holding previous preview frame")
            return
        }
        #if MYCLICK_DEVELOPER
        let elapsedMs = (CACurrentMediaTime() - renderStart) * 1000
        #endif
        DispatchQueue.main.async {
            self.previewImage = composited
            if self.cameraState != .running { self.cameraState = .running }
            #if MYCLICK_DEVELOPER
            self.blurMillis = elapsedMs
            #endif
        }
    }

    /// The armed harvest body (see `offer`): runs the best-of-window harvest — a qualifying frame opens a
    /// short per-slot window, the best-scoring qualifying frame during the window is kept, and the winner
    /// is committed (embedded once) when the window elapses. Pure instrumentation otherwise — it never
    /// captures garbage to "make progress".
    private func harvest(frame: CGImage, cameraIsFront: Bool) {
        let nowTime = now()

        // STEP 1 — window-elapsed check, EVERY frame (even no-face frames), so an open window always closes
        // on time. If the active window has run its course, commit the stored best and return — but ONLY
        // while the subject lock still holds at commit time (spec §10's capture-trigger contract). If the
        // feed stalled long enough for the track's grace to lapse, the stored best is stale (anyone could be
        // standing in that box now) and the window is DISCARDED: no commit, no haptic.
        lock.lock()
        let elapsedWindow: CaptureWindow? = {
            if let w = captureWindow, nowTime - w.startedAt >= Self.captureWindow { return w }
            return nil
        }()
        let lockHoldsAtCommit = subjectTrackBox != nil
            && nowTime - subjectLastSeenAt <= Self.subjectTrackGraceSeconds
        lock.unlock()
        if let w = elapsedWindow {
            if lockHoldsAtCommit {
                commitWindow(w, cameraIsFront: cameraIsFront)
            } else {
                discardWindow(forSlot: w.slot)
            }
            return
        }

        // DIRECTED SKIP-AFTER-TIMEOUT (item C), STEP 1 continued — runs EVERY frame, even no-face ones, so a
        // pose nobody can hit can never trap the sweep. Only while we are harvesting, no window is open, and
        // the subject lock currently HOLDS (a lock-lost frame already restamped the clock in `trackSubject`,
        // so an absent subject never counts toward the skip): if the active target has been active at least
        // `directedSkipSeconds`, SKIP it — advance the cursor past it WITHOUT filling its slot, mark it
        // skipped-this-sweep (a review gap, not re-selected this sweep), reset the streak, and restamp the
        // clock. The next frame announces + pulses the new target (or routes to review if the sweep is now
        // exhausted). Never skip mid-window: an open window means the subject is on-angle and committing.
        lock.lock()
        if workingPhase == .harvesting, !awaitingRecentre, captureWindow == nil, lockHoldsAtCommit,
           let stuck = activeTargetLocked(filled: Set(captures.keys)),
           nowTime - activeTargetEnteredAt >= Self.directedSkipSeconds {
            skippedThisSweep.insert(stuck)
            // Move the cursor to the just-skipped pose's position so the forward scan resumes past it
            // (the skip set keeps it from being re-chosen; advancing the index keeps the scan O(1)-ish).
            if let idx = directedSequence.firstIndex(of: stuck) { activeTargetIndex = max(activeTargetIndex, idx + 1) }
            qualityStreak = 0
            framesSinceProgress = 0
            activeTargetEnteredAt = nowTime
        }
        lock.unlock()

        // Read phase + still-needed slots + the live capture threshold under the lock (no hop to main).
        lock.lock()
        let phaseNow = workingPhase
        let filled = Set(captures.keys)
        let threshold = liveCaptureThreshold
        let activeWindow = captureWindow
        // RE-CENTRE beat: while we are waiting for the subject to look straight again (after a pose banked),
        // the beat OWNS the prompt + the active-target pulse — do NOT compute/announce the next directed
        // target here, and do NOT open any window. The maintenance below (run after the face is tracked)
        // watches for a held-frontal face and, only then, clears the beat and arms the real next target.
        let inRecentre = (phaseNow == .harvesting) && awaitingRecentre
        // DIRECTED (item C): the single active target for this frame (nil when the sweep is exhausted). The
        // reconcile hops to main to publish the pulse + announce the target by voice ONLY on a real change.
        // Suppressed during the re-centre beat (the next pose is not announced until the subject re-centres).
        if phaseNow == .harvesting && !inRecentre {
            let directedTarget = activeTargetLocked(filled: filled)
            reconcileActiveTargetLocked(directedTarget)
        }
        lock.unlock()
        guard let targets = neededTargets(for: phaseNow, filled: filled), !targets.isEmpty else {
            publishLiveScore(nil)   // review (or nothing needed): the loop does no capturing
            // DIRECTED terminal rule (item C): in harvesting with NO active target, the sweep has run the
            // sequence out — every pose is filled OR skipped-this-sweep. Route to review even if the grid is
            // not complete, carrying the skipped slots as retakeable gaps. Outside harvesting (recapture with
            // its one slot already filled) the existing commit paths handle the transition, so do nothing.
            if phaseNow == .harvesting { enterReviewFromExhaustedSweep() }
            return
        }

        // Subject isolation (PROTOCOL.md §4.1) + the capture-trigger contract (spec §10). A frame may only
        // contribute when ONE face is the clear dominance winner (rule 2), that face stands over the
        // dominance floor (rule 3), AND it is the geometrically-continuous LOCKED subject (rule 1). The
        // chosen subject is the only face ever scored or embedded, so a bystander's biometric is never
        // computed. A frame with NO overlapping clear subject is a lock loss: `trackSubject` CANCELS any
        // open best-of-window (discard, no commit, no haptic) and the trigger goes silent — fail-closed,
        // never fabricate a template.
        let faces: [FaceBox]
        do {
            faces = try pipeline.detectFaces(in: frame)
        } catch {
            // Engine failure (model load, memory pressure, device quirk) — fail loud in the logs instead of
            // collapsing to "no clean face this frame", which would hang enrolment showing the normal pose UI.
            log.error("enrolment face detection failed: \(error.localizedDescription, privacy: .public)")
            // No subject could be established this frame: run lock maintenance with no candidate so an open
            // window cancels (fail-closed) and the grace clock governs the track, exactly like a dropout.
            _ = trackSubject(nil, at: nowTime)
            publishLiveScore(nil)
            // During the re-centre beat, a no-face frame breaks the frontal hold (no usable face = not
            // frontal) but keeps the beat alive — it must not advance the sweep or route to review.
            if inRecentre {
                lock.lock()
                maintainRecentreLocked(frontalThisFrame: nil, filled: filled, at: nowTime)
                lock.unlock()
            }
            resetStreak()
            return
        }
        let frameSize = CGSize(width: frame.width, height: frame.height)
        // The candidate subject this frame: the clear winner (rule 2) that also clears the floor (rule 3).
        // A face below the floor is not a subject candidate AT ALL — no window, no streak, no lock.
        let candidate: FaceBox? = {
            guard let f = Self.subjectFace(among: faces, frameSize: frameSize),
                  Self.clearsDominanceFloor(f, frameSize: frameSize) else { return nil }
            return f
        }()
        // Subject lock (rule 1): geometric continuity against the armed-time subject. A frame whose
        // candidate is rejected (or absent) banks nothing; a tracked subject without a readable pose still
        // maintains the track but contributes no capture candidate this frame.
        guard let face = trackSubject(candidate, at: nowTime),
              let yaw = face.yaw, let pitch = face.pitch else {
            publishLiveScore(nil)
            // During the re-centre beat, an absent/unreadable face this frame breaks the frontal hold but
            // keeps the beat alive (we keep waiting for a clear straight look).
            if inRecentre {
                lock.lock()
                maintainRecentreLocked(frontalThisFrame: nil, filled: filled, at: nowTime)
                lock.unlock()
            }
            resetStreak()
            return
        }

        // RE-CENTRE beat, with a readable pose this frame: feed the held-frontal gate. While the beat holds,
        // the loop does NO capturing — only the maintenance runs, and once frontal is held it clears the beat
        // and arms the next pose. Either way, return before any window logic so nothing banks during the beat.
        if inRecentre {
            let frontal = Self.isFrontal(yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront)
            lock.lock()
            maintainRecentreLocked(frontalThisFrame: frontal, filled: filled, at: nowTime)
            lock.unlock()
            publishLiveScore(nil)
            return
        }

        // STEP 2 — a window is open and not yet elapsed. Score the current frame against the windowing slot;
        // if it qualifies and beats the stored best, keep it as the new best. Lower / non-qualifying frames
        // are ignored and do NOT reset the window. No embedding here — only the cheap composite decides.
        if let w = activeWindow {
            guard Self.slotAccepts(w.slot, face: face, yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront),
                  faceIsLargeEnough(face, in: frame) else {
                publishLiveScore(nil)
                return
            }
            let score = compositeScore(frame: frame, face: face, slot: w.slot,
                                       yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront)
            publishLiveScore(score)
            guard score >= threshold, score > w.bestScore else { return }
            lock.lock()
            // Re-check the window is still the same one (it may have committed/cleared between unlocks).
            if var cur = captureWindow, cur.slot == w.slot {
                cur.bestFrame = frame
                cur.bestFace = face
                cur.bestScore = score
                cur.bestYaw = yaw
                cur.bestPitch = pitch
                cur.improvementCount += 1   // dev instrumentation: count this strict improvement over the seed
                captureWindow = cur
            }
            lock.unlock()
            return
        }

        // STEP 3 — no window open. DIRECTED (item C): `targets` is exactly ONE slot — the active target (or
        // the single recapture pose) — so only THAT look can accept this frame. A frame whose locked-subject
        // pose matches a DIFFERENT empty slot (the subject drifted to a left profile while the active target
        // is `up`) fails `slotAccepts(activeTarget, ...)` and is REJECTED: no window opens, nothing banks, the
        // off-angle re-prompt counter ticks. The old diagonal-over-cardinal preference is retired — it solved
        // an ambiguity that cannot occur under direction, where only one slot is ever open (a down-left frame
        // can only ever fill `downLeft`, and only when `downLeft` is the active target). The smile gate
        // (`slotAccepts` ANDs the verified smile for `.smile`) still applies per the active target.
        // Exactly one target by construction — the guard above rejected empty `targets`. A defensive guard
        // (rather than a force-unwrap) keeps the loop fail-safe if that invariant ever changes.
        guard let slot = targets.first else { resetStreak(); return }
        guard Self.slotAccepts(slot, face: face, yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront) else {
            // A usable face, but not on the asked pose. After a while, re-prompt the active target (the
            // gentle off-angle nudge: `targets.first` IS the active target, so this re-surfaces its nudge).
            publishLiveScore(nil)
            advanceNoMatchAndMaybeNudge(targets: targets)
            resetStreakKeepingNudgeCounter()
            return
        }

        let score = compositeScore(frame: frame, face: face, slot: slot,
                                   yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront)

        // Developer readout: surface the score for the slot the current pose matches (display-only; the
        // window decision below is unchanged). Mirrored to main; gated in the UI by the readout toggle.
        publishLiveScore(score)

        guard score >= threshold else {
            // Pose matched but the shot isn't good enough yet. Don't open a window on a soft frame; reset the
            // streak so quality has to be sustained, and keep the screen quiet (pose is on-target).
            resetStreak()
            return
        }

        // Light stability: require a short qualifying streak so one fluke frame doesn't OPEN a window.
        lock.lock()
        qualityStreak += 1
        let ready = qualityStreak >= qualityStreakRequired
        lock.unlock()
        guard ready else { return }

        // OPEN the best-of-window for this slot, seeded with this first qualifying frame as the initial best.
        // No embedding yet — the expensive crop + embed runs ONCE for the winner when the window elapses.
        // `seedScore` records THIS first frame's composite once (dev instrumentation, never persisted) so the
        // commit can report how much better the winner is; `improvementCount` starts at 0.
        lock.lock()
        captureWindow = CaptureWindow(slot: slot, startedAt: nowTime, seedScore: score, improvementCount: 0,
                                      bestFrame: frame, bestFace: face,
                                      bestScore: score, bestYaw: yaw, bestPitch: pitch)
        qualityStreak = 0
        lock.unlock()
        DispatchQueue.main.async {
            self.windowingPose = slot     // "locking in" pulse on this slot
            self.nudge = nil
        }
    }

    /// Commit a best-of-window winner: run the EXPENSIVE step ONCE (matcher crop + embed) for the stored best
    /// frame only, build the `QualityCapture` + wider review snapshot, fill the slot, clear the window, and
    /// buzz. Fail-closed: if the winner's crop/embed fails (rare), the window is discarded and the slot stays
    /// empty so the loop resumes hunting it — we never fabricate a template.
    private func commitWindow(_ w: CaptureWindow, cameraIsFront: Bool) {
        // TRUE-ORIENTATION COMMIT FRAME (issue #287). Detection / pose-gating / slot-targeting ALL ran on the
        // mirrored preview frame (`w.bestFrame`), and the `cameraIsFront` yaw-sign logic is built around that
        // mirror — none of that changes here. But the crop we EMBED + the snapshot we STORE must be the TRUE
        // (un-mirrored) image, or the matcher is trained on a flipped face. For the FRONT camera we therefore
        // straighten the winning frame with a horizontal flip and RE-DETECT the face on it, so Vision assigns
        // the anatomical eye labels natively for the true image — we never hand-flip the mirrored landmarks
        // and hope the left/right labels survive (the classic mirror bug). For the REAR camera the frame is
        // already true: `trueFrame`/`trueFace` are `w.bestFrame`/`w.bestFace` unchanged.
        let trueFrame: CGImage
        let trueFace: FaceBox
        if cameraIsFront {
            guard let flipped = w.bestFrame.horizontallyFlipped() else {
                // Couldn't build the un-mirrored frame (render failure). Fail-closed: a mirrored crop would
                // poison the template, so we never commit one. Resume hunting this slot.
                log.error("enrolment: horizontal flip failed for front-camera commit — discarding window")
                discardWindow(forSlot: w.slot)
                return
            }
            // Re-detect with the SAME Vision detector the harvest used (`pipeline.detectFaces`), so eye labels
            // are native to the true image. Pick the dominant subject exactly as the harvest does.
            let redetected: [FaceBox]
            do {
                redetected = try pipeline.detectFaces(in: flipped)
            } catch {
                log.error("enrolment: re-detect on flipped frame failed — discarding window: \(error.localizedDescription, privacy: .public)")
                discardWindow(forSlot: w.slot)
                return
            }
            let flippedSize = CGSize(width: flipped.width, height: flipped.height)
            guard let subject = Self.subjectFace(among: redetected, frameSize: flippedSize) else {
                // The same face that produced the mirrored window must re-detect on its mirror image; if it
                // does not, FAIL LOUD and skip this capture rather than silently committing a possibly-mirrored
                // crop. The slot stays empty and the loop hunts it again.
                log.error("enrolment: no face re-detected on flipped front-camera frame — discarding window (will not commit a possibly-mirrored crop)")
                discardWindow(forSlot: w.slot)
                return
            }
            trueFrame = flipped
            trueFace = subject
        } else {
            trueFrame = w.bestFrame
            trueFace = w.bestFace
        }

        // THE matcher crop (eye-aligned 112x112, or square-margin fallback) — unchanged shape, so enrolment and
        // recognition share one embedding space; now always built from the TRUE frame/face. We use the
        // eye-alignment-REPORTING variant so the per-capture alignment bit (Signal B, #282) is captured rather
        // than thrown away. Both failure paths below share the fail-closed recovery in `discardWindow(forSlot:)`:
        // discard the window, resume hunting this slot (slot stays empty). Don't fabricate a template.
        guard let aligned = FaceAlignment.alignedCropReportingEyeAlignment(trueFrame, trueFace) else {
            // Alignment couldn't place the matcher crop (no throw — just no usable crop). Fail-closed, quietly.
            discardWindow(forSlot: w.slot)
            return
        }
        let crop = aligned.crop
        let eyesAligned = aligned.eyesAligned
        let embedding: Embedding
        do {
            embedding = try pipeline.embed(face: crop)
        } catch {
            // Embedding the winner threw (model unavailable, request failure). Fail loud in the logs so a
            // window that scores fine but never commits is diagnosable as an engine fault, not a UX miss.
            log.error("enrolment embedding failed: \(error.localizedDescription, privacy: .public)")
            discardWindow(forSlot: w.slot)
            return
        }

        // Tag the capture with the pass's variant (nil for the base no-glasses set; the named eyewear
        // variant otherwise — Refs #92) and the eyes-occluded bit (sunglasses / goggles -> the matcher's
        // stricter bar; spec §13). Both read under the lock so the camera-queue commit sees exactly what
        // the UI set when this pass started.
        lock.lock()
        let variant = workingVariant
        let occludesEyes = workingOccludesEyes
        lock.unlock()
        let capture = QualityCapture(pose: w.slot.name, embedding: embedding,
                                     score: w.bestScore, yaw: w.bestYaw, pitch: w.bestPitch,
                                     variant: variant, occludesEyes: occludesEyes,
                                     eyesAligned: eyesAligned)

        // The WIDER review snapshot — built FIRST, because since the b2 wave it is SUBJECT-MASKED (spec
        // §10 / finding 12: everything outside the subject's expanded box is blurred before the snapshot
        // is stored or displayed) and the sidecar below seals THIS masked image. Built from the TRUE
        // (un-mirrored) frame/face (issue #287) so the persisted context crop matches reality, not the
        // mirrored selfie preview. Memory only.
        let snapshot = makeReviewSnapshot(frame: trueFrame, face: trueFace, score: w.bestScore)

        // ENCRYPTED SIDECAR (ADR-0007 / PROTOCOL §4.8 as amended 2026-06-11): the persisted image is the
        // SUBJECT-MASKED CONTEXT CROP just built for the snapshot, plus the matcher-rect locating the
        // aligned crop the embedding came from within it (stack item 10-B). The unmasked context never
        // reaches this point — masking happened inside `makeReviewSnapshot` — so there is no moment, on
        // any path, at which an unmasked context image could be persisted. If the masked snapshot could
        // not be rendered, fall back to the protocol's named minimum: the bare tight aligned matcher
        // crop (no matcherRect — the legacy full-bleed form). JPEG-encode (the plaintext exists only in
        // this local buffer), seal, then zero the buffer. A write failure is logged loudly and the
        // capture still commits: the sidecar is the audit artefact, the embedding is the recognition
        // artefact, and a missing sidecar shows honestly in the gallery as a dashed placeholder.
        if let sidecars {
            do {
                let image = snapshot?.image ?? crop
                let matcherRect = snapshot.map(\.matcherRect)
                var jpeg = try ImageCodec.encodeJPEG(image, quality: CorrectionService.sidecarJPEGQuality)
                try sidecars.put(jpeg, forCaptureID: capture.id, matcherRect: matcherRect)
                jpeg.resetBytes(in: 0..<jpeg.count)   // zero the local plaintext buffer
            } catch {
                log.error("sidecar write failed for capture \(capture.id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        // DEV instrumentation: the seed-vs-best stat for this committed window. Transient display state only —
        // carries no pixels or embedding, never persisted, never part of `QualityCapture` / the roster.
        let stat = WindowStat(seed: w.seedScore, best: w.bestScore, improvementCount: w.improvementCount)

        #if MYCLICK_DEVELOPER
        // One structured line per commit: how much (if any) the half-second window improved on the first
        // qualifying frame, plus the per-capture alignment path (Signal B, #282: eyesAligned == true means the
        // ArcFace eye-landmark transform ran; false means the square-margin fallback — a silent slide onto the
        // weaker crop is a recall risk worth seeing). Neither composite scores nor the alignment bit are PII;
        // the channel is gated on MYCLICK_DEVELOPER, which ships in Release (ADR-0047) — present but only ever
        // emitted under the runtime-hidden Developer surface, not compiled out.
        windowLog.info(
            "enrol-window slot=\(w.slot.name, privacy: .public) seed=\(stat.seed, format: .fixed(precision: 2), privacy: .public) best=\(stat.best, format: .fixed(precision: 2), privacy: .public) uplift=\(stat.uplift >= 0 ? "+" : "", privacy: .public)\(stat.uplift, format: .fixed(precision: 2), privacy: .public) improved=\(stat.improved, privacy: .public) improvementCount=\(stat.improvementCount, privacy: .public) eyesAligned=\(eyesAligned, privacy: .public)"
        )
        #endif

        // Clear the window (releasing the in-flight best frame) BEFORE filling the slot, so no path can read
        // a stale window after the slot is committed.
        lock.lock()
        if captureWindow?.slot == w.slot { captureWindow = nil }
        lock.unlock()
        DispatchQueue.main.async { if self.windowingPose == w.slot { self.windowingPose = nil } }

        captureSlot(capture: capture, snapshot: snapshot, stat: stat, into: w.slot)
    }

    /// Discard an open best-of-window for `slot` with NO commit and NO haptic: release the in-flight best
    /// frame, reset the quality streak, and clear the locking-in cue. The fail-closed exit shared by the
    /// commit-time failures (alignment/embed) and a subject-lock lapse at commit time (spec §10 rule 1).
    private func discardWindow(forSlot slot: EnrolmentPose) {
        lock.lock()
        if captureWindow?.slot == slot { captureWindow = nil }
        qualityStreak = 0
        lock.unlock()
        DispatchQueue.main.async { if self.windowingPose == slot { self.windowingPose = nil } }
    }

    /// Commit a capture + its review snapshot into a slot, surface its thumbnail with a haptic, and
    /// advance the phase if the set is now complete or the single recapture is done. `stat` is the DEV-ONLY
    /// seed-vs-best window instrumentation, stored alongside the review (display state only; never persisted).
    private func captureSlot(capture: QualityCapture, snapshot: SlotReview?, stat: WindowStat,
                             into slot: EnrolmentPose) {
        lock.lock()
        captures[slot] = capture
        if let snapshot { reviews[slot] = snapshot }
        windowStats[slot] = stat   // dev display state, mirrors the review snapshot's lifecycle
        qualityStreak = 0
        framesSinceProgress = 0
        let filledNow = Set(captures.keys)
        let wasRecapturing: Bool = { if case .recapturing = workingPhase { return true } else { return false } }()
        let returnToReview = recaptureCameFromReview
        // DIRECTED advance-on-capture (item C) + the RE-CENTRE beat ("snap -> confirm -> re-centre -> next"):
        // a harvesting commit fills the active target, so move the cursor past the just-filled pose to the
        // next still-empty, not-skipped pose. But unlike before, we do NOT announce that next pose
        // immediately. Instead we enter the RE-CENTRE beat: ask the subject to "Look straight at the camera"
        // and WAIT (gated on a held-frontal face in the harvest loop) before the next pose is announced. The
        // active-target pulse is cleared for the beat (no next-pose target pulses while we wait for centre).
        //
        // Two exceptions skip the beat: a `.recapturing` redo (its own one-target flow, governed by the
        // `.recapturing` branch — never touches the directed cursor), and a sweep that just EXHAUSTED
        // (`newDirectedTarget == nil` — every pose now filled/skipped), which routes straight to review below.
        var newDirectedTarget: EnrolmentPose?
        var enteringRecentre = false
        if !wasRecapturing {
            if let idx = directedSequence.firstIndex(of: slot) {
                activeTargetIndex = max(activeTargetIndex, idx + 1)
            }
            newDirectedTarget = activeTargetLocked(filled: filledNow)
            if newDirectedTarget != nil {
                // A next pose remains: begin the re-centre beat rather than announcing it now. Clear the
                // active-target pulse (we are not pointing at the next pose yet), arm the re-centre gate, and
                // publish the "look straight" prompt. The harvest loop's re-centre maintenance takes it from
                // here and arms the real next target once frontal is held.
                enteringRecentre = true
                beginRecentreLocked()
            }
            // If newDirectedTarget == nil the sweep is exhausted; the phase transition below routes to review.
        }
        lock.unlock()

        DispatchQueue.main.async {
            self.thumbnails[slot] = snapshot?.image
            // The re-centre beat publishes its OWN prompt (`beginRecentreLocked` -> the "look straight" line),
            // so we only clear the line here when NOT entering the beat (a recapture / terminal commit wants
            // the line quiet; clearing it under the beat would race the prompt to nil).
            if !enteringRecentre { self.nudge = nil }
            self.haptic.notificationOccurred(.success)   // light buzz: this slot was captured
            self.playShutter()                           // always-audible click, even on silent
        }
        // Where a commit goes next (review finding 10): all cells filled -> review, always. A finished redo
        // returns to WHERE IT CAME FROM — review when it was started there, otherwise back to open
        // harvesting while cells remain, so a redo can never force review (and the partial auto-commit that
        // came with it) over a half-filled grid.
        if Self.isComplete(filledCount: filledNow.count) || (wasRecapturing && returnToReview) {
            enterReview()
        } else if wasRecapturing {
            resumeHarvesting()
        }
    }

    /// Build the wider in-memory review snapshot for a slot: the SUBJECT-MASKED context crop (spec §10 /
    /// finding 12 — everything outside the subject's expanded box is blurred, feathered, BEFORE the
    /// snapshot is stored or displayed; the thumbnails inherit it) plus the matcher-crop extent in the
    /// snapshot's own pixel space for the dashed overlay. The geometry and compositing live in
    /// `SubjectBlurCompositor.maskedContext` so the sidecar seals the identical image. Returns nil only
    /// if the masked context can't be rendered (the slot is then captured without a review image — still
    /// scored; the sidecar falls back to the bare matcher crop).
    private func makeReviewSnapshot(frame: CGImage, face: FaceBox, score: Double) -> SlotReview? {
        guard let masked = subjectBlur.maskedContext(frame: frame, faceBox: face.rect) else { return nil }
        return SlotReview(image: masked.image, matcherRect: masked.matcherRect, score: score)
    }

    // MARK: - Targets + nudges

    /// The slots the harvester should currently try to fill, or nil when nothing is being harvested
    /// (review). DIRECTED (item C): harvesting returns AT MOST ONE pose — the single active target — never
    /// "all empties". Recapture -> just that one look (a directed sequence of one; the directed cursor is
    /// not consulted there). Review -> nil.
    private func neededTargets(for phase: EnrolmentPhase, filled: Set<EnrolmentPose>) -> [EnrolmentPose]? {
        switch phase {
        case .review:
            return nil
        case .recapturing(let pose):
            return filled.contains(pose) ? [] : [pose]
        case .harvesting:
            // The single active target, or [] when the cursor has run the sequence out (every pose filled
            // or skipped-this-sweep). The harvest loop reads this and gates the whole gate to that one slot.
            return activeTarget(filled: filled).map { [$0] } ?? []
        }
    }

    /// The DIRECTED active target (item C): the first pose in `directedSequence`, from `activeTargetIndex`
    /// onward, whose slot is still empty AND has not been skipped on this sweep. nil when none remains — the
    /// terminal "sweep exhausted" signal the harvest loop turns into review (carrying any skipped gaps).
    /// Lock-guarded (reads the cursor + skip set); safe to call without holding the lock.
    func activeTarget(filled: Set<EnrolmentPose>) -> EnrolmentPose? {
        lock.withLock { activeTargetLocked(filled: filled) }   // #236
    }

    /// Whether the sweep is currently in the RE-CENTRE beat (a pose just banked; we are waiting for the
    /// subject to look straight again before announcing the next pose). Read-only; used by the UI/tests to
    /// know the next pose is being withheld behind the re-centre. Lock-guarded.
    var isAwaitingRecentre: Bool {
        lock.withLock { awaitingRecentre }   // #236
    }

    /// The active-target scan, with `lock` ALREADY held (the cursor-advance and skip paths call this inside
    /// their critical section). Scans `directedSequence` forward from the cursor for the first still-empty,
    /// not-skipped-this-sweep pose.
    private func activeTargetLocked(filled: Set<EnrolmentPose>) -> EnrolmentPose? {
        guard activeTargetIndex >= 0, activeTargetIndex < directedSequence.count else { return nil }
        for i in activeTargetIndex..<directedSequence.count {
            let pose = directedSequence[i]
            if !filled.contains(pose) && !skippedThisSweep.contains(pose) { return pose }
        }
        return nil
    }

    /// Reset the directed cursor for a FRESH sweep (item C): restore the canonical sequence, rewind the
    /// cursor, clear the skip set, and (re)stamp the skip clock to `now()`. Call wherever `workingPhase` is
    /// set to `.harvesting` for a brand-new sweep (start's countdown completion, beginVariant, beginNextPerson,
    /// scopeRecapture, reset). MUST be called with `lock` held (every caller already holds it). Does NOT
    /// touch the published `activeTargetPose` mirror — the first armed frame's directed maintenance publishes
    /// it, so a disarmed reset leaves the UI quiet until capture actually begins.
    private func resetDirectedCursorLocked() {
        directedSequence = Self.directedOrder
        activeTargetIndex = 0
        skippedThisSweep.removeAll()
        activeTargetEnteredAt = now()
        lastPublishedActiveTarget = nil
        // A fresh sweep is never mid-re-centre: clear any in-progress beat so the new sweep's first pose is
        // announced normally (the first pose of a sweep is never gated behind a re-centre).
        awaitingRecentre = false
        recentreGate.reset()
        recentreReprompted = false
    }

    /// Reconcile the directed active target after the harvest computed this frame's still-needed targets
    /// (item C). When the active target has CHANGED since the last publish, this: (1) restamps the skip clock
    /// (`activeTargetEnteredAt = now()`) so a freshly-promoted target gets its full skip budget, and (2) hops
    /// to main to mirror `activeTargetPose` (the pulse) and write the target's nudge into `model.nudge` — the
    /// shipped speak-once seam (`EnrolmentView`'s `.onChange(of: nudge)` -> `SpeechGate` speaks it ONCE; a new
    /// pose is a new value). A nil target (sweep exhausted / not harvesting) clears the pulse and leaves
    /// `nudge` alone (the terminal path routes to review, which clears it). MUST be called with `lock` held;
    /// it hops to main only on a real change, so a held target is never re-announced or re-stamped per frame.
    private func reconcileActiveTargetLocked(_ target: EnrolmentPose?) {
        guard lastPublishedActiveTarget != target else { return }
        lastPublishedActiveTarget = target
        activeTargetEnteredAt = now()
        DispatchQueue.main.async {
            self.activeTargetPose = target
            if let target { self.nudge = target.nudge }
        }
    }

    // MARK: - Re-centre beat ("snap -> confirm -> re-centre -> next")

    /// Begin the re-centre beat after a pose banks. MUST be called with `lock` held (the commit path calls it
    /// inside its critical section). Arms the held-frontal gate, stamps the beat clock, drops the active-target
    /// pulse (we are not pointing at the next pose yet), and publishes the "Look straight at the camera"
    /// prompt — the existing `.onChange(of: nudge)` -> `SpeechGate` seam then voices it ONCE. The harvest
    /// loop's `maintainRecentreLocked` watches each frame and arms the real next target once frontal is held.
    private func beginRecentreLocked() {
        awaitingRecentre = true
        recentreGate.reset()
        recentreEnteredAt = now()
        recentreReprompted = false
        // Drop the active-target pulse for the beat: no next-pose cell pulses while we wait for centre. Use
        // the reconcile so `lastPublishedActiveTarget` stays in sync (a later arm re-publishes the real next).
        reconcileActiveTargetLocked(nil)
        DispatchQueue.main.async { self.nudge = Self.recentrePrompt }
    }

    /// End the re-centre beat WITHOUT holding the lock-side prompt: clear the flag and the gate. The caller
    /// arms the next target (which republishes its pulse + nudge) immediately after. MUST be called with
    /// `lock` held.
    private func clearRecentreLocked() {
        awaitingRecentre = false
        recentreGate.reset()
        recentreReprompted = false
    }

    /// Per-frame re-centre maintenance, run by the harvest loop while `awaitingRecentre` (item: the cadence
    /// fix). Reads this frame's frontal decision, advances the held-frontal gate, and:
    ///   - `.satisfied` -> clear the beat and ARM the real next directed target (its pulse + nudge land via
    ///     `reconcileActiveTargetLocked`), so the NEXT pose is announced only now;
    ///   - not yet -> keep waiting; past `recentreRepromptSeconds`, re-ask the "look straight" line ONCE.
    ///
    /// `frontalThisFrame` is nil when there is no usable, readable face this frame (no face, multiple, no
    /// pose) — which simply doesn't count as frontal (the hold breaks), so an empty room never advances the
    /// beat. MUST be called with `lock` held; hops to main only on a real prompt/target change.
    private func maintainRecentreLocked(frontalThisFrame: Bool?, filled: Set<EnrolmentPose>, at nowTime: Double) {
        let isFrontal = frontalThisFrame ?? false
        let state = recentreGate.update(isFrontal: isFrontal, at: nowTime)
        switch state {
        case .satisfied:
            clearRecentreLocked()
            // Arm the real next target now that the subject is re-centred: its pulse + nudge are published.
            let next = activeTargetLocked(filled: filled)
            reconcileActiveTargetLocked(next)
        case .holding, .waiting:
            // Still waiting for a settled frontal hold. After the re-prompt timeout, re-ask once.
            if !recentreReprompted, nowTime - recentreEnteredAt >= Self.recentreRepromptSeconds {
                recentreReprompted = true
                DispatchQueue.main.async {
                    // Re-publish the same prompt; the SpeechGate re-speaks because the screen went quiet only
                    // if it did — here the prompt is unchanged, so we briefly clear then re-set to force a
                    // re-speak via the nudge onChange (a distinct nil->prompt transition).
                    if self.nudge == Self.recentrePrompt { self.nudge = nil }
                    self.nudge = Self.recentrePrompt
                }
            }
        }
    }

    /// Play the always-audible shutter click on the main queue (built lazily on first use). Called from the
    /// commit's main hop next to the success haptic. A no-op-safe wrapper: if the player never built, the
    /// shutter's own `play()` is a quiet no-op and the haptic still marks the snap.
    private func playShutter() {
        if shutter == nil { shutter = EnrolmentShutter() }
        shutter?.play()
    }

    /// A usable face that matched no needed slot: count it and, past the threshold, surface a single calm
    /// nudge toward the first still-empty slot.
    private func advanceNoMatchAndMaybeNudge(targets: [EnrolmentPose]) {
        lock.lock()
        framesSinceProgress += 1
        let shouldNudge = framesSinceProgress >= nudgeAfterFrames
        lock.unlock()
        guard shouldNudge, let next = targets.first else { return }
        DispatchQueue.main.async {
            if self.nudge != next.nudge { self.nudge = next.nudge }
        }
    }

    /// No usable face this frame (none, multiple, no pose, or sub-threshold quality): reset the quality
    /// streak AND the no-progress counter, and clear any standing nudge. We only nudge while a real face
    /// is present but pointed the wrong way — not into an empty room.
    private func resetStreak() {
        lock.withLock { qualityStreak = 0; framesSinceProgress = 0 }   // #236: streak reset only, under the lock
        // The @Published nudge clear stays OUTSIDE the lock (main-dispatch), exactly as before.
        DispatchQueue.main.async { if self.nudge != nil { self.nudge = nil } }
    }

    /// A usable face is present but in the wrong bucket: reset the quality streak but keep counting toward
    /// a nudge (handled by `advanceNoMatchAndMaybeNudge`). "No progress", not "no face".
    private func resetStreakKeepingNudgeCounter() {
        lock.withLock { qualityStreak = 0 }   // #236
    }

    /// Mirror the developer live-score readout to main, skipping a hop when the value is unchanged so the
    /// camera queue isn't dispatching to main on every quiet frame. Called from the camera-queue harvest
    /// loop only; display-only, never part of the capture decision.
    private func publishLiveScore(_ value: Double?) {
        DispatchQueue.main.async {
            if self.liveScore != value { self.liveScore = value }
        }
    }
}

extension EnrolmentModel: CameraSessionDelegate {
    func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        // s.position is updated on this same camera queue, so reading it here is consistent.
        offer(frame: frame, cameraIsFront: s.position == .front)
    }

    func cameraSessionDidFailInput(_ s: CameraSession) {
        // No usable video input attached — show the loud "no camera" state, never an eternal spinner.
        DispatchQueue.main.async { self.cameraState = .noInput }
    }
}

private extension String {
    /// Uppercase only the first character (for a variant pass title like "Reading glasses pass"), leaving
    /// the rest as the user typed it. Display-only.
    func capitalizingFirstLetter() -> String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
