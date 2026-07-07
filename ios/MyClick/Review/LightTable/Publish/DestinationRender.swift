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
/// distribute flag is not an explicit `true` (sharing-off OR unknown / absent from the fresh read) is
/// re-blurred. Only an explicit `true` keeps a face clear. A stale/missing read can only over-blur.
struct DestinationRender {

    let obscurer: ImageObscuring

    init(obscurer: ImageObscuring = SegmentationObscurer()) {
        self.obscurer = obscurer
    }

    struct Result {
        /// The outgoing render for this destination: the reviewed render with sharing-off subjects
        /// additionally blurred, in the requested style.
        let image: CGImage
        /// The person ids this resolve re-blurred (sharing-off / unknown) — so a caller can stamp the
        /// face-region sidecar's `blurred` flags to match the pixels (the seal path uses this).
        let reblurredPersonIDs: Set<PersonID>
    }

    /// The face rects to ADD blur for (and the matching person ids), per the fail-closed rule. Pure, so it
    /// is unit-tested with no CoreImage and shared byte-for-byte with the seal path.
    static func reblurRects(faces: [FaceRecord],
                            distributeByPerson: [PersonID: Bool]) -> (rects: [CGRect], personIDs: Set<PersonID>) {
        var ids: Set<PersonID> = []
        var rects: [CGRect] = []
        for face in faces {
            // Key on the REAL server person id: distribute consent is keyed by person_id. A face with no
            // person id is a stranger / manual face — already obscured in the reviewed render, so skip it.
            guard let personID = face.personID else { continue }
            if face.isHidden { continue }               // already blurred in the reviewed render
            if !face.isMatch { continue }               // not a recognised subject
            if distributeByPerson[personID] == true { continue }   // explicit true -> stays clear
            ids.insert(personID)
            rects.append(face.rect)
        }
        return (rects, ids)
    }

    /// Produce the destination's outgoing render. Returns nil ONLY when the obscurer fails — the caller then
    /// bails fail-closed (never shows/persists a clear or under-blurred copy).
    func resolve(reviewed: CGImage, faces: [FaceRecord], distributeByPerson: [PersonID: Bool],
                 style: ObscureStyle, quality: StyleFill.Quality) -> Result? {
        let (rects, ids) = Self.reblurRects(faces: faces, distributeByPerson: distributeByPerson)
        // All subjects sharing-on -> the reviewed copy IS the destination copy (no re-obscure).
        guard !rects.isEmpty else { return Result(image: reviewed, reblurredPersonIDs: []) }
        guard let masked = obscurer.obscure(reviewed, blurring: rects, style: style, quality: quality) else {
            return nil
        }
        return Result(image: masked, reblurredPersonIDs: ids)
    }
}
