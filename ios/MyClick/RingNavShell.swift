#if DEBUG
import SwiftUI
import CoreGraphics
import os

// MARK: - RingNavShell — a THREE-surface RING: Stream — Camera — Light Table (prototype, dev-gated)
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
//                - surface == .stream     : Stream at x = 0 (covering the camera); the right handle / right
//                                           cross-drag slides it back off the LEFT to reveal the camera.
//                - surface == .lightTable : Light Table at x = 0; the left handle / left cross-drag slides it off
//                                           the RIGHT to the camera.
//                - WRAP (Stream <-> Light Table, handle only): a direct animated slide (one off as the other in).
//   }
//
// `screenW` (the off-screen offset magnitude) prefers the injected `glassWidth`, else the overlay reader's width;
// it ONLY positions the overlays — the CAMERA does not depend on it and full-bleeds regardless. The overlay
// container is `.clipped()` to the screen, so any imperfect `screenW` can only fail to push a surface fully
// off-screen and the clip then hides the sliver — the camera is robust to ANY measurement error.
//
// The two ADJACENT transitions (Camera<->Stream, Camera<->Light Table) use the narrow `crossDragStrip`
// finger-tracking cross-drag (`.highPriorityGesture`): the incoming surface tracks the finger (`dragTranslation`)
// sliding over the camera; release commits or settles back. The WRAP (Stream<->Light Table — the two ends of the
// line) cross-drags the ACTIVE surface off in the drag direction and commits to the animated `wrap` jump (F14 —
// was handle-only; now every edge has the same 60pt drag-handle affordance). The shell is `.ignoresSafeArea()`
// so the overlay reader's `proxy.size` is the true glass, exactly the orientation fix CameraStreamShell carries.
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
//   - ALL three surfaces (Camera, Stream, Light Table) carry BOTH the peanut handle AND the edge cross-drag
//     (`crossDragStrip`) on BOTH edges (F14). The two ADJACENT transitions (Camera<->Stream, Camera<->Light
//     Table) cross-drag the neighbouring surface in/out; the two WRAP transitions (Stream<->Light Table) drag
//     the active surface off and commit to the animated `wrap` jump (no neighbouring surface to slide in).
//   - The Light Table's filmstrip pages photos with a horizontal swipe on the centred plate; the 32pt
//     `crossDragStrip` is `highPriorityGesture` and owns the very edge, so an edge-swipe crosses surfaces
//     while an interior swipe still pages the reel. (Device-verify the boundary — sim swipes can't surface the
//     gesture-priority interaction that only shows on real touch hardware.)
//
// DEV-GATED: mounted ONLY under `-RingNav` (see MyClickApp.rootView) or via Settings > Developer > "Ring nav
// (prototype)". The default/production camera path is byte-unchanged.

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
// `StreamView` still mounts/unmounts with the surface. It builds the client / read-state / model EXACTLY
// as the rig's non-seeded in-app live path does — `StreamingUIRig.liveStreamClient()` mirrors
// `StreamingUIRoot`'s `forceLive:true` `else` branch (live `SupabaseStreamRelayApiClient` WITH
// `crypto: Backend.crypto`, NO `StreamingLiveRealPocket` seeding, the launch-arg world + group-key
// resolver) — and constructs the `ReadStateStore` + `StreamViewModel` once. Net effect: leaving and
// returning to the Stream reuses the same model, so filters AND decrypted photos persist.
@MainActor
final class StreamHolder: ObservableObject {
    let readState: ReadStateStore
    let model: StreamViewModel

    init() {
        let client = StreamingUIRig.liveStreamClient()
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
        let cache = StreamHolder.makeDisplayCache()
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
        self.model = StreamViewModel(api: client, readState: readState, displayCache: cache)
    }

    private static let cacheLog = Logger(subsystem: "camera.myclick", category: "stream-display-cache")

