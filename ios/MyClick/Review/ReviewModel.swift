import Foundation
import CoreGraphics

/// Where a face region came from. `.detected` is the pipeline's own call (precise outline,
/// non-draggable in review); `.manual` is a human reverse-detection added in review (the backstop
/// for a face the machine missed). Manual regions are blur-only — never embedded, never matched —
/// and stay moveable + resizable until save.
enum FaceSource { case detected, manual }

/// The shape the on-demand obscurer should render for this region. The review obscurer feathers
/// every rect into an ellipse/silhouette regardless, so this is informational today; it records the
/// intended shape for a manual ellipse and keeps the door open for per-shape rendering later.
enum FaceShape { case rect, ellipse }

/// One detected face in a captured photo: the machine's identity call plus the effective
/// hide/show state (which the user can flip in review). `isHidden` starts as `!isMatch`.
struct ReviewFace: Identifiable {
    /// Stable identity. Defaulted to a fresh UUID so every existing call site (live capture, tests) is
    /// unchanged, but INJECTABLE (AH25) so a face seeded from the pocket carries its PERSISTED id across a
    /// reopen. Without the persisted id a fresh UUID was minted on every reopen, so a just-placed strip mask's
    /// returned id never matched the reopened `editFaces`, `selectedFaceId` stayed nil, and the loupe's
    /// move/resize/delete handles never drew on auto-open (the dashed outline still showed via the ambient
    /// marker layer — "outline yes, buttons no"). The bridge now threads `FaceRecord.id` through here.
    let id: UUID
    var rect: CGRect      // full-res image pixel coords, top-left origin (mutable: manual faces move/resize)
    var isMatch: Bool     // machine: this face matched an enrolled person. Mutable: a "Who is this?"
                          // correction (slice d2) re-labels an obscured stranger as a known member, so this
                          // flips false -> true when the user identifies a wrongly-obscured face.
    var isHidden: Bool    // effective: obscure this face when rendering / saving?
    var source: FaceSource = .detected   // .manual once a human reverse-detects a missed face
    var shape: FaceShape = .rect          // .ellipse for a manual final-fallback drop
    /// The matched person's name for a RECOGNISED face — the only faces the review screen captions
    /// (issue #3). Empty for strangers / fail-closed obscures / manual blurs / head fallbacks, which
    /// are never captioned: a caption is a positive signal of a known person, never a label hung on a
    /// face we don't have consent to remember. Carried from the capture-time match so the review caption
    /// matches the live viewfinder caption.
    var name: String = ""

    /// The matched roster person's REAL server id (`EnrolledPerson.id` == `person_id`) for a recognised face —
    /// the identity the publish/distribute path keys each recognised child's per-Click sharing consent on.
    /// Distinct from `id`, which is a per-face REVIEW UUID used only for selection/persistence UX. `nil` for a
    /// stranger / manual blur / head fallback — an unidentified face the shared-copy masker leaves obscured,
    /// fail-closed. Cleared by `setHidden` (AH33 parity): a re-blurred face stops asserting who it is.
    var personID: UUID? = nil

    /// Whether this stranger has been ERASED from the photo by the removal option (Obscure Styles design spec
    /// section 4.2). A removed face is `isRemoved == true` and `isHidden == false` — it is GONE (inpainted out),
    /// not obscured, so the render router drops it from the obscure set and inpaints its region instead, and the
    /// provenance stamp counts it as `removed`, never as `obscured`. Orthogonal to `isHidden`: removal is a
    /// deliberate per-photo act, never a default (spec section 2). Defaulted false so every call site compiles.
    var isRemoved: Bool = false

    /// Show-anyway = A (#669): photographer editorial reveal — clear in develop-to-Photos without roster
    /// identity. Stream publish re-obscures (Layer-2 consent hard). Cleared when re-blurred via `setHidden`.
    var editorialReveal: Bool = false

    /// DEV DIAGNOSTIC (AI4): the cosine match score this face matched at, carried straight from the pipeline's
    /// `RecognizedFace.similarity`, so a developer build can show it after the recognised name on the Light
    /// Table marker (e.g. "mary anne (0.46)"). `nil` for a stranger / manual blur / head fallback / a face
    /// reopened from a legacy sidecar, or a video track with no per-observation score — those draw the name
    /// alone (graceful absence). Purely review-UX telemetry; never written into the saved photo, and the
    /// caption reads it only under `#if MYCLICK_DEVELOPER`.
    var similarity: Double? = nil

