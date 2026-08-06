import SwiftUI
import UIKit          // window snapshotting for the ring's wall veils (UIGraphicsImageRenderer / drawHierarchy)
import CoreGraphics
import Combine
import os
import NotificationCryptoKit

// MARK: - RingNavShell — a THREE-surface RING: Stream — Camera — Light Table (the default camera shell)
//
// A throwaway prototype extending the proven two-surface `CameraStreamShell` peer pattern to THREE surfaces
// arranged as a RING that WRAPS at the ends:
//
//        ┌──────────┐      ┌──────────┐      ┌────────────┐
//        │  Stream  │ <--> │  Camera  │ <--> │ Light Table│
//        └──────────┘      └──────────┘      └────────────┘
//             ^                                     ^
//             └──────────────  wrap  ───────────────┘
//
// Camera is the HOME/landing surface (centre).
//
// LAYOUT — CAMERA IS THE UNTOUCHED FULL-SCREEN ROOT; STREAM + LIGHT TABLE SLIDE OVER IT (the camera-letterbox
// fix, this time PERMANENT). FIVE prior attempts boxed the camera by putting ViewfinderView inside a
// width-constrained / offset / GeometryReader-sized container and ALL letterboxed/split on device — ViewfinderView
// is designed to OWN the whole screen (it self-measures its own glass via `deviceScreenSize`, owns its own
// `Color.black.ignoresSafeArea()`, and lays its preview out `.frame(maxWidth:.infinity,maxHeight:.infinity).ignoresSafeArea()`),
// and it splits the moment it is a constrained child. So this shell NEVER constrains it:
//
//   ZStack {
//     BOTTOM = the CAMERA — `ViewfinderView(model:queue:settings:)` mounted EXACTLY as `mainScene` does:
//              NO `.frame(width:)`, NO GeometryReader-sized box, NO `.offset`. It is the ZStack root and fills the
//              screen, full-bleeding in BOTH orientations, BYTE-IDENTICAL to the production direct mount.
//     TOP    = an OVERLAY container hosting the Stream + Light Table as full-screen surfaces, positioned by a
//              horizontal `.offset(x:)` and `.clipped()` to the screen so a parked surface can NEVER peek:
//                - surface == .camera     : Stream parked off the LEFT (x = -screenW), Light Table off the RIGHT
//                                           (x = +screenW) — both fully off-screen; ONLY the camera shows.
//                - surface == .stream     : Stream at x = 0 (covering the camera); the right handle TAP slides
//                                           it back off the LEFT to reveal the camera.
//                - surface == .lightTable : Light Table at x = 0; the left handle TAP slides it off the RIGHT
//                                           to the camera.
//                - WRAP (Stream <-> Light Table): a direct animated slide (one off as the other in).
//   }
//
// `screenW` (the off-screen offset magnitude) prefers the injected `glassWidth`, else the overlay reader's width;
// it ONLY positions the overlays — the CAMERA does not depend on it and full-bleeds regardless. The overlay
// container is `.clipped()` to the screen, so any imperfect `screenW` can only fail to push a surface fully
// off-screen and the clip then hides the sliver — the camera is robust to ANY measurement error.
//
// EVERY transition on the SHIPPED SLIDE path is a HANDLE TAP. D4 removed the edge cross-drag strips that F14
// had added: no surface carries a `crossDragStrip` any more, so `dragTranslation` below is written by nothing
// and stays 0 for the life of the shell (the animated `cross`/`wrap` slides do all the moving). The reads of
// it that survive are therefore dead branches — see `dragTranslation`. On the dev-gated ROTATION path a bean
// ALSO turns the channel when it is flicked sideways; the edge strips that briefly owned that drag are gone
// and the turn now lives on the bean itself (see `beanChannelTurnChanged`), so no band of bare glass
// recognises anything. The shell is `.ignoresSafeArea()` so the overlay reader's `proxy.size` is the true
// glass, exactly the orientation fix CameraStreamShell carries.
//
// EACH surface carries a `PeanutHandle` on BOTH its ring-edges, each wearing its DESTINATION's icon + a
// notification count:
//   - Camera:      left -> Stream (unseen inbound count), right -> Light Table (frames awaiting review).
//   - Stream:      right -> Camera (count 0),  left -> Light Table (WRAP).
//   - Light Table: left -> Camera,             right -> Stream (WRAP).
//
// The Light Table room shows the SAME REAL `LightTableSession` the camera's ViewfinderView owns
// (`model.lightTable`) — so the founder's ACTUAL captures appear there (and a clean REAL empty table when there
// are none). No seeded mock content.
//
// GESTURE RULES (critical):
//   - ALL three surfaces (Camera, Stream, Light Table) carry the peanut handle on BOTH edges, and NOTHING
//     ELSE. No strip, band or margin of the bare glass recognises anything — every transition is driven from
//     a bean, whether by tap (`cross`/`wrap`) or by a sideways flick of the bean itself.
//   - A ring handle recognises exactly ONE `DragGesture`, which latches to an AXIS on the first tick that
//     clears that axis's dead zone. VERTICAL (8pt) is the handle's own reposition and never changes surface.
//     HORIZONTAL (40pt, rotation path only) TURNS THE CHANNEL, and only toward that bean's OWN destination —
//     the same room its tap opens. A stationary touch clears neither dead zone, so the tap and the
//     double-tap reset resolve exactly as they always did.
//   - Because nothing but the beans owns a gesture, the Light Table's filmstrip keeps the full width for
//     paging: a horizontal swipe anywhere on the centred plate pages the reel, with no edge boundary to
//     arbitrate against.
//
// PRODUCTION DEFAULT: mounted unconditionally from `MyClickApp.mainScene` via
// `ProductionStreamClient.liveStreamClient()`. The Settings > Developer "Ring nav" row and `-RingNav` launch arg
// are legacy/dev affordances; the shell compiles into Release by design (#630).

// MARK: - StreamHolder — the LONG-LIVED Stream composition (Task A — model hoist)
//
// Root cause (diagnosed): the ring mounts the Stream subtree only while `surface == .stream` (or dragging
// toward it). Leaving the Stream TEARS THE SUBTREE OUT, which used to recreate a fresh `StreamingUIRoot`
// (its `@StateObject ReadStateStore` + the `SupabaseStreamRelayApiClient` built in its `init`) AND a fresh
// `StreamView` (`@StateObject StreamViewModel`) — resetting `side`/`zoom`/`hiddenClicks` AND wiping the
// in-memory decrypt cache (`decryptedImages`/`displayDecrypting`), so returning re-fetched + re-decrypted
// every photo.
//
// The heavy VIEW must keep unmounting (a co-mounted Stream view collapses the live camera — see the body
// comments ~lines 120-160). So this holder keeps the MODEL + caches alive for the app session, while
// `StreamView` still mounts/unmounts with the surface. It builds the client / read-state / model via the
// PRODUCTION `ProductionStreamClient.liveStreamClient()` factory (#630) — a non-DEBUG home for the live
// `SupabaseStreamRelayApiClient` WITH `crypto: Backend.crypto`, NO `StreamingLiveRealPocket` seeding, empty
// seed worlds (the account-driven `subscribedClicks()` replaces `clickWorld`), and the real held-group-key
// resolver. This is the SAME client `StreamingUIRoot`'s `forceLive:true` non-seeded `else` branch builds;
// lifting it out of the `#if DEBUG` `StreamingUIRig` is what lets this shell compile into a Release archive.
// The `ReadStateStore` + `StreamViewModel` are constructed once. Net effect: leaving and returning to the
// Stream reuses the same model, so filters AND decrypted photos persist.
@MainActor
final class StreamHolder: ObservableObject {
    let readState: ReadStateStore
    let model: StreamViewModel
    private var modelChangeCancellable: AnyCancellable?

    init() {
        let client = ProductionStreamClient.liveStreamClient()
        let readState = ReadStateStore()
        self.readState = readState
        // The encrypted on-disk DISPLAY cache (Part a, PROTOCOL.md §8.x) — built at
        // <ApplicationSupport>/displaycache (a SIBLING of the pocket), keyed under a DISTINCT
        // device-cache key (`com.myclick.displaycache`) so the cache drops independently of the pocket
        // (`com.myclick.pocket`). Mirrors `StreamingLiveRealPocket`'s dir/keyProvider construction:
        // Application Support (NOT Caches), the sim dev key on the simulator. Reconciled ONCE at launch
        // (liveBlobIDs: nil => "live set not known yet" => drop only expired / orphan-key / orphan-blob
        // entries and KEEP the rest; the first `reload` then reconciles against the real live listing).
        // `nil` cache if it can't open — the feed simply runs cache-less (fail-soft; non-load-bearing).
        let cache = StreamDisplayCacheStore.openDefault()
        if let cache {
            // Launch reconcile: sweep expired / orphan-key / orphan-blob entries up front. Pass nil (NOT [])
            // so the cache is PRESERVED across relaunch — an empty Set would mean "nothing is live" and nuke
            // every cached photo, re-downloading the whole feed on every cold open. Loud-logged on a failed shred.
            do { try cache.reconcile(liveBlobIDs: nil, now: Date()) }
            catch { StreamHolder.cacheLog.error("display-cache launch reconcile incomplete: \(String(describing: error), privacy: .public)") }
            // ADR-0021 Slice 1: trim a relaunch that comes up over the size/count caps BEFORE warming
            // continues, so the persistent cache stays bounded up front. Loud-logged on a failed shred.
            do { try cache.enforceSizeCap() }
            catch { StreamHolder.cacheLog.error("display-cache launch size-cap incomplete: \(String(describing: error), privacy: .public)") }
        }
        // PROTOCOL.md §8.22 — the durable USER-STATE store (love / hide / dwell), keyed by the publication, in
        // its OWN directory + Keychain service so dropping the display cache never takes the viewer's marks with
        // it. Launch reconcile with `nil` (live set not known yet) sweeps only records past their unfolded root
        // expiry — never an absent-shred, which on a cold launch would erase every mark the viewer has made. A
        // `nil` store (Application Support / Keychain unavailable) makes the love/hide controls render INERT
        // (they refuse a tap they cannot honour) rather than silently losing marks.
        let userState = StreamUserStateStore.openDefault()
        if let userState {
            do { try userState.reconcile(livePublicationIDs: nil, now: Date()) }
            catch { StreamHolder.cacheLog.error("user-state launch reconcile incomplete: \(String(describing: error), privacy: .public)") }
        }
        self.model = StreamViewModel(api: client, readState: readState, displayCache: cache, userState: userState)
        modelChangeCancellable = model.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    private static let cacheLog = Logger(subsystem: "camera.myclick", category: "stream-display-cache")
}

/// Camera edge peanuts are only useful while the camera occupies a portrait-oriented screen. Keeping this
/// predicate separate from the shell makes the visibility contract testable and lets hidden glyph clocks stop.
/// Spec (tap-to-focus): bean handles also hide while focus chrome (reticle / AE-AF Lock) is up.
enum RingCameraPeanutVisibility {
    static func isVisible(onCamera: Bool,
                          orientation: ViewfinderPhysicalOrientation,
                          focusChromeActive: Bool = false) -> Bool {
        onCamera && orientation == .portrait && !focusChromeActive
    }
}

/// Policy for the deferred `model.stop()` scheduled when opening the Light Table.
///
/// Opening LT pauses preview publishes immediately, then stops AVFoundation after a yield so the
/// surface commit can paint first. If the user returns to the camera before that yield lands, a
/// blind stop runs *after* `start()` and leaves the viewfinder permanently busy: publishing paused,
/// session stopped, `cameraState == .starting`, no frame — shutter chrome on black with a spinner.
/// The deferred stop may apply only while the ring is still on the Light Table.
enum DeferredLightTableCameraStop {
    static func shouldApply(stillOnLightTable: Bool) -> Bool { stillOnLightTable }
}

struct RingNavShell: View {
    /// THE UNDERLYING HAZARD, recorded here because this is the line that creates it (AF99c).
    ///
    /// `@ObservedObject` invalidates this body on `objectWillChange`, which fires for ANY `@Published`
    /// property on the object — SwiftUI cannot tell them apart, and this body cannot opt out of the ones it
    /// never reads. `ViewfinderModel` carries ~26 of them plus an explicit relay of the ENTIRE
    /// `LightTableSession` published surface (`ViewfinderModel.swift`, `lightTableObserver`). So this one
    /// line subscribes the whole shell — the camera preview PLUS both overlay surfaces — to every one of
    /// them. Any single property that starts firing at rate re-creates the drag stutter, through a
    /// different property, and the hunt starts over.
    ///
    /// AF99c moved the three that were measured firing at rate (the per-frame display frame, the
    /// recognised-face overlay set, and the dev `cam` readout) onto `model.livePreview` — a separate
    /// `LivePreviewStore` observable, which this body deliberately does not observe. That is a MITIGATION of
    /// the measured cause, not a structural cure:
    /// the rest still funnel through here. The structural cure is for this shell to stop observing
    /// `ViewfinderModel` wholesale — to take the handful of values it actually reads
    /// (`deviceScreenSize`, `deviceSafeArea`, `physicalOrientation`, `contributingClicks`,
    /// `streamingClickIDs`, `processingCount`, `onTableCount`, `localRosterGeneration`, `familyClickIDs`)
    /// as values or via a narrow façade. Deliberately NOT attempted in AF99c: that refactor is wide and it
    /// sits on the live recognition path, so it wants its own change with its own device verification.
    @ObservedObject var model: ViewfinderModel
    @ObservedObject var queue: ReviewQueue
    @ObservedObject var settings: AppSettings
    /// Long-lived Stream composition — owned by MyClickApp so the icon badge can read unseen counts.
    @ObservedObject var streamHolder: StreamHolder
    /// Stream APNs / deep-link tap — open the Stream surface for this Click (nil = no pending route).
    @Binding var pendingStreamRoute: StreamDeepLink?

    // K36b — the pill's LEADING SYSTEM CONTROLS (myClick + Settings) must be reachable on the ring's Stream and
    // Light Table surfaces too, not only the camera (K36 wired the viewfinder pill; K36b threads them onto every
    // surface's pill). Those two overlay surfaces are RingNavShell SIBLINGS of the camera — their pill's
    // `onMyClick` / `onSettings` can't reach ViewfinderView's own hub/Settings/offline destinations, so the shell
    // owns its OWN copies here. The controls are built from the SAME sources the viewfinder uses: the live
    // contributing-Clicks union (`model.contributingClicks`), the app-wide `ConnectivityModel` (K14), and the
    // shell's own `ActionableCountsModel` (the owed-approvals summed badge). The three view-models/env below are
    // exactly what `viewfinderSystemControls` reads.

    /// K14 connectivity, injected app-wide over the whole NavigationStack (MyClickApp) — the same instance the
    /// camera's ViewfinderView resolves. Drives the myClick button's offline `wifi.slash` + tap-to-reconnect.
    @EnvironmentObject private var connectivity: ConnectivityModel
    /// The signed-in session — the Clicks hub sheet the shell presents binds it (ClickDetailView / invite share).
    @EnvironmentObject private var session: AuthSessionModel
    /// The single roster publisher — re-injected into the hub sheet so its pushed ClickDetailView resolves
    /// `@EnvironmentObject RosterAuthority`, exactly as ViewfinderView's hub sheet does.
    @EnvironmentObject private var roster: RosterAuthority

    /// The server-blind owed-approval counts behind the myClick button's summed badge on the ring's overlay
    /// pills. The shell owns its own instance (the viewfinder owns a separate one for the camera pill); both
    /// read the same backend, so the badge total agrees. Loaded on appear, fail-soft (keeps last-known).
    @StateObject private var actionableCounts = ActionableCountsModel()

    /// The Clicks hub sheet, presented from the myClick button on the Stream / Light Table pills (mirrors
    /// ViewfinderView's `showHub`). The shell hosts its own copy because the overlay surfaces can't reach the
    /// camera's sheet.
    @State private var showHub = false
    /// Settings push target for the Settings button on the overlay pills (mirrors ViewfinderView's `showSettings`).
    @State private var showSettings = false
    /// K14 offline-options dialog (Try to reconnect / Open My Clicks), presented when the myClick button is
    /// tapped while offline (mirrors ViewfinderView's `showOfflineOptions`).
    @State private var showOfflineOptions = false
    /// The one-shot "Offline mode engaged" banner state for the shell's `OfflineModeChrome` (mirrors the
    /// viewfinder). The camera's ViewfinderView shows its own banner over the camera; this one covers the
    /// overlay surfaces, so the offline fact is honest on every surface.
    @State private var showOfflineBanner = false

    /// In-flight deferred AV teardown from `openLightTable`. Cancelled when leaving LT so a quick
    /// camera return cannot be undone by a late `model.stop()` (see `DeferredLightTableCameraStop`).
    @State private var lightTableStopTask: Task<Void, Never>?

    /// Dismiss handle for the Settings fullScreenCover entry. nil when mounted as the app root (the `-RingNav`
    /// launch-arg path), where there is nothing to dismiss back to.
    var onClose: (() -> Void)? = nil

    /// THE TRUE GLASS WIDTH, measured at the app ROOT (above the NavigationStack, with `.ignoresSafeArea()`
    /// applied BEFORE the read) and injected in — see the `-RingNav` mount in MyClickApp.swift. This is the
    /// SAME device-true measurement ViewfinderView captures for `deviceScreenSize`. It is used for ONE thing
    /// only: the magnitude of the OFF-SCREEN OFFSET that parks the Stream / Light Table overlays one screen off
    /// each edge (`-screenW` / `+screenW`). The CAMERA does NOT depend on it — the camera is the ZStack root,
    /// laid out unconstrained, and full-bleeds regardless. So even a wrong `glassWidth` cannot box or letterbox
    /// the camera: at worst a parked overlay isn't pushed fully off-screen, and the overlay container's `.clipped()`
    /// then hides the sliver. The overlay reader's own width is the fallback before this lands / where it isn't
    /// injected. It re-measures on interface-size change at the root, so it is correct in BOTH portrait and
    /// landscape (it is NOT a one-shot `UIScreen.main.bounds` capture — that is the landscape regression that
    /// reverted the original shell). 0 until the first root layout pass, in which case the body falls back to the
    /// overlay reader for the offsets that one frame (the camera is full-bleed throughout; only a parked overlay's
    /// resting position is briefly approximate, and clipped anyway).
    var glassWidth: CGFloat = 0

    /// The three surfaces of the ring, in left -> right order. The WRAP closes the loop between `.stream` (the
    /// left end) and `.lightTable` (the right end). Only `.stream` and `.lightTable` are OVERLAY surfaces that
    /// slide over the camera; `.camera` is the untouched full-screen ROOT beneath them.
    private enum Surface: Int, CaseIterable {
        case stream = 0, camera = 1, lightTable = 2

        /// Position around the TRIANGULAR CHANNEL, in 120° steps from the camera. Deliberately NOT the raw enum
        /// value (which encodes the old left-to-right LINE): on the channel the camera is the origin, the Light
        /// Table is one step the way the right bean turns you, and the Stream is one step the way the left bean
        /// turns you. Because a triangle closes, Stream and Light Table are then also exactly one step apart —
        /// which is what makes the old "wrap" an ordinary edge.
        var ringIndex: Int {
            switch self {
            case .camera:     return 0
            case .lightTable: return 1
            case .stream:     return 2
            }
        }
    }
    @State private var surface: Surface = .camera
    /// Freeze the overlay frame to the last GOOD glass size on LT open so a collapsing
    /// Viewfinder cannot rewrite `model.deviceScreenSize` into a feedback loop with `.frame(width:)`.
    @State private var frozenRingScreenSize: CGSize = .zero
    /// Matching safe-area freeze for LT open. After the deferred camera `stop()`, the viewfinder root can
    /// briefly report zero insets; lasers + LT→camera bean clamp both need the glass-true top/bottom captured
    /// at bean tap, not a post-stop zero.
    ///
    /// FILLED FROM `DeviceGlass.current()`, NOT from `model.deviceSafeArea` — see the freeze in
    /// `openLightTable`. The model's insets are a true report about an `.ignoresSafeArea()` region and are
    /// zero on device; freezing those here beat the window reading in `ringSafeArea` and collapsed the loupe
    /// chrome under the Dynamic Island.
    @State private var frozenRingSafeArea: EdgeInsets = EdgeInsets()
    @State private var hasFrozenRingSafeArea = false

    /// The RELIABLE true screen size for the overlay layer + the off-screen park offset. THREE sources, in
    /// this order:
    ///   1. `frozenRingScreenSize` — captured at the bean tap that opens the Light Table. It wins over
    ///      everything so a collapsing Viewfinder cannot reframe an already-open LT.
    ///   2. `DeviceGlass.current()` — the WINDOW's own bounds. A `GeometryReader` reports its own region and
    ///      can be moved by anything above it in the tree; a window's bounds cannot. Preferred whenever it
    ///      answers, which is whenever there is a laid-out foreground window.
    ///   3. `model.deviceScreenSize` — the `GeometryReader` measurement `ViewfinderView` takes at its own
    ///      full-bleed root, vetted by `DeviceGlassPolicy` before it is written. It is the only source that
    ///      has ever written a working value here, so it stays as the fallback and its writer is untouched.
    /// `UIScreen.main.bounds` is GONE from this chain: it reported a phantom ~655pt width on a 402pt screen
    /// and inflated the whole ring overlay in build 957, and there is now a trustworthy window reading to
    /// prefer instead. Before the first layout pass this can still be `.zero`; every consumer already guards
    /// its width, and inventing a number there is what the phantom fallback was doing.
    private var ringScreenSize: CGSize {
        if frozenRingScreenSize.width > 1, frozenRingScreenSize.height > 1 {
            return frozenRingScreenSize
        }
        if let glass = DeviceGlass.current() { return glass.size }
        return model.deviceScreenSize
    }

    /// Safe-area insets for LT layout + bean clamp while the Light Table owns the glass. Same three sources in
    /// the same order as `ringScreenSize`: the freeze captured at bean tap wins (after the deferred camera
    /// `stop()` the viewfinder root can briefly report zero insets), then the WINDOW's own insets, then the
    /// camera reader's mirrored value.
    ///
    /// The freeze WINNING is why `openLightTable` fills it from the window rather than from the model: this
    /// branch overrides the window reading below for as long as the table is open, so anything captured there
    /// is the value the loupe, the laser curtain and the bean clamp all lay out against.
    private var ringSafeArea: EdgeInsets {
        if hasFrozenRingSafeArea { return frozenRingSafeArea }
        if let glass = DeviceGlass.current() { return glass.safeArea }
        return model.deviceSafeArea
    }

    /// PERMANENTLY 0 SINCE D4 — the cross-drag it tracked no longer exists. Its only writer was
    /// `edgeWithDrag`'s `crossDragStrip` binding, and `edgeWithDrag` has no call sites; the `= 0` resets in
    /// `cross`/`wrap` are the sole remaining writes and they assign the value it already holds. Everything that
    /// READS it (`overlayOffset`, the `cameraFreeze` gate, the surface-mount conditions) is therefore a dead
    /// branch that always takes the zero path. Left standing with `edgeWithDrag` rather than ripped out
    /// piecemeal — removing the state and reviving the drag later are both one clean change, and half of each
    /// is worse than either. Was: the live horizontal drag offset the panels tracked the finger with.
    @State private var dragTranslation: CGFloat = 0

    /// The cross animation — a smooth horizontal move so it reads as "crossing to the next room" (~0.3s). Same
    /// spring CameraStreamShell uses; also drives the WRAP cross-fade.
    private let crossAnimation: Animation = .spring(response: 0.34, dampingFraction: 0.86)

