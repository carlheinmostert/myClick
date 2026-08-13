import SwiftUI
import UIKit

extension Color {
    /// RETIRED (issue #135 — "no coral anywhere"). This was the provisional homefit coral (#FF6B35),
    /// borrowed while the real myClick signature colour waits on the brand sprint. Every consumer now
    /// uses plain white instead, so this constant is unreferenced. Kept only so the value is documented;
    /// DO NOT reintroduce it as a UI colour — coral is homefit's accent, never myClick's. The final
    /// signature colour (NOT coral) lands at the brand sprint and gets its own named token then.
    static let brandAccent = Color(red: 1.0, green: 107.0 / 255.0, blue: 53.0 / 255.0)

    /// The review-screen control accent — the orange the sorting-table edge docks (Save/Discard) are
    /// painted in (issue #38). Carl locked this value (#F48C37) in the animation prototype, distinct
    /// from the provisional `brandAccent` coral above; it is the colour the rolled-lip dock gradient is
    /// computed around. When the brand sprint lands a final accent this can fold back into `brandAccent`.
    static let dockAccent = Color(red: 0xF4 / 255.0, green: 0x8C / 255.0, blue: 0x37 / 255.0)

    /// The Light Table's LASER RED (#153). Now used as the colour of the laser-curtain trimmer beam — the
    /// dots' red bloom and their contact sparkle (`LaserCurtain`). Red here is DESCRIPTIVE of the object (a
    /// laser point), not a colour-coded verdict, so it does not break the no-colour-coding rule (#135): cut
    /// and keep are told apart by geography, motion, the word, and the haptic, never by hue. Originally
    /// chosen as a chinagraph wax-pencil red for the keep mark; the keep-mark chinagraph use is retired with the
    /// drying line; this red now lives only on the laser curtain — the one sanctioned colour on the Light Table
    /// surface. It is a
    /// DELIBERATE, named domain colour, NOT the retired homefit coral (#FF6B35) and NOT the dock orange. The
    /// final brand signature colour is still pending the brand sprint and is unrelated to this red.
    static let chinagraph = Color(red: 225 / 255, green: 29 / 255, blue: 42 / 255)   // #E11D2A
}

/// RETIRED (issue #135 — "no coral anywhere"). UIKit mirror of the old provisional coral, used by the
/// marker annotation view's handle buttons; those are now white. Unreferenced — kept only to document
/// the value. DO NOT reintroduce as a UI colour.
let brandAccentUIColor = UIColor(red: 1.0, green: 107.0 / 255.0, blue: 53.0 / 255.0, alpha: 1.0)

// MARK: - Floating tools glass (toolbar + ring navigation)

/// The two accessibility-aware appearances shared by every floating tool surface. Keeping the choice
/// independent of SwiftUI lets tests cover the Reduce Transparency contract without rendering a view.
enum FloatingToolsGlassStyle: Equatable {
    case frosted
    case opaque
}

/// Render recipes are intentionally fewer than call sites: panels share one shadow scale; compact controls
/// share another. `FloatingToolsGlassWiring` is the production mapping between the two.
enum FloatingToolsGlassRole: Equatable {
    case panel
    case compactControl
}

/// Every production call site selects one of these concrete surfaces.
enum FloatingToolsGlassSurface: String, CaseIterable, Hashable {
    case expandedToolbar
    case toolsCapsule
    case collapseChevron
    case ringBean
}

/// One production-consumed wiring table for every supported floating-glass surface.
enum FloatingToolsGlassWiring {
    static func role(for surface: FloatingToolsGlassSurface) -> FloatingToolsGlassRole {
        switch surface {
        case .expandedToolbar, .toolsCapsule:
            return .panel
        case .collapseChevron, .ringBean:
            return .compactControl
        }
    }
}

/// Resolved visual recipe. The modifier below reads Reduce Transparency itself, so callers cannot forget to
/// forward the accessibility value. Tests cover every role through this same resolver.
struct FloatingToolsGlassAppearance: Equatable {
    let style: FloatingToolsGlassStyle
    let hasOpaqueBase: Bool
    let strokeOpacity: Double
    let shadowRadius: CGFloat
    let shadowY: CGFloat

    static func resolve(surface: FloatingToolsGlassSurface, reduceTransparency: Bool) -> Self {
        let role = FloatingToolsGlassWiring.role(for: surface)
        let shadow: (radius: CGFloat, y: CGFloat)
        switch role {
        case .panel:
            shadow = (18, 8)
        case .compactControl:
            shadow = (10, 4)
        }
        return Self(
            style: reduceTransparency ? .opaque : .frosted,
            hasOpaqueBase: reduceTransparency,
            strokeOpacity: reduceTransparency ? 0.46 : 0.32,
            shadowRadius: shadow.radius,
            shadowY: shadow.y
        )
    }
}

/// Injectable production seam for shared floating-tools glass. Every call site goes through
/// `View.floatingToolsGlassChrome`, which reads this applicator from the environment. Production
/// uses the default (real modifier only). Host/integration tests install a recording applicator so
/// removing a production `.floatingToolsGlassChrome` call fails the suite — without source-text asserts.
struct FloatingToolsGlassChromeApplicator {
    /// Optional probe fired once per applied surface when the modifier body evaluates.
    var onApply: ((FloatingToolsGlassSurface) -> Void)?

    /// App default — applies real glass chrome and does not record.
    static let production = FloatingToolsGlassChromeApplicator(onApply: nil)

    /// Test helper — applies the same production modifier while recording each surface.
    static func recording(_ onApply: @escaping (FloatingToolsGlassSurface) -> Void) -> Self {
        FloatingToolsGlassChromeApplicator(onApply: onApply)
    }

