// MyClick/Review/LightTable/Pill/ToolPillModel.swift
//
// The pure, view-independent model for the FLOATING TOOL PILL — a reusable, draggable, edge-snapping
// overlay that floats ABOVE a surface's content/zoom transform (so it is identical zoomed-out or
// zoomed-in) and presents a small set of mode-aware tools. This file holds ONLY value types and pure
// functions: no SwiftUI views, no gesture state. It is unit-testable with no host and no UserDefaults.
//
// Used on three Light Table surfaces (strip / loupe-at-fit / loupe-zoomed) and is component-ready for the
// viewfinder (which carries zero tools today). The pill is STATELESS about behaviour: a `PillTool` carries
// closures (`isOn`, `activate`) that read/mutate the real session truth LIVE — the pill never caches a bool.

import CoreGraphics

/// Which surface a pill instance belongs to. Drives BOTH per-surface position persistence (each surface
/// remembers where its pill rests and which edge it snapped to) and tool registration (which tools the
/// surface vends). A `String` raw value so it keys the persisted `[String: PillRest]` dictionary directly.
enum PillSurface: String, CaseIterable {
    case viewfinder
    case table          // Light Table strip (zoomed-out; `inspecting == nil`)
    case loupeAtFit     // loupe, photo at fit (`zoom <= fitZoom`)
    case loupeZoomed    // loupe, photo zoomed in (`zoom > fitZoom`)
    case stream         // the Streaming "Stream" receive feed (item 1) — a flat surface, no drill depth; its
                        // nav OUT is the CameraStreamShell edge-cross, not a pill out-handle.

    /// Pure derivation of the Light Table surface from the host's live state. Not inspecting -> the strip;
    /// inspecting at/under fit -> the loupe-at-fit surface; inspecting above fit -> the loupe-zoomed surface.
    /// The boundary is INCLUSIVE of fit (`zoom <= fitZoom` is "at fit"), matching the loupe's own
    /// `zoom <= fitZoom + epsilon` fit test. Pure + testable, so the host's `currentPillSurface` is a thin
    /// call into this.
    static func lightTable(inspecting: Bool, zoom: CGFloat, fitZoom: CGFloat) -> PillSurface {
        guard inspecting else { return .table }
        return zoom > fitZoom ? .loupeZoomed : .loupeAtFit
    }
}

/// The edge a released pill snapped to. Persisted so a reopen restores the dimmed ghost on the same edge
/// (AssistiveTouch-style: a snapped pill auto-dims to a ghost clinging to its edge).
enum PillEdge: String, Codable { case leading, trailing, top, bottom }

/// THE DRILL DEPTH — the four-step ladder the bar's nav cluster expresses: camera (the viewfinder) ·
/// table (the Light Table strip) · photo (the loupe at fit) · zoom (the loupe zoomed in). The bar shows a
/// four-dot BREADCRUMB with the current depth FILLED, plus a single OUT handle that steps one rung back. A
/// pure derivation from `PillSurface` so the bar and a test agree on which dot is lit and how deep we are.
enum PillNavDepth: Int, CaseIterable {
    case camera = 0   // the viewfinder — the surface every drill-out eventually returns to
    case table = 1    // the Light Table strip
    case photo = 2    // the loupe at fit (one photo, full-screen)
    case zoom = 3     // the loupe zoomed in past fit

    /// The depth a given pill surface sits at. The breadcrumb fills every dot UP TO AND INCLUDING this one
    /// (a depth gauge, not a single marker), so a glance reads "I am two rungs in". Pure + testable.
    static func from(surface: PillSurface) -> PillNavDepth {
        switch surface {
        case .viewfinder:  return .camera
        case .stream:      return .camera   // the Stream has no drill ladder; its card omits the breadcrumb.
        case .table:       return .table
        case .loupeAtFit:  return .photo
        case .loupeZoomed: return .zoom
        }
    }
}

/// THE OUT-HANDLE ROUTING — what a single press of the bar's drill-OUT handle does on each surface. ONE
/// consistent button replaces the three old scattered back affordances (the strip power icon, the loupe
/// xmark, the loupe zoom-out): each surface steps back exactly one rung. A pure decision so the host wires
/// the closure for the returned case and a test pins the per-surface routing. The VIEWFINDER has no out
/// handle (its leading slot hosts the drill-IN handle instead), so it maps to `.none`.
enum PillOutRoute: Equatable {
    case none           // viewfinder — no out handle here (the in handle occupies the slot)
    case closeTable     // strip -> close the Light Table back to the camera (`onPowerOff`)
    case loupeToStrip   // loupe at fit -> close the loupe back to the strip (`inspecting = nil`)
    case loupeZoomToFit // loupe zoomed -> animate the photo back to fit (stay in the loupe)

    /// The single-press route for a surface. The LONG-PRESS (handled in the view) is always "go straight to the
    /// camera" regardless of depth, so it is not modelled here.
    static func single(for surface: PillSurface) -> PillOutRoute {
        switch surface {
        case .viewfinder:  return .none
        case .stream:      return .none     // the Stream's exit is the shell edge-cross, never a pill out-handle.
        case .table:       return .closeTable
        case .loupeAtFit:  return .loupeToStrip
        case .loupeZoomed: return .loupeZoomToFit
        }
    }

    /// Whether this surface shows an OUT handle at all (everything but the viewfinder).
    static func showsOutHandle(for surface: PillSurface) -> Bool {
        single(for: surface) != .none
    }
}

/// The device ORIENTATION a pill rest belongs to (item 13). The pill now remembers its position per
/// orientation as well as per surface: parking it in portrait must NOT move it in landscape, and vice versa
/// — the two layouts have completely different safe frames (the trailing edge a third of the way down lands
/// in different places), so one shared rest would jump the pill on every rotation. Only the COARSE distinction
/// matters (portrait vs landscape); we don't split the two landscape variants — a normalized anchor still
/// survives a left<->right flip within "landscape" because it re-resolves against the current safe frame.
enum PillOrientation: String, CaseIterable {
    case portrait
    case landscape

