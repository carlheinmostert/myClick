import CoreGraphics
import Foundation

// MARK: - DestinationLensEngine — generation-correct, cached lens renders (Obscure Styles v2, Phase 2)
//
// THE BUILD-1512 STALENESS FIX. The destination lens (`LensedCentrePicture`) used to run the full
// `DestinationRender` resolve (person segmentation + a CoreImage pass at develop quality) SYNCHRONOUSLY on
// the main actor, into a single `@State` image that was NOT keyed to the selection it was computed for. Two
// consequences, both observed on device:
//   1. STALE-AS-CURRENT: while a slow resolve ran, the PREVIOUS selection's pixels (the other lens's frame,
//      or your copy with a non-member clear) stayed painted under the NEW lens's caption — a consent-relevant
//      mispresentation. Fast (empty-reblur) resolves won the race and looked right, so results read as random.
//   2. ONE-AXIS RETRIGGER: the recompute key ignored the async per-Click distribute read, so a lens resolved
//      against a cold (empty) consent map stayed over-blurred even after the real map landed.
//
// This engine fixes the class of bug structurally:
//   - BY-KEY PRESENTATION: the ONLY way to read a render out is `image(for:)` with the caller's CURRENT
//     `Key` — a completed render is stored under the key it was computed for, so a stale result can be
//     cached but can NEVER be presented as another selection's render. No generation counter can be
//     forgotten, because there is no keyless "current image" slot at all.
//   - SELECTION-MATCH APPLICATION: the transient pending/failure state IS keyed — a completion only clears
//     `pendingKey` (and only fires the fail-loud flash) if the selection it was computed for is STILL the
//     selection being presented. A superseded completion just warms the cache and is otherwise dropped.
//   - BOTH AXES + CONSENT RETRIGGER: `Key` fingerprints EVERYTHING the pixels depend on — photo id,
//     destination id, effective style, the face set (hidden flags / person-id resolution / rects), the
//     destination's distribute (consent) map, and the source image identity (the thumbnail→hydrated-render
//     swap mints a new `CGImage`). Any change is a NEW key: the view's `.task(id:)` retriggers and a stale
//     cache entry simply stops being addressable (it ages out of the LRU bound).
//   - OFF-MAIN RENDER: the default resolver runs `DestinationRender` inside `Task.detached` (the same
//     pattern as `ObscureStyleSection.renderSwatches` / the seal path), so a slow resolve never hitches the
//     table and the chip toggle stays responsive.
//   - BOUNDED CACHE: completed renders are LRU-kept (capacity below), so toggling A<->B<->A is instant
//     after each side's first compute. Invalidation is BY KEY: a distribute-map update, a hidden-set /
//     override / style change, or a render hydration changes the fingerprint, which changes the key, which
//     is a miss — the old entry is never served for the new inputs.
//
// FAIL-CLOSED IS UNTOUCHED: the pixels are still produced by `DestinationRender.resolve` (the a035b521
// fail-closed rule — only a positively-confirmed consented member stays clear). This engine only decides
// WHICH completed render may be shown for WHICH selection, and it can only ever show a render under the
// exact inputs it was computed from.
@MainActor
final class DestinationLensEngine: ObservableObject {

    // MARK: Key — the full identity of one lens render

    /// The identity of a lens render: the (photo, destination) selection PLUS a fingerprint of every input
    /// the pixels depend on. Two equal keys ⇒ a cached image is still valid for the current inputs; any
    /// input change (a landed distribute read, a hidden-face toggle, a style override, a render hydration)
    /// produces a DIFFERENT key, so stale pixels are unaddressable rather than merely discouraged.
    struct Key: Hashable {
        let photoID: UUID
        let destinationID: UUID
        let styleToken: String
        /// The face set the resolve reads: rects + isMatch/isHidden + person-id resolution. A review edit
        /// (hide/unhide, manual blur) or a person-id landing changes this — and must recompute the lens.
        let facesFingerprint: Int
        /// The destination's per-person distribute (consent) map. The async read landing AFTER a cold
        /// resolve changes this fingerprint — the one-axis-retrigger fix (the cold resolve stays cached
        /// under its own cold key, harmlessly over-blurred, and simply stops being addressed).
        let distributeFingerprint: Int
        /// The reviewed source image's identity. `LightTableFrame.displayRender` is a stored render or the
        /// stored thumbnail — a hydration swap mints a new `CGImage`, so the lens re-renders at full res.
        let sourceFingerprint: ObjectIdentifier
        /// Whether the reviewed source carries the depth-of-field option. The reviewed image's
        /// object identity (`sourceFingerprint`) already changes on every DoF re-render, but the
        /// key's covenant is to fingerprint EVERY input the pixels depend on EXPLICITLY — a
        /// pre-DoF cached render must be structurally unaddressable for a DoF selection.
        let dofApplied: Bool
        /// The depth-of-field "auto-first-then-brush" refine fingerprint (`LightTableSession.dofBrush`).
        /// A brush correction re-renders the reviewed source (changing `sourceFingerprint`), but this is
        /// fingerprinted EXPLICITLY too — the key's covenant to depend on every pixel input — so a
        /// pre-brush cached lens render is structurally unaddressable after a brush. 0 when no brush is set.
        let dofBrushFingerprint: Int