    // MARK: - Ring rotation (dev-gated) — the three surfaces as a TRIANGULAR CHANNEL turning on a centre rod
    //
    // The founder's model: each surface is a rectangle hinged to its neighbours along its vertical edges. Seen
    // from above the three form an equilateral triangular channel around an imaginary rod; the glass is a fixed
    // window, and changing surface turns the channel until the next face slots in. Every face therefore touches
    // both others — Stream <-> Light Table is a genuine one-step edge, not a wrap shortcut.
    //
    // GEOMETRY. For an equilateral triangle whose side is the glass width W, the face plane sits at the apothem
    // a = W / (2·tan60°) = 0.2887·W from the rod. Each face is rendered flat and rotated about the ROD, which is
    // `a` BEHIND its own centre — expressed with `rotation3DEffect(anchorZ: -a)`, so no manual CATransform3D is
    // needed and the three faces share one rod. One step is 120°.
    //
    // NOTHING TURNS LIVE. A turn needs two faces on screen at once, and this shell has never done that —
    // `dragTranslation` has been permanently 0 since D4, so the mount conditions always took the one-surface path,
    // and co-mounting two full-bleed surfaces is what collapsed the Stream to a column in build 948 and
    // letterboxed the camera in 954. Rather than try to make a live co-mount lay out correctly, every wall wears a
    // STILL for the whole rotation (Carl's call) and dissolves into its live view once the channel seats. The live
    // views stay mounted underneath, so their cost is paid during the turn instead of at the landing — but their
    // geometry stops mattering, because a flat `Image` at the true glass size is what is actually on screen. The
    // hard problem is not solved so much as made irrelevant. See `wall(_:apothem:glass:veil:live:)`.
    //
    // DEV-GATED so the shipped slide path is byte-unchanged until this is proven on device — the same posture
    // RingNavShell itself carried under `-RingNav` before it became the default. TWO SOURCES arm it, both
    // DEBUG-only: the `-RingRotate` launch argument (`RingRotation.launchOverride`) and the Settings > Developer
    // "Ring rotation" toggle (`AppSettings.ringRotation`), which is the one that survives a relaunch from the
    // home screen. Either one arms it, the setting flips it LIVE from any surface, and RELEASE IS UNAFFECTED:
    // `launchOverride` compiles to `false` there and the Settings row does not exist. See `rotationArmed`, the
    // single latched value every call site reads.
    enum RingRotation {
        /// The LAUNCH-ARGUMENT source only — true under `-RingRotate` in a DEBUG build, always false in Release.
        /// It is one of two inputs; `rotationArmed` is the effective gate and is what call sites must read, so a
        /// live toggle flip and a launch-arg run cannot disagree. Named `launchOverride`, not `enabled`, precisely
        /// because it no longer decides on its own.
        static var launchOverride: Bool {
            #if DEBUG
            return ProcessInfo.processInfo.arguments.contains("-RingRotate")
            #else
            return false
            #endif
        }
        /// Apothem as a fraction of the glass width: 1 / (2·tan 60°). The distance from the rod to each face.
        static let apothemRatio: CGFloat = 0.288675134594813
        /// One step around the channel.
        static let step: Double = 120
        /// SwiftUI's relative vanishing point. Higher = nearer eye = more theatrical fold; lower flattens toward
        /// the slide. Carl tunes this on glass — it is the one taste constant in here.
        static let perspective: CGFloat = 0.72
        /// A face is mounted only while it could be on screen. Just under 90° so a settled ring mounts exactly one.
        static let visibilityCutoff: Double = 89.5
        /// The turn itself — a touch longer than the slide it replaces, because 120° of travel needs the room.
        static let animation: Animation = .spring(response: 0.52, dampingFraction: 0.86)
        /// Reduced motion: no spin. A plain cross-fade, per the accessibility fallback.
        static let reduceMotionAnimation: Animation = .easeInOut(duration: 0.2)
        /// How long the still takes to dissolve into the live surface once the channel has seated. Short enough
        /// to feel like the room coming alive, long enough that a Stream mid-decrypt isn't caught snapping in.
        static let dissolve: Double = 0.22
        /// Fraction of a full step the finger must carry the channel through before releasing commits to the next
        /// wall. Below it the ring settles back to where it started. At `beanTurnTravel` that is ~51pt of thumb.
        static let commitFraction: Double = 0.32
        /// A flick this far (points of predicted travel) commits regardless of how far the finger actually got,
        /// so a quick decisive flick turns the channel without dragging it a third of the way round.
        static let flingDistance: CGFloat = 220
        /// The FLOOR under the fling shortcut, in degrees of actual travel. A fling only commits if the channel
        /// genuinely moved this far, so a thumb ROLLING off a bean it meant to tap cannot navigate: at
        /// `beanTurnTravel` one degree is only ~1.3pt, and the old floor of 1 degree was a single point of
        /// travel — well inside the slop of a tap. 8 degrees is ~11pt, which a tap does not produce.
        static let flingFloor: Double = 8
        /// Points of thumb travel that turn the channel one full 120-degree step on a BEAN drag. NOT the
        /// glass width the deleted edge strips used: a strip drag was "grab the channel and turn it 1:1
        /// with the screen"; a bean drag is "flick the tab sideways", and a thumb on a 33pt tab pinned to
        /// the screen edge has nothing like a screen width of room. CARL TUNES THIS ON GLASS.
        static let beanTurnTravel: CGFloat = 160
        /// How far a bean drag must travel HORIZONTALLY before it is read as a channel turn at all. Deliberately
        /// far wider than the gesture's own 8pt activation, and wider than any slip a tap produces, because
        /// crossing it is not free: the first turn tick photographs the whole window (`captureWall`, a
        /// synchronous full-screen `drawHierarchy`) and drops the veils over every surface. A near-tap that
        /// tripped that would read as a full-screen flash for no navigation.
        static let beanTurnDeadZone: CGFloat = 40
        /// Settling a released drag onto its wall. Snappier than a tap-driven turn, because the finger has
        /// usually already done most of the travel and a slow finish reads as lag.
        static let settle: Animation = .spring(response: 0.34, dampingFraction: 0.88)
    }

    /// The channel's current rotation in degrees. 0 parks the CAMERA in the glass; each surface sits at
    /// `-ringIndex · 120`. Animated by `cross`/`wrap`/`openLightTable` when `rotationArmed`, and the sole
    /// driver of every face's angle. Unused on the shipped slide path.
    @State private var ringAngle: Double = 0

    /// The LATCHED effective rotation gate — `RingRotation.launchOverride || settings.ringRotation`, seeded on
    /// appear and re-adopted whenever the setting changes. EVERY call site reads this one value rather than
    /// re-deriving the OR, so the body's branch and the non-body paths (`cross`, `wrap`, `openLightTable`, the
    /// Light Table's `instantActivation`) cannot disagree part-way through a turn if the toggle is flipped while
    /// one is in flight.
    @State private var rotationArmed = false

    /// The gate resolved from its two sources RIGHT NOW — the value `rotationArmed` latches. `#if DEBUG` here and
    /// not merely on `launchOverride`: `AppSettings.ringRotation` is a plain stored property that compiles in
    /// every configuration (it has to, so the type is one shape everywhere), and without this gate a Release
    /// build would honour a stored `dev.ringRotation` key. Release has no way to SET it — the Settings row is
    /// DEBUG-only — but "no UI for it" is not the same as "cannot happen", and an unproven prototype must be
    /// incapable of reaching a shipped build, not merely unlikely to.
    private var rotationGateNow: Bool {
        #if DEBUG
        return RingRotation.launchOverride || settings.ringRotation
        #else
        return false
        #endif
    }

    /// Opacity of every wall's veil: 1 while the channel turns, dissolved to 0 once it seats. Explicit state, NOT
    /// derived from `ringAngle` — `withAnimation` assigns state its destination immediately and only *renders* the
    /// interpolation, so `ringAngle` reads as the target on the turn's first frame and any "am I mid-turn?" test
    /// built on it answers false for the whole rotation.
    @State private var wallVeil: Double = 0

    /// Whether the veils are mounted at all. SEPARATE from `wallVeil` for the same reason `wallVeil` is separate
    /// from `ringAngle`: a `wallVeil > 0` mount test would read the destination value the instant the dissolve is
    /// committed, tear the stills out on that frame, and there would be no dissolve to see. Opacity does the
    /// fading; this does the mounting, and it is cleared from the dissolve's own completion so a settled ring
    /// carries no extra full-screen composite over the live camera.
    @State private var veilMounted = false

    /// The rotation a finger-turn started from, or nil when no finger is on the channel. Doubles as the flag that
    /// tells a live finger-turn apart from an animated one: the beans keep their hit-testing and stay opaque
    /// while it is non-nil, and go inert under the veil when it is nil, so a tap-driven turn cannot be fought
    /// halfway through while the turn a finger is actually holding is never pulled out from under it.
    ///
    /// LOAD-BEARING THAT IT IS CLEARED ON EVERY EXIT PATH — end, cancel and the settings flip all nil it. It is
    /// the seed test in `beanChannelTurnChanged` (`if dragStartAngle == nil`), and `settleBackChannel` writes
    /// only `ringAngle`/`wallVeil`/`veilMounted`. So a stranded non-nil value silently skips the NEXT turn's
    /// seed — no `captureWall`, no `veilMounted`, no `wallVeil` — and all three surfaces then rotate LIVE and
    /// UNVEILED: the exact co-mount that collapsed the Stream to a column in build 948 and letterboxed the
    /// camera in 954.
    @State private var dragStartAngle: Double? = nil

    /// Last screen each surface painted before we turned away from it, keyed by surface. Populated on DEPARTURE
    /// only, so at any moment exactly ONE entry — the wall this turn left — is one turn stale, which is all a
    /// veil needs to be; every other entry is a whole visit old and must not be shown. `veilSource` is what
    /// tells them apart. The camera is never in here: its veil comes from `model.displayImage` because a
    /// hardware preview layer screenshots black.
    @State private var wallSnapshots: [Surface: UIImage] = [:]

    /// Which wall the CURRENT veil set was photographed from. Only THAT wall's still is real: `captureWall`
    /// only ever photographs the surface being DEPARTED, so every other wall's cached still is at least one
    /// full visit old. Showing it is what made an incoming Light Table wear the photo it was focused on
    /// last time - which reads on device as the wall being live but wrong.
    @State private var veilSource: Surface? = nil

    @Environment(\.accessibilityReduceMotion) private var ringReduceMotion

    /// Width of the live edge strip recognising the cross-drag (Camera + Stream only). Matches CameraStreamShell.
    static let edgeStripWidth: CGFloat = 32

    /// Name of the STATIONARY full-screen coordinate space the bean handles measure their vertical drag in.
    /// Stamped on `edgeAffordances` — the layer that HOSTS the handles and is never itself moved by a bean drag —
    /// and read by every `PeanutHandle`'s `DragGesture`. Directly mirrors `FloatingToolPill`'s
    /// `coordinateSpaceName`, which its hosts stamp on the full-bleed container the pill floats inside
    /// (`ViewfinderView.viewfinderPillSpace`, `StreamView.streamPillSpace`, `LightTableView.tablePillSpace`).
    /// Without it the drag reads `.local` — the space of the very view the drag is offsetting. See
    /// `PeanutHandle.dragCoordinateSpace`.
    private static let beanDragSpace = "ring.bean.drag"

    /// Leading-edge inset for the Stream wrap handle while the timeline spine is EXPANDED wide — keeps the spine
    /// column gesture-free. The tab sits `offEdgeFraction` of its width off-screen, so reserve spine width PLUS
    /// that overhang or the handle still steals spine taps/drags. Zero when the spine is collapsed/hidden.
    private static let streamSpineExpandedLeadingReserve: CGFloat =
        StreamingTheme.Metrics.spineWidth
        + PeanutHandle.R * PeanutHandle.widthFactor * PeanutHandle.offEdgeFraction

    /// Dynamic leading inset for the Stream wrap peanut handle — non-zero ONLY while the timeline spine overlay
    /// is expanded wide; collapsed sliver and hidden states keep the handle on the true left edge.
    private var streamWrapHandleLeadingInset: CGFloat {
        guard streamHolder.model.timelineSpineVisibleForRingNav,
              streamHolder.model.timelineSpineExpandedForRingNav else { return 0 }
        return Self.streamSpineExpandedLeadingReserve
    }

    /// Stream edge peanut handles (Light Table wrap + back-to-camera). Hidden while `streamBeansHidden` — the
    /// same gate as the floating toolbar pill and per-photo metadata capsules (E2/E7/E10). Carl's "folder + 0"
    /// / "camera + 0" on the left/right screen edges during spine-expanded grid were these handles, not pill
    /// chips or `StreamGridCellMetadataBean`.
    private var streamPeanutHandlesVisible: Bool {
        surface == .stream && !streamHolder.model.streamBeansHidden
    }

    private var cameraPeanutHandlesVisible: Bool {
        RingCameraPeanutVisibility.isVisible(
            onCamera: surface == .camera,
            orientation: model.physicalOrientation,
            focusChromeActive: model.focusChromeActive)
    }

    var body: some View {
        // AF99c — THE INSTRUMENT. Both lines are `#if DEBUG`, never `#if MYCLICK_DEVELOPER`: `_printChanges()`
        // is private SwiftUI API and must be incapable of reaching a shipped build, and MYCLICK_DEVELOPER is
        // defined in Release (ADR-0047) so it would not stop it. Device installs build `-configuration Debug`,
        // so this still reaches the iPhone where the stutter lives.
        //
        // Disarmed (the default) the first line is one static `Bool` compare and the second evaluates a `Bool`
        // and discards a `()`. Armed, `_printChanges()` names the changed property on the console and the
        // counter feeds the on-screen readout below — see `ShellRenderProbe` for why the shell must NOT observe
        // the probe (an instrument that invalidated the body it counts would manufacture its own signal).
        #if DEBUG
        let _ = ShellRenderProbe.shared.noteBodyEvaluation()
        let _ = ShellRenderProbe.armed ? Self._printChanges() : ()
        #endif

        // CONFIRMED (build 946): the bare ViewfinderView body full-bleeds. The ring is restored via a SIMPLE
        // `.overlay` — NO GeometryReader and NO `.ignoresSafeArea()` on the overlay container. That exact pair
        // (a greedy reader + a safe-area override inside the overlay) was silently collapsing the camera to a
        // ~265pt column on device. A plain overlay conforms to the camera's own frame and never imposes geometry
        // on it. The overlay surfaces park off-screen using the live `UIScreen` width (re-read per render, so it
        // tracks rotation) and the whole layer is clipped so a parked surface can never peek over the camera.
        // The ring has TWO transition bodies. `rotatingBody` is the triangular channel, dev-gated behind
        // `rotationArmed` (the `-RingRotate` launch argument OR the Debug-only Settings toggle, either one arms
        // it; Release can reach neither); the `else` branch is the shipped horizontal slide, byte-unchanged.
        // They are wrapped in a `Group` so the orientation gate, the LT-open trace and the camera restart below
        // attach to BOTH — those are correctness machinery, not presentation, and must not fork with the
        // animation.
        Group {
        if rotationArmed {
            rotatingBody
        } else {
        ViewfinderView(model: model, queue: queue, settings: settings)
            .overlay {
                // At REST on the camera, the overlay is ONLY the small edge handles — nothing full-bleed composites
                // with the camera, so it stays byte-identical to the clean bare-body full-bleed (build 946). The
                // heavy Stream / Light Table surfaces carry their OWN ignoresSafeArea geometry that bleeds into the
                // camera (letterbox + a right sliver) merely by being mounted; so they mount ONLY when in play — on
                // a surface or mid-drag — where a surface is covering the camera anyway. In play they slide over,
                // parked off-screen by the live UIScreen width and clipped.
                if surface == .camera && dragTranslation == 0 {
                    edgeAffordances
                } else {
                    ZStack {
                        // CAMERA-COLLAPSE FIX (device-only, build 954): the live `ViewfinderView` BASE collapses to
                        // a ~265pt letterboxed column the instant a heavy overlay (its own `ignoresSafeArea`)
                        // co-mounts with it. That is invisible AT REST (the active surface covers the camera) but
                        // VISIBLE mid cross-drag, when the incoming surface only partly covers the screen and the
                        // collapsed camera shows beside it. So while ANY surface is in play we lay a SHARP, full-
                        // bleed FREEZE of the last camera frame at the BASE of this overlay — a plain `Image`, which
                        // full-bleeds fine (only `ViewfinderView`'s internal geometry collapses, never an Image) —
                        // covering the collapsed live camera. It is the same already-obscured `displayImage` the
                        // camera shows, scaled to fill, so the swap is seamless; at rest on the camera this whole
                        // branch is gone and the live camera shows again.
                        cameraFreeze

                        // Mount ONLY the surface in play (the active one, or BOTH briefly mid-drag so the incoming
                        // one can slide in). Co-mounting the OTHER heavy surface — parked off-screen — bled its
                        // ignoresSafeArea geometry into the active surface and collapsed it (the Stream's column in
                        // build 948). At rest on a surface, only that surface is mounted, so it full-bleeds.
                        // Mount the Stream when it's active, OR when dragging RIGHT off the camera's leading edge
                        // (positive translation reveals the left neighbour). Mount the Light Table when active, OR
                        // dragging LEFT off the camera's trailing edge (negative translation reveals the right
                        // neighbour). Only ONE heavy surface is ever mounted, so neither can bleed into the other.
                        if surface == .stream || (surface == .camera && dragTranslation > 0) {
                            streamPanel
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .offset(x: overlayOffset(for: .stream, screenW: ringScreenSize.width))
                        }
                        if surface == .lightTable || (surface == .camera && dragTranslation < 0) {
                            lightTablePanel
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .offset(x: overlayOffset(for: .lightTable, screenW: ringScreenSize.width))
                        }
                        edgeAffordances
                    }
                    // PIN THE OVERLAY LAYER TO THE TRUE SCREEN SIZE (build 959). An `.overlay` inherits the BASE
                    // view's size, and `ViewfinderView`'s reported geometry collapses/inflates when a heavy surface
                    // co-mounts — that corrupted size pinned the handles to the wrong edges and spilled the Stream /
                    // Light Table off-screen. We pin this layer to a RELIABLE true size: `model.deviceScreenSize`,
                    // which `ViewfinderView` measures at its own (full-bleed) root and mirrors to the model — proven
                    // correct by the camera-home handles. `UIScreen.main.bounds` is NOT reliable here (it reported a
                    // phantom ~655pt width on a 402pt screen, which INFLATED the whole overlay — build 957's bug);
                    // it is only the last-resort fallback before the camera's first layout pass lands.
                    .frame(width: ringScreenSize.width, height: ringScreenSize.height)
                    // Do NOT spring-animate Surface.lightTable opens. `.animation(value: surface)`
                    // still ran even when `cross(to:)` skipped `withAnimation`, sliding LightTableView in
                    // over ~0.34s while remounting the overlay + peanut TimelineViews on the same turns.
                    // Stream keeps the spring; LT opens under an explicit disablesAnimations transaction.
                    .animation(surface == .lightTable ? nil : crossAnimation, value: surface)
                    .clipped()
                }
            }
        }   // end shipped slide branch
        }   // end Group — shared lifecycle modifiers follow and apply to BOTH transition bodies
            // GLASS PROBE, `pre` LEG — the transition body's frame as laid out with NOTHING of the shell's
            // shared modifier stack applied yet. It is the INNERMOST reading available above either branch,
            // and it is mounted here rather than inside `rotatingBody` for the reason `channelTrace` moved
            // here: hung off the rotation path alone, the legs never measured the shipped slide, so no number
            // either of them produced could be attributed to the channel rather than to the ring at large.
            // Paired with the `post` leg at the very end of this chain it brackets the active transition body
            // AND every shared modifier over it, on BOTH paths. On the shipped path it simply reports the
            // untransformed rect; that is the comparison we want.
            //
            // A `.background` is PROPOSED ITS PRIMARY'S SIZE and cannot change it — the same layout-transparent
            // construction `ViewfinderView`'s own root reader already uses. An `.overlay` was rejected: this
            // file documents overlays perturbing this exact view, and an instrument that moves what it measures
            // is worthless.
            .background(glassProbeReader("pre"))
            // ORIENTATION GATE (#F19). The CAMERA rotates to landscape (a photographer turns the phone for a
            // wide shot — the landscape "Model C" fix anchors the shutter to the physical orientation); the
            // Stream and Light Table are vertical reading/review surfaces and are PORTRAIT-LOCKED. On every
            // surface change we set the shared `OrientationGate.mask` accordingly, then ask UIKit to re-query
            // the AppDelegate's `supportedInterfaceOrientationsFor` (a per-frame PULL — it won't repaint on its
            // own). This is separate from `model.physicalOrientation`, the shutter-anchor signal: the mask
            // decides whether landscape is even PERMITTED for this surface; `physicalOrientation` reacts to the
            // device within what's allowed. Seeded on appear so a remount re-syncs to the current surface.
            .onAppear { applyOrientationGate(for: surface)
                if surface == .stream {
                    Task { await NotifKeyCacheRefresher.warmCacheForStreamClicks() }
                }
                // Latch the rotation gate from BOTH sources for this mount. See `rotationArmed`.
                rotationArmed = rotationGateNow
            }
            // The Settings > Developer "Ring rotation" toggle, applied IMMEDIATELY from whatever surface is on
            // screen — not latched until the next return to camera.
            //
            // The angle SNAP is the load-bearing part, not decoration. `ringAngle` only moves on the rotation
            // path, so while the shipped slide is running it sits wherever it was last left — 0 on a fresh
            // launch. Adopting the gate without re-seating it would arm the channel with `ringAngle == 0` while
            // `surface == .lightTable`, which seats the CAMERA face square-on in the glass even though the beans,
            // the orientation gate and every other downstream consumer still (correctly) believe we are on the
            // Light Table. `ringTarget(surface)` puts the channel where the current surface actually is.
            //
            // Same transaction, animations DISABLED: the flip is a state correction, not a turn, and a spring
            // here would look like a spontaneous rotation nobody asked for. The veil state is cleared with it so
            // a toggle thrown mid-turn (or mid-finger-drag) cannot strand a still over a live surface —
            // `veilSource` included, since a source left behind here would vouch for a still the NEXT turn never
            // took (see `veilSource`).
            .onChange(of: settings.ringRotation) { _, _ in
                var txn = Transaction()
                txn.disablesAnimations = true
                withTransaction(txn) {
                    rotationArmed = rotationGateNow
                    ringAngle = ringTarget(surface)
                    veilMounted = false
                    veilSource = nil
                    wallVeil = 0
                    dragStartAngle = nil
                }
            }
            .onChange(of: surface) { _, newSurface in
                if newSurface == .lightTable {
                    LightTableOpenTrace.begin("ring.surface.lightTable")
                    Task { @MainActor in
                        await Task.yield()
                        applyOrientationGate(for: .lightTable)
                        LightTableOpenTrace.checkpoint("orientationGate.deferred")
                    }
                } else {
                    // Cancel any pending LT-open stop BEFORE restarting the camera — otherwise the
                    // yielded Task from `openLightTable` can land after `start()` and wedge the feed.
                    lightTableStopTask?.cancel()
                    lightTableStopTask = nil
                    frozenRingScreenSize = .zero
                    hasFrozenRingSafeArea = false
                    frozenRingSafeArea = EdgeInsets()
                    applyOrientationGate(for: newSurface)
                    // Restart the camera when leaving LT (stopped on open so AVFoundation
                    // cannot contend with LT first paint / preference loops).
                    if newSurface == .camera {
                        LightTableOpenTrace.note("camera.start.begin")
                        model.start()
                        LightTableOpenTrace.note("camera.start.done")
                    }
                }
                if newSurface == .stream {
                    Task { await NotifKeyCacheRefresher.warmCacheForStreamClicks() }
                }
            }
            .onChange(of: pendingStreamRoute) { _, route in
                guard let route else { return }
                openStream(for: route)
                pendingStreamRoute = nil
            }
            // K36b — the Clicks hub sheet + Settings push + K14 offline chrome for the myClick/Settings controls on
            // the SHELL's overlay pills (Stream + Light Table). These mirror ViewfinderView's own copies so the two
            // controls behave identically no matter which surface the pill rides. Load the owed counts on appear so
            // the myClick button's summed badge is current (fail-soft; keeps last-known).
            .onAppear { Task { await actionableCounts.load() } }
            // Settings pushed from the overlay pills' Settings button. Both current configs define
            // MYCLICK_DEVELOPER, so hand the dev SettingsView the live RosterStore + viewfinder model, matching
            // ViewfinderView's developer branch. (The `#else` public-build path compiles only when a future App
            // Store config drops MYCLICK_DEVELOPER — verify then.)
            .navigationDestination(isPresented: $showSettings) {
                #if MYCLICK_DEVELOPER
                SettingsView(settings: settings, rosterStore: model.store, viewfinder: model)
                #else
                SettingsView(settings: settings)
                #endif
            }
            // The My Clicks hub — presented from the overlay pills' myClick button. Re-inject the same environment
            // ViewfinderView's hub sheet does, so the hub's pushed destinations (ClickDetailView / RosterListView)
            // resolve `session` / `settings` / `RosterAuthority` and frost the live camera feed.
            .sheet(isPresented: $showHub) {
                MyClicksHubView(model: model,
                                session: session,
                                counts: actionableCounts,
                                rosterMatchThreshold: ringRosterMatchThreshold,
                                accountGeneration: ringLocalRosterGeneration)
                    .environmentObject(session)
                    .environmentObject(settings)
                    .environmentObject(roster)
                    .liveFrameStore(model.liveFrameStore)
                    .cardSurfaceOpacity(settings.cardOpacity)
            }
            // K14 offline chrome: the reconnect dialog (tap the offline myClick button) + the "offline engaged"
            // banner over the overlay surfaces. Shares the shell's own state so it never fights the camera's copy.
            .modifier(OfflineModeChrome(
                connectivity: connectivity,
                showOfflineOptions: $showOfflineOptions,
                showOfflineBanner: $showOfflineBanner,
                showHub: $showHub,
                bannerTopPadding: model.deviceSafeArea.top + 44))
            // AF99c — the render probe's readout and its source list. A PLAIN overlay with no GeometryReader and
            // no `ignoresSafeArea` (the pair that collapsed the camera to a ~265pt column on device — build 954),
            // holding one small label that renders nothing while the probe is disarmed.
            //
            // `ShellRenderReadout` is a SIBLING view that owns the observation, so a probe publish re-renders
            // that label and never this body. The shell deliberately does not observe the probe.
            #if DEBUG
            .overlay(alignment: .top) {
                ShellRenderReadout()
                    .padding(.top, model.deviceSafeArea.top + 4)
            }
            // THE CHANNEL TRACE — mounted HERE, on the shared `Group`, so it renders over BOTH transition
            // bodies. It used to hang off `rotatingBody` alone, which is why nothing on record says whether
            // the glass numbers it reports are a rotation-path fact or an everywhere fact: the shipped slide
            // path had never been measured. Topmost so nothing paints over it, and hit-testing off so it
            // cannot steal a turn from the beans it is measuring.
            //
            // PINNED TO `ringScreenSize` for the same reason the beans are: an `.overlay` is proposed the BASE
            // view's size, and the base here can be a camera measured as a collapsed ~265pt column — unpinned,
            // the plate would park mid-screen and its `.padding(.top,)` would then measure from the wrong
            // edge, making the instrument lie about the very geometry it exists to report.
            .overlay(alignment: .top) {
                channelTrace
                    .frame(width: ringScreenSize.width, height: ringScreenSize.height, alignment: .top)
            }
            // Name every `ObservableObject` this body observes, so a re-evaluation can be blamed on the one that
            // published. The shell owns the list (it is the list of things that invalidate it); the probe owns
            // when to subscribe, and replays this closure whenever the switch arms it mid-session. Nothing is
            // subscribed while disarmed — `watch` returns immediately.
            .onAppear {
                ShellRenderProbe.shared.activate { probe in
                    probe.watch("ViewfinderModel", model)
                    probe.watch("ReviewQueue", queue)
                    probe.watch("AppSettings", settings)
                    probe.watch("StreamHolder->StreamViewModel", streamHolder)
                    probe.watch("ConnectivityModel", connectivity)
                    probe.watch("AuthSessionModel", session)
                    probe.watch("RosterAuthority", roster)
                    probe.watch("ActionableCounts", actionableCounts)
                    // `model.livePreview` is deliberately ABSENT: this body does not observe it (AF99c —
                    // that is the fix), so watching it would set `pendingSource` on publishes that cause no
                    // body evaluation here and mis-blame the NEXT unrelated render on it.
                }
            }
            #endif
            // GLASS PROBE, `post` LEG — the OUTERMOST reading, taken past every shared modifier the shell puts
            // over the transition body. With `pre` innermost the pair brackets the whole of it on BOTH paths,
            // so any point at which the region stops being the full glass shows up as a difference between two
            // rows of the same trace rather than as a number with nothing to compare it to. Kept outside the
            // `#if DEBUG` block above deliberately: in RELEASE `glassProbeReader` is a bare `Color.clear`, so
            // the call site stays unconditional and this chain does not fork between configurations.
            .background(glassProbeReader("post"))
            // THE INSIDE OF THE CHANNEL. Between seats the two visible faces project to a silhouette NARROWER
            // than the glass - 85pt at worst, about 21% of the width, and it swaps edges mid-turn. That is not a
            // coverage bug to be closed: an equilateral channel cannot cover its own window between seats, and
            // sweeping `perspective` from 0.72 to 0 moves the worst case by half a point. What was showing
            // through was the NavigationStack root, which sets no background and is WHITE in light appearance.
            // A `.background` is proposed its primary's size and cannot change it - the same layout transparency
            // both probe legs already rely on - so this cannot perturb the camera, and `ignoresSafeArea` here
            // applies to the BACKGROUND CONTENT ONLY. It never reaches `ViewfinderView`'s own root, which is the
            // thing this file bans by name.
            .background(Color.black.ignoresSafeArea())
    }