    /// Derive the coarse orientation from a safe frame's shape. Wider-than-tall (or square) reads as landscape;
    /// taller reads as portrait. Pure + testable so the host's "which orientation am I in" is a thin call into
    /// this, fed the SAME device-true frame the pill snaps inside (never `UIDevice.orientation`, which lies
    /// during transitions and face-up). A degenerate frame defaults to portrait (the app's primary orientation).
    static func from(safeFrame: CGRect) -> PillOrientation {
        guard safeFrame.width > 0, safeFrame.height > 0 else { return .portrait }
        return safeFrame.width >= safeFrame.height ? .landscape : .portrait
    }
}

/// The composite persistence key for one pill rest (item 13) — BOTH the surface AND the orientation. A pure
/// string builder so the instance path (`AppSettings.setPillRest`) and the construction-free statics
/// (`storedSetPillRest`) agree byte-for-byte on the key, and so a test can pin the exact shape. Format is
/// "<surface>.<orientation>", e.g. "table.portrait" / "loupeZoomed.landscape".
///
/// MIGRATION NOTE: the previous shape keyed by `PillSurface.rawValue` alone ("table"). Those legacy entries
/// simply don't match a composite key, so a pill with an old saved rest falls back to its per-surface default
/// once — harmless, a one-time reposition on first launch after this ships. We don't migrate them (the rest is
/// a convenience position, not user data worth a migration path).
enum PillRestKey {
    static func make(surface: PillSurface, orientation: PillOrientation) -> String {
        "\(surface.rawValue).\(orientation.rawValue)"
    }
}

/// The persisted resting state for one surface: a NORMALIZED anchor point (each component 0...1 of the safe
/// frame) plus the snapped edge. Normalized so the rest survives a screen-size / safe-area change between
/// sessions (a different device, a rotation): we store "30% down the trailing edge", not an absolute point
/// that would land off-screen on a different geometry.
struct PillRest: Codable, Equatable {
    var anchorUnit: CGPoint   // each component clamped to 0...1, within the safe frame
    var edge: PillEdge

    /// A layout-safe default resting position, used when nothing is persisted yet. The MERGED TOOLBAR (item A)
    /// free-floats and DEFAULTS TO TOP-CENTRE (Carl): `anchorUnit` is the bar's CENTRE as a 0...1 fraction of
    /// the safe frame, and the bar resolves it via `PillFloat` (both axes, clamped on-screen). `y == 0` clamps
    /// to just below the safe top. `edge` is vestigial for the free-float bar but kept for the persisted struct
    /// shape (and the legacy edge-snap helpers + their tests). Same default on every surface — top-centre, clear
    /// of the LT power/undo band and the viewfinder shutter band (both already inset out of each `pillSafeFrame`).
    static func defaultRest(for surface: PillSurface) -> PillRest {
        // The STREAM defaults to BOTTOM-centre — where its old bespoke Action toolbar sat (item 1), and clear of
        // the Stream's own top header band. The dropdown panel then rolls UP into the feed's space above it (item
        // 2b). Every other surface defaults to TOP-centre, ~9% down — clear of the dynamic island on first launch
        // (AH3 lets the user then drag it anywhere). `anchorUnit` is the bar's centre as a fraction of the FULL screen.
        if surface == .stream {
            return PillRest(anchorUnit: CGPoint(x: 0.5, y: 0.9), edge: .bottom)
        }
        return PillRest(anchorUnit: CGPoint(x: 0.5, y: 0.09), edge: .top)
    }
}

/// FREE-FLOAT geometry for the merged toolbar (item A). Unlike the legacy edge-snapping `PillSnap` (which pins
/// one axis to the nearest edge), the bar floats anywhere the user drops it — both axes of its centre are
/// meaningful — clamped only so the whole bar stays on-screen. Pure + host-free so the clamp / normalize /
/// resolve round-trip is unit-testable. All points are in the surface's own space; `safe` is the device-true
/// safe frame the host threads in (already inset out of the shutter / power bands).
enum PillFloat {
    /// Clamp a desired CENTRE so the whole bar (half its size + margin) stays inside the safe frame. A
    /// degenerate frame returns its centre, harmlessly.
    static func clampCentre(_ c: CGPoint, in safe: CGRect, size: CGSize, margin: CGFloat) -> CGPoint {
        guard safe.width > 0, safe.height > 0 else { return CGPoint(x: safe.midX, y: safe.midY) }
        let hw = size.width / 2 + margin
        let hh = size.height / 2 + margin
        // If the bar is wider/taller than the frame, fall back to the frame centre on that axis (no valid clamp).
        let x = safe.width  >= hw * 2 ? min(max(safe.minX + hw, c.x), safe.maxX - hw) : safe.midX
        let y = safe.height >= hh * 2 ? min(max(safe.minY + hh, c.y), safe.maxY - hh) : safe.midY
        return CGPoint(x: x, y: y)
    }

    /// Normalize a clamped centre to 0...1 of the safe frame for persistence (BOTH axes — free float).
    static func normalize(centre c: CGPoint, in safe: CGRect) -> CGPoint {
        guard safe.width > 0, safe.height > 0 else { return .zero }
        return CGPoint(x: min(max(0, (c.x - safe.minX) / safe.width), 1),
                       y: min(max(0, (c.y - safe.minY) / safe.height), 1))
    }

    /// Resolve a normalized free-float anchor back to a clamped on-screen centre for the current frame + size.
    static func resolve(anchorUnit u: CGPoint, in safe: CGRect, size: CGSize, margin: CGFloat) -> CGPoint {
        guard safe.width > 0, safe.height > 0 else { return CGPoint(x: safe.midX, y: safe.midY) }
        let raw = CGPoint(x: safe.minX + u.x * safe.width, y: safe.minY + u.y * safe.height)
        return clampCentre(raw, in: safe, size: size, margin: margin)
    }
}

/// The resting identity of the whole pill: a TOOLS glyph (wrench + screwdriver — monochrome, single-accent — no
/// multi-colour, the app UI is monochrome). Stable across surfaces; the per-tool glyphs only appear inside
/// the TOOL CARD the pill now opens. The pill telegraphs "opens a panel" with a subtle chevron-up badge
/// (`chevronGlyph`) layered over the identity — see `FloatingToolPill`.
enum PillIdentity {
    static let glyph = "wrench.and.screwdriver"
    /// The chevron badge telegraphing "tapping me opens the card". It points DOWN (AH2, Carl): the card rises
    /// from the BOTTOM of the screen, so the arrow points toward where the card lives, not away from it. A small
    /// SF Symbol on the tool button — monochrome, like everything else.
    static let chevronGlyph = "chevron.down"
}