        init(photoID: UUID, destinationID: UUID, style: ObscureStyle,
             faces: [FaceRecord], distribute: [PersonID: Bool], reviewed: CGImage,
             dofApplied: Bool = false, dofBrushFingerprint: Int = 0) {
            self.photoID = photoID
            self.destinationID = destinationID
            self.styleToken = style.token
            var f = Hasher()
            f.combine(faces.count)
            for face in faces {
                f.combine(face.rect.origin.x); f.combine(face.rect.origin.y)
                f.combine(face.rect.size.width); f.combine(face.rect.size.height)
                f.combine(face.isMatch); f.combine(face.isHidden); f.combine(face.personID)
            }
            self.facesFingerprint = f.finalize()
            var d = Hasher()
            d.combine(distribute)
            self.distributeFingerprint = d.finalize()
            self.sourceFingerprint = ObjectIdentifier(reviewed)
            self.dofApplied = dofApplied
            self.dofBrushFingerprint = dofBrushFingerprint
        }
    }

    // MARK: Resolver — injectable so the guard/cache logic is unit-tested without CoreImage

    /// Produces the destination's outgoing render, or nil on an obscurer failure (the fail-closed bail).
    /// The LIVE resolver runs the real `DestinationRender` OFF the main actor.
    typealias Resolver = (_ reviewed: CGImage, _ faces: [FaceRecord],
                          _ distribute: [PersonID: Bool], _ style: ObscureStyle,
                          _ dofApplied: Bool) async -> CGImage?

    static let liveResolver: Resolver = { reviewed, faces, distribute, style, dofApplied in
        await Task.detached(priority: .userInitiated) {
            DestinationRender().resolve(reviewed: reviewed, faces: faces, distributeByPerson: distribute,
                                        style: style, quality: .develop, dofApplied: dofApplied)?.image
        }.value
    }

    // MARK: State

    /// Completed renders, keyed by the FULL input identity. Bounded LRU (`capacity`).
    @Published private(set) var cache: [Key: CGImage] = [:]
    private var lruOrder: [Key] = []
    let capacity: Int

    /// The selection currently awaiting its render (nil = nothing pending for the presented selection).
    /// Drives the view's fail-closed veil. Only a completion whose key still MATCHES this clears it —
    /// the selection-match application guard.
    @Published private(set) var pendingKey: Key?

    /// Keys whose resolve returned nil (obscurer failure). The view falls back to your copy WITH the loud
    /// caption (fired once, at failure time) — and the engine will not retry-loop the same failing inputs.
    @Published private(set) var failedKeys: Set<Key> = []

    /// Keys with a render already in flight — a re-request for the same key while it runs is a no-op
    /// (it just re-marks the key pending), never a duplicate segmentation pass.
    private var inFlight: Set<Key> = []

    #if DEBUG || MYCLICK_DEVELOPER
    /// DECISION LEDGER bookkeeping (build-1513 nondeterminism root-cause): per in-flight key, the ledger
    /// `seq` of the resolve event and its start time, so the completion event can be joined + timed.
    /// Dev builds only; a release build compiles none of this.
    private var ledgerInFlight: [Key: (seq: Int, startedAt: Date)] = [:]
    /// Injectable for tests (defaults to the shared on-disk ledger). `nil` disables recording.
    var ledger: LensDecisionLedger? = LensDecisionLedger.shared
    #endif

    private let resolver: Resolver
    /// Fail-loud sink — the host wires this to the publish model's `flash`. Fired ONLY for a failure of the
    /// selection still being presented (a superseded failure is silent — its selection is gone).
    var onFailure: (String) -> Void = { _ in }

    init(resolver: @escaping Resolver = DestinationLensEngine.liveResolver, capacity: Int = 12) {
        self.resolver = resolver
        self.capacity = max(1, capacity)
    }

    // MARK: Reads (pure, by-key — structurally never stale)

    /// The completed render for EXACTLY this key, or nil. The only presentation read: a caller can only
    /// ever receive pixels computed from its own current inputs.
    func image(for key: Key) -> CGImage? { cache[key] }

    func hasFailed(_ key: Key) -> Bool { failedKeys.contains(key) }

    /// True while `key` is the presented selection and its render has not landed — the veil driver.
    func isPending(_ key: Key) -> Bool { pendingKey == key }

    // MARK: Request

