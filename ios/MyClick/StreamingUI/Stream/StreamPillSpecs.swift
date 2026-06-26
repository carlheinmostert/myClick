import Foundation

// MARK: - Stream pill specs — the single-source-of-truth identities for the Stream's shared-pill tools
//
// The Stream consolidates its old bespoke header + bottom Action toolbar into the ONE shared `FloatingToolPill`
// (item 1). Its tools are defined here as catalogue entries on the shared spec types, exactly like the
// viewfinder / Light Table toggles live on `ToggleSpec`. Keeping them in ONE place means re-iconing or
// re-wording a Stream control touches a single spot, and the bar + card always agree.
//
// MONOCHROME (the app-UI rule): every glyph is a plain SF Symbol; state reads from WHICH glyph + the meaning
// words, never a hue. The 3-state direction and 4-state zoom controls are `MultiToggleSpec`s — each state owns
// a constant glyph + a plain-English meaning line.

extension ToggleSpec {
    /// SELECT PHOTO — the Stream's selection-MODE toggle (item 1). ON puts the Stream in "pick a photo" state
    /// (the pill's Download / Retract then act on the selected photo); OFF is plain browsing. A binary toggle, so
    /// it follows the standard filled-on / outline-off rule.
    static let streamSelect = ToggleSpec(
        id: "streamSelect",
        name: "Select photo",
        onGlyph: "hand.tap.fill",
        offGlyph: "hand.tap",
        onMeaning: "Tap a photo to act on it",
        offMeaning: "Browsing")
}

extension MultiToggleSpec {
    /// DIRECTION — the 3-state multi-toggle (item 2a): Inbound / Outbound / All. Down-arrow = Inbound (photos
    /// others sent you), up-arrow = Outbound (photos you published), up-down-arrow = All (both, merged). The
    /// ORDER here must match `StreamViewModel.directionCycle` (inbound, outbound, all) so the live index lines up.
    static let streamDirection = MultiToggleSpec(
        id: "streamDirection",
        name: "Direction",
        states: [
            .init(glyph: "arrow.down",          meaning: "Inbound — photos others sent you", label: "Inbound"),
            .init(glyph: "arrow.up",            meaning: "Outbound — photos you published",   label: "Outbound"),
            .init(glyph: "arrow.up.arrow.down", meaning: "All — both inbound and outbound",   label: "All"),
        ])

    /// ZOOM — the 4-state multi-toggle (item 4): Feed / 5-min / 30-min / Day. The ORDER must match
    /// `StreamZoom`'s raw values (feed=0, fiveMin=1, thirtyMin=2, day=3) so the live `zoom.rawValue` indexes it.
    /// The pinch gesture drives the SAME ladder; this is the tap-to-cycle control.
    static let streamZoom = MultiToggleSpec(
        id: "streamZoom",
        name: "Zoom",
        states: [
            .init(glyph: "photo",              meaning: "Feed — the actual photos",      label: "Feed"),
            .init(glyph: "rectangle.grid.2x2", meaning: "Grouped by 5 minutes",          label: "5-min"),
            .init(glyph: "rectangle.grid.3x2", meaning: "Grouped by 30 minutes",         label: "30-min"),
            .init(glyph: "calendar",           meaning: "Grouped by day",                label: "Day"),
        ])
}

extension DropdownSpec {
    /// CLICKS — the multi-select dropdown (item 2b). The chip shows "All" when every Click is shown, else a count
    /// of the shown subset; the panel lists each Click as an on/off row (wired to the Stream's hidden-Click
    /// filter). Default all-on.
    static let streamClicks = DropdownSpec(
        id: "streamClicks",
        glyph: "person.2.circle",
        name: "Clicks")
}