    @ViewBuilder
    func apply<V: View, S: InsettableShape>(
        _ content: V,
        shape: S,
        surface: FloatingToolsGlassSurface
    ) -> some View {
        content.modifier(FloatingToolsGlassModifier(shape: shape, surface: surface, onApply: onApply))
    }
}

private struct FloatingToolsGlassChromeApplicatorKey: EnvironmentKey {
    static let defaultValue = FloatingToolsGlassChromeApplicator.production
}

extension EnvironmentValues {
    /// Override in host tests with `FloatingToolsGlassChromeApplicator.recording(...)`.
    var floatingToolsGlassChromeApplicator: FloatingToolsGlassChromeApplicator {
        get { self[FloatingToolsGlassChromeApplicatorKey.self] }
        set { self[FloatingToolsGlassChromeApplicatorKey.self] = newValue }
    }
}

/// Bridges `View.floatingToolsGlassChrome` to the environment applicator so production and tests
/// share one call path.
private struct FloatingToolsGlassChromeBridge<S: InsettableShape>: ViewModifier {
    let shape: S
    let surface: FloatingToolsGlassSurface
    @Environment(\.floatingToolsGlassChromeApplicator) private var applicator

    func body(content: Content) -> some View {
        applicator.apply(content, shape: shape, surface: surface)
    }
}

