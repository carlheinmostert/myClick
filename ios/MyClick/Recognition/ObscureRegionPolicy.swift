import Foundation

/// THE CONTEXT-AWARE OBSCURE-REGION POLICY (CLAUDE.md "obscuring is context-aware"; PROTOCOL.md §7.13).
///
/// myClick's founding rule was FACE-ONLY obscuring, because a whole-body blur in an otherwise-sharp photo
/// reads AGGRESSIVE. The founder-approved refinement keeps that instinct but makes it context-aware: when a
/// person is ALREADY being softened — the render is under depth-of-field, OR the person is a fully-melted
/// stranger, OR they are being obscured for consent inside a softened render — the obscured region is the
/// WHOLE traced BODY, because in a soft scene a whole-person melt reads NATURAL, not aggressive. In a normal,
/// sharp photo (no scene blur) obscuring stays FACE_FOCUSED — the aggressive look we keep avoiding.
///
/// This is the ONE decision, shared across the obscure / DoF / destination-lens render paths, so the same
/// rule produces the same region everywhere. It is PURE (no image work) and trivially unit-tested; the
/// renderers that consume it own the fail-closed body trace (see `WholePersonObscurer`, which reuses
/// person-instance segmentation to trace the body from the face and never shrinks coverage below the
/// existing face obscure).
///
/// TWO-WAY REFINE (ADR-0039; `feat/refine-two-way-focus`): the depth-of-field Refine brush is bidirectional
/// and may narrow ONE specific softened person's extent from whole-body down to FACE-ONLY — their body returns
/// to the composition, their face stays obscured. That per-person MANUAL override enters this policy as the
/// `manualFaceOnly` input, whose ONLY power is to force the return DOWN to `.faceFocused` — the floor. There is
/// NO case below `.faceFocused` in this enum, so the type itself makes "less than the face" unrepresentable:
/// the face-mosaic privacy floor is STRUCTURAL, not a runtime check that could be skipped or forgotten. The
/// override is an aesthetic EXTENT control, never a reveal — it changes whether the BODY melts, never whether
/// the FACE is exposed (revealing a person is a separate consent-gated flow).
enum ObscureRegionPolicy: Equatable {
    /// Obscure the head/face region only — the review/save default for a normal, sharp photo, and the HARD
    /// FLOOR a manual face-only narrowing shrinks down to (never below). Every consumer still obscures the face
    /// in this case: `.faceFocused` means "body returns, face stays obscured", never "clear".
    case faceFocused
    /// Obscure the whole traced body — used when the render is softened (DoF) or the person is a melted stranger.
    case wholeBody

    /// Resolve the region policy for a person about to be obscured.
    ///
    /// - Parameters:
    ///   - sceneSoftened: the render this person sits in is softened (depth-of-field active). A whole-person
    ///     melt reads natural here.
    ///   - meltedStranger: this person is a fully-melted stranger (their whole silhouette dissolves into the
    ///     scene bokeh). Whole-body by definition.
    ///   - manualFaceOnly: the photographer manually narrowed THIS person's extent to face-only via the Refine
    ///     brush (ADR-0039). Its ONLY power is to CLAMP the region to `.faceFocused` — the face floor —
    ///     regardless of scene softening. It can only ever SHRINK the extent (whole-body -> face-only); it can
    ///     never grow it and never drop below the face (the enum has no sub-face case). Defaulted `false`, so
    ///     every existing consent-path call site keeps its exact behaviour byte-for-byte.
    /// - Returns: `.faceFocused` when `manualFaceOnly` is set (the manual floor); otherwise `.wholeBody` when
    ///   EITHER softening condition holds; else `.faceFocused` (a normal sharp photo).
    static func resolve(sceneSoftened: Bool, meltedStranger: Bool,
                        manualFaceOnly: Bool = false) -> ObscureRegionPolicy {
        // The manual face-only override wins first and pins the region at the face floor. This is the
        // structural enforcement of "Refine may shrink whole-body -> face-only but NEVER below": there is no
        // region narrower than `.faceFocused` to return, and every consumer obscures the face in that case.
        if manualFaceOnly { return .faceFocused }
        return (sceneSoftened || meltedStranger) ? .wholeBody : .faceFocused
    }
}
