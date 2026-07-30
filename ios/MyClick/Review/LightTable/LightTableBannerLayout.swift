import CoreGraphics

/// THE WIDTH A LIGHT TABLE NOTICE LAYS OUT IN.
///
/// Every Light Table banner — the session's `lastError`, the Publish status line, the Mode B import note, and the
/// loupe's own removal refusal — is a full ENGLISH SENTENCE. `LightTableSession` alone carries a dozen-plus of
/// them ("Couldn't open that photo to change the blur. Nothing was changed."). A notice that cannot wrap is a
/// notice nobody can read, and a fail-loud message nobody can read is indistinguishable from a silent failure.
///
/// THE BUG THIS CLOSES. The banners hang off a container pinned to the enclosing `GeometryReader`'s width, and on
/// device that reader is PHANTOM-INFLATED — the `-LoupeDiagnostic` dump caught `583.5` where the real glass is
/// `~402`, a ~181pt divergence, and the same inflation is documented at the Light Table's full-glass frame and in
/// the loupe's `resolvedScreen`. Given 583pt a whole sentence fits on ONE line at ~535pt; that line is then
/// centred inside a 583pt container which is itself centred on 402pt of real screen, so the message is cut off at
/// BOTH horizontal edges. Bounding the layout to the DEVICE-TRUE width instead makes it wrap and land on glass.
///
/// Lifted out of the SwiftUI bodies for the reason the rest of this family is: the phantom width only arises on
/// a real device, so the decision is only provable off-device here.
enum LightTableBannerLayout {

    /// A host banner's bound — the device-true screen width when the host captured one, else unbounded.
    ///
    /// `.infinity` is the honest answer for a non-host caller (previews, repro rigs) whose `deviceScreenSize` is
    /// `.zero`: those fall back to the nested reader, where the phantom divergence does not arise, and a bound
    /// invented from nothing would be worse than none. The `> 1` floor rejects `.zero` without trusting an exact
    /// float compare.
    static func hostMaxWidth(deviceScreenWidth: CGFloat) -> CGFloat {
        deviceScreenWidth > 1 ? deviceScreenWidth : .infinity
    }

    /// The loupe refusal capsule's bound. The loupe already resolves its own device-true `screen`, so this is
    /// always a real number — the inset leaves the capsule clear of both edges, and the floor keeps a
    /// degenerate/zero screen from producing a negative width that would collapse the notice to nothing.
    static func loupeRefusalMaxWidth(screenWidth: CGFloat,
                                     inset: CGFloat = 28,
                                     floor: CGFloat = 160) -> CGFloat {
        max(screenWidth - 2 * inset, floor)
    }
}
