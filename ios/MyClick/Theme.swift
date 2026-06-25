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
    /// chosen as a chinagraph wax-pencil red for the keep mark; the keep mark is now a white peg on the
    /// drying line, so this red lives only on the lasers — the one sanctioned colour on the surface. It is a
    /// DELIBERATE, named domain colour, NOT the retired homefit coral (#FF6B35) and NOT the dock orange. The
    /// final brand signature colour is still pending the brand sprint and is unrelated to this red.
    static let chinagraph = Color(red: 225 / 255, green: 29 / 255, blue: 42 / 255)   // #E11D2A
}

/// RETIRED (issue #135 — "no coral anywhere"). UIKit mirror of the old provisional coral, used by the
/// marker annotation view's handle buttons; those are now white. Unreferenced — kept only to document
/// the value. DO NOT reintroduce as a UI colour.
let brandAccentUIColor = UIColor(red: 1.0, green: 107.0 / 255.0, blue: 53.0 / 255.0, alpha: 1.0)

// MARK: - Dark-glass card surface (the Light Table aesthetic, app-wide)

/// The live camera frame the card screens float their glass plates over — the SAME frame the Light Table
/// uses (`ViewfinderModel.displayImage`, the obscured display frame). There is one shared `ViewfinderModel`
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
final class LiveFrameStore: ObservableObject {
    /// The most recent obscured display frame. `nil` before the camera produces its first frame (and on the
    /// simulator, which has no camera) — `FrostedViewfinderBackdrop` then falls back to plain black + sheen.
    /// MUST be set on the main thread (it drives `@Published`), exactly like `ViewfinderModel.displayImage`,
    /// which is the only writer and already publishes from `DispatchQueue.main.async`.
    @Published var frame: CGImage?
}

private struct LiveFrameStoreKey: EnvironmentKey {
    /// No store by default — a card screen mounted in a visual rig / SwiftUI preview that didn't inject one
    /// simply renders the black + sheen fallback rather than trapping on a missing `@EnvironmentObject`.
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
    /// The app's standard DARK-GLASS CARD surface for a `List` / `Form`, so Settings, Clicks, the roster,
    /// premises and the hub read as the same frosted glass the Light Table floats over its photo film —
    /// "kind of pretty" (Carl). Parts:
    ///
    ///   1. `.scrollContentBackground(.hidden)` drops the List's own OPAQUE system-grouped fill, so the
    ///      backdrop below can actually show through instead of being painted over.
    ///   2. The REAL `FrostedViewfinderBackdrop` (the Light Table's own component) sits full-bleed behind
    ///      the whole list, fed the live/last camera frame — the blurred viewfinder feed with the frost
    ///      overlay and white top/bottom sheen, over black. The cards float over THAT, so a card screen
    ///      reads as resting on the camera the photographer just shot from, identical to the Light Table.
    ///      When there is no frame (cold launch, or the camera-less simulator) the backdrop is plain black
    ///      + the sheen — the component's own correct fallback.
    ///   3. Every row is backed by `.ultraThinMaterial` with a 1px light glass rim, so the dark frosted
    ///      backdrop shows through as a FROSTED GLASS card with a clean glass edge.
    ///   4. `.environment(\.colorScheme, .dark)` forces these screens dark regardless of the system
    ///      appearance — so (a) the system materials frost to DARK glass and (b) every `.primary` /
    ///      `.secondary` label, toggle, menu and inline affordance (the eye, the share icon, the dashed
    ///      "Your name" underline, the owed-approvals badge) flips to a LIGHT foreground automatically,
    ///      legible on the dark frosted camera. The Light Table is always dark; these cards match it.
    ///
    /// The frame source: pass an explicit `frame` (the 3 screens that hold the `ViewfinderModel` do — they
    /// hand `model.displayImage`); otherwise it is read from the injected `LiveFrameStore` in the
    /// environment, so the other 9 card screens get the same live frame without threading it through every
    /// init. Either way the backdrop is the REAL `FrostedViewfinderBackdrop`, never an invented one.
    ///
    /// Why `.ultraThinMaterial`, like the Light Table: on the dark frosted-camera ground ultra-thin reads as
    /// clean, genuinely-translucent glass (the camera feed shows through), where thicker materials creep
    /// toward opaque. An earlier attempt used `.regularMaterial` on a PALE backdrop, which read as a solid
    /// white card; a later attempt invented a charcoal-gradient-plus-coloured-glows backdrop that was NOT
    /// the Light Table — both are the failures this replaces. Monochrome throughout: no hue, no
    /// colour-coding — the translucency and the hairlines carry the card shape (house rule).
    func translucentCardList(frame: CGImage? = nil) -> some View {
        modifier(TranslucentCardListModifier(explicitFrame: frame))
    }
}

/// Backs `translucentCardList(frame:)`. A `ViewModifier` (not a plain chained extension) so it can read the
/// shared `LiveFrameStore` from the environment when no explicit frame was passed — a `View` extension
/// method can't hold an `@EnvironmentObject`. The store is OPTIONAL (`@EnvironmentObject?`-style via a
/// defaulted reader) so a screen mounted in a rig/preview with no store injected still renders (black +
/// sheen fallback) rather than trapping on a missing environment object.
private struct TranslucentCardListModifier: ViewModifier {
    /// A frame handed in directly by a screen that holds the `ViewfinderModel` (`model.displayImage`).
    /// Takes precedence over the environment store.
    let explicitFrame: CGImage?

