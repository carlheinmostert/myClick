import SwiftUI

/// THE WORDMARK — "my" in the surrounding colour, "Click" in the brand accent (A61, Carl 2026-08-06).
///
/// ONE VIEW RATHER THAN A STYLED `Text` AT EACH SITE, deliberately. This is a typographic rule about the mark,
/// not a per-screen decision, and a rule spread across call sites drifts the first time somebody adds a screen —
/// which is exactly how the three existing sites came to share nothing but a string literal.
///
/// SCOPE: the branded LOCKUP only — the places the app presents its own name as a mark (the sign-in gate, the
/// app-switcher privacy cover, the What's New header). NOT body copy. A sentence that happens to contain the
/// word is prose, and colouring half a word mid-sentence would read as a mistake rather than as branding. If
/// Carl wants the treatment in running text too, that is a copy decision and a different change.
///
/// THE COLOUR IS `Color.accentColor`, never a literal. myClick's signature colour is not finally chosen (it must
/// not be coral, and must not be invented here), so the mark resolves the same accent every action fill in the
/// app already uses and follows it automatically the day the real colour lands.
struct MyClickWordmark: View {
    /// The type style. Defaults to the sign-in gate's, which is where the mark was first set.
    var font: Font = .largeTitle.weight(.semibold)
    /// The colour of the "my" half. The "Click" half is always the brand accent.
    var leadingColor: Color = .white
    /// Set for the small-caps label treatment (the What's New header). Applied HERE rather than with
    /// `.textCase(.uppercase)` at the call site, because that modifier does not reach inside an
    /// `AttributedString` and the mark would silently stay mixed-case.
    var uppercased: Bool = false
    /// Letter spacing, for the tracked small-caps treatment. 0 leaves the font's own kerning alone.
    var kerning: CGFloat = 0

    var body: some View {
        // ONE `Text`, built from an AttributedString rather than by concatenating two `Text`s: the halves must
        // kern and sit on one baseline as a single word, and `Text + Text` is deprecated from macOS 26 besides.
        Text(mark)
            .font(font)
            .kerning(kerning)
            .accessibilityLabel("myClick")   // one word to VoiceOver, whatever the colouring does visually
    }

    private var mark: AttributedString {
        var leading = AttributedString(uppercased ? "MY" : "my")
        leading.foregroundColor = leadingColor
        var accented = AttributedString(uppercased ? "CLICK" : "Click")
        accented.foregroundColor = .accentColor
        return leading + accented
    }
}