/// App-level glass modifier used by the expanded toolbar, collapsed Tools capsule, collapse chevron, and ring
/// beans. Fill is clipped first; exactly one outer shadow is then applied to the clipped result.
///
/// C24 — IT ALSO CLAIMS THE SURFACE'S TOUCHES (`claimsChromeTouches`), and that is deliberately not optional.
/// The Light Table loupe's tap observer is a WINDOW-level recogniser that never hit-tests, so a floating-tools
/// surface drawn over the picture gets its own tap AND lets the same tap reach the photo underneath unless it
/// registers a claim (see `ChromeTouchClaim`). Registering used to be a separate thing to remember, and four
/// leaks shipped in one day because of it. Folding it in here makes it structural: this modifier is how a
/// surface GETS the floating-tools material, so you cannot paint the material without owning the taps that land
/// on it. Applied outside the clip, so the claim is the surface's full laid-out box — the shape's corner
/// cut-outs are a couple of points of glass, not picture worth passing a tap through.
private struct FloatingToolsGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let surface: FloatingToolsGlassSurface
    let onApply: ((FloatingToolsGlassSurface) -> Void)?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let appearance = FloatingToolsGlassAppearance.resolve(
            surface: surface,
            reduceTransparency: reduceTransparency
        )
        // Record during body evaluation so UIHostingController layout sees the surface without
        // waiting on appear timing. Production passes nil.
        onApply?(surface)
        return content
            .background {
                shape
                    .fill(
                        appearance.style == .frosted
                            ? AnyShapeStyle(.ultraThinMaterial)
                            : AnyShapeStyle(Color(white: 0.10))
                    )
                    .overlay(
                        shape.fill(
                            LinearGradient(
                                colors: appearance.style == .frosted
                                    ? [
                                        Color.white.opacity(0.22),
                                        Color.white.opacity(0.06),
                                        Color.black.opacity(0.28),
                                    ]
                                    : [
                                        Color.white.opacity(0.11),
                                        Color.black.opacity(0.16),
                                    ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    )
                    .overlay(shape.stroke(Color.white.opacity(appearance.strokeOpacity), lineWidth: 1))
            }
            .clipShape(shape)
            .shadow(
                color: .black.opacity(0.38),
                radius: appearance.shadowRadius,
                y: appearance.shadowY
            )
            .claimsChromeTouches("floatingToolsGlass.\(surface.rawValue)")
    }
}

extension View {
    /// Shared floating-tools glass. Production call sites: expanded toolbar, Tools capsule, collapse
    /// chevron (`FloatingToolPill`), ring bean (`PeanutHandle`). Always routes through the injectable
    /// `floatingToolsGlassChromeApplicator` environment value.
    func floatingToolsGlassChrome<S: InsettableShape>(
        _ shape: S,
        surface: FloatingToolsGlassSurface
    ) -> some View {
        modifier(FloatingToolsGlassChromeBridge(shape: shape, surface: surface))
    }
}

// MARK: - Solid dark card surface (legibility-first, app-wide)

/// The solid dark surfaces every card screen uses instead of frosting the live camera feed. The earlier
/// translucent-glass wave floated see-through cards over the real (blurred) viewfinder, so form content read
/// as text over a busy, ever-changing image — "very difficult to read" (Carl, device test). The design rule
/// is the opposite: content sits in DARKER SOLID dark-grey boxes over a plain dark page. Monochrome, no hue —
/// the box edges and the page/panel value step carry the card shape, never colour (house rule).
enum CardSurfacePalette {
    /// The full-bleed PAGE ground behind every card list — a near-black, so the panels resting on it read as
    /// lifted dark-grey boxes rather than dissolving into the background.
    static let page = Color(white: 0.07)
    /// One content PANEL / box — a dark grey lifted clearly off `page`. This is the "dark grey panel behind
    /// everywhere" Carl expects behind form content: `CardPlate` fills with it, and any screen that draws its
    /// own box (rather than going through `cardSurface()`) uses the same value so the app reads consistent.
    static let panel = Color(white: 0.16)
    /// White's alpha for a hairline drawn ON a panel — the separators between a card's rows. The system's
    /// default separator tint disappears against `panel`, so `cardSurface()` pins this instead. Sits between
    /// `MultiLevelSelectBar`'s 0.07 (a whisper, on near-black) and a full `Divider()`: legible on the panel
    /// at the designed 0.65 card opacity without drawing a ladder of lines across the card.
    static let separatorAlpha: Double = 0.18
}

// MARK: - On-backdrop text legibility (app-wide, OS-vibrancy driven)

extension View {
    /// The app's ONE legibility treatment for text that renders DIRECTLY on the frosted viewfinder backdrop
    /// (`FrostedViewfinderBackdrop`) rather than inside a solid `CardPlate` — section HEADERS and the
    /// body/footer PARAGRAPHS that float between the dark-grey panels on every card screen. The backdrop is a
    /// light-blurred, slightly BRIGHTENED continuation of the live camera frame, so plain white-or-grey text
    /// laid straight onto it reads as "white-on-light-blur" — hard to read (Carl, device test).
    ///
    /// Hub redesign (Carl): `.secondary` vibrancy on the bright frosted camera backdrop reads too light — section
    /// headers and footer copy disappear. The treatment is now an explicit dark grey (`CardSurfacePalette.panel`)
    /// laid directly on the frosted backdrop — NO material chip, no vibrancy. Still monochrome (a neutral grey,
    /// never hue). Text inside solid `CardPlate` panels stays white-on-grey unchanged.
    ///
    /// Two roles share the one treatment so headers and paragraphs stay visually distinct while both leaning
    /// on the same vibrancy machinery:
    ///   - `.header` — the small UPPERCASE section label ("Your People", "Danger zone"). Header weight.
    ///   - `.body` — the footer/paragraph copy (the honest-limit lines). Caption text.
    ///
    /// Text inside the dark `CardPlate` panels (the row content) stays exactly as it is — white-on-grey is
    /// already legible there; this modifier is ONLY for the text that sits on the transparent backdrop.
    func onFrostedBackdrop(_ role: FrostedBackdropTextRole = .body) -> some View {
        modifier(FrostedBackdropTextModifier(role: role))
    }
}

/// Which kind of on-backdrop text this is — picks the text treatment, while both roles lean on the SAME
/// vibrancy legibility machinery (see `onFrostedBackdrop`).
enum FrostedBackdropTextRole {
    /// A section HEADER — the small uppercase label that floats above a card. Header weight.
    case header
    /// A footer / paragraph BODY line — the honest-limit copy between cards. Caption weight.
    case body
}

/// Backs `onFrostedBackdrop(_:)`. Renders on-backdrop copy in explicit `CardSurfacePalette.panel` grey — dark
/// enough to read on the bright frosted camera feed without OS vibrancy washing it out. The two roles differ
/// only in text weight.
private struct FrostedBackdropTextModifier: ViewModifier {
    let role: FrostedBackdropTextRole

    func body(content: Content) -> some View {
        content
            .foregroundStyle(CardSurfacePalette.panel)
            .font(role == .header ? .footnote.weight(.semibold) : .caption)
    }
}

// MARK: - Dark card surface (the Light Table aesthetic, app-wide)

/// The live camera frame the card screens float their glass plates over — the SAME frame the Light Table
/// uses (`ViewfinderModel.livePreview.displayImage`, the obscured display frame). There is one shared `ViewfinderModel`
/// for the whole app (`MyClickApp.viewfinder`), but only 3 of the 12 card screens can reach it directly;
/// the other 9 (Clicks list/detail, roster, premises, create-Click, sign in, …) are pushed/sheet-presented
/// several hops away with no model in scope. Rather than thread a `CGImage` through every navigation hop and
/// init, the model mirrors its current display frame into this tiny shared store, which is injected into the
/// navigation stack (and the hub sheet) exactly like `AppSettings` / `AuthSessionModel` already are. Then
/// `translucentCardList()` reads it from the environment, so EVERY card screen frosts the real last camera
/// frame — the same `FrostedViewfinderBackdrop` the Light Table floats over.
///
/// It holds only the already-obscured DISPLAY frame (never a raw unconsented face): the exact bytes the
/// viewfinder is showing, so nothing here weakens the capture posture.
///
/// ## Backdrop refresh cap (application-wide standard)
///
/// Card screens (`translucentCardList()` → `FrostedBackdropFromStore`) read `frame` here. The live camera
/// preview uses `ViewfinderModel.livePreview.displayImage` at full rate; this store is throttled to **1 Hz** so every
/// frosted card backdrop (Settings, Clicks hub, roster, sign-in gate, …) does not repaint a full-screen
/// blur on every camera frame — that was causing heat and scroll jank on device. Writers call `publish(_:)`
/// at camera rate; consumers observe at most one `@Published` tick per second (first frame immediate, then
/// trailing flush of the latest frame). Screens that pass an explicit `translucentCardList(frame:)` bypass
/// this store and are not capped (none in production today).
@MainActor
final class LiveFrameStore: ObservableObject {
    /// Callable from `ViewfinderModel` (nonisolated); all mutations happen via `publish(_:)` on the main queue.
    nonisolated init() {}

    /// Maximum rate at which card frosted backdrops refresh — one frame per second, app-wide.
    static let backdropRefreshInterval: TimeInterval = 1.0

    /// The throttled obscured display frame card backdrops read. `nil` before the first publish (simulator,
    /// cold launch) — `FrostedViewfinderBackdrop` falls back to its light `noFrameSurface` grey, so the
    /// `onFrostedBackdrop` copy below stays legible until the camera has something to show.
    @Published private(set) var frame: CGImage?

    /// The latest frame the camera handed in — may be ahead of `frame` until the next allowed publish.
    private var latestFrame: CGImage?
    private var lastPublishedAt: TimeInterval?
    private var pendingPublishTask: Task<Void, Never>?

    /// Ingest a new obscured display frame from the camera pipeline. Call at full camera rate; `@Published`
    /// updates to `frame` are capped at `backdropRefreshInterval`. Main-thread only.
    func publish(_ image: CGImage?) {
        latestFrame = image

        if image == nil {
            pendingPublishTask?.cancel()
            pendingPublishTask = nil
            lastPublishedAt = nil
            if frame != nil { frame = nil }
            return
        }

        let now = ProcessInfo.processInfo.systemUptime

        // First frame lands immediately so a newly opened card screen is not blank behind the panels.
        if frame == nil {
            frame = image
            lastPublishedAt = now
            return
        }

        if let last = lastPublishedAt, now - last >= Self.backdropRefreshInterval {
            frame = image
            lastPublishedAt = now
            pendingPublishTask?.cancel()
            pendingPublishTask = nil
            return
        }

        guard pendingPublishTask == nil else { return }

        let elapsed = lastPublishedAt.map { now - $0 } ?? 0
        let delay = max(0, Self.backdropRefreshInterval - elapsed)
        pendingPublishTask = Task { @MainActor in
            let nanos = UInt64(delay * 1_000_000_000)
            if nanos > 0 {
                try? await Task.sleep(nanoseconds: nanos)
            }
            guard !Task.isCancelled else { return }
            if let latest = latestFrame {
                frame = latest
                lastPublishedAt = ProcessInfo.processInfo.systemUptime
            }
            pendingPublishTask = nil
        }
    }
}

private struct LiveFrameStoreKey: EnvironmentKey {
    /// No store by default — a card screen mounted in a visual rig / SwiftUI preview that didn't inject one
    /// simply renders the no-frame frosted-grey fallback rather than trapping on a missing `@EnvironmentObject`.
    static let defaultValue: LiveFrameStore? = nil
}

extension EnvironmentValues {
    /// The shared live-frame store the card backdrops read. Carried as an OPTIONAL environment value (not a
    /// trapping `@EnvironmentObject`) so screens shown outside the main navigation stack stay crash-safe.
    var liveFrameStore: LiveFrameStore? {
        get { self[LiveFrameStoreKey.self] }
        set { self[LiveFrameStoreKey.self] = newValue }
    }
}

extension View {
    /// Inject the shared live-frame store so every `translucentCardList()` below this point frosts the real
    /// camera feed. Applied once at the navigation-stack root (and on the hub sheet), mirroring how
    /// `AppSettings` / `AuthSessionModel` are injected.
    func liveFrameStore(_ store: LiveFrameStore) -> some View {
        environment(\.liveFrameStore, store)
    }
}

private struct CardSurfaceOpacityKey: EnvironmentKey {
    /// Full opacity by default — the shipped card appearance — so a card screen mounted in a visual rig /
    /// SwiftUI preview that did NOT inject the user's setting renders unchanged rather than transparent.
    static let defaultValue: Double = AppSettings.cardOpacityDefault
}

extension EnvironmentValues {
    /// The opacity the dark-glass card surface (`translucentCardList`) should render at — the user's
    /// "Card transparency" setting, expressed as an opacity (1.0 = unchanged, lower = more see-through).
    /// Carried as a plain environment `Double` (not a trapping `@EnvironmentObject`) so screens shown
    /// outside an `AppSettings`-injecting host stay crash-safe and simply use the full-opacity default.
    var cardSurfaceOpacity: Double {
        get { self[CardSurfaceOpacityKey.self] }
        set { self[CardSurfaceOpacityKey.self] = newValue }
    }
}

extension View {
    /// Drive the dark-glass card surface opacity from the user's setting. Applied once at the
    /// navigation-stack root (and on the hub sheet) from `AppSettings.cardOpacity`, exactly like
    /// `liveFrameStore` is injected. Because the root observes `AppSettings`, dragging the Settings
    /// slider re-pushes this value and every `translucentCardList()` below re-renders live.
    func cardSurfaceOpacity(_ opacity: Double) -> some View {
        environment(\.cardSurfaceOpacity, opacity)
    }
}

extension View {
    /// The app's standard card surface for a `List` / `Form`, so Settings, Clicks, the roster, premises and
    /// the hub all read the same: legible content in solid dark-grey panels over the TRANSPARENT frosted
    /// camera backdrop. Parts:
    ///
    ///   1. `.scrollContentBackground(.hidden)` drops the List's own OPAQUE system-grouped fill, so the
    ///      backdrop below can actually show instead of being painted over.
    ///   2. The frosted live/last camera feed (`FrostedBackdropFromStore` → `FrostedViewfinderBackdrop`)
    ///      sits full-bleed behind the whole list — the see-through Light Table aesthetic, kept on purpose.
    ///      It reads `LiveFrameStore.frame`, capped at **1 Hz** app-wide (`LiveFrameStore.backdropRefreshInterval`)
    ///      so card screens do not full-screen-blur at camera frame rate. When there is no frame (cold launch,
    ///      simulator) it is the component's own light `noFrameSurface` grey — the section headers and footer
    ///      paragraphs below are dark grey, so a black fallback would render them unreadable — cross-fading
    ///      to the camera picture once the first frame lands.
    ///   3. Every section is backed by `CardPlate` — a dark-grey panel — via `cardSurface()` on the
    ///      `Section`, which SwiftUI propagates to each of that section's ROWS as their `.listRowBackground`.
    ///      The row plates are flat and EDGE-TO-EDGE, so they butt into one continuous slab and a section
    ///      with N rows reads as ONE card with N rows inside it, not as N stacked cards. The rounded outer
    ///      corners and the hairline separators between rows are both drawn by the system's inset-grouped
    ///      section container — `cardSurface()` only TINTS the hairlines, since the system's default tint is
    ///      invisible against the panel grey. The panel is the legibility fix: content
    ///      reads white-on-grey on a solid box, while the transparent backdrop still shows in the gaps
    ///      BETWEEN sections. (Carl's correction: add a readable panel behind the content, do NOT flatten
    ///      the transparency everywhere.)
    ///   4. `.environment(\.colorScheme, .dark)` forces these screens dark regardless of the system
    ///      appearance — so every `.primary` / `.secondary` label, toggle, menu and inline affordance (the
    ///      eye, the share icon, the dashed "Your name" underline, the owed-approvals badge) flips to a LIGHT
    ///      foreground automatically: white-on-grey, legible on the dark panels.
    ///
    /// `frame` is retained for source compatibility with the 3 screens that hold the `ViewfinderModel` and
    /// passed `model.livePreview.displayImage`; the solid page no longer needs a camera frame, so it is currently unused.
    ///
    /// Monochrome throughout: no hue, no colour-coding — the page/panel value step and the rim hairline carry
    /// the card shape (house rule). An earlier translucent-glass wave (frosted `.ultraThinMaterial` cards over
    /// the live camera) is the failure this replaces; the solid panels are the "dark grey panel behind
    /// everywhere" the design rules want back.
    func translucentCardList(frame: CGImage? = nil) -> some View {
        modifier(TranslucentCardListModifier(explicitFrame: frame))
    }
}

/// Backs `translucentCardList(frame:)`. A `ViewModifier` (not a plain chained extension) so it can read the
/// shared `LiveFrameStore` from the environment when no explicit frame was passed — a `View` extension
/// method can't hold an `@EnvironmentObject`. The store is OPTIONAL (`@EnvironmentObject?`-style via a
/// defaulted reader) so a screen mounted in a rig/preview with no store injected still renders (the
/// no-frame frosted-grey fallback) rather than trapping on a missing environment object.
private struct TranslucentCardListModifier: ViewModifier {
    /// A frame handed in directly by a screen that holds the `ViewfinderModel` (`model.livePreview.displayImage`).
    /// Takes precedence over the environment store.
    let explicitFrame: CGImage?

    /// The injected shared frame store, OPTIONAL (custom environment key, default nil) so a screen mounted
    /// in a rig/preview with no store injected still renders (the no-frame frosted grey) rather than trapping.
    @Environment(\.liveFrameStore) private var liveFrames: LiveFrameStore?

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            // The TRANSPARENT page background stays — the frosted live/last camera feed behind every card
            // screen, the Light Table aesthetic. (Carl: adding a readable panel behind content is NOT an
            // instruction to remove the transparency elsewhere — keep the see-through backdrop; the legibility
            // fix lives on the content PANEL below, not here.) `scrollContentBackground(.hidden)` drops the
            // List's own opaque system fill so the backdrop shows; `FrostedBackdropFromStore` picks the frame.
            .background(FrostedBackdropFromStore(explicitFrame: explicitFrame, store: liveFrames))
            // NOTE: the `CardPlate` is NOT applied here — a `.listRowBackground` on the List *container* is
            // silently dropped by SwiftUI and every cell keeps its opaque system grouped-cell fill, which
            // occludes the plate (the #456 bug). Each `Section` applies the plate itself via `.cardSurface()`,
            // so the solid readable panel becomes the real, visible, slider-controlled cell surface.
            .environment(\.colorScheme, .dark)
            // Frosted-backdrop nav chrome: panel-grey title + bar buttons (not white-on-bright-blur).
            // `.light` toolbar color scheme yields dark foreground; `.tint` pins bar controls to the same
            // `CardSurfacePalette.panel` grey as `onFrostedBackdrop` section headers.
            .toolbarColorScheme(.light, for: .navigationBar)
            .toolbarBackground(.black.opacity(0.45), for: .navigationBar)
            .tint(CardSurfacePalette.panel)
    }
}

