import XCTest
import CoreGraphics
@testable import MyClick

/// The build-1512 staleness fix: generation/selection-correct application of async destination-lens
/// renders, both-axes (photo AND lens AND consent-map) retriggering via the key fingerprint, and the
/// bounded per-(photo, destination) cache. Uses an injected resolver gated on continuations so completions
/// can be interleaved deterministically — no CoreImage, no timing sleeps.
@MainActor
final class DestinationLensEngineTests: XCTestCase {

    // MARK: Fixtures

    /// Distinct CGImages so "which render was presented" is assertable by identity.
    private func image(side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private func face(_ personID: PersonID?, hidden: Bool = false) -> FaceRecord {
        FaceRecord(rect: CGRect(x: 0, y: 0, width: 10, height: 10), isMatch: true, isHidden: hidden,
                   source: "detected", shape: "rect", name: nil, personID: personID)
    }

    private func key(photo: UUID = UUID(), destination: UUID = UUID(),
                     style: ObscureStyle = .mosaic(.square),
                     faces: [FaceRecord] = [], distribute: [PersonID: Bool] = [:],
                     reviewed: CGImage) -> DestinationLensEngine.Key {
        DestinationLensEngine.Key(photoID: photo, destinationID: destination, style: style,
                                  faces: faces, distribute: distribute, reviewed: reviewed)
    }

    /// A resolver whose completions the test releases one by one, in ANY order — the race harness.
    @MainActor
    private final class GatedResolver {
        private var pending: [(style: ObscureStyle, continuation: CheckedContinuation<CGImage?, Never>)] = []
        var startedCount = 0

        var resolver: DestinationLensEngine.Resolver {
            { [weak self] _, _, _, style, _ in
                await withCheckedContinuation { continuation in
                    guard let self else { continuation.resume(returning: nil); return }
                    self.startedCount += 1
                    self.pending.append((style, continuation))
                }
            }
        }

        /// Complete the OLDEST pending resolve with `result` and let the engine's completion hop run.
        /// Waits (cooperative yields) for the engine's spawned Task to have registered its continuation.
        func completeOldest(with result: CGImage?) async {
            var attempts = 0
            while pending.isEmpty, attempts < 200 { await Task.yield(); attempts += 1 }
            guard !pending.isEmpty else { return XCTFail("no pending resolve to complete") }
            pending.removeFirst().continuation.resume(returning: result)
            attempts = 0
            while attempts < 20 { await Task.yield(); attempts += 1 }   // let the completion hop land
        }
    }

    // MARK: Generation / selection-match guard

    /// THE RACE: a slow render for selection 1 completes AFTER the user has switched to selection 2. The
    /// stale completion must NOT be presented for selection 2 (by-key read returns nil for key2 until ITS
    /// render lands) and must NOT clear selection 2's pending state.
    func test_staleCompletion_forSupersededSelection_isNotApplied() async {
        let gate = GatedResolver()
        let engine = DestinationLensEngine(resolver: gate.resolver)
        let source = image(side: 8)
        let photo = UUID()
        let keyA = key(photo: photo, destination: UUID(), reviewed: source)   // lens A
        let keyB = key(photo: photo, destination: UUID(), reviewed: source)   // lens B (same photo)

        engine.request(keyA, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))
        XCTAssertTrue(engine.isPending(keyA))

        // User toggles the lens A -> B while A's render is still in flight.
        engine.request(keyB, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))
        XCTAssertTrue(engine.isPending(keyB), "the new selection is the pending one")

        // A's SLOW render completes now — a stale completion for a superseded selection.
        let renderA = image(side: 4)
        await gate.completeOldest(with: renderA)

        XCTAssertNil(engine.image(for: keyB), "stale A render must never be presented as the B lens")
        XCTAssertTrue(engine.isPending(keyB), "a stale completion must not clear the newer pending veil")
        XCTAssertTrue(engine.image(for: keyA) === renderA, "the stale render is still valid warmth for ITS OWN key")