    /// Set the shared orientation mask for the active surface (camera = landscape-allowed, everything else =
    /// portrait-locked) and prompt UIKit to re-read it. Reuses the foreground-active window-scene idiom from
    /// `ViewfinderModel.refreshPhysicalOrientation()`. When a locked surface comes up while the device is held
    /// in landscape, `requestGeometryUpdate(.iOS(interfaceOrientations:))` firmly snaps the chrome upright;
    /// `setNeedsUpdateOfSupportedInterfaceOrientations()` alone would only take effect on the next rotation.
    private func applyOrientationGate(for surface: Surface) {
        OrientationGate.shared.mask = (surface == .camera) ? .allButUpsideDown : .portrait

        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }

        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        // Firmer snap: when a portrait-locked surface opens while the phone is physically landscape, force the
        // interface back to portrait now (a no-op when the camera surface allows the current orientation).
        if surface != .camera {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        }
    }

    /// Open the Stream surface for a Click (Stream APNs tap / deep link). Unhides the Click filter if needed.
    private func openStream(for route: StreamDeepLink) {
        if streamHolder.model.isHidden(route.clickID) {
            streamHolder.model.hiddenClicks.remove(route.clickID)
            AppSettings.storeStreamHiddenClicks(streamHolder.model.hiddenClicks)
        }
        if let blobID = route.blobID {
            streamHolder.model.prioritizeDisplayBlob(blobID)
        }

        // Live Activity tile Tap-to-View: focus the exact arrivals the tile announced (read from the
        // App Group cache — app-side only, never the widget) and drop straight into one-up on the newest.
        // Empty cache ⇒ fall back to today's behaviour (open the Click stream, no filter, no forced one-up).
        if route.focusArrivals {
            let arrivalStrings = LiveActivityRecentBlobCache.recentBlobIDs(for: route.clickID)
            let arrivalIDs = arrivalStrings.compactMap { UUID(uuidString: $0) }   // newest-first
            streamHolder.model.setArrivalsFilter(arrivalIDs)
            streamHolder.model.pendingArrivalsPeek = arrivalIDs.first   // newest; nil ⇒ no forced one-up
        } else {
            streamHolder.model.clearArrivalsFilter()
        }

        streamHolder.model.side = .inbound
        withAnimation(crossAnimation) {
            surface = .stream
        }
        Task { await streamHolder.model.refresh() }
    }

    // MARK: - Rotating body — the triangular channel (dev-gated)

    /// The channel. Three faces on one rod, the glass a fixed window, `edgeAffordances` riding flat on top so the
    /// beans never tilt with the surfaces they steer.
    ///
    /// The CAMERA face is always mounted — never unmounted by a turn — so `ViewfinderView`'s AV lifecycle stays
    /// exactly as the shipped path leaves it (`openLightTable`'s deferred stop and the `onChange` restart are the
    /// only things that touch it). Stream and Light Table mount only while their face could be on screen, so a
    /// settled ring holds exactly one heavy surface, as today; the second one exists only during the turn.
    ///
    /// THE CAMERA IS THE UNCONSTRAINED ROOT AT REST, and everything else rides it as a PINNED overlay. It used to
    /// be one wall of a `ZStack` that was itself `.frame`d to the glass, which is how the shutter and the
    /// front/back toggle ended up sitting too low: a FIXED frame CONSUMES the safe area, and `ViewfinderView`'s
    /// bottom control cluster is anchored by a plain `VStack { Spacer(); cluster.padding(.bottom, 40) }` with no
    /// explicit safe-area read, so it bottomed out at the GLASS bottom instead of the SAFE-AREA bottom. Mounted
    /// bare — no `.frame`, exactly as `mainScene` and the shipped slide branch mount it — the camera resolves its
    /// own safe area again and the cluster lands where it does everywhere else.
    ///
    /// WHILE IT TURNS the camera IS framed, to the same window-true glass the other two walls declare — see the
    /// `fold` gate in the body. Chrome position only matters at rest and wall size only matters during a turn,
    /// and those never both matter at once: from the first tick of a turn the camera is covered by
    /// `cameraFreeze`. So the frame is `nil` on both axes at rest and the paragraph above still holds there.
    ///
    /// EVERY OVERLAY PINS ITS OWN CONTENT to `glass`, and that is not decoration. An `.overlay` is proposed the
    /// BASE view's layout size, and the base here is the camera, which has been measured as a collapsed ~265pt
    /// column on device (build 954/959 — the reason `DeviceGlassPolicy` exists at all). `edgeAffordances` ends
    /// `.frame(maxWidth: .infinity, maxHeight: .infinity)`, so unpinned it would take that corrupted proposal and
    /// land the beans ~68pt inboard, floating in the middle of the screen. `wall(_:apothem:glass:veil:live:)`
    /// carries its own pin for the same reason; the beans and the DEBUG trace get theirs here.
    @ViewBuilder
    private var rotatingBody: some View {
        let glass = ringScreenSize
        let apothem = glass.width * RingRotation.apothemRatio
        // THE WALL IS DECLARED ONLY WHILE IT TURNS. At rest this frame is `nil` on both axes - a no-op - so
        // the camera stays the bare, unconstrained root and its bottom control cluster keeps resolving its own
        // safe area (the cluster is a plain `VStack { Spacer(); ... .padding(.bottom, 40) }` with no inset
        // read, so a permanent frame would drop the shutter onto the home indicator). The instant the channel
        // folds, the face is DECLARED at the window-true glass - the same literal size `wall()` gives the
        // other two - so all three share one perspective divisor (0.72/874) instead of the camera diverging at
        // 0.72/778. That divergence was 1.322%: 5.87pt of width and 12.8pt of height between two panels that
        // are meant to share a hinge, on a channel with only 3.7pt of coverage slack. It was the slivers, the
        // gaps and the pale band.
        //
        // WHY A DECLARED SIZE IS IMMUNE. A non-identity `rotation3DEffect` overhead is a safe-area barrier: it
        // hands the subtree a region with no insets left, so `ViewfinderView`'s `Color.black.ignoresSafeArea()`
        // has nothing to expand into and the camera silently lays out 96pt short. A declared frame never
        // expands, so the barrier has nothing to cancel.
        //
        // FED FROM THE WINDOW, NOT FROM A READER. `ringScreenSize` prefers `DeviceGlass.current()`, whose
        // bounds no layout can perturb, so this closes NONE of the `deviceScreenSize` <-> `.frame` feedback
        // loop that `DeviceGlassPolicy` exists to stop. The banned shape is a box sized from a reader INSIDE
        // the box; this is not that.
        //
        // THE MODIFIER IS ALWAYS APPLIED - only its parameters change, exactly as `RingFace` does it - so the
        // view's structural identity never changes and `ViewfinderView` is never remounted (which would
        // restart the AV session).
        //
        // Cut from `normalisedFaceAngle(.camera)` against `RingFace.foldRamp`, the SAME angle `faceOnStage`
        // cuts on and the same ramp `RingFace` folds on, so the frame gate, the fold and the mount decision
        // cannot disagree.
        let fold = min(1, abs(normalisedFaceAngle(.camera)) / RingFace.foldRamp)

        // CAMERA — ring index 0, the channel's origin, and the ROOT of this body. Its veil is NOT a screenshot:
        // `drawHierarchy` returns black over a hardware video preview layer, which is precisely why the shipped
        // freeze is built from `model.displayImage` instead. So the camera keeps the frame-based freeze that
        // already works, and only the two ordinary UIKit/SwiftUI surfaces are screenshotted.
        ViewfinderView(model: model, queue: queue, settings: settings)
            .frame(width: fold > 0 ? glass.width : nil,
                   height: fold > 0 ? glass.height : nil)
            // The camera's own veil, applied BEFORE `RingFace` so it turns with the wall it covers, and PINNED
            // BY SIZE exactly like every other veil (see `wall`). It now sits AFTER the declared frame above, so
            // during a turn it centres on the declared 874 rather than on a 778 primary — the 14pt veil/live
            // misregistration goes with it. NO `.ignoresSafeArea()` here — this file bans it by name for this
            // view twice over: it collapsed the live Viewfinder root in build 954 and fed a `deviceScreenSize`
            // <-> `overlay.frame` feedback hang, and `ViewfinderView`'s own root reader writes its safe area
            // back UNGUARDED. A flexible view inside a FIXED frame full-bleeds without ever touching the safe
            // area, and it keeps this veil the same literal size as the other two so the dissolve stays in
            // register.
            .overlay {
                if veilMounted {
                    cameraFreeze
                        .frame(width: glass.width, height: glass.height)
                        // Same wall tag the two heavy walls carry, mounted at the same layer — after the pin,
                        // before `RingFace` — so all three faces label themselves identically. DEBUG only.
                        .overlay(alignment: .topLeading) { veilTag(.camera) }
                        .opacity(wallVeil)
                        .allowsHitTesting(false)
                }
            }
            // The GLASS PROBE's `pre` / `post` legs USED TO BRACKET THIS MODIFIER, which made them a
            // rotation-path-only instrument: the shipped slide path was never probed, so the two paths could
            // never be compared like for like and no reading could be attributed to `RingFace` rather than to
            // the ring in general. They now bracket the shared transition `Group` in `body`, above BOTH
            // transition bodies, exactly as `channelTrace` already does. See `glassProbeReader`.
            .modifier(RingFace(angle: faceAngle(.camera), apothem: apothem,
                               perspective: RingRotation.perspective))
            // The two heavy walls ride ON the camera rather than beside it in a sized stack. Each `wall` pins
            // itself to `glass`, so neither can inherit a collapsed camera measurement; the shared clip keeps a
            // wall swinging past 90 degrees from painting outside the window.
            .overlay {
                ZStack {
                    if faceOnStage(.lightTable) {
                        wall(.lightTable, apothem: apothem, glass: glass,
                             veil: { snapshotVeil(.lightTable) }) { lightTablePanel }
                    }
                    if faceOnStage(.stream) {
                        wall(.stream, apothem: apothem, glass: glass,
                             veil: { snapshotVeil(.stream) }) { streamPanel }
                    }
                }
                .frame(width: glass.width, height: glass.height)
                .clipped()
            }
            // The beans ride flat on top and never tilt with the walls they steer — EXCEPT while a veil is up,
            // when they are hidden. Each snapshot was taken from the live screen and therefore already HAS that
            // surface's beans painted into it; leaving the real ones mounted too would show two sets during every
            // turn, one rotating away with its wall and one standing still. Hiding the live pair also means the
            // beans travel with their own surface, which is what the physical model implies. They come back with
            // the dissolve.
            //
            // THE BEAN A FINGER IS HOLDING IS THE EXCEPTION, on both counts. It now OWNS the turn (the edge
            // strips are gone), so it must stay visible for its own rotation — otherwise the thing under the
            // thumb vanishes the moment it starts working. And it must keep hit-testing: the first turn tick
            // raises `veilMounted`, and an unqualified `allowsHitTesting(!veilMounted)` would pull hit-testing
            // out from under the live gesture and can cancel the drag mid-flight.
            .overlay {
                edgeAffordances
                    .frame(width: glass.width, height: glass.height)
                    .opacity(dragStartAngle != nil ? 1 : 1 - wallVeil)
                    .allowsHitTesting(!veilMounted || dragStartAngle != nil)
            }
            // The DEBUG channel trace USED TO MOUNT HERE, which meant it only ever existed while the channel
            // was armed — so the shipped slide path was never instrumented at all and every glass number ever
            // read off this screen came from the rotation path. It now mounts on the shared `Group` in `body`,
            // above BOTH transition bodies, so the same numbers can be read on either. See `channelTrace`.
    }

    /// ONE LEG OF THE GLASS PROBE — a layout-transparent `GeometryReader` that publishes its own
    /// `frame(in: .global)` into `model.glassProbe[key]`, its own `safeAreaInsets` into
    /// `model.glassProbeInsets[key]`, and does nothing else.
    ///
    /// THE INSETS ARE HALF THE READING. A frame says how big the region is; the insets say how much of the
    /// glass that point in the chain still has LEFT TO GIVE. Together they separate "this leg was handed a
    /// smaller region" from "this leg was handed the full glass and something below it is inset" — which is
    /// the distinction the remaining defect turns on.
    ///
    /// It is only ever used as a `.background`, which is proposed its primary's size and cannot alter it, so
    /// mounting a leg cannot move the thing it is measuring. It writes ONLY to `glassProbe` /
    /// `glassProbeInsets`, dictionaries no product code reads — they are not, and must not become, a second
    /// source of layout truth alongside `model.deviceScreenSize` / `model.deviceSafeArea`.
    ///
    /// In RELEASE it compiles down to a bare `Color.clear`, so the probe is a DEBUG-only instrument while the
    /// `.background(...)` call sites stay unconditional (a `#if` cannot sit mid-chain between two modifiers).
    @ViewBuilder
    private func glassProbeReader(_ key: String) -> some View {
        #if DEBUG
        GeometryReader { proxy in
            Color.clear
                .onAppear {
                    model.glassProbe[key] = proxy.frame(in: .global)
                    model.glassProbeInsets[key] = proxy.safeAreaInsets
                }
                .onChange(of: proxy.frame(in: .global)) { _, new in model.glassProbe[key] = new }
                .onChange(of: proxy.safeAreaInsets) { _, new in model.glassProbeInsets[key] = new }
        }
        #else
        Color.clear
        #endif
    }