extension View {
    /// The card surface for a `Section` inside a `translucentCardList()` List / Form, so the `CardPlate`
    /// becomes the cell's ACTUAL background. Applied to the `Section`; SwiftUI propagates a
    /// `.listRowBackground` to every ROW in that section, so the plate lands on each cell. (It is only ever
    /// applied to Sections — there is no row-level call site anywhere in the app.)
    ///
    /// **A `Section` renders as ONE card, not one per row.** The plate is deliberately flat and
    /// EDGE-TO-EDGE — no corner rounding, no inset, no per-row rim or shadow — so the rows' plates butt into
    /// a single continuous slab. The rounded outer corners and the hairline separators BETWEEN the rows are
    /// then drawn by the system's inset-grouped section container, correctly for any row count and without
    /// any row needing to know whether it is first or last (which matters: 22 of these sections are dynamic
    /// `ForEach` lists whose row count is only known at runtime). Rounding and insetting each row plate
    /// individually — what this used to do — is what made a 5-row section render as 5 stacked pills.
    ///
    /// The one thing this DOES draw is the separator TINT: the system's default hairline colour is invisible
    /// against the panel grey, which would leave the card one undifferentiated block rather than "one thing
    /// with sub sections".
    ///
    /// A caption that must read as belonging to the control above it rather than as a peer sub-row goes in
    /// the SAME List row as that control (a `VStack`) — the `FeelSlider` / `GatedOptInCard` house pattern.
    /// Do not reach for `.listRowSeparator(.hidden, edges: .top)` on the caption: SwiftUI draws a separator
    /// as the BOTTOM edge of the row above, so hiding a row's top edge is a silent no-op here (measured in
    /// `PlatingRig`, variant A). Hiding the control's `.bottom` works, but a caption that renders
    /// conditionally then has to drive that modifier from the same condition, in two places; one row is the
    /// simpler truth.
    ///
    /// Why it lives on the Section and not in `translucentCardList()` itself: `.listRowBackground` only
    /// reaches cells when applied to a Section or row INSIDE the List. Applied to the List *container* (as a
    /// trailing modifier on the whole `List`/`Form`) SwiftUI silently drops it and every cell keeps its
    /// opaque system grouped-cell fill (`secondarySystemGroupedBackground`), which — under the forced dark
    /// colorScheme — renders as the dark plate the user sees. That opaque system fill sat ON TOP of the
    /// container-level `.listRowBackground`, so the `CardPlate` it carried (the thing the transparency slider
    /// fades) was completely occluded and dragging the slider changed nothing (#456). Moving the plate onto
    /// each Section makes it the genuine cell surface, so the slider now visibly fades it.
    func cardSurface() -> some View {
        modifier(CardRowSurfaceModifier())
    }
}

