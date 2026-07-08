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
enum ObscureRegionPolicy: Equatable {
    /// Obscure the head/face region only — the review/save default for a normal, sharp photo.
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
    /// - Returns: `.wholeBody` when EITHER condition holds; `.faceFocused` otherwise (a normal sharp photo).
    static func resolve(sceneSoftened: Bool, meltedStranger: Bool) -> ObscureRegionPolicy {
        (sceneSoftened || meltedStranger) ? .wholeBody : .faceFocused
    }
}