    #if DEBUG
    /// THE CHANNEL TRACE — an instrument for the right-edge turn defect, not a fix for it.
    ///
    /// The report: dragging from the camera's RIGHT edge (finger travelling LEFT, so `ringAngle` DECREASING)
    /// makes all three surfaces appear side by side in what looks like one flat plane, while the LEFT edge turns
    /// correctly. Analysis rules out the obvious explanation — three walls mounted at once needs about 150° of
    /// travel and a full-width swipe carries only ~115°, so that state is not reachable in a single drag from the
    /// camera seat. We therefore do not yet know what is on screen, and the two live hypotheses (a rear-facing
    /// camera face, since `rotation3DEffect` is double-sided and the camera wall is mounted unconditionally; or a
    /// veil that is not actually covering) are exactly what these numbers separate.
    ///
    /// It MEASURES ONLY. No back-face cull and no change to the perspective constant — altering the geometry now
    /// would corrupt the reading being taken.
    ///
    /// THE GLASS BLOCK is a second, separate measurement, and it is FOUR-SIDED ON PURPOSE. The layout defect it
    /// exists for has now survived four attempts, all aimed at explaining a single reported height (the ring
    /// path reads `402x792` against a glass that truly is `402x874`). A FIFTH ROW, `wall`, was added with the
    /// declared-camera fix: it is the first thing ever to measure a heavy wall's own on-glass ORIGIN.
    ///
    /// PERSPECTIVE PROJECTION WAS ON THAT REFUTED LIST AND THE REFUTATION WAS WRONG — it is written out here
    /// because it is exactly the kind of wrong note that cost four diagnoses. The note said a projection is
    /// isotropic, so it would have taken the width to 364 as well; the width read 402, so projection was out.
    /// The projection IS isotropic and it DID move the width — to 450, not 364. It MAGNIFIES, it does not
    /// shrink: `rotation3DEffect` applies its perspective divide about the anchor REGARDLESS OF ANGLE, so a
    /// face displaced to `anchorZ` was blown up by 1/(1 - apothem*perspective/height) = 1.1203 while sitting
    /// perfectly still (402x778 rendered as 450x872, confirmed against the device to sub-point accuracy on all
    /// four numbers). The reasoning went wrong because the row it was reasoned from is a COMPOSITE: `rdr` takes
    /// its ORIGIN from the raw probe but its SIZE and INSETS from `deviceScreenSize` / `deviceSafeArea`, so it
    /// presented as "82pt of height lost, zero width" — a shape no isotropic projection can produce, because it
    /// is not one measurement. `RingFace` now fades both depth terms in with the turn, so a settled face is the
    /// exact identity and this mechanism is genuinely out rather than wrongly excluded.
    ///
    /// The other two are still refuted as written: a fixed `.frame` around `ViewfinderView` (removing it moved
    /// the reading by one point, 791 -> 792) and an ancestor eating the safe area (that predicts 778, or
    /// 812/840/796 for the partial variants). There is no literal 82 anywhere in the app. So the trace stops
    /// trying to explain the number and instead LOCALISES it, by printing the frame at four points in the
    /// chain, each WITH ITS ORIGIN:
    ///
    ///     win   <x>,<y>  <W>x<H>  <top>/<bottom>/<leading>/<trailing>   the WINDOW's own bounds + insets
    ///     pre   <x>,<y>  <W>x<H>  <top>/<bottom>/<leading>/<trailing>   INSIDE the shared transition `Group`
    ///     post  <x>,<y>  <W>x<H>  <top>/<bottom>/<leading>/<trailing>   OUTSIDE it, past every shared modifier
    ///     wall  <x>,<y>  <W>x<H>  <top>/<bottom>/<leading>/<trailing>   a heavy wall's OWN frame, inside `wall`
    ///     rdr   <x>,<y>  <W>x<H>  <top>/<bottom>/<leading>/<trailing>   ViewfinderView's own root reader
    ///
    /// THE ORIGIN IS THE LOAD-BEARING NEW INFORMATION. Every previous reading was size-only, which cannot tell a
    /// region that starts 82pt lower from one that ends 82pt higher — and that distinction decides whether the
    /// height deficit and the sitting-too-low shutter are ONE bug or TWO. All five rects live in the same
    /// `.global` space, so the origins subtract by eye.
    ///
    /// ALL ROWS CARRY INSETS. `pre` / `post` used to print none, which left the plate unable to say whether a
    /// leg was handed a smaller region or was handed the full glass with something below it inset — the same
    /// ambiguity that let a composite row be read as a single measurement (see above). The insets say how much
    /// of the glass each point in the chain still has LEFT TO GIVE.
    ///
    /// `wall` IS THE ONLY ROW MEASURED INSIDE A ROTATING FACE, and it is dashes until a heavy wall is on stage,
    /// which off the channel is most of the time. Arithmetic predicts it sits 14pt low (a 874-tall frame centred
    /// in a 778@62 primary); this row is what confirms or kills that. It reports whichever of the two walls laid
    /// out last — they are the same construction, so either answers the question.
    ///
    /// `pre` / `post` ALSO MOUNT ON BOTH PATHS NOW, on the shared `Group` alongside this plate, for the reason
    /// this plate moved there: hung off `rotatingBody` they measured only the rotation path, so nothing they
    /// reported could be attributed to the channel rather than to the ring at large. On the shipped slide path
    /// they report the untransformed rect, which is exactly the comparison wanted.
    ///
    /// `win` cannot be perturbed by anything in the view tree (see `DeviceGlass`); the other three can, and
    /// `rdr` is the value every prior diagnosis was built on. `pre` and `post` come from `glassProbe` /
    /// `glassProbeInsets`, diagnostic-only dictionaries no product code reads, and each of those two rows is
    /// ONE measurement taken in ONE pass by ONE reader. The `rdr` row is a COMPOSITE and is spelled out so
    /// nobody reads it as one rect: its ORIGIN is the probe's raw global origin, while its SIZE and INSETS are
    /// the values `adoptDeviceGlass` actually published — i.e. what every consumer in the app lays out against.
    ///
    /// Reading the four side by side is the whole point, so they are formatted by ONE function and can differ
    /// only in their numbers. Nothing DERIVED is printed — no difference, no verdict. Judging a fix against a
    /// derived figure on screen is exactly how a wrong value gets tuned until it looks right, and this
    /// instrument has to stay incapable of that.
    ///
    /// THE ROTATION ROWS (seat/angles/veil) NOW MOUNT UNCONDITIONALLY, and that is part of the instrument. They
    /// used to be gated on `rotationArmed`, which made the plate ~86pt tall on the rotation path and ~40pt tall
    /// on the shipped slide path — the two paths whose glass readings differ by 82pt. An overlay should not
    /// inset its base, but this file carries documented precedent for overlays perturbing THIS EXACT VIEW, so
    /// making the plate identical on both paths costs nothing and excludes the instrument itself as a suspect.
    /// Off the channel those three rows read as resting values; each is suffixed `[idle]` so a resting number is
    /// never mistaken for live rotation state.
    ///
    /// Every angle comes from `normalisedFaceAngle`, the same call `faceOnStage` cuts on, so the trace and the
    /// mount decision cannot disagree. `M` means that wall is mounted; `-` means it is not. The camera carries
    /// `M*` because it is mounted UNCONDITIONALLY — it is the one face that can be drawn rear-facing, so its
    /// mount flag says nothing and the star is there to stop anyone reading it as evidence.
    ///
    /// Presented in `ShellRenderReadout`'s idiom (small monospaced text on a dark rounded plate), and parked
    /// clear of both the status bar and the home indicator so a screenshot catches all of it.
    @ViewBuilder
    private var channelTrace: some View {
        let start = dragStartAngle.map { String(format: "%.1f", $0) } ?? "-"
        let window = DeviceGlass.current()
        // Marks the three rotation rows as RESTING values while the channel is not armed. They mount either
        // way so the plate is the same height on both transition paths (see the note above); the suffix is
        // what stops a resting angle being read as a live one.
        let idle = rotationArmed ? "" : "  [idle]"
        VStack(alignment: .leading, spacing: 2) {
            Text("seat \(traceName(surface))   start \(start)   angle \(String(format: "%.1f", ringAngle))\(idle)")
            Text("cam \(traceFace(.camera))*  lt \(traceFace(.lightTable))  str \(traceFace(.stream))\(idle)")
            Text("veil \(veilMounted ? "mounted" : "off") \(String(format: "%.2f", wallVeil))\(idle)")
            Text(traceGlassRow("win", origin: window == nil ? nil : CGPoint.zero,
                               size: window?.size, safeArea: window?.safeArea))
            Text(traceGlassRow("pre", origin: model.glassProbe["pre"]?.origin,
                               size: model.glassProbe["pre"]?.size,
                               safeArea: model.glassProbeInsets["pre"]))
            Text(traceGlassRow("post", origin: model.glassProbe["post"]?.origin,
                               size: model.glassProbe["post"]?.size,
                               safeArea: model.glassProbeInsets["post"]))
            Text(traceGlassRow("wall", origin: model.glassProbe["wall"]?.origin,
                               size: model.glassProbe["wall"]?.size,
                               safeArea: model.glassProbeInsets["wall"]))
            Text(traceGlassRow("rdr", origin: model.glassProbe["rdr"]?.origin,
                               size: model.deviceScreenSize, safeArea: model.deviceSafeArea))
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.72)))
        .padding(.top, model.deviceSafeArea.top + 52)
        .allowsHitTesting(false)
        .accessibilityIdentifier("ring-channel-trace")
    }

    /// One glass row of the trace: `<tag>  <x>,<y>  <W>x<H>  <top>/<bottom>/<leading>/<trailing>`, rounded to
    /// whole points and padded into fixed-width cells so the rows line up vertically under each other.
    /// ALL FIVE rows (`win` / `pre` / `post` / `wall` / `rdr`) are built here, by this one function, so the
    /// readings can differ only in their numbers and never in their shape — a human comparing them at a glance
    /// is the entire value of printing them together.
    ///
    /// EVERY FIELD IS OPTIONAL and prints as dashes when absent, rather than as a stand-in number. `win` has no
    /// origin of its own to report because SwiftUI's `.global` space IS the window's coordinate space, so its
    /// origin is `0,0` by definition rather than by measurement — it is passed explicitly for that reason, and
    /// goes to dashes along with the rest of the row when `DeviceGlass` refuses to read. `pre` / `post` now
    /// carry a safe area of their own: a `.background` reader reports its primary's FRAME, which says nothing
    /// about how much inset that point in the chain still has left, so the two are printed together. A row that
    /// has not been measured yet says so.
    private func traceGlassRow(_ tag: String, origin: CGPoint?, size: CGSize?, safeArea: EdgeInsets?) -> String {
        let originCell = origin.map { "\(traceInt($0.x)),\(traceInt($0.y))" } ?? "-,-"
        let sizeCell = size.map { "\(traceInt($0.width))x\(traceInt($0.height))" } ?? "-x-"
        let insetCell = safeArea.map {
            "  \(traceInt($0.top))/\(traceInt($0.bottom))/\(traceInt($0.leading))/\(traceInt($0.trailing))"
        } ?? ""
        return traceCell(tag, 6) + traceCell(originCell, 10) + traceCell(sizeCell, 10) + insetCell
    }

    /// One rounded whole-point number for the trace. NON-FINITE READINGS PRINT AS `?` rather than crash: a
    /// `GeometryReader` can hand back an infinite or NaN dimension in transient states, and `Int(_:)` traps on
    /// both. This is an instrument reporting that it could not read a number, not a fallback substituting a
    /// plausible one for it.
    private func traceInt(_ value: CGFloat) -> String {
        value.isFinite ? "\(Int(value.rounded()))" : "?"
    }

    /// Left-aligns one trace field into a fixed-width cell, so the four glass rows form readable columns in the
    /// plate's monospaced font. Never truncates — an over-long field pushes its row out of alignment rather than
    /// losing a digit, because a wrong number read off this plate is exactly the failure mode it exists to stop.
    private func traceCell(_ text: String, _ width: Int) -> String {
        text.count >= width ? text + " " : text.padding(toLength: width, withPad: " ", startingAt: 0)
    }

    /// One face's cell in the trace: its normalised angle plus whether that wall is currently mounted. The
    /// camera's mount test is spelled out as the literal `true` `rotatingBody` uses, rather than
    /// `faceOnStage(.camera)`, so the trace reports what is ACTUALLY mounted and not what would be.
    private func traceFace(_ s: Surface) -> String {
        let mounted = (s == .camera) ? true : faceOnStage(s)
        return String(format: "%.1f %@", normalisedFaceAngle(s), mounted ? "M" : "-")
    }

    /// Short, fixed-width-ish surface labels for the trace. Deliberately local to the instrument — these are not
    /// user-facing names and must not drift into anything Carl reads in the product.
    private func traceName(_ s: Surface) -> String {
        switch s {
        case .camera:     return "cam"
        case .lightTable: return "lt "
        case .stream:     return "str"
        }
    }
    #endif

    /// DEBUG ONLY — a wall's own name, baked into that wall's VEIL so it turns with the face it belongs to.
    ///
    /// The one thing the geometry cannot settle from a screenshot is WHICH visible panel is which wall. Every
    /// other instrument in this file reports from outside the channel — `channelTrace` is a flat plate pinned to
    /// the glass, and it can say a face is at -47 degrees without saying which sliver on screen that face IS. So
    /// this rides INSIDE the veil, ahead of `RingFace`: it tilts, skews and slides with its own wall, and a tag
    /// leaning left with the panel under it is unambiguous about what it labels. A tag that did not rotate with
    /// its wall would be worthless for this — it would just be more chrome floating over the window.
    ///
    /// Top-leading so it marks the corner the projection moves MOST, and the same `traceName` labels the plate
    /// prints, so the two instruments cannot disagree about what to call a face. Empty in RELEASE, and hit-testing
    /// off in both, so it can never take a turn from the beans it is there to explain.
    @ViewBuilder
    private func veilTag(_ s: Surface) -> some View {
        #if DEBUG
        Text(traceName(s).trimmingCharacters(in: .whitespaces))
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundStyle(.black)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(.white))
            .padding(6)
            .allowsHitTesting(false)
        #else
        EmptyView()
        #endif
    }

    /// One wall of the channel: the live surface with its VEIL laid over the top, seated on the rod.
    ///
    /// The veil is what the eye actually sees for the whole turn — a still of that surface. The live view stays
    /// mounted underneath so its mount cost is paid DURING the rotation rather than at the landing (remounting
    /// `LightTableView` on arrival is the stutter this whole area has been fighting), but nothing about its
    /// on-screen geometry matters while it is covered. That is the point Carl made and it is the load-bearing
    /// simplification here: we are no longer trying to keep two full-bleed surfaces laying out correctly at once,
    /// which is what collapsed the Stream to a column in build 948 and letterboxed the camera in 954. If a covered
    /// surface collapses mid-turn, nobody sees it; the veil is a flat `Image` at the true glass size and a flat
    /// image has never been the thing that breaks.
    ///
    /// On landing the veil dissolves and the live, settled view is revealed.
    ///
    /// USED FOR THE STREAM AND THE LIGHT TABLE ONLY. The camera is no longer built here: it is `rotatingBody`'s
    /// unconstrained ROOT, because a fixed `.frame` consumes the safe area and pushed its bottom control cluster
    /// down onto the glass edge. It carries this exact construction inline instead — veil pinned by size, then
    /// `RingFace` — so the two paths stay visually identical; only the layout parent differs.
    @ViewBuilder
    private func wall<Live: View, Veil: View>(_ s: Surface,
                                              apothem: CGFloat,
                                              glass: CGSize,
                                              @ViewBuilder veil: () -> Veil,
                                              @ViewBuilder live: () -> Live) -> some View {
        ZStack {
            live()
            if veilMounted {
                veil()
                    .frame(width: glass.width, height: glass.height)
                    // The wall's own name, laid on the veil AFTER the pin so it marks the corner of the glass-true
                    // face rather than of an aspect-filled still, and BEFORE `RingFace` so it turns with the wall
                    // it names. DEBUG only — see `veilTag`.
                    .overlay(alignment: .topLeading) { veilTag(s) }
                    .opacity(wallVeil)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: glass.width, height: glass.height)
        // THE `wall` LEG OF THE GLASS PROBE — the only thing that has ever measured a heavy wall's OWN
        // on-glass origin. It PREDICTED these two sit 14pt low: they are `.frame`d to 874 and centred inside a
        // 778@62 primary, and (62 + 778/2) - 874/2 = 14.0 exactly. THAT IS NOW MEASURED, NOT ARITHMETIC — the
        // face centre reads at global y=451 rather than the 437 a full-glass face would give, and `pre`/`post`
        // both report origin 0,14 with 14/0/0/0 still left to give. Prediction and device agree to the point.
        //
        // AND IT IS INERT DURING A TURN, which is why nothing here moves to correct it: a turning wall spans
        // roughly y -82 to 984 against an 874-tall window, so it over-covers the glass at BOTH ends and the 14pt
        // is absorbed by that overhang. The number is real; it has nowhere to show.
        //
        // Mounted INSIDE `wall` so it reads this frame rather than the shared transition `Group`'s; a
        // `.background` is proposed its primary's size and cannot change it, so the leg is layout-transparent.
        // If both walls are on stage the last to lay out wins the key — fine, we only need the origin's
        // magnitude.
        .background(glassProbeReader("wall"))
        .modifier(RingFace(angle: faceAngle(s), apothem: apothem, perspective: RingRotation.perspective))
    }

    // MARK: - Turning the channel with a finger — ON THE BEANS
    //
    // THE TURN LIVES ON THE BEAN, NOT ON THE GLASS. It began as two invisible 32pt strips down the screen edges,
    // riding above the beans so a drag that started on a bean was taken by the strip. Carl's call retired them:
    // only the beans respond to a drag, and each bean must still respond to a plain tap. So the whole gesture
    // collapses into the ONE `DragGesture` `PeanutHandle` already had for its vertical reposition, which now
    // latches to an axis and reports horizontal travel here. Nothing else changed hands: the tap and the
    // double-tap reset are attached OUTSIDE that drag and are untouched, which is what keeps them alive.
    //
    // WHAT A BEAN TURN MEANS. The old strip drag was "grab the channel and turn it 1:1 with the screen", so its
    // scale was a glass width to a step. A bean drag is "flick the tab sideways" and a thumb on a 33pt tab pinned
    // to the screen edge has nothing like a screen width of room — hence `beanTurnTravel`, a taste value Carl
    // tunes, not a derived one.
    //
    // A BEAN ONLY TURNS TOWARD ITS OWN DESTINATION. `neighbour(of:turningPositive:)` already makes an inward drag
    // land on the same room that bean's TAP opens, on all six beans, with no sign flip and no per-edge special
    // case. The clamp in `beanTurnDelta` then DISCARDS travel pointing the other way. That is not tidiness: at
    // this travel scale one degree is ~1.3pt, so without it a thumb rolling off a bean it meant to tap could
    // satisfy the fling shortcut and navigate — and a roll the WRONG way would open a room the user never asked
    // for. The outward direction is unreachable by distance anyway (the bean's hit region is ~33pt pinned to the
    // edge, against a commit threshold of ~51pt), so the clamp costs nothing real.
    //
    // THE LIGHT TABLE KEEPS ITS FILMSTRIP. The strips used to take the outermost 32pt down each side away from
    // the film, which was a real if narrow cost. Confining the turn to the beans hands that band back — the only
    // thing that now owns a horizontal drag on any surface is the ~33pt of visible bean itself.

    /// Live tick of a bean turn: seat the channel where the finger has carried it.
    ///
    /// `sign` is the direction this bean's OWN destination lies round the channel (+1 when turning `ringAngle`
    /// POSITIVE seats it) — see `beanTurnSign`. The FIRST tick to arrive here is already past the 40pt horizontal
    /// dead zone, which is deliberate: the seed below photographs the whole window (`captureWall` is a
    /// synchronous full-window `drawHierarchy` on the main thread) and drops the veils over every surface, and a
    /// near-tap that tripped that would read as a full-screen flash for nothing.
    private func beanChannelTurnChanged(_ translationWidth: CGFloat, sign: Double) {
        // First move of this turn: photograph the wall we are on and raise the veils, exactly as a tap-driven
        // turn does — from here on the channel is turning and nothing live is on show.
        if dragStartAngle == nil {
            dragStartAngle = ringAngle
            captureWall(surface)
            veilMounted = true
            wallVeil = 1
        }
        guard let start = dragStartAngle else { return }
        // NOT animated: this is the finger's own position, frame by frame.
        ringAngle = start + beanTurnDelta(translationWidth, sign: sign)
    }

    /// Release of a bean turn: commit to the next wall, or rock back to the one we started on.
    private func beanChannelTurnEnded(translationWidth: CGFloat, predictedWidth: CGFloat, sign: Double) {
        guard let start = dragStartAngle else { return }
        // CLEARED FIRST, before anything that animates or navigates. `settleBackChannel` writes only
        // `ringAngle`/`wallVeil`/`veilMounted`, so a value stranded here would skip the NEXT turn's seed and let
        // all three surfaces rotate live and unveiled — see `dragStartAngle`.
        dragStartAngle = nil
        // Travel read off the CLAMPED angle, not off the raw translation: both clamps have already been applied
        // to it, so the commit test measures what the user actually SAW the channel do.
        let travelled = ringAngle - start
        let flung = abs(predictedWidth) > RingRotation.flingDistance
        let committed = abs(travelled) > RingRotation.step * RingRotation.commitFraction
            || (flung && abs(travelled) > RingRotation.flingFloor)
        guard committed else { settleBackChannel(); return }
        // Commit through the SAME path a bean tap uses, so the Light Table still gets its glass-freeze /
        // preview-pause / deferred-camera-stop ceremony and the orientation gate still fires. `cross`
        // routes LT to `openLightTable`; `turnChannel` sees the veils already up and does not re-capture.
        // `travelled` is direction-clamped, so this always resolves to this bean's own destination.
        cross(to: neighbour(of: surface, turningPositive: travelled > 0))
    }

    /// A cancelled bean turn (the system took the touch away — a call, a notification, a competing recogniser).
    /// Rocks the channel back exactly as a too-short release does. Mirrors the release path's ordering: the start
    /// angle is cleared BEFORE the settle, never after.
    private func cancelChannelTurn() {
        guard dragStartAngle != nil else { return }
        dragStartAngle = nil
        settleBackChannel()
    }

    /// How far, in degrees, a bean drag of `translationWidth` has turned the channel — the ONE expression both
    /// clamps live in, so they compose instead of fighting.
    ///
    /// DIRECTION FIRST: travel pointing away from this bean's own destination is discarded outright, so a thumb
    /// rolling the wrong way off a bean contributes zero rather than turning toward a room the user did not ask
    /// for. THEN MAGNITUDE: never more than ONE step either way. A device trace caught `angle -720.0` while
    /// seated on the camera — six accumulated steps — because the assignment was unbounded; a single drag can
    /// only ever be worth one step, and anything past that is the ring winding up with nowhere to go.
    private func beanTurnDelta(_ translationWidth: CGFloat, sign: Double) -> Double {
        let towardDestination = sign > 0 ? max(translationWidth, 0) : min(translationWidth, 0)
        let degrees = Double(towardDestination / RingRotation.beanTurnTravel) * RingRotation.step
        return min(max(degrees, -RingRotation.step), RingRotation.step)
    }

    /// Which way round the channel this bean's destination lies: +1 when turning `ringAngle` POSITIVE seats it,
    /// -1 when negative. Derived from `neighbour` itself rather than from the edge the bean sits on, so the
    /// direction clamp and the commit can never disagree — and a bean re-pointed at a different destination
    /// re-derives its own sign instead of inheriting a hard-coded left/right rule.
    private func beanTurnSign(from s: Surface, to destination: PeanutHandle.Destination) -> Double {
        neighbour(of: s, turningPositive: true) == ringSurface(destination) ? 1 : -1
    }

    /// The `Surface` a bean's destination glyph points at. `PeanutHandle.Destination` is the handle's own
    /// presentation enum (it drives the glyph) and deliberately does not know about the shell's `Surface`; this
    /// is the one place the two are married.
    private func ringSurface(_ d: PeanutHandle.Destination) -> Surface {
        switch d {
        case .camera:     return .camera
        case .stream:     return .stream
        case .lightTable: return .lightTable
        }
    }

    /// The wall one step round from `s`. `ringAngle` is `-ringIndex · 120`, so turning it POSITIVE walks the index
    /// DOWN — camera to Stream to Light Table and back to camera — and negative walks it up.
    private func neighbour(of s: Surface, turningPositive: Bool) -> Surface {
        let step = turningPositive ? -1 : 1
        let idx = ((s.ringIndex + step) % 3 + 3) % 3
        return Surface.allCases.first { $0.ringIndex == idx } ?? s
    }

    /// A finger-turn that did not travel far enough: rock the channel back to the wall it started on and dissolve.
    /// `surface` never changed, so nothing downstream needs telling.
    private func settleBackChannel() {
        withAnimation(ringReduceMotion ? RingRotation.reduceMotionAnimation : RingRotation.settle,
                      completionCriteria: .removed) {
            ringAngle = ringTarget(surface)
        } completion: {
            withAnimation(.easeOut(duration: RingRotation.dissolve), completionCriteria: .removed) {
                wallVeil = 0
            } completion: {
                // `veilSource` retires WITH the mount: it vouches for the still that is coming down, and a
                // source outliving its veils would vouch for the next turn's stills, which nobody took yet.
                veilMounted = false
                veilSource = nil
            }
        }
    }

    /// The cached still for a surface — the screen it painted as we turned away from it, and ONLY when this turn
    /// is the one that photographed it. Black otherwise: on a first visit there is genuinely nothing to show, and
    /// a black wall dissolving into the real thing is honest. Black is also what that surface's own empty state
    /// looks like, so the first turn reads as the room being dark rather than as a missing asset.
    ///
    /// GATED ON `veilSource` because a cached still that is not this turn's is a LIE, not a stale nicety.
    /// `captureWall` only ever photographs the surface being DEPARTED and early-returns for the camera, so
    /// turning camera → Light Table captures nothing and the Light Table's entry in `wallSnapshots` is whatever
    /// it painted the last time we LEFT it — one full visit old. Ungated, an incoming wall wore the photo it was
    /// focused on last visit, which on device reads as a live view showing the wrong thing.
    @ViewBuilder
    private func snapshotVeil(_ s: Surface) -> some View {
        if s == veilSource, let shot = wallSnapshots[s] {
            Image(uiImage: shot)
                .resizable()
                .scaledToFill()
                .clipped()
        } else {
            Color.black
        }
    }

    /// A face's angle to the glass: its seat on the channel (`ringIndex · 120`) carried round by the live
    /// rotation. 0 means square-on in the window.
    private func faceAngle(_ s: Surface) -> Double {
        Double(s.ringIndex) * RingRotation.step + ringAngle
    }

    /// A face's angle to the glass NORMALISED to ±180 — "how far off square-on", symmetric however many laps
    /// `ringAngle` has accumulated. The SINGLE definition of that number: `faceOnStage` cuts on it and the DEBUG
    /// channel trace prints it, so the figure on screen is provably the figure the mount decision used. A trace
    /// that normalised independently could agree with the decision by accident and mislead the next diagnosis.
    private func normalisedFaceAngle(_ s: Surface) -> Double {
        let a = faceAngle(s).truncatingRemainder(dividingBy: 360)
        return a > 180 ? a - 360 : (a < -180 ? a + 360 : a)
    }

    /// Is this face turned far enough toward the glass to be worth mounting? Just under 90°, so a settled ring
    /// mounts exactly ONE heavy surface — the property that keeps a resting ring identical to the shipped path.
    private func faceOnStage(_ s: Surface) -> Bool {
        abs(normalisedFaceAngle(s)) < RingRotation.visibilityCutoff
    }

    /// Screenshot the surface currently filling the glass, so it can veil its wall on the way round.
    ///
    /// Taken from the key window rather than re-rendered from the view tree: `ImageRenderer` would re-run the
    /// SwiftUI body offscreen, which misses async-loaded photos and anything drawn by a layer the view does not
    /// own, and costs a full re-render. `drawHierarchy(afterScreenUpdates: false)` composites what is already on
    /// screen — the true last-known screen, chrome and all, which is correct: the beans belong to the wall they
    /// sit on and should rotate away with it.
    ///
    /// Returns nil rather than a blank image when there is no key window, so `snapshotVeil` falls back to black
    /// instead of caching a white rectangle. Never captures the camera — see `wallSnapshots`.
    ///
    /// STAMPS `veilSource` FIRST, before the camera early-return, because the stamp is about the whole veil set
    /// and not about this screenshot: it records which wall the veils now up were sourced from, so every OTHER
    /// wall shows black instead of a still from a previous visit (see `veilSource`). The camera is correctly
    /// stamped on its way out even though nothing is photographed — its veil is `cameraFreeze`, built from the
    /// live `model.displayImage`, which is genuinely current.
    @MainActor
    private func captureWall(_ s: Surface) {
        veilSource = s
        guard s != .camera else { return }
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow }), window.bounds.width > 1 else { return }
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        wallSnapshots[s] = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
    }

    /// The horizontal offset (points) for an OVERLAY surface on the SHIPPED SLIDE path:
    ///   - When that overlay is the active surface, it sits centred over the camera (0).
    ///   - Otherwise it parks one screen off its ring side: the Stream off the LEFT (`-screenW`), the Light
    ///     Table off the RIGHT (`+screenW`).
    /// `screenW` is passed in per-pass (true glass when injected, else the reader) so it re-resolves on rotation.
    ///
    /// The `dragTranslation` term is DEAD since D4 — it is always 0, so this reduces to the two cases above and
    /// the animated `surface` flip in `cross`/`wrap` does all the moving. Retained only so reviving the
    /// cross-drag stays a one-line change; see `dragTranslation`.
    private func overlayOffset(for s: Surface, screenW: CGFloat) -> CGFloat {
        if surface == s { return dragTranslation }            // active overlay: centred (+ live drag)
        let parked: CGFloat = (s == .stream) ? -screenW : screenW   // Stream off LEFT, Light Table off RIGHT
        return parked + dragTranslation                       // incoming surface tracks the finger
    }

    // MARK: - Camera freeze (the cross-drag collapse fix)

    /// A SHARP, full-bleed freeze of the last live camera frame, laid at the base of the in-play overlay so the
    /// (device-only) collapsing `ViewfinderView` base is covered while a surface is partly on screen during a
    /// cross-drag. A plain `Image` of the already-obscured `displayImage` — full-bleeds correctly (the collapse
    /// is specific to `ViewfinderView`'s internal geometry, never a bare Image) and matches the camera's own
    /// `scaledToFill` framing, so the swap to/from the live camera at rest is seamless. Black when there is no
    /// frame yet (the same fail-soft the camera shows).
    @ViewBuilder
    private var cameraFreeze: some View {
        // NON-INFLATING (build 960): the layout size is a flexible `Color` that fills the (correctly-sized)
        // overlay; the frozen frame rides as a CLIPPED overlay on top, so `scaledToFill` can fill without its
        // scaled-up size becoming the layout size. The earlier version used `Image…scaledToFill…ignoresSafeArea`
        // directly, whose layout size ballooned to the scaled image (~655pt on a 402pt screen) and corrupted the
        // whole ring overlay — handles flew off-edge, surfaces spilled. NO `ignoresSafeArea` here: the overlay
        // layer is already pinned to the device-true screen, so a flexible `Color` covers it edge to edge.
        //
        // At rest on Light Table, skip the live-frame `Image` entirely — the camera is stopped on LT open
        // and its last obscured frame is already a stable freeze, so there is nothing new to paint. Mid-drag
        // still needs the freeze so the collapsing camera base stays covered while a surface is partly on screen.
        Color.black
            .overlay {
                let showFreezeImage = surface != .lightTable || dragTranslation != 0
                // A plain SNAPSHOT read — this body deliberately does not observe `model.livePreview`
                // (AF99c). That is exactly the semantics the name already promises: a FREEZE of the last
                // frame, re-read whenever `surface` / `dragTranslation` re-evaluate this body, which is
                // every moment it matters (drag start, surface change).
                if showFreezeImage, let frame = model.livePreview.displayImage {
                    Image(decorative: frame, scale: 1, orientation: .up)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
    }

    // MARK: - Stream surface (overlay, ring index 0 — parks off the LEFT)

    /// PURE Stream CONTENT — no edge overlays (the handles + cross-drag now ride on the shared `edgeAffordances`
    /// layer above the clip). Mounts a fresh `StreamView` bound to the HOISTED, long-lived `StreamViewModel`
    /// (Task A) so leaving + returning reuses the same filters AND decrypted-photo cache (no re-list /
    /// re-decrypt). The back handle is wired to slide the shell home to the camera (the ring's
    /// `externalStreamBack`). The model is built by the production `ProductionStreamClient.liveStreamClient()`
    /// factory (live relay + `Backend.crypto`, no pocket seed) — see `StreamHolder`.
    @ViewBuilder
    private var streamPanel: some View {
        StreamView(model: streamHolder.model,
                   onBack: { cross(to: .camera) },
                   // K36b: the myClick + Settings controls ride the Stream pill too, reachable independent of surface.
                   systemControls: ringSystemControls)
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
    }

    // MARK: - K36b system controls (myClick + Settings) for the overlay pills

    /// The leading SYSTEM CONTROLS (myClick + Settings) handed to the ring's Stream and Light Table pills, so
    /// those controls are reachable regardless of surface (K36b). Built the SAME way `viewfinderSystemControls`
    /// is: the contributing-Clicks count + 0-state from the live union, the K14 offline `wifi.slash` +
    /// tap-to-reconnect, the summed owed-approvals badge, opening the Clicks hub, and opening Settings. The nav
    /// closures route through the shell's OWN `showHub` / `showOfflineOptions` / `showSettings` state, since the
    /// overlay surfaces are shell siblings of the camera and can't reach ViewfinderView's destinations.
    private var ringSystemControls: PillSystemControls {
        let p = ContributingClicksPresentation(model.contributingClicks)
        var a11y = "My Clicks. \(p.pillAccessibilityLabel)"
        if connectivity.isOffline {
            a11y += " Offline mode — running on last-known Clicks. Tap to try to reconnect."
        }
        let owed = actionableCounts.grandTotal
        if owed > 0 {
            a11y += actionableCounts.isStale ? " \(owed) waiting on you, last known." : " \(owed) waiting on you."
        }
        return PillSystemControls(
            clicksCount: p.count,
            clicksIsEmpty: p.isEmpty,
            isOffline: connectivity.isOffline,
            owedCount: owed,
            owedIsStale: actionableCounts.isStale,
            myClickAccessibilityLabel: a11y,
            onMyClick: {
                // K14: offline -> offer reconnect first; else open the hub. Same branch as the viewfinder.
                if connectivity.isOffline { showOfflineOptions = true } else { showHub = true }
            },
            onSettings: { showSettings = true })
    }

    /// The DEBUG account-switch stamp / enrolment threshold the hub sheet threads into its family
    /// `RosterListView`, mirroring ViewfinderView's `localRosterGenerationValue` / `rosterMatchThreshold`.
    /// The threshold resolves through `AppSettings.operatingMatchThreshold` — the ONE flag-branch
    /// resolution site (DUPC-7); no local branch here any more. The generation stamp keeps its own flag
    /// branch (it is not a threshold): both current configs define MYCLICK_DEVELOPER, so its developer
    /// branch is in force here (the `#else` public-build path compiles only when a future App Store config
    /// drops MYCLICK_DEVELOPER — verify then).
    private var ringRosterMatchThreshold: Double {
        settings.operatingMatchThreshold
    }
    private var ringLocalRosterGeneration: Int {
        #if MYCLICK_DEVELOPER
        model.localRosterGeneration
        #else
        0
        #endif
    }

    // MARK: - Light Table surface (overlay, ring index 2 — parks off the RIGHT)

    /// PURE Light Table CONTENT — no edge overlays (handles live on `edgeAffordances`). The SAME REAL
    /// `LightTableSession` the camera's ViewfinderView owns (`model.lightTable`) — so the founder's ACTUAL
    /// captures appear here, and a clean REAL empty table when there are none. No seeded mock content.
    @ViewBuilder
    private var lightTablePanel: some View {
        ZStack {
            // Plain Color.black (NO ignoresSafeArea). The ring overlay is already
            // full-bleed-pinned; ignoresSafeArea here collapses the live Viewfinder root
            // (build 954) and fed the deviceScreenSize ↔ overlay.frame feedback hang.
            Color.black
            if let session = model.lightTable {
                LightTableView(session: session,
                               // Camera is stopped on LT open — last obscured frame is a stable freeze
                               // (no per-frame republish storm into LT layout). A plain snapshot read:
                               // this body does not observe `model.livePreview` (AF99c).
                               liveFrame: model.livePreview.displayImage,
                               saver: PhotoLibrarySaver(),
                               publishContext: PublishContext.live(
                                   contributingClicks: model.contributingClicks.map {
                                       (clickID: $0.clickID, name: $0.name)
                                   },
                                   streamingClickIDs: model.streamingClickIDs,
                                   liveClickName: { id in
                                       ClickNameCache.shared.displayName(forClick: id)
                                       ?? model.contributingClicks.first(where: { $0.clickID == id })?.name
                                       ?? model.streamingClickRefs.first(where: { $0.clickID == id })?.name
                                   },
                                   liveFamilyClick: { id in model.familyClickIDs.contains(id) },
                                   pocket: model.pocketStore),
                               streamingClickIDs: model.streamingClickIDs,
                               deviceSafeArea: ringSafeArea,
                               deviceScreenSize: ringScreenSize.width > 1 ? ringScreenSize : model.deviceScreenSize,
                               processingCount: model.processingCount,
                               micEnabled: settings.micEnabled,
                               // On the channel the turn is the entrance — the strip is simply there when the
                               // wall comes round. The shipped slide keeps the staged warm-up.
                               instantActivation: rotationArmed,
                               onMicToggle: { settings.micEnabled.toggle() },
                               onPowerOff: {
                                   // The Light Table's power switch returns to the camera (the ring's home).
                                   cross(to: .camera)
                               },
                               onImport: { images, onProgress, onTick in
                                   await model.importImages(images, onProgress: onProgress, onTick: onTick)
                               },
                               // MODE B — finish-current-then-stop for the attended import (ADR-0026, item #19).
                               onCancelImport: { model.cancelImport() },
                               // K36b: the myClick + Settings controls ride the Light Table pill too, reachable
                               // independent of surface. Same builder as the Stream panel above.
                               systemControls: ringSystemControls,
                               // X29 — Hub / Settings / offline dialogs cover LT; silence strip face taps.
                               externalModalPresented: showHub || showSettings || showOfflineOptions)
            } else {
                // The session is nil ONLY if the encrypted pocket couldn't open (no Keychain key, etc.) — the
                // same fail-soft state the camera shows. Calm placeholder, never a crash.
                Text("Light Table unavailable")
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    // MARK: - Edge affordances — the six bean handles, riding ABOVE everything (outside the clip)

    /// The edge handles for the CURRENT surface, mounted on a full-screen layer that sits ON TOP of the camera
    /// AND the (clipped) overlay surfaces — so the camera's own handles are reachable over the full-bleed preview,
    /// and no handle is ever clipped. Only ONE surface's pair is hit-testable at a time (the others are
    /// `opacity 0` + `allowsHitTesting(false)` via the `visible:` flag), so the inactive handles never steal
    /// touches.
    //
    // D4 SUPERSEDED F14. F14 gave every edge a cross-drag strip alongside its handle; D4 took the strips back
    // out, so all six edges below are built with `handleOnly` and `edgeWithDrag` has NO call site at all. Do
    // not read the surviving `edgeWithDrag` as the live path — it is dead code kept for reference. The
    // handle's icon is universal: every handle pointing at a given destination renders that destination's
    // glyph (`destinationGlyph`), so the affordance reads the same on every surface.
    @ViewBuilder
    private var edgeAffordances: some View {
        ZStack {
            // D4 — tabs only: peanut handles tap to cross/wrap; edge cross-drag strips removed. Each handle also
            // slides vertically along its edge (drag) and remembers its own height PER surface+edge, defaulting to
            // 30%-up-from-the-bottom (bean-handle placement — `ringHandle` wires the offset/drag/reset).
            handleOnly(
                ringHandle(surface: .camera, edge: .leading, destination: .stream,
                           count: inboundUnseenCount,
                           label: "Open the Stream",
                           identifier: "ring-handle-camera-to-stream",
                           active: cameraPeanutHandlesVisible,
                           onTap: { cross(to: .stream) }),
                alignment: .leading,
                visible: cameraPeanutHandlesVisible
            )
            handleOnly(
                ringHandle(surface: .camera, edge: .trailing, destination: .lightTable,
                           count: lightTableReviewCount,
                           label: "Open the Light Table",
                           identifier: "ring-handle-camera-to-lighttable",
                           active: cameraPeanutHandlesVisible,
                           onTap: {
                               // X38 — FIRST line of the bean tap, before any navigation.
                               LightTableOpenTrace.tapFired("ring-handle-camera-to-lighttable")
                               cross(to: .lightTable)
                           }),
                alignment: .trailing,
                visible: cameraPeanutHandlesVisible
            )

            handleOnly(
                ringHandle(surface: .stream, edge: .trailing, destination: .camera, count: 0,
                           label: "Back to the camera",
                           identifier: "ring-handle-stream-to-camera",
                           active: streamPeanutHandlesVisible,
                           onTap: { cross(to: .camera) }),
                alignment: .trailing,
                visible: streamPeanutHandlesVisible
            )
            handleOnly(
                ringHandle(surface: .stream, edge: .leading, destination: .lightTable,
                           count: lightTableReviewCount,
                           label: "Wrap to the Light Table",
                           identifier: "ring-handle-stream-to-lighttable",
                           active: streamPeanutHandlesVisible,
                           onTap: {
                               LightTableOpenTrace.tapFired("ring-handle-stream-to-lighttable")
                               wrap(to: .lightTable)
                           }),
                alignment: .leading,
                visible: streamPeanutHandlesVisible,
                edgeInset: streamWrapHandleLeadingInset
            )

            handleOnly(
                ringHandle(surface: .lightTable, edge: .leading, destination: .camera, count: 0,
                           label: "Back to the camera",
                           identifier: "ring-handle-lighttable-to-camera",
                           active: surface == .lightTable,
                           onTap: { cross(to: .camera) }),
                alignment: .leading,
                visible: surface == .lightTable
            )
            handleOnly(
                ringHandle(surface: .lightTable, edge: .trailing, destination: .stream,
                           count: inboundUnseenCount,
                           label: "Wrap to the Stream",
                           identifier: "ring-handle-lighttable-to-stream",
                           active: surface == .lightTable,
                           onTap: { wrap(to: .stream) }),
                alignment: .trailing,
                visible: surface == .lightTable
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // THE STATIONARY DRAG ANCHOR. This layer holds all six handles and is never displaced by a bean drag —
        // a bean drag moves nothing but that one handle's own `.offset(y:)`, deep inside `PeanutHandle`. Naming
        // it here gives every handle a fixed frame to measure its finger against, instead of `.local`, which is
        // the handle's own space and therefore travels with the offset the drag is driving. Same construction as
        // the floating tool pill's host surfaces. See `PeanutHandle.dragCoordinateSpace`.
        .coordinateSpace(name: Self.beanDragSpace)
    }

    // MARK: - Edge composition helpers

    /// DEAD CODE — ZERO call sites. This was F14's edge composition (a full-height clear strip owning the
    /// horizontal cross-drag, with the handle riding its centre as the affordance + tap target); D4 removed
    /// the cross-drag strips and moved every edge to `handleOnly`. Kept only so the construction is on hand if
    /// the cross-drag is ever wanted back; whether it earns that keep is a separate decision, not this
    /// comment's to make. It is also the ONLY writer of `dragTranslation`, which is why that state is now
    /// permanently 0.
    ///
    /// If it is ever revived: pinned to its screen edge via `alignment`, mounted/hit-testable only when its
    /// surface is in view, and the `commit` closure receives `true` when the drag passed the commit threshold
    /// (the caller routes it to `cross`/`wrap` as appropriate for that edge).
    @ViewBuilder
    private func edgeWithDrag(edge: PeanutHandle.Edge,
                              handle: PeanutHandle,
                              alignment: Alignment,
                              visible: Bool,
                              commit: @escaping (_ shouldCross: Bool) -> Void,
                              edgeInset: CGFloat = 0) -> some View {
        // #F14b: mount the handle as a ZStack SIBLING of the 32pt drag strip — not as an `.overlay` on the strip.
        // An overlay inherits the strip's 32pt layout proposal; on device that still squeezed the tab chrome even
        // after PeanutHandle's outer `.frame(width: shapeWidth)` fix. The drag zone stays 32pt; the handle gets
        // the full-screen proposal and holds its 60pt width.
        //
        // `edgeInset` pushes the handle inward from its pinned edge (Stream's leading wrap handle reserves the
        // timeline spine column so peanut taps/drags don't steal spine gestures).
        ZStack(alignment: alignment) {
            Color.clear
                .frame(width: Self.edgeStripWidth)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .crossDragStrip(edge: edge.crossEdge, translation: $dragTranslation, commit: commit)

            handle
                .padding(.leading, alignment == .leading ? edgeInset : 0)
                .padding(.trailing, alignment == .trailing ? edgeInset : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
    }

    /// THE LIVE EDGE COMPOSITION — all six ring edges are built with this (D4). The peanut handle alone, NO
    /// cross-drag strip. Pinned to its screen edge via `alignment` and mounted/hit-testable only when its
    /// surface is in view.
    @ViewBuilder
    private func handleOnly(_ handle: PeanutHandle, alignment: Alignment, visible: Bool, edgeInset: CGFloat = 0) -> some View {
        handle
            .padding(.leading, alignment == .leading ? edgeInset : 0)
            .padding(.trailing, alignment == .trailing ? edgeInset : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
    }

    // MARK: - Bean-handle placement (docs/design/bean-handle-placement.md)
    //
    // Each of the six ring bean handles defaults to 30%-up-from-the-bottom, slides FREELY up/down along its own
    // edge (a vertical drag; horizontal stays pinned to the edge), remembers its height PER surface+edge in
    // `AppSettings.beanHandlePositions` (independent + durable), and double-taps back to the 30% baseline. The
    // maths lives here so the store only ever sees a clamped, normalised value; `PeanutHandle` owns the live
    // finger-tracking (its own `@GestureState`), resolves each tick through this maths, and reports only the
    // RELEASE back for persisting — no shell state moves mid-drag. `handleOnly` keeps owning the visible/hide
    // gate, so a repositioned handle still hides on peek / Focus / expanded-spine (`streamBeansHidden` and
    // peers) — untouched.

    /// Persistence key for one bean handle's remembered height — "<surface>|<edge>" (e.g. "stream|leading").
    private func beanKey(_ surface: Surface, _ edge: PeanutHandle.Edge) -> String {
        let s: String
        switch surface {
        case .stream:     s = "stream"
        case .camera:     s = "camera"
        case .lightTable: s = "lightTable"
        }
        return "\(s)|\(edge == .leading ? "leading" : "trailing")"
    }

    /// Clamp a handle's CENTRE (measured from the TOP of the layer) into the on-screen band, so no drag can tuck
    /// the tab under the notch / home indicator or run it off either end: the glass height minus the safe-area
    /// insets, half the tab's own height, and a small margin. A degenerate height falls back to centre.
    private func beanClampCenterY(_ centreFromTop: CGFloat, height: CGFloat) -> CGFloat {
        let halfHandle = PeanutHandle.R * PeanutHandle.heightFactor / 2
        let margin: CGFloat = 8
        // Prefer the LT-open freeze so a post-stop zero inset cannot shove the camera bean off-glass.
        let safe = ringSafeArea
        let lo = safe.top + halfHandle + margin
        let hi = height - safe.bottom - halfHandle - margin
        guard lo < hi else { return height / 2 }
        return min(max(centreFromTop, lo), hi)
    }

    /// The CLAMPED on-screen centre (from the TOP of the layer) for one handle displaced by a live drag: its
    /// persisted normalised height resolved against the true glass height, moved by the finger, clamped into the
    /// band. The SINGLE maths path behind both the live render and the release commit, so the height the finger
    /// lands on is exactly the height that persists.
    private func beanCentreFromTop(key: String, translation: CGFloat, height: CGFloat) -> CGFloat {
        let norm = CGFloat(settings.beanHandlePosition(key: key))   // fraction UP FROM THE BOTTOM
        let centreFromTop = height * (1 - norm) + translation        // 0.30 up ⇒ 0.70 down from the top
        return beanClampCenterY(centreFromTop, height: height)
    }

    /// The concrete vertical offset (points, from the layer's vertical CENTRE) for one handle, at rest or at a
    /// given live drag translation. PURE — reads only, writes nothing. The handle resolves each drag tick through
    /// this off its own `@GestureState`, so tracking the finger never invalidates this shell's body (the camera
    /// plus both overlay surfaces); that whole-shell re-render per tick is what made the drag stutter instead of
    /// track. Fed to `PeanutHandle.verticalOffsetFromCenter` (at rest) and `.liveOffsetForDrag` (mid-drag).
    private func beanVerticalOffset(key: String, translation: CGFloat = 0) -> CGFloat {
        let height = ringScreenSize.height
        guard height > 1 else { return 0 }
        return beanCentreFromTop(key: key, translation: translation, height: height) - height / 2
    }

    /// Commit a finished vertical drag: convert the clamped on-screen centre back into a normalised height and
    /// persist it (per surface+edge, durable). The handle's own `@GestureState` zeroes itself on the same turn,
    /// so it lands on this newly-persisted position without a jump.
    private func beanDragEnded(key: String, translation: CGFloat) {
        let height = ringScreenSize.height
        guard height > 1 else { return }
        let centreFromTop = beanCentreFromTop(key: key, translation: translation, height: height)
        settings.setBeanHandlePosition(Double(1 - centreFromTop / height), key: key)
    }

    /// Double-tap reset — snap one handle back to the 30% baseline. Spring-animated, since the rendered offset is
    /// derived from the now-cleared stored value.
    private func beanReset(key: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            settings.resetBeanHandlePosition(key: key)
        }
    }

    /// Build a ring `PeanutHandle` fully wired for bean placement: its resting vertical offset (persisted per
    /// surface+edge, 30%-up default), the vertical-drag callbacks, the double-tap reset, and — since the edge
    /// strips were retired — the HORIZONTAL channel turn. The tap action (cross/wrap) and the visible/hide gate
    /// are unchanged.
    ///
    /// The bean's own turn direction is resolved ONCE here and captured by the two turn closures, so the handle
    /// never has to know about `Surface` or which way round the channel anything lies. It reports travel; the
    /// shell decides what that travel means.
    ///
    /// THE TURN IS WIRED ONLY WHEN THE CHANNEL IS ARMED, and that gate is load-bearing rather than tidy. This
    /// builder serves BOTH transition bodies, and the shipped horizontal slide has no channel to turn: left
    /// wired there, a sideways bean flick would seed a rotation nothing renders — `captureWall` would take a
    /// full-window screenshot for no reason, and `veilMounted`/`wallVeil` would be raised with no
    /// `turnChannel`/`settleBackChannel` on that path to ever lower them again, stranding the shell one flip of
    /// the Settings toggle away from a visible stale still. `nil` closures mean the handle never latches its
    /// horizontal axis at all (see `interactiveTab`), so the shipped path keeps a bean that only repositions and
    /// taps, exactly as before.
    private func ringHandle(surface: Surface, edge: PeanutHandle.Edge, destination: PeanutHandle.Destination,
                            count: Int, label: String, identifier: String, active: Bool,
                            onTap: @escaping () -> Void) -> PeanutHandle {
        let key = beanKey(surface, edge)
        let turnSign = beanTurnSign(from: surface, to: destination)
        return PeanutHandle(
            edge: edge, destination: destination, count: count,
            label: label, identifier: identifier, onTap: onTap, active: active,
            verticalOffsetFromCenter: beanVerticalOffset(key: key),
            liveOffsetForDrag: { beanVerticalOffset(key: key, translation: $0) },
            onDragEnded: { beanDragEnded(key: key, translation: $0) },
            onReset: { beanReset(key: key) },
            onTurnChanged: rotationArmed ? { beanChannelTurnChanged($0, sign: turnSign) } : nil,
            onTurnEnded: rotationArmed
                ? { beanChannelTurnEnded(translationWidth: $0, predictedWidth: $1, sign: turnSign) } : nil,
            onTurnCancelled: rotationArmed ? { cancelChannelTurn() } : nil,
            // Measure the reposition drag against the stationary `edgeAffordances` layer, never the handle's own
            // (moving) local space — the pill's construction. See `beanDragSpace`.
            dragCoordinateSpace: .named(Self.beanDragSpace))
    }

    // MARK: - Crossing + wrapping

    /// LINEAR cross to an adjacent surface: animate the surface change and clear any residual drag in the same
    /// transaction, so a tap or a committed drag both resolve through the one smooth slide (the per-surface
    /// offsets recompute against the new `surface` and the spring interpolates them).
    private func cross(to target: Surface) {
        if target == .lightTable {
            openLightTable(reason: "bean.cross")
            return
        }
        // Soft bean-handle surface-change cue — fired only on a real cross (the Light-Table path
        // delegates to `openLightTable`, which fires its own, so we sit AFTER that guard to avoid a
        // double buzz). Not on the double-tap reset or reposition drag — those never reach here.
        Haptics.beanTap()
        if rotationArmed { turnChannel(to: target); return }
        withAnimation(crossAnimation) {
            surface = target
            dragTranslation = 0
        }
    }

    /// Turn the channel until `target` seats in the glass. The single mover on the rotation path: `ringAngle`
    /// drives every face's angle, so animating it IS the transition. `surface` still flips in the same
    /// transaction because the beans, the orientation gate and the LT ceremony all key off it.
    ///
    /// Reduced motion gets a plain cross-fade rather than a spin — a 120° turn is exactly the vestibular trigger
    /// the setting exists for.
    private func turnChannel(to target: Surface) {
        // 1. Photograph the wall we are leaving WHILE it still fills the glass — the only moment it is guaranteed
        //    laid out and painted — and raise every veil BEFORE the animation is committed, so the stills are up
        //    on the turn's first rendered frame. A veil that arrives one frame late shows the live surfaces
        //    reflowing at the leading edge, the exact artefact it exists to hide. Un-animated: a cut, not a fade.
        //
        //    SKIPPED when the veils are already up, which is how a finger-turn hands over: the drag captured the
        //    departing wall when it began and has been turning the channel ever since. Re-capturing here would
        //    photograph the ring MID-ROTATION and bake a tilted, half-turned frame into the wall's still.
        if !veilMounted {
            captureWall(surface)
            veilMounted = true
            wallVeil = 1
        }
        // 3. Turn. Completion is `.removed` (actually finished, not merely logically settled) so the dissolve
        //    cannot start while the channel is still visibly moving. iOS 17 is the floor, so this overload exists.
        withAnimation(ringReduceMotion ? RingRotation.reduceMotionAnimation : RingRotation.animation,
                      completionCriteria: .removed) {
            ringAngle = ringTarget(target)
            surface = target
            dragTranslation = 0
        } completion: {
            // 4. Dissolve into the live view, which has been mounting underneath for the whole turn and is warm
            //    by now. Reduced motion still gets the dissolve — a cross-fade is the fallback it asked for, and
            //    a hard cut to live would be harsher than the thing being replaced.
            withAnimation(.easeOut(duration: RingRotation.dissolve),
                          completionCriteria: .removed) {
                wallVeil = 0
            } completion: {
                // Only now unmount, so a settled ring is back to one surface and no veil composite. The veil's
                // source retires with it — it vouches for these stills only, never for the next turn's.
                veilMounted = false
                veilSource = nil
            }
        }
    }

    /// The rotation that seats `s` in the glass, resolved to the SHORTEST way round from where the channel is
    /// now. Without this the ring would unwind the long way whenever the accumulated angle drifted past a lap —
    /// Stream to Light Table would sweep 240° through the camera instead of turning one step.
    private func ringTarget(_ s: Surface) -> Double {
        var target = -Double(s.ringIndex) * RingRotation.step
        while target - ringAngle >  180 { target -= 360 }
        while target - ringAngle < -180 { target += 360 }
        return target
    }

    /// WRAP to a NON-adjacent surface (the two ends of the line): the same `surface` state drives the per-surface
    /// offsets, so changing it animates the destination in from its off-screen rest position; the quick spring
    /// keeps it smooth (a cross-fade-feeling jump rather than a slow multi-screen sweep).
    private func wrap(to target: Surface) {
        if target == .lightTable {
            openLightTable(reason: "bean.wrap")
            return
        }
        // Soft bean-handle surface-change cue — see `cross(to:)`: placed after the Light-Table guard so
        // the LT path (which fires in `openLightTable`) does not double-buzz.
        Haptics.beanTap()
        // On the channel there is no such thing as a wrap: a triangle closes, so Stream and Light Table are one
        // step apart exactly like every other pair. This path stays only because the shipped slide still needs
        // the distinction, and `ringTarget` resolves the same shortest turn either way.
        if rotationArmed { turnChannel(to: target); return }
        withAnimation(crossAnimation) {
            surface = target
            dragTranslation = 0
        }
    }

    /// Open the Light Table surface: flip to LT with animations disabled, freeze glass size,
    /// pause preview publishes immediately, and defer the camera stop. LightTableView mounts
    /// directly (no deferral stub). No peanut matched-geometry teleport on the ring path
    /// (handles are opacity tabs only); the underlying republish + size-feedback loops are
    /// fixed in committed code, so the glass-freeze + preview-pause + deferred stop are all
    /// that is needed for a prompt, freeze-free open.
    private func openLightTable(reason: String) {
        // Soft bean-handle surface-change cue for opening the Light Table. This is the single fire for
        // the LT path — `cross`/`wrap` delegate here before firing their own, so there is exactly one
        // beanTap per surface change.
        Haptics.beanTap()
        LightTableOpenTrace.begin(reason)
        // Freeze BEFORE remount so a collapsing Viewfinder cannot rewrite the overlay frame / safe area.
        let glass = ringScreenSize
        frozenRingScreenSize = glass
        // THE SAFE-AREA FREEZE TAKES THE WINDOW'S INSETS, NOT THE MODEL'S, and that is a correction. Setting
        // `hasFrozenRingSafeArea` makes this value BEAT the window reading inside `ringSafeArea` for as long as
        // the Light Table is open, so whatever is captured here is what `LightTableView(deviceSafeArea:)` lays
        // out against — and from there `LoupeFrame.loupeSafeArea(hostTop:)`, the laser curtain's `safeTop`
        // anchor, and the LT->camera bean clamp. `model.deviceSafeArea` is 0/0/0/0 on device, so freezing it
        // collapsed the loupe chrome under the Dynamic Island (issue #153 items 12 and 14, silently regressed),
        // floated the laser beam about 62pt too high, and widened the bean clamp band to the full glass.
        //
        // THE MODEL'S ZEROS ARE NOT A BUG TO BE FIXED AT THE WRITER. `ViewfinderView`'s root reader carries
        // `.ignoresSafeArea()` on itself, so its region genuinely has no remaining insets — zero is a TRUE
        // report about that region, and the seven other consumers are calibrated against it. Changing what that
        // reader publishes would push all of them ~62pt down. This is the one consumer that wants the DEVICE's
        // safe area rather than extra padding on top of an already-inset region, so the correction belongs
        // here. `DeviceGlass.current()` reads 402x874 62/34/0/0 on both the rotation and the slide path; it
        // refuses rather than guesses, and the model value stays as the fallback for when it does.
        frozenRingSafeArea = DeviceGlass.current()?.safeArea ?? model.deviceSafeArea
        hasFrozenRingSafeArea = true
        LightTableOpenTrace.checkpoint("glass.frozen.\(Int(glass.width))x\(Int(glass.height))")
        // Stop feeding the live-preview store on this turn (no AV teardown yet).
        model.pausePreviewPublishing()
        LightTableOpenTrace.checkpoint("preview.publish.paused")
        if rotationArmed {
            // On the channel the Light Table is turned into like any other wall. The cut this replaces was a JANK
            // FIX, not a style choice: sliding `LightTableView` in while it mounted stuttered, so the open was
            // committed under `disablesAnimations` and the animation abandoned. Two things pay for the turn now —
            // the filmstrip's throw-in entrance is dropped (`instantActivation`; Carl's call, the strip is simply
            // there as the wall comes round), and the glass-freeze / preview-pause / deferred-camera-stop ceremony
            // above still runs untouched, because that is correctness machinery and not presentation.
            // If it still stutters on device, `LightTableOpenTrace` is already wired through this exact path.
            turnChannel(to: .lightTable)
        } else {
            var txn = Transaction()
            txn.disablesAnimations = true
            withTransaction(txn) {
                surface = .lightTable
                dragTranslation = 0
            }
        }
        // Stop AVFoundation after the surface commit — sync stop on the bean-tap turn contended with paint.
        // Cancel any prior deferred stop, and re-check surface after the yield: a quick return to camera
        // (or Stream) must not let this Task undo the subsequent `model.start()` (AN-T1 busy spinner).
        lightTableStopTask?.cancel()
        lightTableStopTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            guard DeferredLightTableCameraStop.shouldApply(stillOnLightTable: surface == .lightTable) else {
                LightTableOpenTrace.note("camera.stop.skipped.leftLightTable")
                return
            }
            LightTableOpenTrace.checkpoint("camera.stop.begin")
            model.stop()
            LightTableOpenTrace.checkpoint("camera.stop.done")
        }
    }

    /// A drag that did not pass the commit threshold — settle the panels back to the resting position.
    private func settleBack() {
        withAnimation(crossAnimation) { dragTranslation = 0 }
    }

    // MARK: - Counts

    /// Unseen inbound Stream items — live count from the long-lived StreamViewModel (notification accumulation).
    /// Seen = ViewTime > 0 OR hidden OR loved. Drives Stream-bound peanut numerals (#12 / #40).
    private var inboundUnseenCount: Int { streamHolder.model.inboundUnseenCount }

    /// Frames awaiting review on the REAL Light Table — the SAME `onTableCount` the camera badge shows (pocket
    /// count + in-flight captures). Drives the count on the Light-Table-bound handles, so a real capture bumps
    /// the handle's numeral the instant the shutter fires, exactly like the viewfinder pill. `@MainActor`-safe:
    /// the body reads it on the main actor.
    private var lightTableReviewCount: Int { model.onTableCount }
}

// MARK: - RingFace — seat one surface on the channel wall
//
// Places a flat, full-glass surface as one wall of the triangular channel. `anchorZ` is what makes the channel
// rigid DURING A TURN: the rotation axis is pushed `apothem` points BEHIND the face's own centre, which puts it
// exactly on the centre rod. All three faces therefore turn about the SAME axis without any of them being
// translated by hand — no per-face offset to keep in sync, no CATransform3D to hand-assemble.
//
// BUT `anchorZ` IS DELIBERATELY ZERO AT REST, and that is not a detail. The perspective divide is applied about
// the anchor REGARDLESS OF ANGLE, so a face displaced to `anchorZ` is magnified even at zero degrees, where this
// modifier is supposed to be the identity. Both depth terms therefore fade in with the turn (see `body`), so a
// settled face carries no projection at all.
//
// `rotation3DEffect` is a RENDER effect, not a layout one: the face keeps its full-glass layout size whatever
// angle it is at, which is what lets `ViewfinderView` (which self-measures and full-bleeds, and collapses the
// moment it is laid out into a constrained box) sit on a wall at all. The RENDERED size is a different matter —
// that is precisely what the resting projection was inflating.
private struct RingFace: ViewModifier {
    /// Degrees off square-on to the glass. 0 = filling the window.
    let angle: Double
    /// Rod-to-wall distance, 0.2887 x glass width for an equilateral channel.
    let apothem: CGFloat
    /// SwiftUI's relative vanishing point — the fold's drama dial.
    let perspective: CGFloat

    func body(content: Content) -> some View {
        // THE PROJECTION IS APPLIED ABOUT THE ANCHOR REGARDLESS OF ANGLE. With the content displaced to
        // `anchorZ` the perspective divide magnifies it by 1/(1 - apothem*perspective/height) even at zero
        // degrees - on a 402x778 camera face that is 1.1203, which blew the live preview up 12% and cropped
        // 24pt off each side while nothing was turning. So the projection FADES IN WITH THE TURN: at rest
        // `anchorZ` and `perspective` are both zero and the modifier is the exact identity.
        //
        // The MODIFIER IS ALWAYS APPLIED - only its parameters change. A conditional modifier would change
        // the view's structural identity and remount `ViewfinderView`, which restarts the AV session.
        let wrapped = angle.truncatingRemainder(dividingBy: 360)
        let off = wrapped > 180 ? wrapped - 360 : (wrapped < -180 ? wrapped + 360 : wrapped)
        let fold = min(1, abs(off) / RingFace.foldRamp)
        return content.rotation3DEffect(
            .degrees(angle),
            axis: (x: 0, y: 1, z: 0),
            anchor: .center,
            anchorZ: -apothem * fold,   // negative = behind the face = on the rod; zero at rest
            perspective: perspective * fold
        )
    }

    /// Degrees of turn over which the fold reaches full depth. A taste value like `perspective`; small
    /// enough that the channel looks rigid from the first frame of a turn, non-zero so a settled face is
    /// geometrically identical to the shipped slide path.
    ///
    /// NOT `private`, deliberately: `rotatingBody` gates the camera's declared frame on this SAME ramp, so
    /// the wall is declared over exactly the degrees the projection is being faded in over. Two copies of
    /// the number could drift apart and leave a band of angles that is folded but not declared — the
    /// mismatched-divisor state this whole gate exists to remove.
    static let foldRamp: Double = 12
}

// MARK: - PeanutHandle — the edge handle (replaces EdgeHandle for this prototype)
//
// SHAPE (founder's pick, replacing the peanut): a vertical HALF-ROUNDED TAB. WIDENED ~50% (#15) to W = 3R
// (≈60pt) by H = 4.8R (≈96pt) so it fits a THREE-DIGIT notification count AND a slightly bigger destination
// icon. Rounded (radius `cornerRadius` = 21pt, scaled with the widen) ONLY on the VISIBLE (inner) corners; the
// screen-edge corners stay square so the tab sits flush against the edge. The shared floating-tools glass
// modifier supplies the same accessibility-aware material/wash/stroke as the toolbar, including its opaque
// Reduce Transparency fallback and compact-control shadow. The legacy `PeanutShape` (below) is retained for
// comparison but no longer mounted.
//
// CONTENTS:
//   - TOP lobe: a DESTINATION glyph (camera = SF "camera", light table = SF "rectangle.stack"), at 18pt
//     (#15 — enlarged with the wider tab). The STREAM destination is special-cased (#F11): instead of an SF
//     Symbol it draws a bare monochrome MATRIX-WATERFALL glyph (`StreamMatrixGlyph`) — vertical columns of
//     glyph-strokes with a bright head fading to a tail, in the SAME light streaming ink (white
//     head / grey tail, never green; single-accent per the app monochrome rule), thinned to ~3 columns at
//     nav size so it reads as the Stream's falling-glyph identity. The icon says WHERE the handle takes you.
//   - BOTTOM lobe: a notification COUNT, ALWAYS shown (default "0"), muted white when 0, RED NUMERAL when >= 1
//     (a red numeral only — NOT a red background fill). Up to three digits show as-is; beyond 999 it caps to
//     "999+" (`countText`) so the numeral never overflows the visible reveal.
//
// REVEAL: the handle sits 45% OFF the screen edge — so 55% of its width is visible at rest (the founder's
// tuned reveal). With the widened W = 3R that visible slice is ~33pt, wide enough for a 3-digit numeral at the
// 15pt count size (~9pt/digit, "999" ≈ 27pt). The icon + number are OPTICALLY positioned within that VISIBLE
// slice: each is placed 0.275·W IN FROM THE VISIBLE (inner) edge, with NO further horizontal nudge
// (contentNudgeX = 0). The glyph still rides −2pt up / the count +2pt down. No dynamic glide/recentre — static
// at 45% off. Both orientations: anchored via `.overlay(alignment:)` against the safe area; the icon/number do
// NOT counter-rotate.
//
// LEFT/RIGHT SYMMETRY (founder-reported fix): a leading (left) handle and a trailing (right) handle are exact
// MIRROR IMAGES — identical 45%-off reveal magnitude, identical 0.275·W content inset measured from the
// VISIBLE edge, identical sizes. Every left/right-dependent value is expressed as a single magnitude times a
// mirrored sign (`visibleEdgeX` / `inwardSign` on `PeanutTabFace`), so there is no path by which one edge can
// stick out further than the other.
//
// SPLIT: `PeanutHandle` owns the INTERACTION (the tap, the double-tap reset, and the one two-axis drag — the
// bean's vertical reposition and the channel turn — plus the live `@GestureState` translation, the resolved
// placement offset, accessibility). Everything DRAWN — the glass chrome, the tab outline, the destination glyph,
// the count numeral, and all the mirror geometry named above — lives in the memoised `PeanutTabFace` below the
// handle, so a drag tick cannot rebuild it. See that type for why.
//
// The handle DECIDES NOTHING about navigation. It reports which way the finger went; the shell owns what a turn
// is worth, which way that bean's room lies, and every clamp (`RingNavShell.beanTurnDelta`).

struct PeanutHandle: View {
    /// `Equatable` is declared explicitly (not just synthesised) because it is load-bearing: `PeanutTabFace`'s
    /// memoisation compares it to decide whether the expensive chrome may skip its body.
    enum Edge: Equatable {
        case leading, trailing
        /// Map to the reused `crossDragStrip`'s edge type (CameraStreamShell's `EdgeHandle.Edge`), so the ring's
        /// cross-drag direction-clamp matches the shipped two-surface shell exactly.
        var crossEdge: EdgeHandle.Edge { self == .leading ? .leading : .trailing }
    }

    /// The ring destinations a handle can point to (drives the TOP-lobe glyph). `Equatable` for the same
    /// memoisation reason as `Edge` above.
    enum Destination: Equatable {
        case camera, stream, lightTable
        /// The SF Symbol name for the destinations that use one. `.stream` returns nil — it renders the
        /// custom `StreamMatrixGlyph` (the matrix-waterfall) instead of an SF Symbol (#F11), so this is only
        /// asked for `.camera` / `.lightTable`.
        var symbol: String? {
            switch self {
            case .camera:     return "camera"
            case .stream:     return nil
            case .lightTable: return "rectangle.stack"
            }
        }
    }

    let edge: Edge
    let destination: Destination
    /// The BOTTOM-lobe notification count. Always rendered (0 shows a muted "0"); >= 1 shows a RED numeral.
    let count: Int
    let label: String
    let identifier: String
    let onTap: () -> Void
    /// Whether the Stream destination's matrix-waterfall glyph should ANIMATE (#F11b). Only meaningful for
    /// `.stream` handles (the SF-Symbol destinations ignore it). Tie this to the handle's on-screen `visible`
    /// flag at the call site so the `TimelineView(.animation)` clock only runs while the handle is actually
    /// shown — when the surface changes and the handle goes opacity-0, this flips false and the clock tears
    /// down, so the animated nav glyph never burns CPU off-screen. Defaults true so non-stream call sites and
    /// existing test harnesses keep compiling unchanged.
    var active: Bool = true

    // MARK: Bean-handle placement (docs/design/bean-handle-placement.md)
    //
    // Supplied ONLY by the ring composition (`RingNavShell.ringHandle`). Every legacy call site (the DEBUG glyph
    // rig, unit tests) omits them and keeps the historic vertical-CENTRE, tap-only handle.

    /// The concrete vertical offset (points, from the layer's vertical centre) at which to render this handle.
    /// `nil` ⇒ the legacy vertical-centre placement (and no drag / reset). The ring passes the resolved offset
    /// for this handle's persisted position (30%-up-from-the-bottom by default).
    var verticalOffsetFromCenter: CGFloat? = nil
    /// Resolves a live vertical drag translation (points) to the clamped offset this handle should render at.
    /// PURE — the ring hands over the maths, not a place to write to, so a drag tick costs one handle re-render
    /// rather than a whole-shell one. `nil` at legacy call sites (a plain tap tab).
    var liveOffsetForDrag: ((CGFloat) -> CGFloat)? = nil
    /// Vertical-drag-ended callback — the final vertical translation in points, so the ring can commit + persist.
    var onDragEnded: ((CGFloat) -> Void)? = nil
    /// Double-tap RESET callback — the ring snaps this handle back to the 30% baseline. When `nil`, the handle
    /// keeps an instant single tap (no double-tap disambiguation delay) for legacy tap-only call sites.
    var onReset: (() -> Void)? = nil

    // MARK: The channel turn (the horizontal axis of the SAME drag)
    //
    // Declared BEFORE `dragCoordinateSpace` on purpose, so that stays the LAST member: the DEBUG glyph rig
    // already labels its `onTap:` rather than passing a trailing closure precisely because this type grew
    // trailing closure members, and adding new ones after the coordinate space would re-open that hazard for
    // the next caller. Both legacy call sites (the rig, `PillCompositionTests`) use the memberwise defaults and
    // are untouched by these three.

    /// Live horizontal travel (points) of a drag that has latched to the HORIZONTAL axis. `nil` at every legacy
    /// call site and on the shipped slide path, which is what keeps this handle a pure reposition tab there.
    var onTurnChanged: ((CGFloat) -> Void)? = nil
    /// Release of a horizontal drag: the final translation and the predicted end translation, so the shell can
    /// apply its own commit / fling test. The handle deliberately makes no decision about what a turn is worth.
    var onTurnEnded: ((CGFloat, CGFloat) -> Void)? = nil
    /// The horizontal drag was CANCELLED rather than ended — the system took the touch away. Distinct from a
    /// release because the shell must rock the channel back rather than test it for a commit. See the
    /// `onChange(of: isDragging)` hook in `body` for why this cannot simply be read off `@GestureState`.
    var onTurnCancelled: (() -> Void)? = nil

    /// The coordinate space the reposition drag is MEASURED IN. Must name a STATIONARY ancestor — never `.local`
    /// on a handle whose own `.offset(y:)` is driven by this very drag. The gesture is attached BENEATH that
    /// offset (see `body`), so a `.local` space is carried along by the thing the drag moves: each tick reports
    /// its translation against a frame that the PREVIOUS tick displaced. That is a one-frame-delayed feedback
    /// loop between the touch stream and the render, which reads on glass as a rhythmic stutter rather than a
    /// clean track of the finger.
    ///
    /// Mirrors `FloatingToolPill` — the control that drags SMOOTHLY on these same surfaces, doing strictly more
    /// per-tick work. It takes a `coordinateSpaceName`, its hosts stamp `.coordinateSpace(name:)` on the
    /// full-bleed STATIONARY container, and all of its drags read `.named(...)` while riding a child that the
    /// drag itself offsets. `RingNavShell` does the same for the six ring beans: `beanDragSpace`, stamped on the
    /// stationary `edgeAffordances` layer.
    ///
    /// Defaults to `.local` for the legacy tap-only call sites (the DEBUG glyph rig, unit tests): they supply no
    /// `liveOffsetForDrag`/`onDragEnded`, so nothing moves and the space is never read.
    var dragCoordinateSpace: CoordinateSpace = .local

    /// The live vertical drag in points, owned BY THE HANDLE. `@GestureState` so the finger-tracking stays local
    /// to this handle and auto-zeroes the instant the gesture ends — pairing with `onDragEnded`'s persist, which
    /// lands on the same turn. It was previously a `@State` pair on the shell, which invalidated the shell's
    /// whole body — the live camera and both overlay surfaces — on every tick of every drag: the handle jumped
    /// between repaints instead of tracking the finger.
    ///
    /// Reading this invalidates `PeanutHandle.body` per tick, and `DragGesture` ticks at the DISPLAY REFRESH
    /// RATE (~120Hz on a ProMotion device), not at finger velocity. So `body` is kept deliberately thin: the
    /// only thing it does with the value is resolve `placementOffsetY` and apply an `.offset(y:)`. The glass
    /// material and its drop shadow sit behind `PeanutTabFace`'s `.equatable()` memo, which this value is NOT an
    /// input to and therefore cannot dirty. The animated `Canvas` glyph is NOT covered by that memo — it drives
    /// itself off the display link, see the correction on `PeanutTabFace` — but it was exonerated on device
    /// (Reduce Motion: both beans stuttered identically), so it is not what this handle's cost problem is.
    @GestureState private var liveDragTranslation: CGFloat = 0

    /// Whether a reposition drag is IN FLIGHT. Deliberately separate from the translation, because "is the finger
    /// down" and "how far has it moved" are different questions and the translation cannot answer the first: it is
    /// legitimately ZERO whenever the finger returns to its exact starting y mid-drag. `placementOffsetY` used to
    /// test `liveDragTranslation != 0` and so read every such frame as "no drag", snapping the handle back to its
    /// resting position under the finger. `FloatingToolPill` is immune to this by construction (`if let
    /// dragCentre` — an absent optional, not a sentinel value); this flag gives the handle the same shape. Set on
    /// the first `updating` tick and auto-cleared alongside the translation the instant the gesture ends.
    @GestureState private var isDragging: Bool = false

    /// The two things a drag on a bean can mean. Latched ONCE per drag, on the first tick that clears that
    /// axis's dead zone, and held for the life of the gesture — a drag that has committed to repositioning the
    /// bean never starts turning the channel half way through, and vice versa.
    enum DragAxis { case vertical, horizontal }

    /// Which axis this drag latched to, or `nil` while it is still ambiguous (and for every drag on a legacy
    /// tap-only handle, which supplies no turn closures). `@State`, not `@GestureState`: it must survive into
    /// `.onEnded`, which is the one place that knows whether the gesture ENDED or was cancelled.
    @State private var dragAxis: DragAxis? = nil

    /// Vertical dead zone — the gesture's own `minimumDistance`, restated so the axis test reads in one place.
    /// The reposition is the handle's historic behaviour and its feel is deliberately untouched.
    private static let verticalDragDeadZone: CGFloat = 8

    /// Horizontal dead zone — FAR wider than the vertical one, and not symmetric with it by oversight. Crossing
    /// it starts a channel turn, and the first turn tick photographs the whole window and veils every surface;
    /// a near-tap that tripped that would read as a full-screen flash for no navigation. The shell owns the
    /// value (`RingRotation.beanTurnDeadZone`) because it owns what crossing it costs; this mirror keeps the
    /// handle compilable on its own terms.
    private static let horizontalDragDeadZone: CGFloat = RingNavShell.RingRotation.beanTurnDeadZone

    // MARK: Tunable geometry (Carl tunes on glass)
    //
    // The mockup basis the founder tuned against: W = 2·R (peanut width), H = 3.2·R (height), the TOP lobe
    // centre at 0.3125·H from the top and the BOTTOM lobe centre at 0.6875·H. The existing PeanutShape already
    // realises exactly this — with `lobeGapFactor = 1.2`, shapeHeight = 2R + 1.2R = 3.2R, the top lobe centre
    // sits at R = 0.3125·H and the bottom at 2.2R = 0.6875·H — so the smoothed Shape geometry is UNCHANGED and
    // the tuned values below map straight onto it.

    /// Lobe radius. The vertical lobe geometry scales off this. R = 20.
    static let R: CGFloat = 20
    /// WIDTH multiple of R (#15 — widen the tab ~50%). Was 2·R (≈40pt); now 3·R (≈60pt) so a THREE-DIGIT count
    /// fits within the visible reveal and the destination icon can grow. The visible slice at rest is
    /// `(1 - offEdgeFraction)·W` = 0.55·60 ≈ 33pt — wide enough for a 3-digit numeral (see `countPointSize`).
    static let widthFactor: CGFloat = 3
    /// HEIGHT multiple of R (#15). Was 3.2·R (≈64pt, = 2·R + lobeGapFactor·R); now 4.8·R (≈96pt), the same ~50%
    /// taller. The two lobe centres stay at 0.3125·H / 0.6875·H, so the glyph + count placement is unchanged in
    /// PROPORTION — only the absolute size grew.
    static let heightFactor: CGFloat = 4.8
    /// Vertical centre-to-centre distance between the two lobes, as a multiple of R. Retained for the legacy
    /// `PeanutShape` (which still builds H = 2·R + lobeGapFactor·R); the live tab now sizes off `heightFactor`.
    static let lobeGapFactor: CGFloat = 1.2
    /// Waist fillet (concave smoothing) radius, as a multiple of R. ~0.5·R is a soft pinch, not a cusp.
    /// (Retained for the legacy `PeanutShape`; the live handle is now the half-rounded tab below.)
    static let waistFilletFactor: CGFloat = 0.5
    /// Corner radius of the half-rounded TAB (founder's pick, replacing the peanut). Only the VISIBLE (inner)
    /// corners are rounded; the screen-edge corners stay square so the tab sits flush to the edge. Scaled with
    /// the ~50% widen (#15: was 14pt) so the rounding stays proportional to the bigger tab.
    static let cornerRadius: CGFloat = 21

    /// REVEAL: the fraction of the handle width that is pushed OFF the screen edge at rest. 0.45 off => 55%
    /// visible (the founder's tuned reveal). The SAME magnitude is used on both edges (mirrored sign), so the
    /// left and right handles reveal identically.
    static let offEdgeFraction: CGFloat = 0.45
    /// Content inset from the VISIBLE (inner) edge, as a fraction of W: the optical centre of the visible slice.
    static let contentInsetFraction: CGFloat = 0.275
    /// Per-axis nudge after the base placement (founder's tuning): X toward the SCREEN EDGE; the glyph up, the
    /// count down. Mirrored in sign on the opposite edge so both handles stay mirror images.
    /// K21 CORRECTION (Carl, 2026-07-06, device feedback): the original K21 change pushed content OUTWARD
    /// (toward the docked screen edge), which device testing showed jams the glyph + count against the outer
    /// edge of the bean on both left- and right-docked handles. Flipped back to an INWARD nudge (toward the
    /// screen centre / inner side of the bean) via `contentX`'s `+ inwardSign * contentNudgeX`, so the content
    /// sits balanced/centred within the bean instead of hugging the edge. Value halved from the reverted 6pt to
    /// 3pt inward — a full 6pt swing the other way risked overshooting past centre; 3pt is a gentle centring
    /// nudge. `inwardSign` still mirrors, so left and right docks stay symmetric.
    static let contentNudgeX: CGFloat = 3
    /// K21: both lobes also move DOWN ~15% of the tab's own height (`heightFactor · R` ≈ 96pt → ~14.4pt), on top
    /// of the existing up/down glyph/count split, so the whole content block sits lower in the tab.
    static let verticalDockNudge: CGFloat = 0.15 * heightFactor * R   // ≈14.4pt (15% of shapeHeight)
    static let glyphNudgeY: CGFloat = -2 + verticalDockNudge
    static let countNudgeY: CGFloat = 2 + verticalDockNudge
    /// Destination glyph canvas. All three destinations now share the same taller rectangular box, so Stream,
    /// Camera, and Light Table spend the same vertical space in the top lobe instead of mixing a tall Stream mark
    /// with square SF Symbols. The width still fits within the visible reveal; the height gives each mock
    /// animation enough room to read on glass.
    static let glyphCanvasWidth: CGFloat = 22
    static let glyphCanvasHeight: CGFloat = 38
    /// Backward-compatible aliases for the DEBUG rig and any local probes that still reference the old names.
    static let glyphPointSize: CGFloat = glyphCanvasWidth
    static let streamGlyphHeight: CGFloat = glyphCanvasHeight
    static let countPointSize: CGFloat = 15

    /// Full tab width (W = widthFactor·R ≈ 60pt, #15) and height (H = heightFactor·R ≈ 96pt). STATIC because
    /// they derive purely from the tuning constants above: `PeanutHandle` needs the width for its outer
    /// edge-pinned frame and the memoised `PeanutTabFace` needs both for the chrome it draws, and one
    /// definition beats two that can drift apart. The legacy lobe arithmetic (2R + gap) is retained inside
    /// `PeanutShape`; the live half-rounded tab sizes off the factors.
    static let shapeWidth: CGFloat = R * widthFactor
    static let shapeHeight: CGFloat = R * heightFactor

    var body: some View {
        // The tab FACE — glass chrome + destination glyph + count numeral, pushed 45% off the screen edge —
        // now lives in `PeanutTabFace` behind an `.equatable()` memo (see that type for the why). NOTHING it
        // draws depends on `liveDragTranslation`, so a drag tick evaluates only this thin wrapper: the memo
        // compares equal, the face's body is not re-evaluated FROM HERE, and the finger just moves an
        // already-rendered layer. "Not from here" is the whole claim — the `.stream` glyph's
        // `TimelineView(.animation)` keeps re-rendering itself off the display link regardless, memo or no
        // memo. See the CORRECTION on `PeanutTabFace`.
        let tab = PeanutTabFace(edge: edge, destination: destination, count: count, active: active)
            .equatable()

        return interactiveTab(tab)
            // Anchor against the safe area so it re-resolves in both orientations, like the existing EdgeHandle,
            // then apply the bean-placement vertical offset (nil ⇒ the historic centre). The root frame is
            // exactly the shape width and pinned hard to the matching screen edge, so the off-edge reveal is the
            // SOLE source of how far the peanut tucks — identical on both sides.
            //
            // #F14: FIXED width (`width:`, not `maxWidth:`). When a handle is mounted inside a narrower container
            // a FLEXIBLE `maxWidth` let the tab collapse to that container instead of holding its full 60pt
            // (`shapeWidth`); a hard `width` keeps the tab its true width regardless of the container it rides in.
            .frame(maxHeight: .infinity, alignment: .center)
            .offset(y: placementOffsetY)
            .frame(width: Self.shapeWidth, alignment: edge == .leading ? .leading : .trailing)
            // Replaces the former `Button`'s implicit button semantics now that the tap is gesture-driven, so
            // VoiceOver still announces one activatable button labelled `label` and UI tests keep resolving by id.
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
            .accessibilityAction { onTap() }
            // CANCELLATION — the only signal there is, and it must not race the release.
            //
            // `isDragging` is `@GestureState`, so it auto-resets on BOTH a normal release and a cancellation and
            // cannot tell them apart on its own. What separates them is `.onEnded`: a release runs it, a
            // cancellation never does. So this hook DEFERS one runloop turn and only then asks whether the axis
            // is still latched. After a release `.onEnded` has already cleared it, and this is a guaranteed
            // no-op; after a cancellation nothing cleared it, and the shell is told to rock the channel back.
            //
            // The deferral is load-bearing, not caution. Fired inline, the reset render can land BEFORE
            // `.onEnded`: the cancel would settle the channel back, and `.onEnded` would then commit a second
            // animation on the same `ringAngle`, replacing `settleBackChannel`'s and firing its completion
            // EARLY — tearing the veil off mid-turn, with all three surfaces live and rotating underneath.
            //
            // `dragAxis` is cleared HERE and in `.onEnded`, never before either has read it.
            .onChange(of: isDragging) { _, dragging in
                guard !dragging else { return }
                Task { @MainActor in
                    if dragAxis == .horizontal { onTurnCancelled?() }
                    dragAxis = nil
                }
            }
    }

    /// Where the handle renders vertically: its persisted resting offset, or — while a finger is on it — the live
    /// offset resolved from `@GestureState` through the ring's own maths, so the drag lands exactly where the
    /// release persists. This is the ONE place a drag tick's value is consumed, and the `.offset(y:)` above is
    /// the ONE thing it moves — everything the tick used to rebuild now sits behind `PeanutTabFace`'s memo.
    /// `nil` `verticalOffsetFromCenter` ⇒ the legacy vertical-CENTRE tap tab, which has no `liveOffsetForDrag`
    /// either and so never moves.
    ///
    /// The in-flight test is `isDragging`, NOT `liveDragTranslation != 0`: a zero translation is a legitimate
    /// mid-drag state (the finger back at its starting y), and testing it snapped the handle to rest under the
    /// finger. See `isDragging`.
    ///
    /// It is ALSO gated on the drag having latched to the VERTICAL axis. The same gesture now serves the channel
    /// turn, and `liveDragTranslation` keeps tracking the finger's y throughout; without this test a sideways
    /// flick that happened to drift a little vertically would slide the bean up or down while it turned the
    /// channel. A turn moves the room, not the tab.
    private var placementOffsetY: CGFloat {
        guard isDragging, dragAxis == .vertical, let liveOffsetForDrag else {
            return verticalOffsetFromCenter ?? 0
        }
        return liveOffsetForDrag(liveDragTranslation)
    }

    /// Attach the handle's gestures: the cross/wrap TAP always, plus — for ring handles (an `onReset` was
    /// supplied) — the double-tap RESET and the ONE reposition/turn DRAG. Legacy call sites (no `onReset`) keep
    /// an instant single tap with no double-tap disambiguation delay. The drag uses an 8pt activation threshold
    /// so a stationary tap always reads as a tap. `updating` (not `onChanged`) keeps the reposition's ticks
    /// inside this handle's own gesture state — see `liveDragTranslation`.
    ///
    /// ONE DRAG, TWO AXES (the edge strips are gone — Carl's call: only the beans respond to a drag). It stays
    /// ONE `DragGesture` at the SAME 8pt threshold in the SAME place rather than a second recogniser alongside,
    /// because two drags on one handle would arbitrate against each other and against the taps, and the taps
    /// surviving is the whole point. The gesture latches to an AXIS on the first tick that clears that axis's
    /// dead zone (vertical 8pt, horizontal 40pt) and holds it: VERTICAL repositions the bean, exactly as before;
    /// HORIZONTAL reports travel to the shell, which turns the channel toward this bean's own destination. X was
    /// previously discarded outright — it is the one thing this gesture does that it did not do before.
    ///
    /// `.highPriorityGesture`, not `.gesture` — matching `FloatingToolPill`, which uses it at every one of its
    /// four drag attach points and drags smoothly. It ranks the reposition drag above anything the tab subtree
    /// could recognise, so the drag can never be starved by a descendant recogniser (the failure this repo has
    /// already paid for once, in `LightTableInspectEditor`'s loupe).
    ///
    /// WHY BOTH OF THOSE ARE COPIED RATHER THAN REASONED OUT, AND WHAT THAT COST. The two load-bearing choices
    /// here — a NAMED STATIONARY coordinate space (`dragCoordinateSpace`) and `.highPriorityGesture` — are
    /// taken wholesale from `FloatingToolPill` because it is the one control in this app that demonstrably
    /// drags smoothly on these same three surfaces while doing strictly MORE per-tick work. Nine candidate
    /// mechanisms were proposed and falsified on device before that comparison was made (among them the
    /// animated glyph's `TimelineView` clock and the DEBUG memory watchdog, both since exonerated by their own
    /// controls). If this drag regresses, copy the pill again before theorising again.
    ///
    /// THE DOUBLE-TAP STILL RESOLVES, and that is load-bearing (board test AF-T5). Two independent reasons.
    /// (1) `minimumDistance: 8` — a `DragGesture` cannot recognise, and so cannot claim the touch or pre-empt
    /// anything, until the finger has travelled 8pt. A double-tap is stationary, so the drag never enters the
    /// arbitration at all and the taps resolve exactly as they did before. This is the same construction the
    /// pill relies on for its tool button: a `minimumDistance: 4` drag attached `.highPriorityGesture` OVER a
    /// `Button`, where the stationary tap still falls through to `openCard()`.
    /// (2) Priority here is measured against the tab SUBTREE, and the two `.onTapGesture`s below are applied
    /// OUTSIDE this drag, not inside it — their standing relative to the drag is what it always was. Raising
    /// the drag above `tab`'s own recognisers cannot reorder gestures that are not in `tab`.
    /// Order the taps double-then-single, as below, so the single waits on the double failing.
    @ViewBuilder
    private func interactiveTab<T: View>(_ tab: T) -> some View {
        let dragged = tab.highPriorityGesture(
            DragGesture(minimumDistance: 8, coordinateSpace: dragCoordinateSpace)
                .updating($isDragging) { _, state, _ in state = true }
                .updating($liveDragTranslation) { value, state, _ in state = value.translation.height }
                .onChanged { value in
                    // LATCH THE AXIS, once, on the first tick that clears a dead zone. Re-tested every tick
                    // until it takes, so a drag that starts ambiguous still resolves as soon as it commits.
                    //
                    // VERTICAL WINS TIES. The reposition is this handle's historic behaviour and the one a
                    // finger reaches for by accident; the turn has to be asked for deliberately, which is what
                    // the far wider horizontal dead zone says. Below both thresholds NOTHING moves — that band
                    // belongs to the tap.
                    //
                    // A HANDLE WITH NO `onTurnChanged` HAS NO HORIZONTAL AXIS AT ALL. That is how the legacy
                    // tap-only call sites and the shipped slide path keep a bean that only repositions: without
                    // this test they would still latch horizontal and silently suppress the reposition for the
                    // rest of the drag, in exchange for a callback that goes nowhere.
                    if dragAxis == nil {
                        let dx = abs(value.translation.width)
                        let dy = abs(value.translation.height)
                        if dy >= dx, dy >= Self.verticalDragDeadZone {
                            dragAxis = .vertical
                        } else if dx > dy, dx >= Self.horizontalDragDeadZone, onTurnChanged != nil {
                            dragAxis = .horizontal
                        }
                    }
                    // The vertical branch is deliberately absent: the reposition renders from `@GestureState`
                    // via `placementOffsetY`, which is why a drag tick costs one handle re-render and not a
                    // whole-shell one. Only the turn has to talk to the shell.
                    if dragAxis == .horizontal { onTurnChanged?(value.translation.width) }
                }
                .onEnded { value in
                    switch dragAxis {
                    case .vertical:   onDragEnded?(value.translation.height)
                    case .horizontal: onTurnEnded?(value.translation.width,
                                                   value.predictedEndTranslation.width)
                    case .none:       break   // never cleared a dead zone — nothing to commit
                    }
                    // Cleared only AFTER the branch above has read it. The cancellation hook in `body` defers a
                    // runloop turn precisely so it observes this clear rather than racing it.
                    dragAxis = nil
                }
        )
        if let onReset {
            dragged
                .onTapGesture(count: 2) { onReset() }
                .onTapGesture(count: 1) { onTap() }
        } else {
            dragged
                .onTapGesture { onTap() }
        }
    }
}

// MARK: - PeanutTabFace — the handle's memoised chrome (the per-drag-tick cost fix)
//
// THE PROBLEM. `PeanutHandle.body` reads `placementOffsetY`, which reads the handle's `@GestureState` drag
// translation. `DragGesture` callbacks fire at the DISPLAY REFRESH RATE (~120Hz on an iPhone 17 Pro), not at
// finger velocity, so a single slow drag re-evaluated the whole handle body ~120 times a second — and that body
// carried the two most expensive things the handle owns: the `.floatingToolsGlassChrome` glass
// (`.ultraThinMaterial` + a gradient/stroke overlay + a drop shadow) and a `TimelineView(.animation)` driving a
// `Canvas` behind `.drawingGroup()` (an offscreen render pass).
//
// THE FIX, mirroring `HubRowList` in `MyClicksHubView.swift`. There, the hub is invalidated far more often than
// its rows change, so the parent takes VALUE snapshots of what the rows genuinely depend on, hands them to an
// `.equatable()` child, and keeps the high-frequency source (the Light Table's `objectWillChange` relay) OUT of
// the child's inputs — a tick that moved no row data compares equal and the expensive body is skipped. Same
// shape here, with the drag translation playing the part of the per-frame publish: the four inputs below are
// the COMPLETE set this face draws from, and the drag translation is not among them — it is not even reachable,
// living on `PeanutHandle` as `@GestureState`. So no drag tick can dirty this view FROM ABOVE. The finger moves
// an already-rendered layer via the parent's `.offset(y:)` and nothing here is re-evaluated on its account.
//
// CORRECTION (this claim was overstated when the memo landed in d4de4697). `.equatable()` suppresses exactly one
// thing: PARENT-DRIVEN re-evaluation. It does NOT freeze this subtree. The destination glyph for `.stream` is a
// `TimelineView(.animation)` driving a `Canvas`, and a `TimelineView(.animation)` is SELF-driving — it schedules
// itself off the display link and re-renders every frame while `active` is true, memo or no memo, because
// nothing about its clock passes through this view's inputs. So the earlier reading of this comment — that the
// memo stops the animated glyph re-rendering during a drag — is false, and no measurement ever supported it.
//
// The self-driving glyph stays regardless: it has since been EXONERATED as a stutter cause on device, by the
// Reduce Motion control (which stops that clock) leaving both beans stuttering identically. And the memo still
// earns its keep on the glass chrome and its drop shadow, which genuinely ARE parent-driven only.
//
// What re-renders it from ABOVE: a notification `count` change, the surface flipping the handle's `active` flag,
// or a different `edge`/`destination` — none of which can happen mid-drag.
//
// Everything below is moved VERBATIM out of `PeanutHandle` (mirror geometry, content placement, tab outline,
// glyph selection, count numeral, the 45%-off-edge shift and the hit shape) — this is a rendering-COST change,
// not a visual one, so the drawn result is byte-identical to before.
private struct PeanutTabFace: View, Equatable {
    let edge: PeanutHandle.Edge
    let destination: PeanutHandle.Destination
    /// The BOTTOM-lobe notification count. Always rendered (0 shows a muted "0"); >= 1 shows a RED numeral.
    let count: Int
    /// Whether the destination glyph's `TimelineView(.animation)` clock runs (the handle's on-screen flag).
    let active: Bool

    /// Written out rather than synthesised so the memo's inputs are auditable at a glance: these four are the
    /// whole comparison, and the drag translation is absent by construction (it lives on `PeanutHandle`).
    /// Mirrors `HubRowList.==`. Adding a stored property here REQUIRES adding it to this comparison, or the
    /// face will render stale.
    static func == (lhs: PeanutTabFace, rhs: PeanutTabFace) -> Bool {
        lhs.edge == rhs.edge
            && lhs.destination == rhs.destination
            && lhs.count == rhs.count
            && lhs.active == rhs.active
    }

    private var shapeWidth: CGFloat { PeanutHandle.shapeWidth }
    private var shapeHeight: CGFloat { PeanutHandle.shapeHeight }

    // MARK: Mirror helpers — every left/right value is a magnitude × a mirrored sign, so the two edges match.

    /// The local x of the VISIBLE (inner) edge of the shape frame: leading handle pushes off the LEFT, so its
    /// visible edge is the RIGHT (x = W); trailing pushes off the RIGHT, so its visible edge is the LEFT (x = 0).
    private var visibleEdgeX: CGFloat { edge == .leading ? shapeWidth : 0 }
    /// The sign that points from the visible edge INWARD (toward the shape centre): leading visible edge is the
    /// right, so inward is −x; trailing visible edge is the left, so inward is +x.
    private var inwardSign: CGFloat { edge == .leading ? -1 : 1 }

    /// Horizontal offset that pushes 45% of the peanut off the screen edge. Leading pushes LEFT (negative);
    /// trailing pushes RIGHT (positive) — the same magnitude, mirrored.
    private var offEdgeShift: CGFloat {
        let off = shapeWidth * PeanutHandle.offEdgeFraction
        return edge == .leading ? -off : off
    }

    /// Shared content X (glyph + count): 0.275·W in from the visible edge, then a nudge TOWARD the INNER side
    /// (screen centre) — K21 CORRECTION: device feedback showed the prior outward nudge jammed content against
    /// the docked screen edge. Expressed in the shape's local frame so `.position(x:)` lands it identically
    /// (mirrored) on both edges.
    private var contentX: CGFloat {
        let base = visibleEdgeX + inwardSign * (shapeWidth * PeanutHandle.contentInsetFraction)
        // Toward the inner/centre side = same direction as inward.
        return base + inwardSign * PeanutHandle.contentNudgeX
    }
    /// Glyph Y = 0.3125·H (top third) − 2pt up.
    private var glyphY: CGFloat { shapeHeight * 0.3125 + PeanutHandle.glyphNudgeY }
    /// Count Y = 0.6875·H (bottom third) + 2pt down.
    private var countY: CGFloat { shapeHeight * 0.6875 + PeanutHandle.countNudgeY }

    /// The count STRING shown in the bottom lobe (#15). Up to three digits render as-is (0…999); beyond three
    /// digits the value caps to "999+" so the numeral never overflows the widened tab's visible reveal. Negative
    /// counts (never expected) clamp to 0.
    private var countText: String {
        let n = max(0, count)
        return n > 999 ? "999+" : "\(n)"
    }

    /// The half-rounded TAB outline: only the VISIBLE (inner) corners are rounded; the screen-edge corners stay
    /// square so the tab tucks flush against the edge. Leading handle pushes off the LEFT, so its visible edge is
    /// the RIGHT (round the trailing corners); trailing pushes off the RIGHT, so its visible edge is the LEFT
    /// (round the leading corners). Mirror images, like the rest of the handle's geometry.
    private func tabShape() -> UnevenRoundedRectangle {
        let r = PeanutHandle.cornerRadius
        switch edge {
        case .leading:   // tucks off LEFT -> visible (rounded) edge is the RIGHT
            return UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0,
                                          bottomTrailingRadius: r, topTrailingRadius: r,
                                          style: .continuous)
        case .trailing:  // tucks off RIGHT -> visible (rounded) edge is the LEFT
            return UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r,
                                          bottomTrailingRadius: 0, topTrailingRadius: 0,
                                          style: .continuous)
        }
    }

    /// The TOP-lobe destination glyph. Every destination renders inside the same tall rectangle:
    /// Stream keeps the matrix-waterfall, Light Table shuffles a tiny photo stack, and Camera pulses a calm
    /// focus/aperture mark. Both edges are mirror images because the glyph is positioned via the shared `contentX`
    /// above, not by anything inside this view.
    @ViewBuilder
    private var destinationGlyph: some View {
        switch destination {
        case .stream:
            StreamMatrixGlyph(active: active)
                .frame(width: PeanutHandle.glyphCanvasWidth, height: PeanutHandle.glyphCanvasHeight)
        case .lightTable:
            LightTableStackGlyph(active: active)
                .frame(width: PeanutHandle.glyphCanvasWidth, height: PeanutHandle.glyphCanvasHeight)
        case .camera:
            CameraFocusGlyph(active: active)
                .frame(width: PeanutHandle.glyphCanvasWidth, height: PeanutHandle.glyphCanvasHeight)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: shapeWidth, height: shapeHeight)
                .floatingToolsGlassChrome(tabShape(), surface: .ringBean)

            // Glyph + count placed ABSOLUTELY in the shape's local frame, each `contentX` in from the
            // visible edge — so a left handle and a right handle are exact mirror images. The STREAM
            // destination draws the bespoke matrix-waterfall glyph (#F11); every other destination uses
            // its SF Symbol.
            destinationGlyph
                .position(x: contentX, y: glyphY)
            Text(countText)
                .font(.system(size: PeanutHandle.countPointSize, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                // RED numeral only when there's something to see; muted white at zero. No red background.
                .foregroundStyle(count >= 1 ? Color.red : Color.white.opacity(0.55))
                .position(x: contentX, y: countY)
        }
        .frame(width: shapeWidth, height: shapeHeight)
        // Push 45% of the handle off the screen edge — static, no dynamic glide.
        .offset(x: offEdgeShift)
        // Clip the off-screen part so it doesn't overdraw the neighbouring panel during a slide, and make the
        // VISIBLE tab (not its full 60pt frame) the tap + drag target. Kept INSIDE the memoised face (it was
        // always the last modifier on the tab): the hit region propagates out through `.equatable()` to the
        // gestures `PeanutHandle.interactiveTab` attaches, exactly as it did when both lived in one body.
        .contentShape(tabShape().offset(x: offEdgeShift))
    }
}

// MARK: - StreamMatrixGlyph — the Stream destination's animated matrix-waterfall glyph (#F11 / #F11b)
//
// A bare, monochrome matrix-waterfall mark that stands in for the Stream in the handle's top lobe, replacing
// the old `wave.3.up` SF Symbol. It gives the Stream destination a distinct falling-glyph identity:
// a few vertical columns of stacked glyph-strokes, each with a BRIGHT head fading down into a dim tail. It
// uses the light streaming ink — a white head fading to grey (`StreamingTheme.Palette.lit` /
// `.inkFaint`), NEVER green (single-accent per the app monochrome rule). At nav size it is deliberately
// THINNED to ~3 columns so the waterfall reads clearly in the ~18pt lobe box rather than turning to mush.
//
// #F11b — ANIMATED. The glyph is a LIVE, miniature falling-glyph waterfall: when
// `active` is true the head of each column streams DOWNWARD and recycles from the top, on a simple fall law
// (head progress = (t/period + phase) mod 1, trailing cells fading behind it). The
// clock is a single shared `TimelineView(.animation)`, mounted ONLY while `active` is true — when the
// handle is off-screen (`visible` false) the caller flips `active` false and the whole `TimelineView` tears
// down, so the animated nav glyph never animates off-screen and never tanks the battery. When inactive a
// single STATIC frame is drawn (one draw, then nothing) so the layer still occupies its space at zero
// per-frame cost. The glyph fills whatever frame it is given; the ring handle gives it a tall rectangle.
private struct StreamMatrixGlyph: View {
    /// Whether the waterfall animates. Tie to the handle's `visible` flag at the call site so the
    /// `TimelineView(.animation)` clock only runs while the handle is on-screen. When false, a single
    /// static frame is drawn (one draw, no clock, no battery).
    var active: Bool = true

    /// Number of vertical columns. Thinned to 3 at nav size so the falling-glyph shape stays legible in the
    /// small lobe box (a full-screen glyph rain would use far more across a whole screen).
    private let columnCount = 3
    /// Dot cells per column, mirroring the canvas mock's dense rain columns.
    private let cellsPerColumn = 12

    // The mock's rhythm: three columns starting above the 22x38 canvas, falling 58px every 2.6s with staggered
    // negative delays. Expressed as ratios so the glyph still scales if the shared canvas size changes later.
    private static let period: Double = 2.6
    private static let delayOffsets: [Double] = [0.2, 0.65, 1.0]
    private static let columnLeftFractions: [CGFloat] = [1 / 22, 8 / 22, 15 / 22]

    var body: some View {
        Group {
            if active {
                TimelineView(.animation) { timeline in
                    canvas(now: timeline.date.timeIntervalSinceReferenceDate)
                }
            } else {
                // A still frame at t = 0 — present but frozen; one draw, then nothing.
                canvas(now: 0)
            }
        }
        .drawingGroup()             // composite off the main render tree (GPU, cheap)
        .allowsHitTesting(false)    // purely decorative — never intercepts the handle's tap
        .accessibilityHidden(true)
    }

    private func canvas(now: Double) -> some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let dot = max(1.5, size.width * (3 / 22))
            let gap = size.height * (3 / 38)
            let step = dot + gap
            let startY = -size.height * (42 / 38)
            let travel = size.height * (58 / 38)

            for c in 0..<columnCount {
                let offset = Self.delayOffsets[c % Self.delayOffsets.count]
                let cycles = (now + offset) / Self.period
                let progress = CGFloat(cycles - cycles.rounded(.down))
                let columnY = startY + progress * travel
                let x = size.width * Self.columnLeftFractions[c % Self.columnLeftFractions.count]

                for cell in 0..<cellsPerColumn {
                    let y = columnY + CGFloat(cell) * step
                    if y < -dot || y > size.height + dot { continue }

                    // Matches the mock's repeating opacity cadence while keeping the app monochrome.
                    let ordinal = cell + 1
                    let opacity: Double = ordinal.isMultiple(of: 3) ? 0.55 : (ordinal.isMultiple(of: 2) ? 0.9 : 0.25)
                    let ink = opacity > 0.8 ? StreamingTheme.Palette.lit : StreamingTheme.Palette.inkFaint
                    let rect = CGRect(x: x, y: y, width: dot, height: dot)
                    context.fill(Path(ellipseIn: rect), with: .color(ink.opacity(opacity)))
                }
            }
        }
    }
}

// MARK: - LightTableStackGlyph - the Light Table destination's animated mini-carousel glyph
//
// A small monochrome vertical photo carousel that uses the same tall rectangular nav canvas as the Stream and
// Camera glyphs. It matches the approved canvas: three tiny photo cards pass through the rectangle, fading in from
// below, centring briefly, and fading out above. This is intentionally NOT a breathing stack shuffle.
private struct LightTableStackGlyph: View {
    var active: Bool = true

    var body: some View {
        Group {
            if active {
                TimelineView(.animation) { timeline in
                    frame(now: timeline.date.timeIntervalSinceReferenceDate)
                }
            } else {
                frame(now: 0)
            }
        }
        .drawingGroup()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func frame(now: Double) -> some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }

            let plate = CGSize(width: size.width * (18 / 22), height: size.height * (20 / 38))
            let left = size.width * (2 / 22)
            let radius = max(2, size.width * (4 / 22))
            let stroke = max(0.85, size.width * (1.5 / 22))

            for phaseOffset in [0.0, 1.4, 2.8] {
                let phase = positiveRemainder(now - phaseOffset, modulo: 4.2) / 4.2
                let pose = carouselPose(phase: phase, size: size)
                let rect = CGRect(x: left + (plate.width * (1 - pose.scale) / 2),
                                  y: pose.y + (plate.height * (1 - pose.scale) / 2),
                                  width: plate.width * pose.scale,
                                  height: plate.height * pose.scale)
                drawPlate(in: &context, rect: rect, radius: radius * pose.scale,
                          stroke: stroke, opacity: pose.opacity)
            }
        }
    }

    private func positiveRemainder(_ value: Double, modulo: Double) -> Double {
        let remainder = value.truncatingRemainder(dividingBy: modulo)
        return remainder >= 0 ? remainder : remainder + modulo
    }

    private func carouselPose(phase: Double, size: CGSize) -> (y: CGFloat, scale: CGFloat, opacity: Double) {
        let frames: [(phase: Double, y: CGFloat, scale: CGFloat, opacity: Double)] = [
            (0.00, size.height * (38 / 38), 0.82, 0.0),
            (0.12, size.height * (23 / 38), 0.90, 0.35),
            (0.34, size.height * (10 / 38), 1.00, 0.95),
            (0.56, -size.height * (3 / 38), 0.90, 0.35),
            (0.68, -size.height * (18 / 38), 0.82, 0.0),
            (1.00, -size.height * (18 / 38), 0.82, 0.0)
        ]

        for index in 0..<(frames.count - 1) where phase >= frames[index].phase && phase <= frames[index + 1].phase {
            let start = frames[index]
            let end = frames[index + 1]
            let raw = (phase - start.phase) / (end.phase - start.phase)
            let eased = 0.5 - 0.5 * cos(raw * Double.pi)
            return (lerp(start.y, end.y, eased),
                    lerp(start.scale, end.scale, eased),
                    lerp(start.opacity, end.opacity, eased))
        }

        return (frames[0].y, frames[0].scale, frames[0].opacity)
    }

    private func lerp(_ start: CGFloat, _ end: CGFloat, _ phase: Double) -> CGFloat {
        start + (end - start) * CGFloat(phase)
    }

    private func lerp(_ start: Double, _ end: Double, _ phase: Double) -> Double {
        start + (end - start) * phase
    }

    private func drawPlate(in context: inout GraphicsContext,
                           rect: CGRect,
                           radius: CGFloat,
                           stroke: CGFloat,
                           opacity: Double) {
        let path = Path(roundedRect: rect, cornerRadius: radius)
        context.fill(path, with: .color(Color.black.opacity(0.18)))
        context.stroke(path, with: .color(Color.white.opacity(opacity)), lineWidth: stroke)

        let topLine = CGRect(x: rect.minX + rect.width * 0.17,
                             y: rect.minY + rect.height * 0.20,
                             width: rect.width * 0.66,
                             height: max(1, rect.height * 0.18))
        context.fill(Path(roundedRect: topLine, cornerRadius: topLine.height / 2),
                     with: .color(Color.white.opacity(opacity * 0.35)))

        let bottomLine = CGRect(x: rect.minX + rect.width * 0.17,
                                y: rect.maxY - rect.height * 0.28,
                                width: rect.width * 0.56,
                                height: max(0.75, rect.height * 0.075))
        context.fill(Path(roundedRect: bottomLine, cornerRadius: bottomLine.height / 2),
                     with: .color(Color.white.opacity(opacity * 0.55)))
    }
}

// MARK: - CameraFocusGlyph - the Camera destination's animated iris-shutter glyph
//
// Native SwiftUI translation of origin/main's canonical `iris-shutter-22x38.svg`: six physical blades in a
// 22x38 crop and the seam-patch repaint that restores the cyclic blade overlap near open. In the bean-handle
// nav glyph, the dark blade/backplate areas are deliberately translucent so the frosted handle material reads
// through; only the iris edge detail stays crisp. The host still supplies the same shared taller glyph canvas.
private struct CameraFocusGlyph: View {
    var active: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Horizontal nudge for the iris mechanism centre within the 22 x 38 slot (fraction of
    /// width). At the rest/open swing pose the aperture opening sits ~1.8 pt right of optical
    /// centre; shifting left balances left/right margins within the glyph canvas on glass.
    private static let mechanismCenterOffsetX: CGFloat = -1.8 / 22

    var body: some View {
        Group {
            if active && !reduceMotion {
                TimelineView(.animation) { timeline in
                    canvas(now: timeline.date.timeIntervalSinceReferenceDate)
                }
            } else {
                canvas(now: 0)
            }
        }
        .drawingGroup()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func canvas(now: Double) -> some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }

            let center = CGPoint(x: size.width / 2 + size.width * Self.mechanismCenterOffsetX,
                                 y: size.height / 2)
            let scale = 2.6 * size.width / 22
            let swing = swingAngle(at: now)
            let seamOpacity = seamPatchOpacity(at: now)
            let slotRadius = max(2, size.width * (3 / 22))
            let slot = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: slotRadius)

            context.clip(to: slot)

            let mechanismTransform = CGAffineTransform.identity
                .translatedBy(x: center.x, y: center.y)
                .rotated(by: .pi / 6)
                .scaledBy(x: scale, y: scale)

            for bladeIndex in 0..<6 {
                drawBlade(in: &context, mechanismTransform: mechanismTransform, bladeIndex: bladeIndex,
                          swingDegrees: swing, opacity: 1)
            }

            context.drawLayer { layer in
                layer.concatenate(mechanismTransform)
                layer.clip(to: seamPatchPath())
                drawBlade(in: &layer, mechanismTransform: .identity, bladeIndex: 0,
                          swingDegrees: swing, opacity: seamOpacity)
            }

            context.stroke(Path(roundedRect: CGRect(x: 0.25, y: 0.25, width: size.width - 0.5, height: size.height - 0.5),
                                cornerRadius: max(1, slotRadius - 0.25)),
                           with: .color(Color(red: 154 / 255, green: 154 / 255, blue: 164 / 255).opacity(0.6)),
                           lineWidth: max(0.35, size.width * (0.5 / 22)))
        }
    }

    private func drawBlade(in context: inout GraphicsContext,
                           mechanismTransform: CGAffineTransform,
                           bladeIndex: Int,
                           swingDegrees: Double,
                           opacity: Double) {
        let bladeTransform = mechanismTransform
            .rotated(by: Double(bladeIndex) * .pi / 3)
            .translatedBy(x: 9.6, y: 0)
            .rotated(by: swingDegrees * .pi / 180)
            .translatedBy(x: -9.6, y: 0)
        let scale = hypot(bladeTransform.a, bladeTransform.c)
        let origin = CGPoint.zero.applying(bladeTransform)

        context.fill(bladePath().applying(bladeTransform),
                     with: .radialGradient(Gradient(stops: [
                        .init(color: Color.white.opacity(0.03 * opacity), location: 0),
                        .init(color: Color.white.opacity(0.08 * opacity), location: 0.55),
                        .init(color: Color(red: 154 / 255, green: 154 / 255, blue: 164 / 255).opacity(0.14 * opacity), location: 1)
                     ]), center: origin, startRadius: 0, endRadius: 12 * scale))

        let bevel = Color(red: 154 / 255, green: 154 / 255, blue: 164 / 255)
        let strokeWidth = max(0.25, 0.16 * scale)
        context.stroke(leadingEdgePath().applying(bladeTransform),
                       with: .linearGradient(Gradient(stops: [
                        .init(color: bevel.opacity(0), location: 0),
                        .init(color: bevel.opacity(0.3 * opacity), location: 0.5),
                        .init(color: bevel.opacity(0.85 * opacity), location: 0.8),
                        .init(color: bevel.opacity(0.95 * opacity), location: 1)
                       ]),
                       startPoint: CGPoint(x: -2.4, y: -2.42).applying(bladeTransform),
                       endPoint: CGPoint(x: 2.74, y: 10.24).applying(bladeTransform)),
                       style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round))

        context.stroke(cuttingEdgePath().applying(bladeTransform),
                       with: .linearGradient(Gradient(stops: [
                        .init(color: bevel.opacity(1 * opacity), location: 0),
                        .init(color: bevel.opacity(1 * opacity), location: 0.42),
                        .init(color: bevel.opacity(0.25 * opacity), location: 0.7),
                        .init(color: bevel.opacity(0), location: 1)
                       ]),
                       startPoint: CGPoint(x: 8.38, y: -2.89).applying(bladeTransform),
                       endPoint: CGPoint(x: -2.4, y: -2.42).applying(bladeTransform)),
                       style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round))
    }

    private func bladePath() -> Path {
        var path = cuttingEdgePath()
        path.addQuadCurve(to: CGPoint(x: 2.74, y: 10.24), control: CGPoint(x: -1.87, y: 4.74))
        path.addArc(center: .zero, radius: 10.6, startAngle: .degrees(75), endAngle: .degrees(-18),
                    clockwise: true)
        path.addQuadCurve(to: CGPoint(x: 8.38, y: -2.89), control: CGPoint(x: 9.4, y: -3.6))
        path.closeSubpath()
        return path
    }

    private func cuttingEdgePath() -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 8.38, y: -2.89))
        path.addArc(center: CGPoint(x: 2.812, y: -6.788), radius: 6.8,
                    startAngle: .degrees(35), endAngle: .degrees(140), clockwise: false)
        return path
    }

    private func leadingEdgePath() -> Path {
        var path = Path()
        path.move(to: CGPoint(x: -2.4, y: -2.42))
        path.addQuadCurve(to: CGPoint(x: 2.74, y: 10.24), control: CGPoint(x: -1.87, y: 4.74))
        return path
    }

    private func seamPatchPath() -> Path {
        var path = Path()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 12.98, y: -5.25))
        path.addArc(center: .zero, radius: 14,
                    startAngle: .degrees(atan2(-5.25, 12.98) * 180 / .pi),
                    endAngle: .degrees(atan2(9, 10.72) * 180 / .pi),
                    clockwise: false)
        path.closeSubpath()
        return path
    }

    private func swingAngle(at now: Double) -> Double {
        let t = positiveRemainder(now, modulo: 3) / 3
        switch t {
        case 0..<0.12:
            return -25.5
        case 0.12..<0.38:
            return interpolate(from: -25.5, to: -5.5, phase: (t - 0.12) / 0.26,
                               c1x: 0.55, c1y: 0, c2x: 0.45, c2y: 1)
        case 0.38..<0.55:
            return -5.5
        case 0.55..<0.85:
            return interpolate(from: -5.5, to: -25.5, phase: (t - 0.55) / 0.30,
                               c1x: 0.3, c1y: 0, c2x: 0.25, c2y: 1)
        default:
            return -25.5
        }
    }

    private func seamPatchOpacity(at now: Double) -> Double {
        let t = positiveRemainder(now, modulo: 3) / 3
        switch t {
        case 0..<0.12:
            return 1
        case 0.12..<0.30:
            return 1 - ((t - 0.12) / 0.18)
        case 0.30..<0.62:
            return 0
        case 0.62..<0.85:
            return (t - 0.62) / 0.23
        default:
            return 1
        }
    }

    private func positiveRemainder(_ value: Double, modulo: Double) -> Double {
        let remainder = value.truncatingRemainder(dividingBy: modulo)
        return remainder >= 0 ? remainder : remainder + modulo
    }

    private func interpolate(from start: Double, to end: Double, phase: Double,
                             c1x: Double, c1y: Double, c2x: Double, c2y: Double) -> Double {
        start + (end - start) * cubicBezierY(forX: phase, c1x: c1x, c1y: c1y, c2x: c2x, c2y: c2y)
    }

    private func cubicBezierY(forX x: Double, c1x: Double, c1y: Double, c2x: Double, c2y: Double) -> Double {
        var lower = 0.0
        var upper = 1.0
        var t = x
        for _ in 0..<8 {
            let estimate = cubicBezier(t, 0, c1x, c2x, 1)
            if estimate < x {
                lower = t
            } else {
                upper = t
            }
            t = (lower + upper) / 2
        }
        return cubicBezier(t, 0, c1y, c2y, 1)
    }

    private func cubicBezier(_ t: Double, _ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double) -> Double {
        let u = 1 - t
        return u * u * u * p0 + 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t * p3
    }
}

