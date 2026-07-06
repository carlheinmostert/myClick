import SwiftUI

/// The house inline-name editor: a `TextField` under a dashed underline that HUGS the text (item 3),
/// with NO Save button — the edit commits when the field loses focus or the user hits return (house
/// rule: mint-with-default, rename inline, commit-on-blur). This is the shared form of a pattern that
/// was hand-rolled in several screens; it owns the parts that are always the same and leaves the
/// *meaning of committing* to the parent.
///
/// ## What the component owns
/// - Its own `@FocusState`, so the parent never reaches into the field's focus.
/// - The width measurement (`measuresInlineNameWidth()` / `InlineNameWidthKey`) and the dashed-underline
///   sizing that hugs the rendered text.
/// - The optional auto-focus-and-select-all-on-create behaviour (`autoFocusSelectAllOnCreate`) — a
///   one-shot focus + select-all when a freshly-minted entity first appears.
/// - Commit-on-blur (focus lost) and commit-on-return, both routed through the parent's `onCommit`.
///
/// ## What the PARENT owns — the commit logic
/// The three adopting sites commit to different places, and they MUST stay distinct:
/// - `PersonDetailView` person-name → `roster.rename` + backend `syncDisplayName` (its `commitName`).
/// - `PersonDetailView` look-name → `store.renameVariant` (its `commitLookName`).
/// - `EnrolmentView` look-name → `model.renameActiveVariant` (its `commitLookName`).
/// The component only surfaces the edited text plus a commit signal (`onCommit(text)`); the parent
/// decides what committing means, including any revert-on-blank / clash handling.
///
/// ## Not for the live-binding case
/// This is a COMMIT-on-blur editor over a `text` binding the parent treats as an edit buffer. A field
/// that writes live into a model on every keystroke (e.g. `EnrolmentView`'s new-enrolment person name,
/// bound straight to `model.name` and read live by the spoken-prompt / name-taken machinery) is a
/// different shape and is intentionally left inline — see that file for why.
struct InlineNameField<Caption: View>: View {
    /// The edit buffer the parent owns. The component writes the user's keystrokes here live (so the
    /// dash hugs the current text) but only signals `onCommit` on blur / return — the parent decides
    /// what to persist and whether to revert.
    @Binding var text: String
    /// Called on focus-loss and on return with the CURRENT edited text. The parent's commit logic lives
    /// here (persist, revert-on-blank, clash handling) — the component never persists anything itself.
    let onCommit: (String) -> Void

    /// The placeholder shown when the field is empty (the house sites use "Name" / "Look name" / none).
    var placeholder: String = ""
    /// The text font — headline for the app-bar title sites, subheadline for the body look-name field.
    var font: Font = .headline
    /// The field's alignment. `.center` for the app-bar title fields (which also centre their text),
    /// `.leading` for the body look-name field. Drives BOTH the VStack column alignment and the text's
    /// own `multilineTextAlignment`, matching the hand-rolled sites exactly.
    var alignment: HorizontalAlignment = .center
    /// The VStack row spacing between the field, its underline, and the caption. The sites use 2 (title)
    /// or 4 (body).
    var spacing: CGFloat = 2
    /// Whether to apply `.textFieldStyle(.plain)` (the Enrolment app-bar fields do; the roster fields
    /// keep the platform default). Kept explicit so each site renders byte-identically to before.
    var usesPlainStyle: Bool = false
    /// An optional accessibility identifier for the `TextField` (the look-name fields carry
    /// "look-name-field"; the person-name field carries none).
    var accessibilityID: String?
    /// One-shot auto-focus + select-all when a just-created entity first appears (#5). The parent gates
    /// it on an init flag (true only on the create transition) — pass `false` for an edit surface.
    var autoFocus: Bool = false

    /// The optional caption drawn beneath the underline — e.g. a name-clash warning or a rename-failure
    /// line. Each site styles its own caption (a red clash note, a secondary failure line); the slot is a
    /// `@ViewBuilder` so the wording and styling stay exactly where they were.
    @ViewBuilder var caption: () -> Caption

    @FocusState private var focused: Bool
    /// Measured rendered width of the name text, so the dashed underline hugs it (item 3). Seeded
    /// small-but-non-zero so the dash never collapses before the first measurement lands.
    @State private var underlineWidth: CGFloat = 80
    /// One-shot latch so the auto-focus + select-all fires exactly once on the create transition.
    @State private var didAutoFocus = false

    var body: some View {
        VStack(alignment: alignment, spacing: spacing) {
            styledField
            DashedUnderline().frame(width: underlineWidth)
            caption()
        }
        .onPreferenceChange(InlineNameWidthKey.self) { underlineWidth = max($0, 24) }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { onCommit(text) }
        }
        .autoFocusSelectAllOnCreate(autoFocus, focus: $focused, didRun: $didAutoFocus)
    }

    /// The `TextField` with the exact modifier stack the hand-rolled sites carried — font, alignment,
    /// `.fixedSize()` (so the width measurement equals the text's rendered width), optional plain style,
    /// focus, return-to-commit, optional accessibility id, and the shared width-measuring background.
    private var styledField: some View {
        TextField(placeholder, text: $text)
            .multilineTextAlignment(alignment == .center ? .center : .leading)
            .font(font)
            .modifier(OptionalPlainStyle(active: usesPlainStyle))
            .fixedSize()
            .focused($focused)
            .submitLabel(.done)
            .onSubmit { onCommit(text) }
            .modifier(OptionalAccessibilityID(id: accessibilityID))
            .measuresInlineNameWidth()
    }
}

extension InlineNameField {
    /// Convenience for the common no-caption case, so a site with no warning line reads cleanly.
    init(text: Binding<String>,
         placeholder: String = "",
         font: Font = .headline,
         alignment: HorizontalAlignment = .center,
         spacing: CGFloat = 2,
         usesPlainStyle: Bool = false,
         accessibilityID: String? = nil,
         autoFocus: Bool = false,
         onCommit: @escaping (String) -> Void) where Caption == EmptyView {
        self.init(text: text,
                  onCommit: onCommit,
                  placeholder: placeholder,
                  font: font,
                  alignment: alignment,
                  spacing: spacing,
                  usesPlainStyle: usesPlainStyle,
                  accessibilityID: accessibilityID,
                  autoFocus: autoFocus,
                  caption: { EmptyView() })
    }
}

/// Applies `.textFieldStyle(.plain)` only when the site asked for it, so a site that kept the platform
/// default renders byte-identically to its hand-rolled form (no style modifier at all).
private struct OptionalPlainStyle: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active { content.textFieldStyle(.plain) } else { content }
    }
}

/// Applies `.accessibilityIdentifier(_:)` only when the site provided one, so a site with no identifier
/// stays exactly as it was.
private struct OptionalAccessibilityID: ViewModifier {
    let id: String?
    func body(content: Content) -> some View {
        if let id { content.accessibilityIdentifier(id) } else { content }
    }
}