/// Backs `cardSurface()`. Reads the user's card-opacity setting from the environment (defaulting to full
/// opacity for a rig/preview with no setting injected) and applies the clamped `CardPlate` as the Section's
/// `.listRowBackground` — the cell's real, visible surface.
private struct CardRowSurfaceModifier: ViewModifier {
    @Environment(\.cardSurfaceOpacity) private var cardOpacity: Double

    /// Clamped to the valid range so an out-of-range environment value can never escape `0...1`.
    private var plateOpacity: Double {
        min(max(cardOpacity, AppSettings.cardOpacityRange.lowerBound), AppSettings.cardOpacityRange.upperBound)
    }

    func body(content: Content) -> some View {
        content.listRowBackground(
            // The dark-grey panel at the designed card opacity (`AppSettings.cardOpacityDefault`, 0.65 — the
            // plate is TRANSLUCENT on purpose, so the frosted backdrop reads through it; 0.0 would be the
            // panel gone entirely, only the row content floating over the page).
            //
            // NO padding. The plate fills the cell edge-to-edge so consecutive rows in a section join into
            // one continuous slab. The 2pt vertical / 1pt horizontal inset that used to sit here is exactly
            // what cut each row into its own free-floating pill. Re-adding padding would not just re-notch
            // the card: at 0.65 opacity the gap lets the bright frosted backdrop through, striping a light
            // band across every row join.
            CardPlate(opacity: plateOpacity)
        )
        // RESTORE THE ACCENT INSIDE THE CARD. `translucentCardList()` pins `.tint(CardSurfacePalette.panel)`
        // to colour the NAV BAR's chrome — that is all it was ever for, and its own comment says so
        // ("pins bar controls"). But `.tint` is an environment value, so it does not stop at the bar: it
        // reaches every control in the list BODY too, and `Color.accentColor` resolves against it. The
        // result was device-proven on an iPhone 12 mini: a Toggle that is ON renders in the same grey as
        // the card it sits on, near-indistinguishable from OFF, and a primary action button fills
        // `#292929` instead of `#2F6BFF` — permanently, not as a settle flash (zero accent pixels after
        // ten seconds). Which of the two a given row got depended only on whether it was realised at
        // first paint or later on scroll, so one screen showed both.
        //
        // Re-asserting the accent HERE is the scoped fix: the bar keeps its panel-grey chrome, and
        // everything on the card plate goes back to reading the brand accent. One place, rather than a
        // `.tint` at every call site that would have to be remembered forever.
        .tint(Color("AccentColor"))
        // The hairlines that separate the rows INSIDE the card. The system already draws these (nothing in
        // the app ever calls `.listRowSeparator`), but at their default tint they are INVISIBLE on the
        // panel grey — the card then reads as one undifferentiated block instead of "one thing with sub
        // sections" (Carl). Tinting them to the house white-hairline value is what makes the rows read as
        // rows. Same idiom as `GatedOptInCard`'s `Divider().opacity(0.4)`; a lit hairline, never a colour.
        .listRowSeparatorTint(Color.white.opacity(CardSurfacePalette.separatorAlpha))
    }
}