// MARK: - PeanutShape — the continuous two-lobe outline with a smoothed concave waist
//
// Built in the rect (width = 2R, height = 2R + gap), origin top-left, lobes centred horizontally. The outline is
// one continuous path: top lobe arc (open at the bottom) -> right concave fillet arc into the waist -> bottom
// lobe arc -> left concave fillet arc back up. The concave fillets (radius `waistFillet`) replace the sharp cusp
// where two tangent circles would meet, pinching the waist to ~0.85 of the lobe width with a soft fillet.
private struct PeanutShape: Shape {
    let lobeRadius: CGFloat   // R
    let lobeGap: CGFloat      // centre-to-centre vertical distance
    let waistFillet: CGFloat  // concave smoothing radius at the waist

    func path(in rect: CGRect) -> Path {
        let r = lobeRadius
        let cx = rect.midX
        let topC = CGPoint(x: cx, y: rect.minY + r)            // top lobe centre
        let botC = CGPoint(x: cx, y: rect.minY + r + lobeGap)  // bottom lobe centre
        let halfGap = lobeGap / 2                              // each lobe centre is halfGap from the waist line
        let waistY = (topC.y + botC.y) / 2

        // The concave waist fillet, computed by EXTERNAL TANGENCY so the outline is one smooth curve — no cusp,
        // no crossing. Each side has a fillet circle of radius `f` whose centre sits OUT to the side at the waist
        // line; the fillet bulges INWARD (concave), externally tangent to both lobes. External tangency means the
        // fillet centre is `r + f` from each lobe centre. By symmetry the fillet centre is on the waist line, so
        // its horizontal distance from the axis is dx = sqrt((r+f)² - halfGap²). `f` is clamped so a real
        // (non-NaN) dx exists and the pinch stays inside the lobe width.
        let f = max(0, min(waistFillet, r - 0.5))
        let need = (r + f) * (r + f) - halfGap * halfGap
        // If the gap is too wide for the chosen fillet to reach (or f≈0), fall back to two plain tangent circles
        // (a soft cusp) rather than draw a broken curve — fail to the simplest correct shape, never a glitch.
        guard need > 0 else { return twoLobeFallback(topC: topC, botC: botC, r: r) }
        let dx = need.squareRoot()
        let rightFilletC = CGPoint(x: cx + dx, y: waistY)
        let leftFilletC  = CGPoint(x: cx - dx, y: waistY)

        // The tangent point between a lobe and a fillet lies ON the line joining their centres, `r` out from the
        // lobe centre. The angle (measured at the lobe centre, screen coords with +y DOWN) toward the right
        // fillet from the TOP lobe:
        let aTopRight = atan2(rightFilletC.y - topC.y, rightFilletC.x - topC.x)   // points down-right
        let aBotRight = atan2(rightFilletC.y - botC.y, rightFilletC.x - botC.x)   // points up-right
        // The angle at the fillet centre toward each lobe's tangent point (the fillet arc sweeps BETWEEN these).
        let fTopRight = atan2(topC.y - rightFilletC.y, topC.x - rightFilletC.x)   // up-left
        let fBotRight = atan2(botC.y - rightFilletC.y, botC.x - rightFilletC.x)   // down-left
        let aTopLeft = atan2(leftFilletC.y - topC.y, leftFilletC.x - topC.x)      // down-left
        let aBotLeft = atan2(leftFilletC.y - botC.y, leftFilletC.x - botC.x)      // up-left
        let fTopLeft = atan2(topC.y - leftFilletC.y, topC.x - leftFilletC.x)      // up-right
        let fBotLeft = atan2(botC.y - leftFilletC.y, botC.x - leftFilletC.x)      // down-right

        var p = Path()
        // Top lobe: sweep clockwise from the TOP (-90°) around the RIGHT down to the right-waist tangent.
        p.addArc(center: topC, radius: r,
                 startAngle: .radians(-Double.pi / 2), endAngle: .radians(aTopRight), clockwise: false)
        // Right fillet: concave arc from the top-lobe tangent down to the bottom-lobe tangent (sweep the SHORT
        // way, which is clockwise:true here — the fillet bulges inward toward the axis).
        p.addArc(center: rightFilletC, radius: f,
                 startAngle: .radians(fTopRight), endAngle: .radians(fBotRight), clockwise: true)
        // Bottom lobe: clockwise from the right-waist tangent around the BOTTOM to the left-waist tangent.
        p.addArc(center: botC, radius: r,
                 startAngle: .radians(aBotRight), endAngle: .radians(aBotLeft), clockwise: false)
        // Left fillet: concave arc from the bottom-lobe tangent up to the top-lobe tangent.
        p.addArc(center: leftFilletC, radius: f,
                 startAngle: .radians(fBotLeft), endAngle: .radians(fTopLeft), clockwise: true)
        // Top lobe: from the left-waist tangent back up to the top, closing the outline.
        p.addArc(center: topC, radius: r,
                 startAngle: .radians(aTopLeft), endAngle: .radians(Double.pi * 1.5), clockwise: false)
        p.closeSubpath()
        return p
    }