/// A RICH, CUSTOM-DRAWN CARD GLYPH (items D / H / M / N). The status HUD + the merged toolbar render a toggle
/// with its small, crisp SF Symbol (`onGlyph`/`offGlyph`) — those read at status-strip size. The TOOL CARD,
/// which is the "teacher" surface with room to breathe, instead draws a bespoke illustrative glyph for the
/// tools Carl called out: a face being blurred under a fingertip (manual obscure), a face boxed by a marker
/// under a fingertip (face markers), photos pegged to a washing line (keep all), and a photo fed up through a
/// dotted laser into strips (shred all). One enum names them; `ToolIconView` draws them. A tool with no
/// `cardIcon` falls back to its SF Symbol on the card too, so this is purely additive.
///
/// CARD vs HUD is a DESIGNED relationship, not drift: both still resolve from ONE catalogue entry (the
/// `ToggleSpec` owns BOTH its `onGlyph`/`offGlyph` for the small surfaces AND its `cardIcon` for the card), so
/// renaming or re-iconing a toggle still touches exactly one place.
enum ToolIconKind: Equatable {
    case manualObscure   // a face being blurred under a fingertip
    case faceMarkers     // a face inside a marker box, under a fingertip
    case keepAll         // photos pegged to a washing line
    case shredAll        // a photo fed up through a dotted laser into strips
    case developAll      // a pegged print released DOWN off the line into the developing tray (out to Photos)
}

/// THE SINGLE SOURCE OF TRUTH FOR A TOGGLE'S IDENTITY (item 8 — the structural fix behind the Markers/HUD
/// drift). Before this, the HUD (`StatusGlyph`) and the card (`PillTool`) each defined their OWN glyph + label
/// for the same toggle, so they silently drifted (HUD Markers = dashed rectangle; card Markers = viewfinder).
/// Now every toggle is defined ONCE here — its id, its name, its ON/OFF glyph pair, and the plain-English
/// MEANING of each state — and BOTH surfaces read this table, so they can never disagree again.
///
/// MONOCHROME / NO COLOUR (item 7). There is NO `isAccent` here on purpose: after this wave, NOTHING in the
/// card or the HUD uses the brand accent to encode a toggle's state. The single, consistent rule is structural,
/// applied to EVERY toggle on BOTH surfaces:
///   - ON  -> the FILLED symbol variant, drawn at full strength (card: white chip fill + dark glyph; HUD: the
///            filled glyph at full opacity).
///   - OFF -> the OUTLINE symbol variant, drawn normal (card: hollow chip + white glyph; HUD: the outline glyph).
/// "True always looks one way, false always the other, everywhere" — the words (`meaning`) carry the state too,
/// so the colour-free design is never ambiguous.
///
/// The SF Symbol names remain provisional placeholders (the brand sprint finalises them); the point of this
/// type is that there is ONE place to change them and both surfaces follow. Markers is standardised on the
/// dashed rectangle (reads as the obscuring "footprint"), retiring the card's old `viewfinder` glyph.
struct ToggleSpec: Equatable {
    /// Stable id, shared with the tool + the HUD glyph ("manualObscure" / "markers" / "mic").
    let id: String
    /// The short control NAME shown on the card tile and used as the HUD's accessibility name root.
    let name: String
    /// The SF Symbol for the ON state — by convention the FILLED variant (item 7: ON = filled/inverted).
    let onGlyph: String
    /// The SF Symbol for the OFF state — by convention the OUTLINE variant (item 7: OFF = outline/normal).
    let offGlyph: String
    /// Plain-English meaning of the ON state, e.g. "On — footprint shown". Drives the card tile's second line
    /// (item 9: the tile shows the current STATE, not just the name) AND the HUD glyph's accessibility label.
    let onMeaning: String
    /// Plain-English meaning of the OFF state, e.g. "Off". Same two consumers as `onMeaning`.
    let offMeaning: String
    /// The rich, custom-drawn CARD glyph for this toggle (items D / H), or nil to fall back to the SF Symbol on
    /// the card too. The small surfaces (HUD / merged toolbar) ignore this and always use `onGlyph`/`offGlyph`.
    var cardIcon: ToolIconKind? = nil

    /// The glyph to draw for a given state — filled when on, outline when off (the one consistent rule).
    func glyph(on: Bool) -> String { on ? onGlyph : offGlyph }
    /// The compact STATUS for the tile's second line (AH17) — just "On" / "Off".
    func status(on: Bool) -> String { on ? "On" : "Off" }
    /// The transient HINT shown as a brief pop-up when the toggle is flipped (AH17) — what the toggle does in
    /// that state ("Tap a photo to place a blur"). Empty -> no pop-up. Also the HUD/bar accessibility root.
    func meaning(on: Bool) -> String { on ? onMeaning : offMeaning }

    // MARK: the catalogue — every toggle defined exactly once

    /// The microphone / mute toggle. ON = the mic is claiming audio; OFF = muted (other audio keeps playing).
    /// Shared by the viewfinder card, the Light Table card (item 5), and the status HUD on both surfaces.
    static let mic = ToggleSpec(
        id: "mic",
        name: "Microphone",
        onGlyph: "mic.fill",
        offGlyph: "mic.slash.fill",
        onMeaning: "Microphone live",
        offMeaning: "Muted — other audio keeps playing")

    /// The Light Table "Manual obscure" toggle (default OFF). ON makes a tap-on-photo drop a manual mask.
    static let manualObscure = ToggleSpec(
        id: "manualObscure",
        name: "Blur",                    // renamed from "Manual obscure" (AH18) — it's the verb, instantly clear
        onGlyph: "hand.draw.fill",
        offGlyph: "hand.draw",
        onMeaning: "Tap a photo to place a blur",   // the transient pop-up shown on toggle (AH17)
        offMeaning: "Blur off",
        cardIcon: .manualObscure)        // card draws the face in a round dashed box (AH19)