/// The dark CARD PLATE — a `CardSurfacePalette.panel` dark-grey pane — that backs every
/// `translucentCardList()` row. This is the "dark grey panel behind everywhere" (Carl) that the earlier
/// frosted-glass plate had dissolved into the live camera feed. Its visibility is the designed card opacity:
/// at `opacity == 1` it is a solid dark-grey box, at `0` it is fully transparent so only the row content
/// floats over the dark page. The fade scales the fill's colour alpha by `opacity` (a bare view `.opacity()`
/// is avoided so the behaviour stays predictable).
///
/// A FLAT, SQUARE, edge-to-edge rectangle on purpose. One plate is not one card — a card is a whole
/// `Section`, and a section's card is the union of its rows' plates butted together. So the plate draws no
/// corner rounding, no rim and no shadow of its own:
///
///   * **Rounding** would notch every row join, which is what made a multi-row section read as N pills.
///     The system's inset-grouped section container rounds the section's real outer corners instead —
///     including all four for a single-row section, so those render exactly as they always did.
///   * **A rim** drawn per row would either stripe a doubled hairline across every join or, clipped by the
///     container's corner radius, leave the four corner arcs unpainted. The `page`/`panel` value step
///     carries the card shape on its own (house rule: monochrome, no hue).
///   * **A shadow** cast by each row would fall on its neighbours and band the card.
///
/// The hairlines that separate rows INSIDE the card are the system's own row separators — already on by
/// default app-wide (`.listRowSeparator` is never called), which is why nothing here draws them.
private struct CardPlate: View {
    /// 0 = fully transparent (panel gone), 1 = the solid dark-grey box. Already clamped by the caller.
    let opacity: Double