    /// Make `key` the presented selection and ensure its render exists: cache hit → done (instant A<->B
    /// re-toggle); known-failed → done (your copy + the already-fired caption, no retry loop); otherwise
    /// mark pending and resolve asynchronously. A completion is applied to the presented state ONLY if the
    /// selection it was computed for is still presented; a superseded completion only warms the cache.
    /// `distributeSource` is a diagnostic label for the ledger only (where the distribute map came from:
    /// "absent" / "cached(n)", "+refreshing" while a refresh is in flight). It never affects the decision.
    func request(_ key: Key, reviewed: CGImage, faces: [FaceRecord],
                 distribute: [PersonID: Bool], style: ObscureStyle,
                 distributeSource: String = "?") {
        if cache[key] != nil {
            recordResolve(key, faces: faces, distribute: distribute,
                          source: distributeSource, cacheState: "hit")
            touch(key)
            if pendingKey != nil { pendingKey = nil }   // satisfied; any older pending is superseded
            return
        }
        if failedKeys.contains(key) {
            recordResolve(key, faces: faces, distribute: distribute,
                          source: distributeSource, cacheState: "known-failed")
            if pendingKey != nil { pendingKey = nil }   // your-copy fallback already flashed; no retry loop
            return
        }
        pendingKey = key
        guard inFlight.insert(key).inserted else {
            recordResolve(key, faces: faces, distribute: distribute,
                          source: distributeSource, cacheState: "in-flight")
            return   // already resolving these exact inputs
        }
        let seq = recordResolve(key, faces: faces, distribute: distribute,
                                source: distributeSource, cacheState: "miss")
        markLedgerStart(key, seq: seq)
        Task { [weak self] in
            guard let self else { return }
            // `key.dofApplied` carries whether the reviewed render is softened — the region policy the
            // resolver applies (whole-body melt vs face-focused). It is part of the key, so a DoF and a
            // pre-DoF selection can never share a cached render.
            let resolved = await self.resolver(reviewed, faces, distribute, style, key.dofApplied)
            self.complete(key, with: resolved)
        }
    }

    /// The selection returned to your copy (no active lens) — nothing pending to present. In-flight renders
    /// keep running to warm the cache; their completions are superseded and cannot touch presented state.
    func clearSelection() {
        if pendingKey != nil { pendingKey = nil }
    }

    // MARK: Completion (selection-match guarded)

    private func complete(_ key: Key, with resolved: CGImage?) {
        inFlight.remove(key)
        recordComplete(key, ok: resolved != nil, superseded: pendingKey != key)
        if let resolved {
            store(key, resolved)      // ALWAYS cached under its OWN key — free warmth, never mispresented
        } else {
            failedKeys.insert(key)
            if failedKeys.count > 64 { failedKeys.removeAll() }   // stay bounded; worst case a retry
        }
        // SELECTION-MATCH GUARD: only a completion for the STILL-PRESENTED selection may clear the pending
        // veil or fire the fail-loud caption. A superseded completion (the user changed photo or lens while
        // it rendered) is dropped here — never painted, never flashed.
        guard pendingKey == key else { return }
        pendingKey = nil
        if resolved == nil {
            onFailure("Couldn't preview that stream — showing your copy")
        }
    }

    // MARK: Bounded LRU

    private func store(_ key: Key, _ image: CGImage) {
        if cache[key] == nil { lruOrder.append(key) }
        cache[key] = image
        while lruOrder.count > capacity {
            let evicted = lruOrder.removeFirst()
            cache[evicted] = nil
        }
    }

    private func touch(_ key: Key) {
        guard let i = lruOrder.firstIndex(of: key) else { return }
        lruOrder.remove(at: i)
        lruOrder.append(key)
    }

    // MARK: Decision-ledger hooks (dev builds only; release compiles these to nothing)

    /// Append one ledger resolve event and return its `seq` (0 in release / when disabled). The verdicts
    /// are computed by `DestinationRender.verdicts` — the SAME pure function that produces the pixels —
    /// so the ledger can never disagree with what was rendered for these inputs.
    @discardableResult
    private func recordResolve(_ key: Key, faces: [FaceRecord], distribute: [PersonID: Bool],
                               source: String, cacheState: String) -> Int {
        #if DEBUG || MYCLICK_DEVELOPER
        return ledger?.recordResolve(key: key, faces: faces, distribute: distribute,
                                     distributeSource: source, cacheState: cacheState) ?? 0
        #else
        return 0
        #endif
    }

    private func markLedgerStart(_ key: Key, seq: Int) {
        #if DEBUG || MYCLICK_DEVELOPER
        guard ledger != nil else { return }
        ledgerInFlight[key] = (seq, Date())
        #endif
    }

    private func recordComplete(_ key: Key, ok: Bool, superseded: Bool) {
        #if DEBUG || MYCLICK_DEVELOPER
        guard let entry = ledgerInFlight.removeValue(forKey: key) else { return }
        ledger?.recordComplete(seq: entry.seq, duration: Date().timeIntervalSince(entry.startedAt),
                               ok: ok, superseded: superseded)
        #endif
    }
}
