import Foundation

/// The pure, view-agnostic shape behind the viewfinder's CLICKS PILL + dropdown (Clicks UX wave 2).
///
/// The pill and its dropdown REPLACE two older surfaces that did the same job in two places: the
/// standalone report-only contributing-Clicks chip (which overflowed into the nav buttons when several
/// Clicks contributed) and the round Clicks nav chip. They are now one control — a count on the pill, a
/// per-Click list in the dropdown — driven entirely by the SAME `[BackendRosterProvider.ClickRef]` the
/// old chip received (`ViewfinderModel.contributingClicks`, the recognition union). Nothing here
/// recomputes the union; it only PRESENTS it.
///
/// Pure (no SwiftUI, no model) so the count, the 0-state, and the rendered name list are unit-testable
/// without standing up a camera or a view. Founder-voice copy lives here too, in one place.
struct ContributingClicksPresentation: Equatable {
    /// The contributing Clicks, in the order the recognition union produced them. Each is one row in the
    /// dropdown (eye glyph + name) and one toward the pill's count.
    let clicks: [BackendRosterProvider.ClickRef]

    init(_ clicks: [BackendRosterProvider.ClickRef]) {
        self.clicks = clicks
    }

    /// The number shown on the collapsed pill — the count of contributing Clicks. `0` is a real,
    /// legible state (the everyone-gets-blurred state), rendered muted by the view, never hidden.
    var count: Int { clicks.count }

    /// True when no Click is contributing here — drives the pill's muted `0` and the dropdown's honest
    /// empty line. NOT an error: it is the calm "nothing is recognised here yet" state.
    var isEmpty: Bool { clicks.isEmpty }

    /// The Click display names, in union order — one per dropdown row. Empty in the 0-state.
    var names: [String] { clicks.map(\.name) }

    /// The dropdown header. Plain, present-tense, honest about scope ("here" = this place, this moment).
    var header: String { "Recognising here" }

    /// The dropdown's empty-state line, shown ABOVE the manage row when nothing contributes. Founder
    /// voice: plain, not alarming — it states the fact, not a failure.
    var emptyStateLine: String { "No Clicks are recognising people here yet" }

    /// The full-management row label — the entry to the existing ClicksListView.
    var manageRowTitle: String { "Manage all your Clicks" }

    /// The dropdown footer. Founder voice: the whole promise in two short sentences.
    var footer: String { "Their people stay visible. Everyone else is blurred." }

    /// The collapsed pill's accessibility label — folds the count into one spoken phrase so VoiceOver
    /// reads the same fact the glyph + number show sighted users.
    var pillAccessibilityLabel: String {
        switch count {
        case 0: return "No Clicks recognising people here. Everyone is blurred."
        case 1: return "1 Click recognising people here."
        default: return "\(count) Clicks recognising people here."
        }
    }
}