    /// The Light Table "Markers" toggle (default ON). Standardised on the dashed rectangle (the obscuring
    /// FOOTPRINT), retiring the card's old `viewfinder` glyph so the HUD and the card finally agree (item 8).
    static let markers = ToggleSpec(
        id: "markers",
        name: "Face Markers",                 // renamed from "Markers" (item G) — these are the recognised-face boxes
        onGlyph: "rectangle.dashed",          // ON: footprint shown (the "filled"/active variant for this pair)
        offGlyph: "rectangle.slash",          // OFF: footprint hidden
        onMeaning: "Tap a face to fix who it is",   // the transient pop-up shown on toggle (AH17)
        offMeaning: "Markers hidden",
        cardIcon: .faceMarkers)               // card draws the face in a square solid box (AH19)
}

/// THE SINGLE SOURCE OF TRUTH FOR A GENERAL MULTI-STATE TOGGLE (item 2a — Stream wave). A binary `ToggleSpec`
/// flips between exactly two looks; a `MultiToggleSpec` CYCLES through N >= 2 states on tap, each state owning
/// its OWN CONSTANT glyph + a plain-English MEANING line. This is the SAME monochrome discipline the binary
/// toggle keeps — the state reads via glyph + meaning words, NEVER colour — only generalised to more than two
/// states. The Stream uses it twice: a 3-state DIRECTION control (Inbound / Outbound / All) and a 4-state ZOOM
/// ladder (Feed / 5-min / 30-min / Day).
///
/// This is a NEW, separate type beside `ToggleSpec` on purpose: the binary toggle's `onGlyph`/`offGlyph` pair +
/// filled-vs-outline ON/OFF rule is load-bearing for the viewfinder + Light Table chips, and is left completely
/// untouched. The multi-state spec instead carries an ORDERED list of states; the FILL never encodes which
/// state you are in (every state is "selected"), so the bar/card chip for a multi-toggle draws the current
/// state's glyph on a neutral chip and lets the glyph + meaning words carry the state — there is no on/off
/// inversion to read.
struct MultiToggleSpec: Equatable {
    /// One state in the cycle: its CONSTANT glyph (an SF Symbol) and the plain-English meaning of being in it.
    struct State: Equatable {
        /// The SF Symbol drawn while this state is current. Constant per state (state shows via WHICH glyph, not
        /// a fill) — e.g. `arrow.down` (Inbound), `arrow.up` (Outbound), `arrow.up.arrow.down` (All).
        let glyph: String
        /// The plain-English meaning of this state, e.g. "Inbound — photos others sent you". The card tile's
        /// second line + the transient flip hint + the a11y value all read this.
        let meaning: String
        /// The short control-line label, e.g. "Inbound" / "All" / "Feed". Shown under the tile name.
        let label: String
    }

    /// Stable id, shared between the tool + any HUD mirror ("direction" / "zoom").
    let id: String
    /// The short control NAME on the card tile, e.g. "Direction" / "Zoom".
    let name: String
    /// The ORDERED states the tool cycles through (>= 2). The current index points into this; a tap advances it
    /// modulo `states.count`, so it wraps from the last state back to the first.
    let states: [State]

    /// The glyph to draw for a given current-state index — clamped into range so an out-of-bounds index (a stale
    /// read) draws the first state rather than crashing. Constant per state (no fill inversion to compute).
    func glyph(at index: Int) -> String { states[safeIndex(index)].glyph }
    /// The plain-English meaning of the current state (the card's second line + the flip hint + a11y value).
    func meaning(at index: Int) -> String { states[safeIndex(index)].meaning }
    /// The short status label of the current state (the card tile's compact second line — like the binary
    /// toggle's "On"/"Off", but the named state instead).
    func label(at index: Int) -> String { states[safeIndex(index)].label }

    private func safeIndex(_ i: Int) -> Int {
        guard !states.isEmpty else { return 0 }
        return min(max(0, i), states.count - 1)
    }
}

/// THE SINGLE SOURCE OF TRUTH FOR A MULTI-SELECT DROPDOWN (item 2b — Stream wave). A dropdown tool shows a
/// single glyph + a SUMMARY (the word "All" when every option is selected, else a COUNT of the selected
/// subset, reusing the bar's `CountBadge` affordance), and tapping it OPENS a temporary panel listing each
/// option as an independent on/off toggle. Used by the Stream's "Clicks" filter (each Click is an on/off row,
/// default all on; toggling one is the same `toggleHidden` the old filter pills drove).
///
/// The panel OPENS TOWARD AVAILABLE SPACE: it drops DOWN when the pill rests in the TOP half of the safe frame
/// and rolls UP when the pill rests in the BOTTOM half. The view computes the direction from the pill's known
/// resting anchor; this model only carries the data (the options + the live selection seam).
struct DropdownSpec: Equatable {
    /// One selectable option in the panel — its opaque id (a `String` so the spec stays Equatable + host-free)
    /// and its display label (a Click name, resolved on-device).
    struct Option: Equatable, Identifiable {
        let id: String
        let label: String
    }

    /// Stable id ("clicks").
    let id: String
    /// The glyph drawn on the bar/card chip (a Clicks glyph).
    let glyph: String
    /// The control NAME on the card tile + the panel header ("Clicks").
    let name: String

    static func == (lhs: DropdownSpec, rhs: DropdownSpec) -> Bool {
        lhs.id == rhs.id && lhs.glyph == rhs.glyph && lhs.name == rhs.name
    }
}

/// One tool the pill presents inside the TOOL CARD. The pill/card is STATELESS about behaviour — it only
/// presents the tool and routes the gesture to it. Kinds:
///   - `.toggle`  — a single TAP flips a reversible on/off state. Reads `isOn` LIVE (a closure, never a cached
///                  bool) so a shared toggle (manual-obscure / markers / mic, shared across surfaces and with
///                  the status HUD) always reflects the one source of truth. Lives ABOVE the card's divider.
///   - `.multiToggle` — a single TAP CYCLES through N >= 2 states (item 2a), each with its own constant glyph +
///                  meaning line. Reads `multiIndex` LIVE; `activate` advances it. Same monochrome discipline as
///                  `.toggle` (state via glyph + words, never colour); same single-tap dispatch; lives ABOVE the
///                  divider in the toggles section. Additive — it does NOT change the binary `.toggle` at all.
///   - `.dropdown` — a single TAP OPENS a temporary multi-select panel (item 2b). The chip shows a summary
///                  ("All" / a count); the panel lists each option as an on/off row. Lives ABOVE the divider.
///   - `.action`  — a DESTRUCTIVE / irreversible finalizer (delete-all, develop-all). A single tap is NEVER
///                  enough: the first tap ARMS the tile (it fills/inverts, a ring races a ~3s countdown), and
///                  ONLY a SECOND tap within that window CONFIRMS and runs it; the window expiring auto-
///                  DISARMS (it never fires on its own). `confirmCuePrefix` + `confirmCueCount` build the
///                  "Tap again to develop all 3 to Photos" hint shown while armed. Lives BELOW the divider.
///                  This REPLACES the retired press-and-hold-ring `.holdToCommit` UX; the underlying `activate`
///                  closures (shred / develop logic) are preserved unchanged — only the confirm UX changed.
struct PillTool: Identifiable {
    enum Kind: Equatable { case toggle, multiToggle, dropdown, action }