    /// G10 — true when the pipeline REFUSED TO SCORE this face because its detected box was narrower than
    /// the identification floor (`Matcher.identificationFloorPx`): no embed, no match, no identity, and
    /// nothing may be taught from it. The face stays detected and fail-closed obscured; what the flag
    /// changes is what the "Who is this?" menus may offer (no roster names, the "Too far away to
    /// recognise" line) and what the teach seam refuses (`.tooSmallToLearn`). SEALED at capture time and
    /// carried verbatim through persist + reopen (ruling R6 — never re-derived from the rect at read
    /// time, so a floor recalibration cannot re-describe an old capture). Untouched by `setHidden`: the
    /// face's size never changes with its blur state.
    var belowSizeFloor: Bool = false

    /// G12 — true when this VIDEO marker's frame was cleared by the continuity backfill: the segment's
    /// anchors carried it, not its own score, so the developer-build caption shows `bf` where the cosine
    /// would sit (`RecognitionMarkerCaption`). `similarity` is nil whenever this is true — the two are
    /// set together in `VideoTrackTimeline.faces(onFrame:)` and bridged verbatim. Always false for a
    /// still, a stranger, a manual blur, and every legacy record.
    var backfilled: Bool = false

    /// `id` is last with a default so every positional call site (e.g. `ReviewFace(rect:isMatch:isHidden:...)`)
    /// compiles unchanged; the bridge passes `id:` explicitly to inject a persisted id (AH25). `similarity`,
    /// `belowSizeFloor` and `backfilled` likewise have defaults so no existing call site needs them.
    init(rect: CGRect, isMatch: Bool, isHidden: Bool,
         source: FaceSource = .detected, shape: FaceShape = .rect, name: String = "",
         id: UUID = UUID(), personID: UUID? = nil, isRemoved: Bool = false,
         editorialReveal: Bool = false, similarity: Double? = nil, belowSizeFloor: Bool = false,
         backfilled: Bool = false) {
        self.id = id
        self.rect = rect
        self.isMatch = isMatch
        self.isHidden = isHidden
        self.source = source
        self.shape = shape
        self.name = name
        self.personID = personID
        self.isRemoved = isRemoved
        self.editorialReveal = editorialReveal
        self.similarity = similarity
        self.belowSizeFloor = belowSizeFloor
        self.backfilled = backfilled
    }

    /// A human-added, blur-only face: hidden, never a match, manual origin.
    static func manual(rect: CGRect, shape: FaceShape) -> ReviewFace {
        ReviewFace(rect: rect, isMatch: false, isHidden: true, source: .manual, shape: shape)
    }

    /// Set this face's effective obscure state, applying the AH33 rule: BLURRING a recognised face CLEARS its
    /// identity. Hiding a face flips `isHidden` true AND, if it was a recognised match, drops `isMatch` to false
    /// and `name` to "" — so it becomes a hidden UNNAMED face (`caption(for:)` then draws nothing, and AH27
    /// persistence stores no name). The user chose to obscure this person, so we stop asserting who they are;
    /// blur-then-unblur does NOT restore the old name (REVEALING never touches identity — it yields a visible
    /// unnamed face the user can re-identify via the menu). The single, regression-checked place this rule lives,
    /// shared by the loupe's Blur action.
    mutating func setHidden(_ hidden: Bool) {
        isHidden = hidden
        if hidden {
            isMatch = false
            name = ""
            // AH33 parity: a re-blurred face stops asserting WHO it is. Dropping the real person id keeps the
            // distribute/publish path from ever resolving sharing consent for a face the user chose to obscure
            // (and the shared-copy masker already skips hidden faces — they're blurred in the reviewed render).
            personID = nil
            editorialReveal = false
        } else if !isMatch && personID == nil {
            // Show-anyway = A (#669): revealing without identifying is an editorial reveal — clear for
            // develop-to-Photos, but Stream must re-obscure (no person id / Layer-2 consent).
            editorialReveal = true
        }
    }
}