    /// Build the encrypted on-disk display cache at <ApplicationSupport>/displaycache with the DISTINCT
    /// display-cache device key. Returns nil (fail-soft) if Application Support / the Keychain key is
    /// unavailable — the feed then runs cache-less.
    @MainActor
    private static func makeDisplayCache() -> StreamDisplayCacheStore? {
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            let dir = base.appendingPathComponent("displaycache", isDirectory: true)
            // DISTINCT service/account from the pocket's `com.myclick.pocket` so the cache key (and thus the
            // whole cache) can drop without touching the pocket. Device-bound, non-synchronizable (free from
            // KeychainStoreKeyProvider's defaults). On the simulator use the dev key so a seeded cache
            // survives relaunch the same way the pocket does.
            let keyProvider: StoreKeyProviding = {
                #if targetEnvironment(simulator)
                if SimulatorDevStoreKeys.isActive {
                    return InMemoryStoreKeyProvider(key: SimulatorDevStoreKeys.displayCache)
                }
                #endif
                return KeychainStoreKeyProvider(service: "com.myclick.displaycache", account: "device-store-key")
            }()
            return try StreamDisplayCacheStore(directory: dir, keyProvider: keyProvider)
        } catch {
            cacheLog.error("display-cache open failed (running cache-less): \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}

struct RingNavShell: View {
    @ObservedObject var model: ViewfinderModel
    @ObservedObject var queue: ReviewQueue
    @ObservedObject var settings: AppSettings

    /// The LONG-LIVED Stream composition (Task A). Owned here as a `@StateObject` so the
    /// `StreamViewModel` (with its `decryptedImages` / `displayDecrypting` / `side` / `zoom` /
    /// `hiddenClicks`), its `SupabaseStreamRelayApiClient`, and the `ReadStateStore` are created ONCE and
    /// persist for the app session. `streamPanel` hands this model to a fresh `StreamView` on each mount;
    /// only the heavy view comes and goes with the surface, never the model or its caches.
    @StateObject private var streamHolder = StreamHolder()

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
    private enum Surface: Int, CaseIterable { case stream = 0, camera = 1, lightTable = 2 }
    @State private var surface: Surface = .camera

    /// The RELIABLE true screen size for the overlay layer + the off-screen park offset. `ViewfinderView`
    /// measures the device-true glass at its own full-bleed root and mirrors it to `model.deviceScreenSize`;
    /// that is correct on both the simulator and device. `UIScreen.main.bounds` is the last-resort fallback
    /// ONLY until the camera's first layout pass lands — it cannot be trusted as the primary source (it
    /// reported a phantom ~655pt width on a 402pt screen, inflating the whole ring overlay in build 957).
    private var ringScreenSize: CGSize {
        let s = model.deviceScreenSize
        return (s.width > 1 && s.height > 1) ? s : UIScreen.main.bounds.size
    }

    /// The live horizontal drag offset while a cross-drag is in progress (points), added on top of the resting
    /// offset so the panels track the finger. Zeroed (animated) when the drag ends. Same role as CameraStreamShell.
    @State private var dragTranslation: CGFloat = 0

    /// The cross animation — a smooth horizontal move so it reads as "crossing to the next room" (~0.3s). Same
    /// spring CameraStreamShell uses; also drives the WRAP cross-fade.
    private let crossAnimation: Animation = .spring(response: 0.34, dampingFraction: 0.86)

    /// Width of the live edge strip recognising the cross-drag (Camera + Stream only). Matches CameraStreamShell.
    static let edgeStripWidth: CGFloat = 32

    var body: some View {
        // CONFIRMED (build 946): the bare ViewfinderView body full-bleeds. The ring is restored via a SIMPLE
        // `.overlay` — NO GeometryReader and NO `.ignoresSafeArea()` on the overlay container. That exact pair
        // (a greedy reader + a safe-area override inside the overlay) was silently collapsing the camera to a
        // ~265pt column on device. A plain overlay conforms to the camera's own frame and never imposes geometry
        // on it. The overlay surfaces park off-screen using the live `UIScreen` width (re-read per render, so it
        // tracks rotation) and the whole layer is clipped so a parked surface can never peek over the camera.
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
                    .animation(crossAnimation, value: surface)
                    .clipped()
                }
            }
            // ORIENTATION GATE (#F19). The CAMERA rotates to landscape (a photographer turns the phone for a
            // wide shot — the landscape "Model C" fix anchors the shutter to the physical orientation); the
            // Stream and Light Table are vertical reading/review surfaces and are PORTRAIT-LOCKED. On every
            // surface change we set the shared `OrientationGate.mask` accordingly, then ask UIKit to re-query
            // the AppDelegate's `supportedInterfaceOrientationsFor` (a per-frame PULL — it won't repaint on its
            // own). This is separate from `model.physicalOrientation`, the shutter-anchor signal: the mask
            // decides whether landscape is even PERMITTED for this surface; `physicalOrientation` reacts to the
            // device within what's allowed. Seeded on appear so a remount re-syncs to the current surface.
            .onAppear { applyOrientationGate(for: surface) }
            .onChange(of: surface) { _, newSurface in applyOrientationGate(for: newSurface) }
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

    /// The horizontal offset (points) for an OVERLAY surface, given the current `surface` and the off-screen
    /// magnitude `screenW`:
    ///   - When that overlay is the active surface, it sits at `0 + dragTranslation` (centred over the camera).
    ///   - Otherwise it parks one screen off its ring side: the Stream off the LEFT (`-screenW`), the Light Table
    ///     off the RIGHT (`+screenW`) — plus the live drag so an incoming surface tracks the finger as it slides
    ///     over the camera. Released drag commits (the `surface` flips) or settles back (`dragTranslation -> 0`).
    /// `screenW` is passed in per-pass (true glass when injected, else the reader) so it re-resolves on rotation.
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
        Color.black
            .overlay {
                if let frame = model.displayImage {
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
    /// `externalStreamBack`). The model is built exactly as the rig's non-seeded live path builds it (live
    /// relay + `Backend.crypto`, no pocket seed) — see `StreamHolder`.
    @ViewBuilder
    private var streamPanel: some View {
        StreamView(model: streamHolder.model, onBack: { cross(to: .camera) })
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
    }

    // MARK: - Light Table surface (overlay, ring index 2 — parks off the RIGHT)

    /// PURE Light Table CONTENT — no edge overlays (handles live on `edgeAffordances`). The SAME REAL
    /// `LightTableSession` the camera's ViewfinderView owns (`model.lightTable`) — so the founder's ACTUAL
    /// captures appear here, and a clean REAL empty table when there are none. No seeded mock content.
    @ViewBuilder
    private var lightTablePanel: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let session = model.lightTable {
                // The SAME REAL Light Table session the camera's ViewfinderView owns (`model.lightTable`) — the
                // founder's ACTUAL captures appear here. NOW FULLY WIRED to PARITY with the camera's own mount
                // (it was a minimal prototype init before, so develop/publish/import didn't work): the live
                // publish context (so a downward flick seals + uploads through the real relay), the device-true
                // safe area + size mirrored off the camera root (so the loupe lays out correctly on device), the
                // mic toggle, the glyph rotation (landscape), and the Mode B import handler. Identical to
                // `ViewfinderView`'s showReview mount — the ring's Light Table is no longer a half-wired stub.
                LightTableView(session: session,
                               liveFrame: model.displayImage,
                               saver: PhotoLibrarySaver(),
                               publishContext: PublishContext.live(
                                   contributingClicks: model.contributingClicks.map {
                                       (clickID: $0.clickID, name: $0.name)
                                   },
                                   // F9b shared-cache resolver (sibling of the ViewfinderView call site):
                                   // resolve the band's Click id through `ClickNameCache.shared` — the
                                   // SAME source the Hub and the Viewfinder Light Table read — so a
                                   // contributing Click no longer in the live union still shows its real
                                   // name, not a raw id prefix. Live-union kept as a cold-start fallback.
                                   liveClickName: { id in
                                       ClickNameCache.shared.displayName(forClick: id)
                                       ?? model.contributingClicks.first(where: { $0.clickID == id })?.name
                                   },
                                   liveFamilyClick: { id in model.familyClickIDs.contains(id) },
                                   pocket: model.pocketStore),
                               deviceSafeArea: model.deviceSafeArea,
                               deviceScreenSize: model.deviceScreenSize,
                               processingCount: model.processingCount,
                               micEnabled: settings.micEnabled,
                               onMicToggle: { settings.micEnabled.toggle() },
                               onPowerOff: {
                                   // The Light Table's power switch returns to the camera (the ring's home).
                                   cross(to: .camera)
                               },
                               onImport: { images, onProgress, onTick in
                                   await model.importImages(images, onProgress: onProgress, onTick: onTick)
                               },
                               // MODE B — finish-current-then-stop for the attended import (ADR-0026, item #19).
                               onCancelImport: { model.cancelImport() })
            } else {
                // The session is nil ONLY if the encrypted pocket couldn't open (no Keychain key, etc.) — the
                // same fail-soft state the camera shows. Calm placeholder, never a crash.
                Color.black.ignoresSafeArea()
                    .overlay(Text("Light Table unavailable").foregroundStyle(.white.opacity(0.6)))
            }
        }
    }

    // MARK: - Edge affordances — the handles + cross-drag strips, riding ABOVE everything (outside the clip)

    /// The edge handles for the CURRENT surface, mounted on a full-screen layer that sits ON TOP of the camera
    /// AND the (clipped) overlay surfaces — so the camera's own handles are reachable over the full-bleed preview,
    /// and no handle is ever clipped. Only ONE surface's pair is hit-testable at a time (the others are
    /// `opacity 0` + `allowsHitTesting(false)` via the `visible:` flag), so the inactive handles never steal
    /// touches.
    //
    // F14 — ALL three surfaces now carry BOTH the peanut handle AND the edge cross-drag (`edgeWithDrag`) on
    // BOTH edges. The two ADJACENT transitions (Camera<->Stream, Camera<->Light Table) cross-drag the
    // neighbouring surface in/out as before. The two WRAP transitions (Stream<->Light Table, the ends of the
    // line) cross-drag the ACTIVE surface off in the drag direction (the camera root shows through mid-drag,
    // covered by `cameraFreeze`) and commit to the animated `wrap` jump — so the WRAP edges get the same
    // 60pt drag-handle affordance as the adjacent edges, even though there is no neighbouring surface to
    // slide in during the drag. The handle's icon is universal: every handle pointing at a given destination
    // renders that destination's glyph (`destinationGlyph`), so the affordance reads the same on every surface.
    @ViewBuilder
    private var edgeAffordances: some View {
        ZStack {
            // ── CAMERA surface (home) ──────────────────────────────────────────────────────────────────────
            // LEFT edge -> Stream (cross-drag + handle): drag RIGHT slides the Stream in from the left.
            edgeWithDrag(
                edge: .leading,
                handle: PeanutHandle(edge: .leading, destination: .stream,
                                     count: inboundUnseenCount,
                                     label: "Open the Stream",
                                     identifier: "ring-handle-camera-to-stream",
                                     active: surface == .camera) { cross(to: .stream) },
                alignment: .leading,
                visible: surface == .camera,
                commit: { shouldCross in shouldCross ? cross(to: .stream) : settleBack() }
            )
            // RIGHT edge -> Light Table (cross-drag + handle): drag LEFT slides the Light Table in from the right.
            edgeWithDrag(
                edge: .trailing,
                handle: PeanutHandle(edge: .trailing, destination: .lightTable,
                                     count: lightTableReviewCount,
                                     label: "Open the Light Table",
                                     identifier: "ring-handle-camera-to-lighttable") { cross(to: .lightTable) },
                alignment: .trailing,
                visible: surface == .camera,
                commit: { shouldCross in shouldCross ? cross(to: .lightTable) : settleBack() }
            )

            // ── STREAM surface ─────────────────────────────────────────────────────────────────────────────
            // RIGHT edge -> Camera (cross-drag + handle): drag LEFT slides the Stream off to the left, revealing
            // the camera (Stream feed scrolls vertically, so a horizontal edge-pan is safe).
            edgeWithDrag(
                edge: .trailing,
                handle: PeanutHandle(edge: .trailing, destination: .camera, count: 0,
                                     label: "Back to the camera",
                                     identifier: "ring-handle-stream-to-camera") { cross(to: .camera) },
                alignment: .trailing,
                visible: surface == .stream,
                commit: { shouldCross in shouldCross ? cross(to: .camera) : settleBack() }
            )
            // LEFT edge -> Light Table (the WRAP — cross-drag + handle). Dragging RIGHT tracks the Stream off
            // to the right (the camera root + `cameraFreeze` show through mid-drag); release commits to the
            // animated `wrap` jump, which slides the Light Table in from its off-right park.
            edgeWithDrag(
                edge: .leading,
                handle: PeanutHandle(edge: .leading, destination: .lightTable,
                                     count: lightTableReviewCount,
                                     label: "Wrap to the Light Table",
                                     identifier: "ring-handle-stream-to-lighttable") { wrap(to: .lightTable) },
                alignment: .leading,
                visible: surface == .stream,
                commit: { shouldCross in shouldCross ? wrap(to: .lightTable) : settleBack() }
            )

            // ── LIGHT TABLE surface ─────────────────────────────────────────────────────────────────────────
            // LEFT edge -> Camera (cross-drag + handle): drag RIGHT slides the Light Table off to the right,
            // revealing the camera. The filmstrip's own horizontal paging gesture sits on the centred plate
            // (centre of the screen); the 32pt edge strip's `highPriorityGesture` owns the very edge, so an
            // edge- swipe crosses surfaces while an interior swipe still pages the reel.
            edgeWithDrag(
                edge: .leading,
                handle: PeanutHandle(edge: .leading, destination: .camera, count: 0,
                                     label: "Back to the camera",
                                     identifier: "ring-handle-lighttable-to-camera") { cross(to: .camera) },
                alignment: .leading,
                visible: surface == .lightTable,
                commit: { shouldCross in shouldCross ? cross(to: .camera) : settleBack() }
            )
            // RIGHT edge -> Stream (the WRAP — cross-drag + handle). Dragging LEFT tracks the Light Table off
            // to the left (camera root + `cameraFreeze` show through mid-drag); release commits to the animated
            // `wrap` jump, which slides the Stream in from its off-left park.
            edgeWithDrag(
                edge: .trailing,
                handle: PeanutHandle(edge: .trailing, destination: .stream,
                                     count: inboundUnseenCount,
                                     label: "Wrap to the Stream",
                                     identifier: "ring-handle-lighttable-to-stream",
                                     active: surface == .lightTable) { wrap(to: .stream) },
                alignment: .trailing,
                visible: surface == .lightTable,
                commit: { shouldCross in shouldCross ? wrap(to: .stream) : settleBack() }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Edge composition helpers

    /// A live edge STRIP carrying both the cross-drag AND the peanut handle — mounted on ALL three surfaces,
    /// both edges (F14). A full-height clear strip owns the horizontal cross-drag; the handle rides its centre
    /// as the affordance + tap target. Pinned to its screen edge via `alignment` and mounted/hit-testable only
    /// when its surface is in view. The `commit` closure receives `true` when the drag passed the commit
    /// threshold (the caller routes it to `cross`/`wrap` as appropriate for that edge).
    @ViewBuilder
    private func edgeWithDrag(edge: PeanutHandle.Edge,
                              handle: PeanutHandle,
                              alignment: Alignment,
                              visible: Bool,
                              commit: @escaping (_ shouldCross: Bool) -> Void) -> some View {
        // #F14b: mount the handle as a ZStack SIBLING of the 32pt drag strip — not as an `.overlay` on the strip.
        // An overlay inherits the strip's 32pt layout proposal; on device that still squeezed the tab chrome even
        // after PeanutHandle's outer `.frame(width: shapeWidth)` fix. The drag zone stays 32pt; the handle gets
        // the full-screen proposal and holds its 60pt width.
        ZStack(alignment: alignment) {
            Color.clear
                .frame(width: Self.edgeStripWidth)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .crossDragStrip(edge: edge.crossEdge, translation: $dragTranslation, commit: commit)

            handle
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
    }

    /// A handle-ONLY edge (retained for any edge that wants the peanut handle with NO cross-drag — currently
    /// unused after F14 wired every edge to `edgeWithDrag`, but kept so a future edge can opt out of the drag
    /// without re-implementing the pin/visible/hit-test plumbing). The peanut handle alone, NO cross-drag strip.
    /// Pinned to its screen edge via `alignment` and mounted/hit-testable only when its surface is in view.
    @ViewBuilder
    private func handleOnly(_ handle: PeanutHandle, alignment: Alignment, visible: Bool) -> some View {
        handle
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
    }

    // MARK: - Crossing + wrapping

    /// LINEAR cross to an adjacent surface: animate the surface change and clear any residual drag in the same
    /// transaction, so a tap or a committed drag both resolve through the one smooth slide (the per-surface
    /// offsets recompute against the new `surface` and the spring interpolates them).
    private func cross(to target: Surface) {
        withAnimation(crossAnimation) {
            surface = target
            dragTranslation = 0
        }
    }

    /// WRAP to a NON-adjacent surface (the two ends of the line): the same `surface` state drives the per-surface
    /// offsets, so changing it animates the destination in from its off-screen rest position; the quick spring
    /// keeps it smooth (a cross-fade-feeling jump rather than a slow multi-screen sweep).
    private func wrap(to target: Surface) {
        withAnimation(crossAnimation) {
            surface = target
            dragTranslation = 0
        }
    }

    /// A drag that did not pass the commit threshold — settle the panels back to the resting position.
    private func settleBack() {
        withAnimation(crossAnimation) { dragTranslation = 0 }
    }

    // MARK: - Counts

    /// Unseen inbound Stream items. The live Stream's read-state isn't cheaply readable from the shell, so the
    /// prototype stubs a small non-zero value to exercise the RED-numeral state on the Stream-bound handles.
    private var inboundUnseenCount: Int { 3 }

    /// Frames awaiting review on the REAL Light Table — the SAME `onTableCount` the camera badge shows (pocket
    /// count + in-flight captures). Drives the count on the Light-Table-bound handles, so a real capture bumps
    /// the handle's numeral the instant the shutter fires, exactly like the viewfinder pill. `@MainActor`-safe:
    /// the body reads it on the main actor.
    private var lightTableReviewCount: Int { model.onTableCount }
}

// MARK: - PeanutHandle — the edge handle (replaces EdgeHandle for this prototype)
//
// SHAPE (founder's pick, replacing the peanut): a vertical HALF-ROUNDED TAB. WIDENED ~50% (#15) to W = 3R
// (≈60pt) by H = 4.8R (≈96pt) so it fits a THREE-DIGIT notification count AND a slightly bigger destination
// icon. Rounded (radius `cornerRadius` = 21pt, scaled with the widen) ONLY on the VISIBLE (inner) corners; the
// screen-edge corners stay square so the tab sits flush against the edge. A thin hairline stroke, filled with
// translucent neutral chrome that reads over the live camera (monochrome, matching CameraStreamShell's
// EdgeHandle: ~black 0.34 fill + white 0.28 hairline, white glyph). The legacy `PeanutShape` (below) is
// retained for comparison but no longer mounted.
//
// CONTENTS:
//   - TOP lobe: a DESTINATION glyph (camera = SF "camera", light table = SF "rectangle.stack"), at 18pt
//     (#15 — enlarged with the wider tab). The STREAM destination is special-cased (#F11): instead of an SF
//     Symbol it draws a bare monochrome MATRIX-WATERFALL glyph (`StreamMatrixGlyph`) — vertical columns of
//     glyph-strokes with a bright head fading to a tail, in the SAME light ink as `MatrixBackdrop` (white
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
// mirrored sign (`visibleEdgeX` / `inwardSign` below), so there is no path by which one edge can stick out
// further than the other.

struct PeanutHandle: View {
    enum Edge {
        case leading, trailing
        /// Map to the reused `crossDragStrip`'s edge type (CameraStreamShell's `EdgeHandle.Edge`), so the ring's
        /// cross-drag direction-clamp matches the shipped two-surface shell exactly.
        var crossEdge: EdgeHandle.Edge { self == .leading ? .leading : .trailing }
    }

    /// The ring destinations a handle can point to (drives the TOP-lobe glyph).
    enum Destination {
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
    /// Fill + hairline chrome (monochrome, matched to EdgeHandle).
    static let fillOpacity: Double = 0.34
    static let hairlineOpacity: Double = 0.28
    static let hairlineWidth: CGFloat = 1

    /// REVEAL: the fraction of the handle width that is pushed OFF the screen edge at rest. 0.45 off => 55%
    /// visible (the founder's tuned reveal). The SAME magnitude is used on both edges (mirrored sign), so the
    /// left and right handles reveal identically.
    static let offEdgeFraction: CGFloat = 0.45
    /// Content inset from the VISIBLE (inner) edge, as a fraction of W: the optical centre of the visible slice.
    static let contentInsetFraction: CGFloat = 0.275
    /// Per-axis nudge after the base placement (founder's tuning): X toward the SCREEN EDGE; the glyph up, the
    /// count down. Mirrored in sign on the opposite edge so both handles stay mirror images. Set to 0 (was +2
    /// toward the VISIBLE/inner side) so the founder's tuned content now sits 2pt CLOSER to the screen edge —
    /// applied symmetrically to both mirrored edges via `inwardSign` in `contentX`.
    static let contentNudgeX: CGFloat = 0
    static let glyphNudgeY: CGFloat = -2
    static let countNudgeY: CGFloat = 2
    /// Glyph + count point sizes, fixed in points. Grown with the ~50% wider tab (#15): the destination icon is
    /// "slightly bigger" (18pt, was 13pt), and the count is sized so a THREE-DIGIT numeral ("999") fits within
    /// the ~33pt visible reveal — 15pt bold monospaced digits are ~9pt each, so "999" ≈ 27pt < 33pt. Beyond three
    /// digits the value is capped to "999+" (`countText`), which is intentionally a touch tighter (the rare 1000+
    /// case), the "+" overhanging toward the off-screen edge.
    static let glyphPointSize: CGFloat = 18
    static let countPointSize: CGFloat = 15

    private var R: CGFloat { Self.R }
    /// Full tab width (W = widthFactor·R ≈ 60pt, #15) and height (H = heightFactor·R ≈ 96pt). The legacy lobe
    /// arithmetic (2R + gap) is retained inside `PeanutShape`; the live half-rounded tab sizes off the factors.
    private var shapeWidth: CGFloat { R * Self.widthFactor }
    private var shapeHeight: CGFloat { R * Self.heightFactor }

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
        let off = shapeWidth * Self.offEdgeFraction
        return edge == .leading ? -off : off
    }

    /// Shared content X (glyph + count): 0.275·W in from the visible edge, then +2pt nudge TOWARD the visible
    /// side. Expressed in the shape's local frame so `.position(x:)` lands it identically (mirrored) on both edges.
    private var contentX: CGFloat {
        let base = visibleEdgeX + inwardSign * (shapeWidth * Self.contentInsetFraction)
        // Toward the visible side = opposite of inward.
        return base - inwardSign * Self.contentNudgeX
    }
    /// Glyph Y = 0.3125·H (top third) − 2pt up.
    private var glyphY: CGFloat { shapeHeight * 0.3125 + Self.glyphNudgeY }
    /// Count Y = 0.6875·H (bottom third) + 2pt down.
    private var countY: CGFloat { shapeHeight * 0.6875 + Self.countNudgeY }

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
        let r = Self.cornerRadius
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

    /// The TOP-lobe destination glyph. `.camera` / `.lightTable` render their SF Symbol at `glyphPointSize`;
    /// `.stream` renders the bespoke `StreamMatrixGlyph` matrix-waterfall (#F11), sized into the SAME glyph
    /// box so it sits in the lobe exactly where an SF Symbol would. Both edges are mirror images because the
    /// glyph is positioned via the shared `contentX` above, not by anything inside this view.
    @ViewBuilder
    private var destinationGlyph: some View {
        if destination == .stream {
            StreamMatrixGlyph(active: active)
                .frame(width: Self.glyphPointSize, height: Self.glyphPointSize)
        } else if let symbol = destination.symbol {
            Image(systemName: symbol)
                .font(.system(size: Self.glyphPointSize, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
        }
    }

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .topLeading) {
                tabShape()
                    .fill(Color.black.opacity(Self.fillOpacity))
                    .overlay(
                        tabShape()
                            .stroke(Color.white.opacity(Self.hairlineOpacity), lineWidth: Self.hairlineWidth)
                    )
                    .frame(width: shapeWidth, height: shapeHeight)

                // Glyph + count placed ABSOLUTELY in the shape's local frame, each `contentX` in from the
                // visible edge — so a left handle and a right handle are exact mirror images. The STREAM
                // destination draws the bespoke matrix-waterfall glyph (#F11); every other destination uses
                // its SF Symbol.
                destinationGlyph
                    .position(x: contentX, y: glyphY)
                Text(countText)
                    .font(.system(size: Self.countPointSize, weight: .bold))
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
            // Clip the off-screen part so it doesn't overdraw the neighbouring panel during a slide.
            .contentShape(tabShape().offset(x: offEdgeShift))
        }
        .buttonStyle(.plain)
        // Anchor against the safe area so it re-resolves in both orientations, like the existing EdgeHandle. The
        // root frame is exactly the shape width and pinned hard to the matching screen edge, so the off-edge
        // reveal is the SOLE source of how far the peanut tucks — identical on both sides.
        //
        // #F14: FIXED width (`width:`, not `maxWidth:`). When a camera-side handle is mounted inside the
        // `edgeWithDrag` composition its container is the 32pt drag strip; a FLEXIBLE `maxWidth` let the tab
        // collapse to that 32pt strip instead of holding its full 60pt (`shapeWidth`), narrowing the handle.
        // A hard `width` keeps the tab its true width regardless of the container it rides in. The drag zone
        // (`edgeWithDrag`'s own 32pt strip) is untouched.
        .frame(maxHeight: .infinity, alignment: .center)
        .frame(width: shapeWidth, alignment: edge == .leading ? .leading : .trailing)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - StreamMatrixGlyph — the Stream destination's animated matrix-waterfall glyph (#F11 / #F11b)
//
// A bare, monochrome matrix-waterfall mark that stands in for the Stream in the handle's top lobe, replacing
// the old `wave.3.up` SF Symbol. It echoes the Stream surface's own falling-glyph identity (`MatrixBackdrop`):
// a few vertical columns of stacked glyph-strokes, each with a BRIGHT head fading down into a dim tail. It
// uses the SAME light ink as the backdrop — a white head fading to grey (`StreamingTheme.Palette.lit` /
// `.inkFaint`), NEVER green (single-accent per the app monochrome rule). At nav size it is deliberately
// THINNED to ~3 columns so the waterfall reads clearly in the ~18pt lobe box rather than turning to mush.
//
// #F11b — ANIMATED. The glyph is now a LIVE, miniature reference to the Stream's `MatrixBackdrop`: when
// `active` is true the head of each column streams DOWNWARD and recycles from the top, the same fall law
// `MatrixColumn` uses (head progress = (t/period + phase) mod 1, trailing cells fading behind it). The
// clock is a single shared `TimelineView(.animation)`, mounted ONLY while `active` is true — when the
// handle is off-screen (`visible` false) the caller flips `active` false and the whole `TimelineView` tears
// down, so the animated nav glyph never animates off-screen and never tanks the battery. When inactive a
// single STATIC frame is drawn (one draw, then nothing) so the layer still occupies its space at zero
// per-frame cost. The glyph fills whatever square frame it is given.
private struct StreamMatrixGlyph: View {
    /// Whether the waterfall animates. Tie to the handle's `visible` flag at the call site so the
    /// `TimelineView(.animation)` clock only runs while the handle is on-screen. Matches `MatrixBackdrop`'s
    /// `active` discipline — when false, a single static frame is drawn (one draw, no clock, no battery).
    var active: Bool = true

    /// Number of vertical columns. Thinned to 3 at nav size so the falling-glyph shape stays legible in the
    /// small lobe box (the full `MatrixBackdrop` uses ~14 across a whole screen).
    private let columnCount = 3
    /// Glyph-strokes stacked per column (head + tail). 4 reads as a short comet at this size.
    private let cellsPerColumn = 4

    // Per-column fall params — deterministic, in the same spirit as `MatrixField`'s seeded columns but tiny
    // and inline (3 columns don't justify the full splitmix field). Periods 2.4–3.8s are SNAPPIER than the
    // backdrop's 4–10s because this is an 18pt nav mark — a fall has to be visible without staring — but
    // still calm enough not to distract. Phases stagger so the three columns don't fall in lockstep.
    private static let periods: [Double] = [3.1, 2.4, 3.8]
    private static let phases:  [Double] = [0.0, 0.33, 0.18]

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
        .drawingGroup()             // composite off the main render tree (GPU, cheap) — same trick as MatrixBackdrop
        .allowsHitTesting(false)    // purely decorative — never intercepts the handle's tap
        .accessibilityHidden(true)
    }

    private func canvas(now: Double) -> some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let columnPitch = size.width / CGFloat(columnCount)
            let cellPitch = size.height / CGFloat(cellsPerColumn)
            // A short vertical dash per cell — a glyph-STROKE, not a character, so it stays crisp when tiny.
            let dashWidth = max(1, size.width * 0.12)
            let dashHeight = cellPitch * 0.62
            // The head travels one full height + a cell's worth of lead so cells enter/exit cleanly and the
            // wrap (modulo) recycles a cell leaving the bottom back to the top — a continuous downward stream.
            let travel = size.height + cellPitch
            for c in 0..<columnCount {
                let period = Self.periods[c % Self.periods.count]
                let phase = Self.phases[c % Self.phases.count]
                // Same fall law as MatrixColumn.headProgress: fractional part of (t/period + phase) in [0, 1).
                let cycles = now / period + phase
                let headProgress = cycles - cycles.rounded(.down)
                let headY = CGFloat(headProgress) * travel
                let cx = columnPitch * (CGFloat(c) + 0.5)
                for cell in 0..<cellsPerColumn {
                    // Each trailing cell sits one cellPitch BEHIND the head; the whole column wraps modulo
                    // travel so a cell leaving the bottom re-enters the top — the comet recycles continuously.
                    let raw = headY - CGFloat(cell) * cellPitch
                    let y = (raw.truncatingRemainder(dividingBy: travel) + travel)
                        .truncatingRemainder(dividingBy: travel) - cellPitch / 2
                    // Head (cell 0) is brightest; each trailing cell fades linearly toward the tail — the same
                    // comet fade as MatrixBackdrop, just on strokes instead of characters.
                    let fade = 1.0 - Double(cell) / Double(cellsPerColumn)
                    let ink = cell == 0 ? StreamingTheme.Palette.lit : StreamingTheme.Palette.inkFaint
                    // Skip cells just outside the visible band so edges stay clean during the wrap.
                    if y < -dashHeight || y > size.height + dashHeight { continue }
                    let rect = CGRect(x: cx - dashWidth / 2, y: y - dashHeight / 2,
                                      width: dashWidth, height: dashHeight)
                    context.fill(Path(roundedRect: rect, cornerRadius: dashWidth / 2),
                                 with: .color(ink.opacity(0.35 + 0.6 * fade)))
                }
            }
        }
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

                // The glyph at its true nav size (18pt), on the dark ground it reads against in the handle.
                StreamMatrixGlyph(active: active)
                    .frame(width: PeanutHandle.glyphPointSize, height: PeanutHandle.glyphPointSize)
                    .background(Color.black.opacity(0.5))
                    .border(Color.white.opacity(0.15), width: 0.5)

                // A 3× scaled-up copy so the streaming strokes are easy to see in a screenshot.
                StreamMatrixGlyph(active: active)
                    .frame(width: 72, height: 72)
                    .background(Color.black.opacity(0.5))
                    .border(Color.white.opacity(0.15), width: 0.5)

                // The full handle, exactly as the ring mounts it for a `.stream` destination.
                PeanutHandle(edge: .leading, destination: .stream,
                             count: 3,
                             label: "Open the Stream",
                             identifier: "stream-glyph-rig-handle",
                             active: active) { }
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

#endif