    let id: String                    // stable id: "shred" / "manualObscure" / "develop" / "markers" / "mic"
    /// The toggle's single-source-of-truth identity (item 8), or nil for an ACTION. When present, the tile's
    /// glyph + name + state meaning ALL resolve from it (and the HUD reads the SAME spec), so the card and the
    /// HUD can never drift. Nil for actions, which carry their own static `glyph` + `label`.
    let spec: ToggleSpec?
    /// The MULTI-STATE toggle's single-source-of-truth identity (item 2a), or nil for any other kind. When
    /// present (a `.multiToggle`), the tile's glyph + name + state meaning resolve from it + the live
    /// `multiIndex`. Additive — leaves the binary `spec` path untouched.
    let multiSpec: MultiToggleSpec?
    /// The DROPDOWN's single-source-of-truth identity (item 2b), or nil for any other kind. When present (a
    /// `.dropdown`), the chip shows its glyph + summary and a tap opens the multi-select panel.
    let dropdownSpec: DropdownSpec?
    private let staticGlyph: String   // the action's fixed SF Symbol; toggles override via `spec`
    private let staticLabel: String   // the action's fixed name; toggles override via `spec.name`
    /// The rich custom CARD glyph (items D / H / M / N), or nil to draw the SF Symbol. For a toggle this is
    /// copied from its `ToggleSpec.cardIcon`; an action sets it directly. The HUD / toolbar ignore it.
    let cardIcon: ToolIconKind?
    let kind: Kind
    /// Whether this tool renders a CHIP on the merged bar (the always-on shortcut). TRUE by default — most
    /// toggles are both the live status read AND a one-tap shortcut on the bar. Set FALSE for a tool that
    /// should live ONLY inside the tool card (the labelled long-form), not on the bar: the mic is the first
    /// such tool (the bar's leading slot now hosts the drill-in / drill-out nav, so the mic chip would crowd it).
    /// The bar filters its chips on this flag; the CARD renders ALL tools regardless, so a card-only tool is
    /// still fully reachable. Ignored for actions (actions never render a bar chip — they live below the card's
    /// divider behind the arm-confirm gate), but defaulted TRUE so the flag is meaningful only where it is read.
    let showsBarChip: Bool
    /// Whether an ACTION needs the two-tap arm-confirm gate before it fires. TRUE for destructive / irreversible
    /// finalizers (Shred all crypto-shreds; develop crossed the leak boundary) — the default. FALSE for a SAFE,
    /// reversible bulk action (Keep all just moves prints onto the on-device drying line, undoable per-print and
    /// never a leak), which fires on a SINGLE tap. Ignored for toggles (always one tap).
    let requiresConfirm: Bool
    let isOn: () -> Bool              // LIVE read for toggles (on/off state cue); ignored for actions
    /// LIVE read of the current state index for a `.multiToggle` (item 2a) — points into `multiSpec.states`.
    /// `activate` advances it (the host wires the cycle); ignored for every other kind.
    let multiIndex: () -> Int
    /// The dropdown's current OPTIONS for a `.dropdown` (item 2b), live so a Click added/removed mid-session
    /// shows up; ignored for every other kind.
    let dropdownOptions: () -> [DropdownSpec.Option]
    /// LIVE read of whether a given dropdown OPTION is selected (the Stream's "not hidden" read); ignored for
    /// every other kind.
    let dropdownIsOn: (String) -> Bool
    /// Toggle a given dropdown OPTION's selection (the Stream's `toggleHidden`); ignored for every other kind.
    let dropdownToggle: (String) -> Void
    let isEnabled: () -> Bool         // LIVE read — a DISABLED action is inert (cannot arm, no confirm hint)
    let confirmCuePrefix: String?     // "Tap again to develop all " -> the live armed hint; nil for toggles
    let confirmCueSuffix: String?     // " to Photos" trailer after the count; nil when no trailer
    let confirmCueCount: (() -> Int)? // LIVE N woven into the confirm hint (the stakes count); nil for toggles
    let activate: () -> Void          // toggle: flip the state. action: run it (called ONLY on the 2nd/confirm tap).

    /// The SF Symbol to draw for this tile RIGHT NOW. A binary toggle resolves it LIVE from its spec (item 7:
    /// ON = filled, OFF = outline); a `.multiToggle` resolves the CURRENT state's constant glyph (item 2a); a
    /// `.dropdown` uses its fixed glyph; an action uses its fixed glyph.
    var glyph: String {
        if let spec { return spec.glyph(on: isOn()) }
        if let multiSpec { return multiSpec.glyph(at: multiIndex()) }
        if let dropdownSpec { return dropdownSpec.glyph }
        return staticGlyph
    }
    /// The human NAME under the tile. A binary toggle reads its spec's name; a `.multiToggle` reads its
    /// `multiSpec.name`; a `.dropdown` reads its `dropdownSpec.name`; an action uses its fixed label.
    var label: String {
        if let spec { return spec.name }
        if let multiSpec { return multiSpec.name }
        if let dropdownSpec { return dropdownSpec.name }
        return staticLabel
    }
    /// The plain-English CURRENT-STATE line shown under a toggle's name (item 9), e.g. "On — footprint shown" or
    /// (multi) "Inbound — photos others sent you". nil for an action / dropdown (those carry their own hint /
    /// summary). Reads the SAME spec the HUD uses, so words + HUD never disagree.
    var stateMeaning: String? {
        if let spec { return spec.meaning(on: isOn()) }
        if let multiSpec { return multiSpec.meaning(at: multiIndex()) }
        return nil
    }
    /// The compact SECOND-LINE status (AH17): "On" / "Off" for a binary toggle, the named state ("Inbound") for
    /// a `.multiToggle`. nil for an action / dropdown.
    var statusLabel: String? {
        if let spec { return spec.status(on: isOn()) }
        if let multiSpec { return multiSpec.label(at: multiIndex()) }
        return nil
    }