    var body: some View {
        // At `opacity == 0` the fill is fully clear, so the panel genuinely disappears and only the row
        // content remains over the dark page.
        Rectangle()
            // The dark-grey box — translucent at the designed 0.65, so the frosted backdrop still reads
            // through. This is what makes content read as white-on-grey and legible, instead of floating
            // over whatever is behind the list.
            .fill(CardSurfacePalette.panel.opacity(opacity))
    }
}

/// Renders the REAL Light Table backdrop (`FrostedViewfinderBackdrop`) for a card screen, choosing the
/// frame source. An explicit frame (handed in by a screen that holds the `ViewfinderModel`) wins; otherwise
/// it OBSERVES the shared `LiveFrameStore` so the backdrop tracks the live camera. Split into its own view
/// so the `@ObservedObject` only exists when a store is actually present — a `nil` store (rig/preview) takes
/// the no-observation branch and falls back to the no-frame frosted grey, never trapping.
private struct FrostedBackdropFromStore: View {
    let explicitFrame: CGImage?
    let store: LiveFrameStore?

    var body: some View {
        if let explicitFrame {
            FrostedViewfinderBackdrop(frame: explicitFrame)
        } else if let store {
            ObservedFrostedBackdrop(store: store)
        } else {
            // No explicit frame and no store (rig / preview): the component's own no-frame grey fallback.
            FrostedViewfinderBackdrop(frame: nil)
        }
    }

    /// Observes the store so a new camera frame redraws the backdrop. Only instantiated when a store exists.
    private struct ObservedFrostedBackdrop: View {
        @ObservedObject var store: LiveFrameStore
        var body: some View { FrostedViewfinderBackdrop(frame: store.frame) }
    }
}

/// A PRIMARY action button with an explicit, STATIC accent fill — stable under parent re-renders.
///
/// HISTORY (the claim this comment used to make is no longer true). Card screens once repainted the live
/// camera frame as their frosted backdrop on EVERY camera frame, re-rendering the whole List — buttons
/// included — at frame rate. The system `.borderedProminent` material re-animates its fill on each such
/// repaint, which read as a continuous blue FLICKER: invisible while the button was white-on-white,
/// obvious once the fill became the blue action accent. That is what this style was written for.
///
/// BOTH halves of that mechanism have since been fixed, so do NOT cite it as a live per-frame cost:
///   * `LiveFrameStore` throttles backdrop refreshes to 1 Hz (`backdropRefreshInterval`), so the frame is
///     not per-camera-frame any more; and
///   * the `@ObservedObject` lives in the leaf `FrostedBackdropFromStore.ObservedFrostedBackdrop`, so a
///     store tick redraws that backdrop leaf, not the enclosing List and its buttons.
///
/// The style is still the right default: a plain shape fill has nothing to re-animate, so it stays
/// rock-steady under whatever re-renders do still occur, at any rate. Blue = actions (house rule); white
/// label + spinner. It DIMS (never flickers) when disabled, and dips slightly on press. Use this for the
/// prominent action on any card screen instead of `.borderedProminent` + `.tint`.
///
/// ## Why this is also the LEGIBILITY fix on card screens
///
/// `translucentCardList()` pins the whole List's `.tint` to `CardSurfacePalette.panel` (white 0.16 ~ #292929)
/// so the NAV BAR chrome reads panel-grey. `.tint` is an environment value, so it reaches every descendant:
/// any button in the list BODY whose style FOLLOWS the tint (`.automatic`, `.borderless`) renders its label
/// in that near-black on the near-black card plate — measured 1.07:1 to 2.23:1 depending on what the camera
/// is pointed at, i.e. effectively invisible. This style never consults the tint: it paints an opaque
/// `Color.accentColor` fill with a hard-coded white label, so contrast is constant on ANY backdrop.
/// That constant is **4.50:1** against the brand accent `#2F6BFF` — computed, not estimated. (It used to
/// say 4.02:1, which was white on the SYSTEM blue `#007AFF` and predates the accent being pinned to the
/// brand colour.) Two honest caveats on that number: it is 4.4988:1 before rounding, i.e. a hair UNDER the
/// 4.5:1 AA floor for body-size text, and comfortably over the 3:1 floor that applies to large text and UI
/// components — which a 17pt semibold button label arguably is. Founder-accepted at that value.
/// That is why it — not a tint override at the call site — is the house answer for an action on a card screen.
///
/// ## Width
///
/// `expandsToFullWidth` (default `true`) stretches the pill across its container: correct when the button is
/// the SCREEN's main action. Pass `false` for an action that sits INLINE in a row beside other content, where
/// a full-width capsule would shout — the pill then hugs its label with symmetric horizontal padding.
struct StableProminentButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 12
    /// `true` (default) = the pill fills its container, for a screen's main action. `false` = it hugs its
    /// label, for an inline row action. Defaulted so every existing call site keeps its current full width.
    var expandsToFullWidth: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        Content(configuration: configuration, cornerRadius: cornerRadius, expandsToFullWidth: expandsToFullWidth)
    }

    // Internal (not private): the opaque return type of `makeBody` must be as accessible as the conforming
    // style, which `ButtonStyle` requires. Named `Content` (not `Body`) so it never shadows the protocol's
    // own `Body` associatedtype.
    struct Content: View {
        let configuration: ButtonStyleConfiguration
        let cornerRadius: CGFloat
        /// See `StableProminentButtonStyle.expandsToFullWidth`.
        let expandsToFullWidth: Bool
        /// `.disabled(...)` on the button sets this; we DIM the static fill rather than swapping to the
        /// system material (the dim is a constant opacity, so it can't flicker under the per-frame repaint).
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.body.weight(.semibold))
                // White label + white inline ProgressView spinner (`.tint`) on the blue fill, both schemes.
                // This is a HARD-CODED white, deliberately: it is what makes the style immune to the ambient
                // `.tint(CardSurfacePalette.panel)` that `translucentCardList()` puts in the environment.
                .foregroundStyle(.white)
                .tint(.white)
                // Full width for a screen's main action; hug the label for an inline row action. The hugging
                // case needs its own horizontal padding — the stretched case gets its breathing room from the
                // container, but a content-width pill would otherwise sit flush against the fill's edge.
                .frame(maxWidth: expandsToFullWidth ? .infinity : nil)
                .padding(.horizontal, expandsToFullWidth ? 0 : 16)
                .padding(.vertical, 14)        // ~ the height of `.controlSize(.large)`
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        // `Color("AccentColor")` reads the ASSET, not the environment. `Color.accentColor`
                        // resolves against the ambient `.tint`, which is exactly what this style claims to
                        // be immune to and was not: inside `translucentCardList()` (tint pinned to the
                        // panel grey) it filled `#292929` on a `#292929` card. Belt to the brace added in
                        // `cardSurface()` — this one holds even where no card surface is involved.
                        .fill(Color("AccentColor"))
                )
                .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                // Scope any animation to the press only — never to the ambient per-frame re-render.
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