    /// The injected shared frame store, OPTIONAL (custom environment key, default nil) so a screen mounted
    /// in a rig/preview with no store injected still renders (black + sheen fallback) rather than trapping.
    @Environment(\.liveFrameStore) private var liveFrames: LiveFrameStore?

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            // The REAL Light Table backdrop — the live/last camera frame, blurred, with the white sheen,
            // over black. Explicit frame wins; otherwise the shared store's current frame (observed live so
            // the backdrop tracks the camera). `FrostedBackdropFromStore` does the conditional observation.
            .background(FrostedBackdropFromStore(explicitFrame: explicitFrame, store: liveFrames))
            // NOTE: the frosted-glass `CardPlate` is NOT applied here — a `.listRowBackground` on the List
            // *container* is silently dropped by SwiftUI and every cell keeps its opaque system grouped-cell
            // fill, which occludes the plate (the #456 bug). Each `Section` applies the plate itself via
            // `.cardSurface()`, so it becomes the real, visible, slider-controlled cell surface.
            .environment(\.colorScheme, .dark)
            // Match the navigation bar to the dark frosted plate: a translucent dark toolbar with light
            // title + bar-button text, so the title doesn't read as a light strip floating over the dark
            // frosted camera. `.automatic` visibility keeps the bar's own blur, just re-schemed dark.
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black.opacity(0.45), for: .navigationBar)
    }
}

extension View {
    /// The PER-SECTION card surface. Apply to each `Section` (or row) inside a `translucentCardList()` List /
    /// Form so the frosted-glass `CardPlate` becomes the cell's ACTUAL background — driven by the user's
    /// "Card transparency" setting.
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
            // The whole frosted-glass plate (material + white sheen + glass rim + drop shadow), at the
            // user's card-transparency opacity (default 1.0 = the shipped appearance; 0.0 = the plate gone,
            // only the row content floating over the frosted backdrop).
            CardPlate(opacity: plateOpacity)
                .padding(.vertical, 2)
                .padding(.horizontal, 1)
        )
    }
}

/// The frosted-glass CARD PLATE — the dark `.ultraThinMaterial` pane with its white sheen, gradient glass
/// rim and soft drop shadow — that backs every `translucentCardList()` row. Its visibility is the user's
/// "Card transparency" setting: at `opacity == 1` it is the shipped solid-glass appearance, at `0` it is
/// fully transparent so only the row content floats over the frosted backdrop. The fade is driven by
/// scaling each layer's STYLE alpha (`ShapeStyle.opacity` on the material, scaled colour alphas on the
/// sheen / rim / shadow) rather than a view `.opacity()` modifier — a bare `.opacity()` on a
/// `.fill(.ultraThinMaterial)` is ignored (the system material re-samples the backdrop at full strength
/// regardless), which was one of the reasons the slider read as having no effect.
private struct CardPlate: View {
    /// 0 = fully transparent (plate gone), 1 = the shipped solid-glass appearance. Already clamped by the caller.
    let opacity: Double

    var body: some View {
        // Fade by scaling each layer's STYLE alpha by `opacity` (see the type doc). At `opacity == 0` every
        // layer is fully clear, so the plate genuinely disappears and only the row content remains.
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(.ultraThinMaterial.opacity(opacity))
            // A whisper of white over the frost lifts the pane off the dark ground so the card reads
            // as a glass surface, not a hole in the backdrop — without tipping toward opaque.
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.05 * opacity))
            )
            .overlay(
                // A gradient glass RIM — brighter at the top edge (where light catches a glass lip),
                // fading down the sides. This top highlight is what reads as "a pane of glass" rather
                // than a flat fill. White at low opacity so it's a lit edge, never a colour.
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.35 * opacity), Color.white.opacity(0.08 * opacity)],
                            startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
            )
            // Soft elevation so the frosted card floats above the frosted-camera backdrop — its alpha
            // also scales with the setting, so the shadow fades out with the plate it casts.
            .shadow(color: .black.opacity(0.35 * opacity), radius: 8, x: 0, y: 4)
    }
}

/// Renders the REAL Light Table backdrop (`FrostedViewfinderBackdrop`) for a card screen, choosing the
/// frame source. An explicit frame (handed in by a screen that holds the `ViewfinderModel`) wins; otherwise
/// it OBSERVES the shared `LiveFrameStore` so the backdrop tracks the live camera. Split into its own view
/// so the `@ObservedObject` only exists when a store is actually present — a `nil` store (rig/preview) takes
/// the no-observation branch and falls back to black + sheen, never trapping.
private struct FrostedBackdropFromStore: View {
    let explicitFrame: CGImage?
    let store: LiveFrameStore?

    var body: some View {
        if let explicitFrame {
            FrostedViewfinderBackdrop(frame: explicitFrame)
        } else if let store {
            ObservedFrostedBackdrop(store: store)
        } else {
            // No explicit frame and no store (rig / preview): the component's own black + sheen fallback.
            FrostedViewfinderBackdrop(frame: nil)
        }
    }

    /// Observes the store so a new camera frame redraws the backdrop. Only instantiated when a store exists.
    private struct ObservedFrostedBackdrop: View {
        @ObservedObject var store: LiveFrameStore
        var body: some View { FrostedViewfinderBackdrop(frame: store.frame) }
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
}