    /// The general initializer — used by ACTIONS (and by tests that build bare toggles). A toggle built this way
    /// carries no spec and shows no state line; production toggles use `PillTool.toggle(spec:...)` below.
    init(id: String,
         glyph: String,
         label: String,
         kind: Kind,
         spec: ToggleSpec? = nil,
         multiSpec: MultiToggleSpec? = nil,
         dropdownSpec: DropdownSpec? = nil,
         cardIcon: ToolIconKind? = nil,
         showsBarChip: Bool = true,
         requiresConfirm: Bool = true,
         isOn: @escaping () -> Bool = { false },
         multiIndex: @escaping () -> Int = { 0 },
         dropdownOptions: @escaping () -> [DropdownSpec.Option] = { [] },
         dropdownIsOn: @escaping (String) -> Bool = { _ in false },
         dropdownToggle: @escaping (String) -> Void = { _ in },
         isEnabled: @escaping () -> Bool = { true },
         confirmCuePrefix: String? = nil,
         confirmCueSuffix: String? = nil,
         confirmCueCount: (() -> Int)? = nil,
         activate: @escaping () -> Void) {
        self.id = id
        self.staticGlyph = glyph
        self.staticLabel = label
        self.kind = kind
        self.spec = spec
        self.multiSpec = multiSpec
        self.dropdownSpec = dropdownSpec
        self.cardIcon = cardIcon
        self.showsBarChip = showsBarChip
        self.requiresConfirm = requiresConfirm
        self.isOn = isOn
        self.multiIndex = multiIndex
        self.dropdownOptions = dropdownOptions
        self.dropdownIsOn = dropdownIsOn
        self.dropdownToggle = dropdownToggle
        self.isEnabled = isEnabled
        self.confirmCuePrefix = confirmCuePrefix
        self.confirmCueSuffix = confirmCueSuffix
        self.confirmCueCount = confirmCueCount
        self.activate = activate
    }

    /// The TOGGLE factory — the only way production builds a toggle, so every toggle carries its `ToggleSpec`
    /// (item 8) and so the card's icon/name/state-line and the HUD's glyph/label come from the ONE catalogue.
    /// `isOn` reads the live session truth; `activate` flips it. The id comes from the spec (one id, both
    /// surfaces). No glyph/label argument exists here on purpose — they are NOT a call-site choice any more.
    static func toggle(spec: ToggleSpec,
                       showsBarChip: Bool = true,
                       isOn: @escaping () -> Bool,
                       activate: @escaping () -> Void) -> PillTool {
        PillTool(id: spec.id,
                 glyph: spec.offGlyph,           // unused fallback; `glyph`/`label` resolve through `spec`
                 label: spec.name,
                 kind: .toggle,
                 spec: spec,
                 cardIcon: spec.cardIcon,        // the rich card glyph travels with the spec (items D / H)
                 showsBarChip: showsBarChip,     // false -> card-only (the mic); the bar omits its chip
                 isOn: isOn,
                 activate: activate)
    }

    /// The MULTI-STATE TOGGLE factory (item 2a) — the only way production builds a `.multiToggle`, so every one
    /// carries its `MultiToggleSpec` and resolves its glyph/name/state-line through it. `multiIndex` reads the
    /// live current-state index; `activate` advances it (the host wires the cycle, modulo the state count). No
    /// glyph/label argument — they resolve through the spec, exactly like the binary toggle.
    static func multiToggle(spec: MultiToggleSpec,
                            showsBarChip: Bool = true,
                            multiIndex: @escaping () -> Int,
                            activate: @escaping () -> Void) -> PillTool {
        PillTool(id: spec.id,
                 glyph: spec.states.first?.glyph ?? "",   // unused fallback; `glyph` resolves through `multiSpec`
                 label: spec.name,
                 kind: .multiToggle,
                 multiSpec: spec,
                 showsBarChip: showsBarChip,
                 multiIndex: multiIndex,
                 activate: activate)
    }

    /// The DROPDOWN factory (item 2b) — the only way production builds a `.dropdown`. The chip shows the spec's
    /// glyph + a summary ("All" / a count); a tap opens the multi-select panel. `dropdownOptions` reads the live
    /// option list; `dropdownIsOn` / `dropdownToggle` read + flip each option (the Stream's hidden-Click seam).
    /// `activate` is unused for a dropdown (the pill opens the panel directly), so it defaults to a no-op.
    static func dropdown(spec: DropdownSpec,
                         showsBarChip: Bool = true,
                         options: @escaping () -> [DropdownSpec.Option],
                         isOn: @escaping (String) -> Bool,
                         toggle: @escaping (String) -> Void) -> PillTool {
        PillTool(id: spec.id,
                 glyph: spec.glyph,
                 label: spec.name,
                 kind: .dropdown,
                 dropdownSpec: spec,
                 showsBarChip: showsBarChip,
                 dropdownOptions: options,
                 dropdownIsOn: isOn,
                 dropdownToggle: toggle,
                 activate: {})
    }

    /// The dropdown's bar/card SUMMARY (item 2b): "All" when EVERY option is selected (or there are none), else
    /// the COUNT of selected options (shown via the bar's `CountBadge`). nil for any non-dropdown kind.
    var dropdownSelectedCount: Int? {
        guard kind == .dropdown else { return nil }
        return dropdownOptions().filter { dropdownIsOn($0.id) }.count
    }
    /// Whether the dropdown summary reads "All" (every option selected, or the list is empty). nil for non-dropdown.
    var dropdownIsAllSelected: Bool? {
        guard kind == .dropdown else { return nil }
        let opts = dropdownOptions()
        return opts.allSatisfy { dropdownIsOn($0.id) }
    }

    /// The live CONFIRM HINT shown while this action is armed ("Tap again to develop all 3 to Photos"), or nil
    /// for a toggle, an action with no prefix, OR a DISABLED action (nothing to act on shows no hint — the tile
    /// can't arm either, see `startArm`). Pure assembly of prefix + count + suffix, so the view just reads it.
    /// The COUNT and STAKES are named here on purpose: develop crosses the privacy-leak boundary (photos leave
    /// the on-device pocket for Apple Photos / iCloud, irretrievably), so its hint must state how many and where.
    var confirmCue: String? {
        guard isEnabled() else { return nil }
        guard let prefix = confirmCuePrefix else { return nil }
        let n = confirmCueCount?() ?? 0
        return "\(prefix)\(n)\(confirmCueSuffix ?? "")"
    }
}