    /// Degenerate fallback: two plain tangent lobe circles (a soft cusp at the waist) when the chosen fillet
    /// can't span the gap. Correct and continuous, just without the smoothed pinch — never a broken curve.
    private func twoLobeFallback(topC: CGPoint, botC: CGPoint, r: CGFloat) -> Path {
        var p = Path()
        p.addArc(center: topC, radius: r, startAngle: .radians(-Double.pi / 2),
                 endAngle: .radians(Double.pi / 2), clockwise: false)
        p.addArc(center: botC, radius: r, startAngle: .radians(Double.pi / 2),
                 endAngle: .radians(Double.pi * 1.5), clockwise: false)
        p.closeSubpath()
        return p
    }
}

// MARK: - StreamGlyphRig — camera-less sim harness for the animated Stream matrix glyph (#F11b)
//
// A DEBUG-only rig that mounts the (file-private) `StreamMatrixGlyph` and a full `.stream` `PeanutHandle` on a
// dark camera-like ground, so the animated nav glyph can be screenshotted + frame-grabbed on the camera-less
// sim without a signed-in account (the real ring sits behind the sign-in gate). Gated by `-StreamGlyphRig`,
// consistent with the repo's other `-…Rig` harnesses. Also exposes an `active` toggle so the on→off clock
// teardown (the off-screen CPU guard) can be eyeballed: flip it off and the rain freezes instantly.
#if DEBUG
struct StreamGlyphRig: View {
    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains("-StreamGlyphRig") }

    @State private var active = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 24) {
                Text("Stream matrix glyph — #F11b")
                    .font(.system(size: 15, weight: .semibold, design: .default))
                    .foregroundStyle(Color.white.opacity(0.7))

                // The glyph at its true nav size, on the dark ground it reads against in the handle.
                StreamMatrixGlyph(active: active)
                    .frame(width: PeanutHandle.glyphPointSize, height: PeanutHandle.streamGlyphHeight)
                    .background(Color.black.opacity(0.5))
                    .border(Color.white.opacity(0.15), width: 0.5)

                // A 3× scaled-up copy so the streaming strokes are easy to see in a screenshot.
                StreamMatrixGlyph(active: active)
                    .frame(width: 72, height: 144)
                    .background(Color.black.opacity(0.5))
                    .border(Color.white.opacity(0.15), width: 0.5)

                // The full handle, exactly as the ring mounts it for a `.stream` destination. Labeled `onTap:`
                // (not a trailing closure) so it binds to `onTap` now that the handle has trailing placement
                // closures; this rig omits the bean-placement params, so the handle stays a centred tap tab.
                PeanutHandle(edge: .leading, destination: .stream,
                             count: 3,
                             label: "Open the Stream",
                             identifier: "stream-glyph-rig-handle",
                             onTap: { }, active: active)
                    .frame(width: 200, height: 140)

                Toggle("active (clock runs)", isOn: $active)
                    .tint(.white)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .frame(width: 240)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}
#endif