        // B's render lands — the MATCHING completion IS applied.
        let renderB = image(side: 5)
        await gate.completeOldest(with: renderB)
        XCTAssertTrue(engine.image(for: keyB) === renderB)
        XCTAssertFalse(engine.isPending(keyB), "the matching completion clears pending")
    }

    /// The same race across the PHOTO axis: paging to another photo while a lens render is in flight — the
    /// old photo's lens render must not be presented for (or clear the pending state of) the new photo.
    func test_staleCompletion_acrossPhotoAxis_isNotApplied() async {
        let gate = GatedResolver()
        let engine = DestinationLensEngine(resolver: gate.resolver)
        let destination = UUID()
        let source1 = image(side: 8), source2 = image(side: 9)
        let key1 = key(photo: UUID(), destination: destination, reviewed: source1)
        let key2 = key(photo: UUID(), destination: destination, reviewed: source2)

        engine.request(key1, reviewed: source1, faces: [], distribute: [:], style: .mosaic(.square))
        engine.request(key2, reviewed: source2, faces: [], distribute: [:], style: .mosaic(.square))

        await gate.completeOldest(with: image(side: 4))   // photo 1's stale completion
        XCTAssertNil(engine.image(for: key2))
        XCTAssertTrue(engine.isPending(key2))

        let render2 = image(side: 5)
        await gate.completeOldest(with: render2)
        XCTAssertTrue(engine.image(for: key2) === render2)
        XCTAssertFalse(engine.isPending(key2))
    }

    /// A superseded FAILURE is silent (its selection is gone); a failure of the PRESENTED selection fires
    /// the fail-loud caption exactly once and marks the key failed (your-copy fallback, no retry loop).
    func test_failure_onlyPresentedSelectionFlashes() async {
        let gate = GatedResolver()
        let engine = DestinationLensEngine(resolver: gate.resolver)
        var flashes: [String] = []
        engine.onFailure = { flashes.append($0) }
        let source = image(side: 8)
        let keyA = key(reviewed: source), keyB = key(reviewed: source)

        engine.request(keyA, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))
        engine.request(keyB, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))

        await gate.completeOldest(with: nil)   // A fails, but B is presented -> silent
        XCTAssertTrue(flashes.isEmpty, "a superseded failure must not flash")
        XCTAssertTrue(engine.hasFailed(keyA))

        await gate.completeOldest(with: nil)   // B fails while presented -> one loud caption
        XCTAssertEqual(flashes.count, 1)
        XCTAssertTrue(engine.hasFailed(keyB))
        XCTAssertFalse(engine.isPending(keyB), "failure resolves the pending state (your-copy fallback)")

        // Re-requesting a known-failed key does not re-render or re-flash (no retry loop).
        engine.request(keyB, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))
        XCTAssertEqual(gate.startedCount, 2)
        XCTAssertEqual(flashes.count, 1)
        XCTAssertFalse(engine.isPending(keyB))
    }

    /// Re-requesting the key already in flight re-marks it pending but never starts a duplicate render.
    func test_inFlightDeduplication() async {
        let gate = GatedResolver()
        let engine = DestinationLensEngine(resolver: gate.resolver)
        let source = image(side: 8)
        let k = key(reviewed: source)

        engine.request(k, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))
        engine.request(k, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))

        let render = image(side: 4)
        await gate.completeOldest(with: render)
        XCTAssertEqual(gate.startedCount, 1, "same-key re-request must not duplicate the render")
        XCTAssertTrue(engine.image(for: k) === render)
        XCTAssertFalse(engine.isPending(k))
    }

    // MARK: Cache + invalidation triggers

    /// Toggling back to an already-rendered selection is a synchronous cache hit — no new render, pending
    /// clears immediately (the instant A<->B<->A re-toggle).
    func test_cacheHit_isInstant_noNewRender() async {
        let gate = GatedResolver()
        let engine = DestinationLensEngine(resolver: gate.resolver)
        let source = image(side: 8)
        let k = key(reviewed: source)

        engine.request(k, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))
        let render = image(side: 4)
        await gate.completeOldest(with: render)

        engine.request(k, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))
        XCTAssertEqual(gate.startedCount, 1, "cache hit must not re-render")
        XCTAssertTrue(engine.image(for: k) === render)
        XCTAssertFalse(engine.isPending(k))
    }

    /// INVALIDATION BY KEY — a distribute-map update changes the fingerprint, so the cold-map render stops
    /// being addressable and the lens recomputes against the landed consent read. (The one-axis-retrigger
    /// fix: pre-fix the lens key ignored the distribute read entirely.)
    func test_distributeMapUpdate_changesKey_recomputes() async {
        let gate = GatedResolver()
        let engine = DestinationLensEngine(resolver: gate.resolver)
        let source = image(side: 8)
        let photo = UUID(), destination = UUID(), lauren = UUID()
        let faces = [face(lauren)]

        // Cold read: empty distribute map (fail-closed over-blur).
        let coldKey = key(photo: photo, destination: destination, faces: faces, distribute: [:], reviewed: source)
        engine.request(coldKey, reviewed: source, faces: faces, distribute: [:], style: .mosaic(.square))
        let coldRender = image(side: 4)
        await gate.completeOldest(with: coldRender)
        XCTAssertTrue(engine.image(for: coldKey) === coldRender)

        // The async distribute read lands: Lauren is a confirmed member. NEW key -> cache miss -> recompute.
        let warm: [PersonID: Bool] = [lauren: true]
        let warmKey = key(photo: photo, destination: destination, faces: faces, distribute: warm, reviewed: source)
        XCTAssertNotEqual(coldKey, warmKey, "a landed distribute read must change the key")
        XCTAssertNil(engine.image(for: warmKey), "the cold render must not answer for the warm inputs")

        engine.request(warmKey, reviewed: source, faces: faces, distribute: warm, style: .mosaic(.square))
        let warmRender = image(side: 5)
        await gate.completeOldest(with: warmRender)
        XCTAssertEqual(gate.startedCount, 2, "the warm key requires a fresh render")
        XCTAssertTrue(engine.image(for: warmKey) === warmRender)
    }

    /// The other invalidation triggers: a hidden-set change, a style change, and a source-render hydration
    /// each produce a distinct key (so the cached render for the old inputs is never served).
    func test_key_changesOn_hiddenSet_style_andSourceHydration() {
        let source = image(side: 8)
        let photo = UUID(), destination = UUID(), person = UUID()
        let base = key(photo: photo, destination: destination, style: .mosaic(.square),
                       faces: [face(person)], distribute: [:], reviewed: source)

        let hiddenChanged = key(photo: photo, destination: destination, style: .mosaic(.square),
                                faces: [face(person, hidden: true)], distribute: [:], reviewed: source)
        XCTAssertNotEqual(base, hiddenChanged, "hiding a face must invalidate the lens render")

        let styleChanged = key(photo: photo, destination: destination, style: .mosaic(.hex),
                               faces: [face(person)], distribute: [:], reviewed: source)
        XCTAssertNotEqual(base, styleChanged, "a style/override change must invalidate the lens render")

        let hydrated = key(photo: photo, destination: destination, style: .mosaic(.square),
                           faces: [face(person)], distribute: [:], reviewed: image(side: 8))
        XCTAssertNotEqual(base, hydrated, "a thumbnail->full-render hydration must invalidate the lens render")
    }

    /// The cache is bounded: filling past capacity evicts the least-recently-used entry.
    func test_cache_boundedLRU_evictsOldest() async {
        let gate = GatedResolver()
        let engine = DestinationLensEngine(resolver: gate.resolver, capacity: 2)
        let source = image(side: 8)
        let k1 = key(reviewed: source), k2 = key(reviewed: source), k3 = key(reviewed: source)

        for k in [k1, k2, k3] {
            engine.request(k, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))
            await gate.completeOldest(with: image(side: 4))
        }
        XCTAssertNil(engine.image(for: k1), "capacity 2: the oldest entry is evicted")
        XCTAssertNotNil(engine.image(for: k2))
        XCTAssertNotNil(engine.image(for: k3))
    }

    /// Returning to your copy clears the pending selection, so no veil lingers and a later completion of
    /// the abandoned render is fully superseded (cache-warmth only).
    func test_clearSelection_supersedesInFlight() async {
        let gate = GatedResolver()
        let engine = DestinationLensEngine(resolver: gate.resolver)
        let source = image(side: 8)
        let k = key(reviewed: source)

        engine.request(k, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))
        engine.clearSelection()
        XCTAssertFalse(engine.isPending(k))

        let render = image(side: 4)
        await gate.completeOldest(with: render)
        XCTAssertTrue(engine.image(for: k) === render, "abandoned render still warms the cache")
        XCTAssertFalse(engine.isPending(k))
    }
}