/// Whether a single TAP may invoke a tool of this kind. The destructive guard, expressed purely: a tap can
/// flip a `.toggle` directly, CYCLE a `.multiToggle` (item 2a), or OPEN a `.dropdown` panel (item 2b); an
/// `.action` NEVER fires on a single tap (the first tap only ARMS it — the arm-confirm gate, see `ActionGate`,
/// is what eventually fires it on the second tap).
enum PillTapDispatch {
    static func activatesOnTap(kind: PillTool.Kind) -> Bool {
        switch kind {
        case .toggle, .multiToggle, .dropdown: return true
        case .action: return false
        }
    }
}

/// The pure split of a surface's tool set into the tool card's two sections — TOGGLES (above the divider) and
/// ACTIONS (below). Order WITHIN each section is preserved from the vended array. Pure so the card just reads
/// it and the surface compositions are testable with no SwiftUI host.
enum ToolCardSections {
    /// The TOP section: every non-action tool — binary toggles, multi-state toggles (item 2a), and dropdowns
    /// (item 2b). They all live ABOVE the divider (one-tap controls), so the section is "everything but actions".
    static func toggles(_ tools: [PillTool]) -> [PillTool] { tools.filter { $0.kind != .action } }
    static func actions(_ tools: [PillTool]) -> [PillTool] { tools.filter { $0.kind == .action } }
    /// The TOGGLES the merged BAR renders as chips — the card's toggles MINUS any flagged card-only
    /// (`showsBarChip == false`, e.g. the mic). The card itself still renders ALL toggles; this is the bar's
    /// stricter subset so a card-only tool never paints a chip in the bar's leading cluster. Pure so the bar
    /// reads it and a test can pin "the mic has no bar chip, the others keep theirs".
    static func barToggles(_ tools: [PillTool]) -> [PillTool] {
        toggles(tools).filter { $0.showsBarChip }
    }
    /// The divider is drawn only when BOTH sections are non-empty (a toggles-only viewfinder card has nothing
    /// to divide).
    static func showsDivider(_ tools: [PillTool]) -> Bool {
        !toggles(tools).isEmpty && !actions(tools).isEmpty
    }
}

/// THE ARM-CONFIRM GATE — the pure state machine behind a card ACTION tile (develop-all / delete-all). It
/// REPLACES the retired press-and-hold ring (`HoldCommit`): instead of holding while a ring sweeps, the user
/// TAPS to arm and TAPS AGAIN within a countdown window to confirm. The action NEVER fires on its own — only
/// the second (confirm) tap fires it; the window elapsing auto-DISARMS. The view owns the wall-clock timer +
/// the racing ring + the haptics + reduce-motion; this enum owns only the pure decisions, so it is testable
/// with no host.
///
/// INVARIANTS (each load-bearing, mirrored by the tests):
///   - Only ONE action may be armed at a time. Arming a different tile, flipping a toggle, or closing the card
///     all DISARM (the view enforces single-arm by tracking one `armedID`; `armResult` decides the transition).
///   - A DISABLED action cannot arm (nothing to develop / delete is inert).
///   - The window expiring fires NOTHING — it only returns to idle (`.disarm`).
enum ActionGate {
    /// The default arm window (seconds) — how long an armed action stays confirmable before it auto-disarms,
    /// and the exact span the ring races over. ~3s, per the spec. The view drives the ring + the timeout off
    /// this so the ring reaching full and the window closing are the same instant.
    static let armWindowSeconds: Double = 3.0

    /// What a TAP on an action tile should do, given whether THIS tile is the currently-armed one and whether
    /// it is enabled. Pure: the view passes its live state in and acts on the returned transition.
    enum TapResult: Equatable {
        case ignore   // disabled action — inert, no arm, no fire
        case arm      // first tap on an idle (or different) tile — arm it, start the countdown + light haptic
        case fire     // second tap on the already-armed tile — run `activate`, firm haptic, return to idle
    }

    /// The transition for a tap on an action tile. A disabled tile is inert; tapping the already-armed tile
    /// CONFIRMS (fires); tapping any other (idle / different) enabled tile ARMS it (which implicitly disarms
    /// whatever was armed — single-arm is the caller's job, but the decision is the same: arm this one).
    static func tap(isArmed: Bool, isEnabled: Bool) -> TapResult {
        guard isEnabled else { return .ignore }
        return isArmed ? .fire : .arm
    }
}

/// THE DROPDOWN PANEL OPEN DIRECTION (item 2b) — a pure decision so "opens toward available space" is testable
/// with no SwiftUI host. The multi-select panel drops DOWN when the pill's resting CENTRE sits in the TOP half
/// of the safe frame (there is room below), and rolls UP when it rests in the BOTTOM half (there is room above).
/// Fed the pill's known resting centre + the device-true safe frame the host already threads in.
enum DropdownDirection: Equatable {
    case down   // panel hangs BELOW the bar — the pill rests in the top half
    case up     // panel rises ABOVE the bar — the pill rests in the bottom half

    /// Down when the resting centre is at/above the safe-frame midline, up when below it. A degenerate frame
    /// defaults to `.down` (the app's primary, top-anchored layout).
    static func resolve(restingCentreY: CGFloat, in safe: CGRect) -> DropdownDirection {
        guard safe.height > 0 else { return .down }
        return restingCentreY <= safe.midY ? .down : .up
    }
}