/// Shared tactile feedback for the camera action buttons (issue #100). A single helper so the shutter,
/// flip, and enrolment capture/rotate buttons all feel the same on tap across both screens, with no
/// settings toggle (always on). These are `UIImpactFeedbackGenerator` "tap" cues — deliberately distinct
/// from the `UINotificationFeedbackGenerator` success/warning buzzes the enrolment model fires on a
/// capture OUTCOME (kept / review-me). Generators are cheap, so we create one per call and let it go;
/// the tap is a discrete, infrequent event where a long-lived prepared generator buys nothing.
enum Haptics {
    /// The standard button-tap cue — a light/medium impact for secondary controls (camera flip,
    /// enrolment rotate-view).
    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// A slightly firmer impact reserved for the shutter / capture button — the "you took the shot"
    /// press should feel weightier than a plain control tap.
    static func shutter() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Light Table KEEP landing (#153, item 6): a SOFT thunk as the dragged negative clips onto the drying
    /// line. A `.soft` impact reads as the print settling on the clothesline — gentler than the shutter.
    static func keepLanded() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    /// A restrained selection tick for one-up Stream carousel snaps. Uses UIKit's selection generator rather
    /// than an impact so vertical browse feels like a detent, not an action verdict.
    static func selectionTick() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// Two-section destination chip — ARMING a live stream (the LIVE section tap). Firmer than a lens flip:
    /// arming commits a publish destination, so it lands with weight (chip-polish package). Feel is
    /// device-only truth.
    static func armLive() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Two-section destination chip — flipping the LENS (the name-section tap). Deliberately LIGHTER than
    /// `armLive()`: a lens is an inspection, not a commitment, and the pairing (light look / firm arm) is
    /// part of the chip's language (chip-polish package).
    static func lensFlip() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Light Table CUT tear (#153, item 6): a SHARPER snap as the lifted negative tears apart in the air. A
    /// `.rigid` impact reads as the crisp rip of film — deliberately more incisive than the keep thunk, so
    /// the two verdicts feel distinct in the hand (the WORD/haptic carry the meaning, never colour).
    static func cutTear() {
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }

    /// The floating bar's NAVIGATION cue — fired the moment a navigation handle is pressed (drilling in to the
    /// Light Table, drilling back out a rung, or leaving the table for the camera). A `.rigid` impact is quick
    /// and sharp — the crisp family — so a navigation press lands decisively in the hand, with no soft give. It
    /// shares the `.rigid` crispness with `cutTear`, but is its own named cue for the nav context: a back/leave/
    /// open press is a different gesture from a film tear, and naming it apart keeps each call site honest.
    static func navTap() {
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }

    /// The Feed↔Focus GATE cue (the guarded detent). Fired both when a confined pinch STOPS dead at the
    /// boundary (the clamp) and when a fresh pinch CROSSES it. Deliberately FIRMER and heavier than the light
    /// per-rung `tap()` detent tick on the bucket ladder, so a "you hit / crossed the wall" lands distinctly in
    /// the hand and is never mistaken for a routine rung click. A `.heavy` impact at full intensity reads as a
    /// solid wall, not a tick. Named so the style is tweakable in one place (the actual stop-feel + weight are
    /// device-only — verify on glass).
    static func boundaryGate() {
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred(intensity: 1.0)
    }

    /// The ring bean/handle SURFACE-CHANGE cue — fired the moment a bean handle tap actually crosses,
    /// wraps, or opens the Light Table (a real surface change), never on the double-tap reset or the
    /// reposition drag. Deliberately SOFTER than `navTap()`'s `.rigid` press: a `.light` impact reads as
    /// a gentle "you moved" nudge, distinct from the crisp nav press, so the bean handle has its own feel
    /// in the hand (device-only truth — verify on glass).
    static func beanTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// The Clicks Hub's manual-refresh-failed cue (K4 follow-up — a louder failure signal). Uses the
    /// `UINotificationFeedbackGenerator` "outcome" idiom (the same generator family as the enrolment
    /// success/warning buzzes referenced above) rather than a plain impact, since this reports an
    /// OUTCOME (the refresh you just asked for didn't happen), not a routine control tap. Fired ONLY from
    /// an explicit user-initiated manual refresh that fails — never from passive/background sync — so it
    /// never nags.
    static func refreshFailed() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}
