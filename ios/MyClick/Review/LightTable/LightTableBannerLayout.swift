import CoreGraphics

/// THE WIDTH A LIGHT TABLE NOTICE LAYS OUT IN.
///
/// Every Light Table banner — the session's `lastError`, the Publish status line, the Mode B import note, and the
/// loupe's own removal refusal — is a full ENGLISH SENTENCE. `LightTableSession` alone carries a dozen-plus of
/// them ("Couldn't open that photo to change the blur. Nothing was changed."). A notice that cannot wrap is a
/// notice nobody can read, and a fail-loud message nobody can read is indistinguishable from a silent failure.
///
/// THE BUG THIS CLOSES, in the loupe. `LightTableInspectEditor.loupeRefusalBanner` is `.position`ed, and
/// `.position` hands its child the child's IDEAL size — so a full sentence laid out on ONE unbounded line and
/// was then centred, running off both edges of the glass. Its `.padding(.horizontal, 28)` could not help: the
/// padding sits OUTSIDE a view that was already far too wide. This is the bound the padding was reaching for.
///
/// THE TABLE'S OWN BANNERS ARE FIXED ELSEWHERE, and deliberately not here. `LightTableView.errorBanner` /
/// `importBannerView` hang off a container pinned to the enclosing `GeometryReader`'s width, and on device that
/// reader is PHANTOM-INFLATED — the `-LoupeDiagnostic` dump caught `583.5` where the real glass is `~402`. They
/// take an exact `glassWidth` from `pillLayoutSize` (the device-true-else-nested ladder) rather than a maximum,
/// so there is exactly ONE width decision per surface and no second, competing bound.
///
/// Lifted out of the SwiftUI bodies for the reason the rest of this family is: the geometry only misbehaves on a
/// real device, so the decision is only provable off-device here.
enum LightTableBannerLayout {

    /// The loupe refusal capsule's bound. The loupe already resolves its own device-true `screen`, so this is
    /// always a real number — the inset leaves the capsule clear of both edges, and the floor keeps a
    /// degenerate/zero screen from producing a negative width that would collapse the notice to nothing.
    static func loupeRefusalMaxWidth(screenWidth: CGFloat,
                                     inset: CGFloat = 28,
                                     floor: CGFloat = 160) -> CGFloat {
        max(screenWidth - 2 * inset, floor)
    }
}
