import CoreGraphics

/// THE PER-(PHOTO, DESTINATION) RENDER RESOLVER (Obscure Styles v2, Phase 2 — destination lenses).
///
/// Answers the one question the Light Table lens needs: "what does this photo look like AS IT LEAVES to
/// destination X?" It takes the already-reviewed obscured render (strangers + hidden faces already blurred
/// at review time) and ADDS the per-Click consent re-blur (Layer 2 — spec section 7.1) ON TOP, in the SAME
/// style as the rest of the copy (spec section 7.3 corollary: a mosaic photo gains mosaic'd re-blurred
/// faces, never a foreign smudge — one copy, one coherent texture).
///
/// This is the on-device counterpart to the seal-time masking in `StreamSharedCopy` — it uses the SAME
/// fail-closed re-blur rule and the SAME obscurer, so the on-screen lens and the sealed bytes agree. The
/// difference is only that it renders at develop quality in a chosen style; `StreamSharedCopy` delegates its
/// mask math here so the two never drift.
///
/// FAIL-CLOSED (per-Click distribution consent is a hard invariant): a recognised, not-hidden subject whose
/// membership-with-consent in the viewed destination CANNOT be POSITIVELY confirmed is re-blurred. A face
/// that is CLEAR in the reviewed render (a recognised match, not hidden) stays clear ONLY when it carries a
/// REAL server person id that is present in the destination's fresh distribute map with an explicit `true`.
/// Everything else re-blurs: a sharing-off flag, a person id absent from the read (a non-member, or an
/// unread / failed / stale read), OR NO RESOLVABLE PERSON ID AT ALL (the roster / person-id read has not yet
/// landed for THIS photo — the per-photo fail-open this closes). A stale/missing/cold read can only over-blur,
/// so the result never depends on per-photo cache warmth and never shows a non-member to a Click.
struct DestinationRender {

    let obscurer: ImageObscuring
    /// The whole-person melt used when the reviewed render is SOFTENED (depth-of-field). A consent-excluded
    /// subject in a DoF render is sharp whole-body in the reviewed copy; face-only re-blur would leave a
    /// visible sharp body. Under DoF the region policy is WHOLE_BODY (see `ObscureRegionPolicy`), so the
    /// person is melted whole-body into the same bokeh as the DoF strangers — never face-blurred-with-body.
    let wholePerson: WholePersonObscurer

    init(obscurer: ImageObscuring = SegmentationObscurer(),
         wholePerson: WholePersonObscurer = WholePersonObscurer()) {
        self.obscurer = obscurer
        self.wholePerson = wholePerson
    }

    struct Result {
        /// The outgoing render for this destination: the reviewed render with sharing-off subjects
        /// additionally blurred, in the requested style.
        let image: CGImage
        /// The person ids this resolve re-blurred (sharing-off / unknown) — so a caller can stamp the
        /// face-region sidecar's `blurred` flags to match the pixels (the seal path uses this).
        let reblurredPersonIDs: Set<PersonID>
    }

    // MARK: - Per-face verdicts (the ONE pure decision function — lens pixels, decision ledger, dev overlay)

    /// One face's lens decision, fully explained: WHAT was decided (keep clear vs obscure in the destination's
    /// outgoing copy) and WHY (the reason enum), plus the raw decision inputs (person id presence, the
    /// membership-map lookup result) so a diagnostic can distinguish "not a member" from "map had no entry"
    /// from "no person id resolved yet". `reblurRects` below derives its rect list FROM these verdicts, so the
    /// pixels, the decision ledger, and the dev overlay can never disagree about a face.
    struct FaceVerdict: Equatable {
        enum Decision: String { case keep, obscure }
        /// WHY the decision fell the way it did. Order of checks matches the fail-closed rule exactly.
        enum Reason: String {
            /// Positively-confirmed consented member: real person id, present in the map, explicit `true`. KEEP.
            case member
            /// Already blurred at review time (user hid it) — nothing for the lens to add. OBSCURE (no new rect).
            case hiddenAtReview = "hidden"
            /// Photographer-only Show-anyway reveal: clear locally, but distribution consent remains hard.
            /// RE-BLUR for every Click destination; there is deliberately no person id to authorize it.
            case editorialReveal = "editorial"
            /// A stranger / manual blur — already obscured in the reviewed render. OBSCURE (no new rect).
            case strangerAtReview = "stranger"
            /// Recognised match but NO resolvable server person id (`personID == nil`) — consent cannot be
            /// keyed (per-photo roster/person-id read not landed, or a legacy sidecar). Fail-closed RE-BLUR.
            case unresolvedPersonID = "id?"
            /// Real person id, but ABSENT from the destination's distribute map — a non-member, OR a map that
            /// simply hasn't loaded / failed / is partial for this destination (the conflation this
            /// instrumentation exists to expose). Fail-closed RE-BLUR.
            case absentFromMap = "no-mem"
            /// Real person id, present in the map, but the flag is an explicit `false` (sharing-off). RE-BLUR.
            case sharingOff = "share-off"
        }
        let faceIndex: Int
        let isMatch: Bool
        let isHidden: Bool
        /// The face's resolved server person id, or nil (unresolved — a prime nondeterminism suspect).
        let personID: PersonID?
        /// The RAW membership-map lookup: `true` / `false` when the id has an entry, nil when the id is absent
        /// from the map (or there is no id to look up). Distinguishes not-a-member from map-not-loaded upstream.
        let membershipLookup: Bool?
        let decision: Decision
        let reason: Reason
        /// True iff this verdict ADDS a re-blur rect in the destination render (an obscure decision on a face
        /// that is CLEAR in the reviewed render — hidden/stranger faces are already obscured, so they add none).
        let addsReblurRect: Bool
    }