/// Where a captured photo sits in the asynchronous capture pipeline (issue #40).
///
/// The shutter is decoupled from processing: a press grabs the frame, gives immediate feedback, and
/// drops a `.processing` PLACEHOLDER into the tray straight away (the count bumps, the photographer
/// sees their shot is "in the oven"), then the heavy obscure pass runs OFF the critical path and
/// RESOLVES the placeholder to `.ready` (faces decided, safe to render/save) a beat later — or to
/// `.failed` if the pass could not make the photo safe.
///
/// FAIL-CLOSED is enforced on this state:
///  - `.processing` / `.failed` items have NO usable obscured render (`obscuredImage` returns nil),
///    so nothing unobscured can ever be shown or written before the pass has decided the faces. A
///    placeholder NEVER displays the raw original — we have not yet decided which faces to hide.
///  - Only `.ready` items can be saved (see `ReviewQueue.save`). A failed pass holds the photo as a
///    loud "couldn't make this safe — retry / discard" card; it is never auto-saved and never leaked.
enum ReviewStatus: Equatable {
    /// The obscure pass is still running. Placeholder card: spinner, no photo shown, not saveable.
    case processing
    /// The obscure pass finished; `faces` are decided and the obscured render is safe to show/save.
    case ready
    /// The obscure pass failed (detection threw, render/encode failed). Held in the tray as a loud
    /// retry/discard card; never saveable, never leaked.
    case failed
}

/// A pending photo awaiting human review. Holds the in-memory original (never written to disk)
/// plus per-face decisions; the obscured image is rendered on demand from these. `status` tracks the
/// async pipeline (issue #40): a placeholder is born `.processing` and resolves to `.ready`/`.failed`.
struct ReviewItem: Identifiable {
    let id: UUID
    /// The in-memory captured frame. nil ONLY for a placeholder whose original has already been zeroed
    /// (a failed pass that released the frame). Never written to disk; held only while the photo is in
    /// the tray. A `.processing`/`.failed` placeholder still keeps it (for the eventual resolve / a
    /// retry), but the tray NEVER renders the raw original — only the obscured render of a `.ready`
    /// item ever reaches the screen.
    let original: CGImage?
    var faces: [ReviewFace]
    /// Where this capture sits in the async pipeline. Defaults to `.ready` so every existing call site
    /// (tests, any direct construction) is a fully-processed item exactly as before; the async shutter
    /// path is the only producer of `.processing`/`.failed`.
    var status: ReviewStatus = .ready
    /// True when the embedding pipeline was wholly unavailable for this capture — EVERY detected face
    /// failed to embed (e.g. the CoreML model failed to load), so none could be matched and all were
    /// fail-closed to hidden. The behaviour is correct (better to obscure than leak), but it inverts the
    /// product promise — the user's own people come back blurred — so the review screen surfaces a banner
    /// rather than letting the user assume the app is misbehaving. False for the normal case AND for a
    /// capture where only SOME faces failed to embed (those still fail closed individually, no banner).
    /// Defaults false so every existing call site is unchanged (issue #59).
    var recognitionUnavailable: Bool = false

    /// Faces currently obscured.
    var hiddenCount: Int { faces.filter { $0.isHidden }.count }
    /// Enrolled people kept sharp ("M members kept" in the trust chip).
    var keptYoursCount: Int { faces.filter { $0.isMatch && !$0.isHidden }.count }
    /// Rects to blur when rendering the obscured image.
    var blurRects: [CGRect] { faces.filter { $0.isHidden }.map { $0.rect } }

    /// A `.processing` placeholder for a just-pressed shutter: holds the in-memory original so the
    /// resolve can run on it, but carries no face decisions yet and renders as a neutral tile.
    static func placeholder(id: UUID, original: CGImage) -> ReviewItem {
        ReviewItem(id: id, original: original, faces: [], status: .processing)
    }
}

/// Render the obscured image for display and for saving. Fail-closed on TWO levels:
///  1. STATUS — a `.processing` or `.failed` item has no safe render yet, so this returns nil. The raw
///     original is NEVER returned (we have not decided which faces to hide), so nothing unobscured can
///     reach the screen or a save before the pass has finished.
///  2. RENDER — for a `.ready` item the obscurer's own contract holds (it blurs exactly the rects
///     passed; an empty set returns the original unchanged, which is correct only because `.ready`
///     means the pass confirmed there is nothing to hide).
func obscuredImage(for item: ReviewItem, using obscurer: ImageObscuring) -> CGImage? {
    guard item.status == .ready, let original = item.original else { return nil }
    return obscurer.obscure(original, blurring: item.blurRects)
}