/// Pure snapping / persistence geometry for the pill. Kept free of SwiftUI so the snap law and the
/// normalize<->resolve round-trip are unit-testable with no host. All points are in the surface's own
/// coordinate space; `safe` is the device-true safe frame the host threads in (never a nested-reader lie).
enum PillSnap {
    /// Given a RELEASE point and the safe frame, return the nearest edge and the clamped resting point ON
    /// that edge. "Nearest edge" is decided by the smallest distance to each of the four edges; the resting
    /// point pins the pill's CENTRE a `margin` in from that edge, and clamps the free axis so the whole pill
    /// (half its size + margin) stays inside the safe frame. A degenerate (empty) safe frame snaps to its
    /// origin on the leading edge, harmlessly.
    static func snap(point: CGPoint, in safe: CGRect, pillSize: CGSize, margin: CGFloat) -> (edge: PillEdge, point: CGPoint) {
        guard safe.width > 0, safe.height > 0 else { return (.leading, CGPoint(x: safe.minX, y: safe.minY)) }
        let distLeading = point.x - safe.minX
        let distTrailing = safe.maxX - point.x
        let distTop = point.y - safe.minY
        let distBottom = safe.maxY - point.y
        let minDist = min(distLeading, distTrailing, distTop, distBottom)

        let halfW = pillSize.width / 2
        let halfH = pillSize.height / 2
        // Clamp the FREE axis (the one not pinned to the edge) so the pill stays fully inside the safe frame.
        func clampX(_ x: CGFloat) -> CGFloat { min(max(safe.minX + halfW + margin, x), safe.maxX - halfW - margin) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(safe.minY + halfH + margin, y), safe.maxY - halfH - margin) }

        let edge: PillEdge
        let resting: CGPoint
        if minDist == distLeading {
            edge = .leading
            resting = CGPoint(x: safe.minX + halfW + margin, y: clampY(point.y))
        } else if minDist == distTrailing {
            edge = .trailing
            resting = CGPoint(x: safe.maxX - halfW - margin, y: clampY(point.y))
        } else if minDist == distTop {
            edge = .top
            resting = CGPoint(x: clampX(point.x), y: safe.minY + halfH + margin)
        } else {
            edge = .bottom
            resting = CGPoint(x: clampX(point.x), y: safe.maxY - halfH - margin)
        }
        return (edge, resting)
    }

    /// Convert an absolute resting point + its snapped edge into a NORMALIZED `PillRest` for persistence: the
    /// anchor's components are expressed as 0...1 fractions of the safe frame (clamped), so a different
    /// geometry on the next session resolves them back to a valid on-screen point. A degenerate safe frame
    /// normalizes to the origin (0,0).
    static func normalize(point: CGPoint, edge: PillEdge, in safe: CGRect) -> PillRest {
        guard safe.width > 0, safe.height > 0 else { return PillRest(anchorUnit: .zero, edge: edge) }
        let ux = (point.x - safe.minX) / safe.width
        let uy = (point.y - safe.minY) / safe.height
        let clamped = CGPoint(x: min(max(0, ux), 1), y: min(max(0, uy), 1))
        return PillRest(anchorUnit: clamped, edge: edge)
    }

    /// Convert a persisted normalized `PillRest` into an absolute resting point for a given safe frame + pill
    /// size. The pinned axis is recomputed from the edge (so the pill always rests a `margin` in from its
    /// snapped edge, even if the geometry changed); only the FREE axis comes from the stored fraction, clamped
    /// so the pill stays fully inside. This is the inverse of `normalize` for the free axis and authoritative
    /// for the pinned axis.
    static func resolve(_ rest: PillRest, in safe: CGRect, pillSize: CGSize, margin: CGFloat) -> CGPoint {
        guard safe.width > 0, safe.height > 0 else { return CGPoint(x: safe.minX, y: safe.minY) }
        let halfW = pillSize.width / 2
        let halfH = pillSize.height / 2
        let freeX = safe.minX + rest.anchorUnit.x * safe.width
        let freeY = safe.minY + rest.anchorUnit.y * safe.height
        func clampX(_ x: CGFloat) -> CGFloat { min(max(safe.minX + halfW + margin, x), safe.maxX - halfW - margin) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(safe.minY + halfH + margin, y), safe.maxY - halfH - margin) }
        switch rest.edge {
        case .leading:  return CGPoint(x: safe.minX + halfW + margin, y: clampY(freeY))
        case .trailing: return CGPoint(x: safe.maxX - halfW - margin, y: clampY(freeY))
        case .top:      return CGPoint(x: clampX(freeX), y: safe.minY + halfH + margin)
        case .bottom:   return CGPoint(x: clampX(freeX), y: safe.maxY - halfH - margin)
        }
    }
}

/// The pure tap-routing gate for the manual-obscure MODE — it transforms the raw `PhotoTapRouter` action into
/// the EFFECTIVE one given whether the mode is on. Its jobs, mirroring the toggle's own promise ("On — tap a
/// photo to place a mask") while keeping a detected face's identity menu always reachable:
///   - MODE OFF (browsing): the router's action stands, EXCEPT an empty-space `.addManual` is suppressed to
///     `.none` so no stray mask drops while you pan / zoom. (The original browse-time guard.)
///   - MODE ON (placing): a tap on EMPTY picture places a manual mask (`.addManual`), so "tap a photo to place a
///     mask" holds across the background; a tap on an EXISTING MANUAL mask still SELECTS it (so you can move /
///     resize / delete a mask you already placed); and an OFF-picture `.none` stays a no-op.
///
/// AH29 SUPERSEDES AH5 FOR DETECTED FACES. A tap that lands INSIDE a detected-face marker ALWAYS opens the
/// "Who is this?" identity menu — REGARDLESS of Blur mode. Earlier (AH5) a detected-face tap while Blur was ON
/// was rewritten to `.addManual`, dropping a manual mask over the recognised face instead of offering to manage
/// who it is. That made the identity menu unreachable whenever Blur happened to be on, which Carl flagged: a
/// detected marker is the affordance for "fix who this is", and that must not depend on a mode the user may not
/// even realise is active. So `.toggleDetected` now passes straight through in BOTH modes (the menu opens); you
/// still place a manual mask anywhere there ISN'T a detected face by tapping empty picture with Blur on.
/// Pure so `handlePhotoTap` calls straight into it and the test covers the exact routing.
enum ManualPlacementGate {
    static func resolve(_ action: PhotoTapRouter.Action, modeOn: Bool) -> PhotoTapRouter.Action {
        guard modeOn else {
            return action == .addManual ? .none : action
        }
        switch action {
        // A detected-face tap ALWAYS opens its identity menu, even with Blur ON (AH29) — never silently masked.
        case .toggleDetected:      return action
        case .selectManual, .none: return action     // edit an existing mask / off-picture no-op
        default:                   return .addManual  // place a mask on empty picture (the deselect/add cases)
        }
    }
}