    /// The pure fail-closed decision, one verdict per face, in face order. This is THE single decision
    /// function: `reblurRects` (the pixels + the seal path), the lens decision ledger, and the dev overlay all
    /// read these verdicts, so what is rendered, what is logged, and what is badged always agree.
    static func verdicts(faces: [FaceRecord],
                         distributeByPerson: [PersonID: Bool]) -> [FaceVerdict] {
        faces.enumerated().map { index, face in
            let lookup = face.personID.flatMap { distributeByPerson[$0] }
            let decision: FaceVerdict.Decision
            let reason: FaceVerdict.Reason
            var addsRect = false
            if face.isHidden {
                // Already blurred in the reviewed render — the lens adds nothing.
                decision = .obscure; reason = .hiddenAtReview
            } else if face.editorialReveal == true {
                // Show-anyway is local editorial permission, never distribution consent. Re-blur in both the
                // on-screen destination lens and Stream seal path (which delegates to this same verdict).
                decision = .obscure; reason = .editorialReveal; addsRect = true
            } else if !face.isMatch {
                // A stranger / manual face — already obscured in the reviewed render.
                decision = .obscure; reason = .strangerAtReview
            } else if face.personID == nil {
                // Recognised-but-unresolved: consent cannot be keyed. Fail-closed re-blur (a035b521).
                decision = .obscure; reason = .unresolvedPersonID; addsRect = true
            } else if lookup == nil {
                // Absent from the map: a non-member, or an unread / failed / partial read. Fail-closed re-blur.
                decision = .obscure; reason = .absentFromMap; addsRect = true
            } else if lookup == true {
                // The ONLY keep: a positively-confirmed consented member.
                decision = .keep; reason = .member
            } else {
                // Present but explicitly false: sharing-off. Re-blur.
                decision = .obscure; reason = .sharingOff; addsRect = true
            }
            return FaceVerdict(faceIndex: index, isMatch: face.isMatch, isHidden: face.isHidden,
                               personID: face.personID, membershipLookup: lookup,
                               decision: decision, reason: reason, addsReblurRect: addsRect)
        }
    }

    /// The face rects to ADD blur for (and the matching person ids), per the fail-closed rule. Pure, so it
    /// is unit-tested with no CoreImage and shared byte-for-byte with the seal path.
    ///
    /// Derived FROM `verdicts(faces:distributeByPerson:)` — the one decision function — so the rendered
    /// pixels can never disagree with the decision ledger or the dev overlay. The fail-closed rule
    /// (unchanged from a035b521): a face CLEAR in the reviewed render stays clear ONLY on a REAL server
    /// person id present in the destination's distribute map with an explicit `true`; no id, id absent from
    /// the map (non-member OR unread/failed/partial read), or an explicit `false` all RE-BLUR. A missing /
    /// cold read can only ever OVER-blur — never leak a non-member to a Click, regardless of cache warmth.
    static func reblurRects(faces: [FaceRecord],
                            distributeByPerson: [PersonID: Bool]) -> (rects: [CGRect], personIDs: Set<PersonID>) {
        var ids: Set<PersonID> = []
        var rects: [CGRect] = []
        for verdict in verdicts(faces: faces, distributeByPerson: distributeByPerson) where verdict.addsReblurRect {
            rects.append(faces[verdict.faceIndex].rect)
            if let personID = verdict.personID { ids.insert(personID) }   // stamp only real ids for the sidecar
        }
        return (rects, ids)
    }

    /// Produce the destination's outgoing render. Returns nil ONLY when the obscurer fails — the caller then
    /// bails fail-closed (never shows/persists a clear or under-blurred copy).
    ///
    /// `dofApplied` marks the reviewed render as SOFTENED (depth-of-field). The obscure-REGION policy is
    /// context-aware (`ObscureRegionPolicy`): under DoF a consent-excluded subject is melted WHOLE-BODY (the
    /// gap a face-only re-blur left — a visible sharp body in a soft render); in a normal sharp render the
    /// re-blur stays FACE_FOCUSED (unchanged — a whole-body blur would read aggressive there).
    func resolve(reviewed: CGImage, faces: [FaceRecord], distributeByPerson: [PersonID: Bool],
                 style: ObscureStyle, quality: StyleFill.Quality, dofApplied: Bool = false) -> Result? {
        let (rects, ids) = Self.reblurRects(faces: faces, distributeByPerson: distributeByPerson)
        // All subjects sharing-on -> the reviewed copy IS the destination copy (no re-obscure).
        guard !rects.isEmpty else { return Result(image: reviewed, reblurredPersonIDs: []) }
        let masked: CGImage?
        switch ObscureRegionPolicy.resolve(sceneSoftened: dofApplied, meltedStranger: false) {
        case .wholeBody:
            masked = wholePerson.obscure(reviewed, faceRects: rects, style: style, quality: quality)
        case .faceFocused:
            masked = obscurer.obscure(reviewed, blurring: rects, style: style, quality: quality)
        }
        guard let masked else { return nil }
        return Result(image: masked, reblurredPersonIDs: ids)
    }
}
