import XCTest
import CoreGraphics
@testable import MyClick

/// THE DETERMINISM FUZZER (build-1513 verdict-nondeterminism root-cause). Replays scripted interleavings —
/// rapid A/B lens toggles, photo swaps mid-resolve, the distribute map arriving late / empty / partial /
/// clobbered back to empty, person ids resolving late, resolves completing out of order or failing — across
/// randomized-but-SEEDED orderings, mimicking `LensedCentrePicture` exactly (any input change mints a new
/// `Key` and re-requests; the presented image is only ever `engine.image(for: currentKey)`).
///
/// INVARIANTS asserted after EVERY step and at settle:
///   1. PRESENTED == COMPUTED-FROM-CURRENT: any presented render's recorded decision inputs (faces,
///      distribute, style, source image) DEEP-EQUAL the current inputs — not just fingerprint-equal. A
///      violation here with key-equality intact would mean the Key fingerprint fails to capture an input
///      that actually changed (one of the named suspects).
///   2. FAIL-CLOSED: the verdicts of any presented render's inputs contain NO keep for a face that is not a
///      positively-confirmed member of those inputs' distribute map (pure-function property, re-checked on
///      the actual inputs each presented render was computed from).
///   3. SETTLED == PURE: once everything lands, the presented render for the settled (photo, destination)
///      exists (or is a recorded fail-closed failure) and was computed from exactly the settled inputs, so
///      its verdicts equal the pure-function verdict of the settled inputs.
@MainActor
final class DestinationLensDeterminismFuzzerTests: XCTestCase {

    // MARK: Recording resolver — completions releasable in ANY order, inputs recorded per render

    /// The decision inputs a single resolve was started with — recorded so any presented image can be
    /// traced back to exactly what it was computed from.
    private struct ResolveInputs {
        let reviewed: CGImage
        let faces: [FaceRecord]
        let distribute: [PersonID: Bool]
        let style: ObscureStyle
    }

    @MainActor
    private final class RecordingResolver {
        private var pending: [(inputs: ResolveInputs, continuation: CheckedContinuation<CGImage?, Never>)] = []
        /// ObjectIdentifier(render) -> the inputs it was computed from.
        private(set) var inputsByRender: [ObjectIdentifier: ResolveInputs] = [:]
        var pendingCount: Int { pending.count }

        var resolver: DestinationLensEngine.Resolver {
            { [weak self] reviewed, faces, distribute, style, _ in
                await withCheckedContinuation { continuation in
                    guard let self else { continuation.resume(returning: nil); return }
                    self.pending.append((ResolveInputs(reviewed: reviewed, faces: faces,
                                                       distribute: distribute, style: style), continuation))
                }
            }
        }

        /// Complete the pending resolve at `index` (0 = oldest). `fail` completes with nil (obscurer failure).
        func complete(at index: Int, fail: Bool) async {
            var attempts = 0
            while pending.isEmpty, attempts < 200 { await Task.yield(); attempts += 1 }
            guard !pending.isEmpty else { return XCTFail("no pending resolve to complete") }
            let entry = pending.remove(at: min(index, pending.count - 1))
            if fail {
                entry.continuation.resume(returning: nil)
            } else {
                let render = Self.uniqueImage()
                inputsByRender[ObjectIdentifier(render)] = entry.inputs
                entry.continuation.resume(returning: render)
            }
            attempts = 0
            while attempts < 20 { await Task.yield(); attempts += 1 }   // let the completion hop land
        }

        nonisolated static func uniqueImage() -> CGImage {
            let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            return ctx.makeImage()!
        }
    }

    // MARK: The scripted world

    /// The mutable world the script perturbs: two photos, two destinations (A: Lauren IS a member; B: she
    /// is NOT), person ids resolving late, per-destination distribute maps arriving in stages.
    private struct World {
        let lauren = UUID()
        let zack = UUID()
        let destA = UUID()
        let destB = UUID()
        let photoIDs = [UUID(), UUID()]
        let sources: [CGImage]
        /// Per-photo person-id resolution state: false = FaceRecords still carry nil person ids.
        var personIDResolved = [false, false]
        /// Per-destination distribute map state, staged: 0 = not loaded ([:]), 1 = partial, 2 = full,
        /// 3 = clobbered back to empty (the failed-refresh signature).
        var distStage: [UUID: Int]
        var currentPhoto = 0
        var currentLens: UUID?   // nil = your copy

        init() {
            sources = [RecordingResolver.uniqueImage(), RecordingResolver.uniqueImage()]
            distStage = [destA: 0, destB: 0]
        }

        func faces(forPhoto index: Int) -> [FaceRecord] {
            let resolved = personIDResolved[index]
            return [
                FaceRecord(rect: CGRect(x: 0, y: 0, width: 10, height: 10), isMatch: true, isHidden: false,
                           source: "detected", shape: "rect", name: "Lauren",
                           personID: resolved ? lauren : nil),
                FaceRecord(rect: CGRect(x: 20, y: 0, width: 10, height: 10), isMatch: true, isHidden: false,
                           source: "detected", shape: "rect", name: "Zack",
                           personID: resolved ? zack : nil),
                FaceRecord(rect: CGRect(x: 40, y: 0, width: 10, height: 10), isMatch: false, isHidden: false,
                           source: "detected", shape: "rect", name: nil, personID: nil),   // stranger
            ]
        }

        func distribute(for destination: UUID) -> [PersonID: Bool] {
            switch distStage[destination, default: 0] {
            case 1:  return destination == destA ? [lauren: true] : [zack: false]          // partial
            case 2:  return destination == destA ? [lauren: true, zack: false] : [zack: false] // full: Lauren NOT in B
            case 3:  return [:]                                                            // clobbered/failed
            default: return [:]                                                            // not loaded
            }
        }

        var currentKey: DestinationLensEngine.Key? {
            guard let lens = currentLens else { return nil }
            return DestinationLensEngine.Key(photoID: photoIDs[currentPhoto], destinationID: lens,
                                             style: .mosaic(.square), faces: faces(forPhoto: currentPhoto),
                                             distribute: distribute(for: lens),
                                             reviewed: sources[currentPhoto])
        }
    }

    // MARK: The harness — mimics LensedCentrePicture's `.task(id:)` retrigger exactly

    /// Recompute the key for the current world and re-request (any input change = new key = re-request);
    /// your copy clears the selection. This IS the production view's drive contract.
    private func drive(_ world: World, engine: DestinationLensEngine) {
        guard let key = world.currentKey, let lens = world.currentLens else {
            engine.clearSelection()
            return
        }
        engine.request(key, reviewed: world.sources[world.currentPhoto],
                       faces: world.faces(forPhoto: world.currentPhoto),
                       distribute: world.distribute(for: lens), style: .mosaic(.square))
    }

    /// INVARIANTS 1 + 2, checked against whatever is presented right now.
    private func assertPresentedIsFaithful(_ world: World, engine: DestinationLensEngine,
                                           resolver: RecordingResolver, context: String) {
        guard let key = world.currentKey, let render = engine.image(for: key),
              let lens = world.currentLens else { return }
        guard let inputs = resolver.inputsByRender[ObjectIdentifier(render)] else {
            return XCTFail("\(context): presented a render with no recorded inputs")
        }
        // INVARIANT 1 — deep input equality (stronger than the fingerprint; catches an under-capturing Key).
        XCTAssertEqual(inputs.faces, world.faces(forPhoto: world.currentPhoto),
                       "\(context): presented render computed from DIFFERENT faces than current")
        XCTAssertEqual(inputs.distribute, world.distribute(for: lens),
                       "\(context): presented render computed from a DIFFERENT distribute map than current")
        XCTAssertTrue(inputs.reviewed === world.sources[world.currentPhoto],
                      "\(context): presented render computed from a different source image")
        // INVARIANT 2 — fail-closed on the ACTUAL inputs the presented pixels came from.
        for v in DestinationRender.verdicts(faces: inputs.faces, distributeByPerson: inputs.distribute)
        where v.decision == .keep {
            guard let pid = v.personID, inputs.distribute[pid] == true else {
                return XCTFail("\(context): presented render KEEPS a non-confirmed member")
            }
        }
    }

    // MARK: The fuzz loop

    private enum Op: CaseIterable {
        case toggleLensA, toggleLensB, lensOff, swapPhoto
        case landDistributePartial, landDistributeFull, clobberDistribute
        case resolvePersonID
        case completeOldest, completeNewest, failOldest
    }

    /// One seeded scripted run. Returns the op trace so a failure names its exact interleaving.
    private func run(seed: UInt64, ops: Int) async -> [String] {
        var rng = SplitMix64(seed: seed)
        var world = World()
        let resolver = RecordingResolver()
        let engine = DestinationLensEngine(resolver: resolver.resolver)
        engine.ledger = nil   // the fuzzer exercises decisions, not the on-disk diagnostic
        var trace: [String] = []

        for step in 0..<ops {
            let op = Op.allCases[Int(rng.next() % UInt64(Op.allCases.count))]
            trace.append("\(step):\(op)")
            switch op {
            case .toggleLensA: world.currentLens = world.currentLens == world.destA ? nil : world.destA
            case .toggleLensB: world.currentLens = world.currentLens == world.destB ? nil : world.destB
            case .lensOff:     world.currentLens = nil
            case .swapPhoto:   world.currentPhoto = 1 - world.currentPhoto
            case .landDistributePartial:
                world.distStage[rng.next() % 2 == 0 ? world.destA : world.destB] = 1
            case .landDistributeFull:
                world.distStage[rng.next() % 2 == 0 ? world.destA : world.destB] = 2
            case .clobberDistribute:
                world.distStage[rng.next() % 2 == 0 ? world.destA : world.destB] = 3
            case .resolvePersonID:
                world.personIDResolved[Int(rng.next() % 2)] = true
            case .completeOldest:
                if resolver.pendingCount > 0 { await resolver.complete(at: 0, fail: false) }
            case .completeNewest:
                if resolver.pendingCount > 0 { await resolver.complete(at: resolver.pendingCount - 1, fail: false) }
            case .failOldest:
                if resolver.pendingCount > 0 { await resolver.complete(at: 0, fail: true) }
            }
            drive(world, engine: engine)
            assertPresentedIsFaithful(world, engine: engine, resolver: resolver,
                                      context: "seed \(seed) step \(step) [\(trace.joined(separator: " "))]")
        }

        // SETTLE: force a lens on, then drain resolves — in seeded-random order — until the engine has
        // presented (or recorded a failure for) the settled selection. Draining is driven by the ENGINE's
        // pending state, not the resolver's queue length: the engine's spawned Task registers its
        // continuation asynchronously, so an empty queue can still owe the settled render.
        if world.currentLens == nil { world.currentLens = world.destA; trace.append("settle:lensA") }
        drive(world, engine: engine)
        var drains = 0
        while let key = world.currentKey, engine.isPending(key), !engine.hasFailed(key), drains < 64 {
            // `complete(at:)` itself waits (cooperative yields) for a continuation to register.
            await resolver.complete(at: Int(rng.next() % UInt64(max(1, resolver.pendingCount))), fail: false)
            drains += 1
        }

        // INVARIANT 3 — the settled presentation equals the pure-function verdict of the settled inputs.
        let context = "seed \(seed) settle [\(trace.joined(separator: " "))]"
        guard let key = world.currentKey else { return trace }
        if engine.hasFailed(key) {
            // A recorded obscurer failure presents your copy with the loud caption — fail-closed, and the
            // engine must NOT present any render under this key.
            XCTAssertNil(engine.image(for: key), "\(context): failed key must present nothing")
        } else {
            XCTAssertNotNil(engine.image(for: key), "\(context): settled selection never presented its render")
            assertPresentedIsFaithful(world, engine: engine, resolver: resolver, context: context)
            // And the presented inputs' verdicts ARE the pure verdicts of the settled world state.
            if let render = engine.image(for: key),
               let inputs = resolver.inputsByRender[ObjectIdentifier(render)],
               let lens = world.currentLens {
                XCTAssertEqual(
                    DestinationRender.verdicts(faces: inputs.faces, distributeByPerson: inputs.distribute),
                    DestinationRender.verdicts(faces: world.faces(forPhoto: world.currentPhoto),
                                               distributeByPerson: world.distribute(for: lens)),
                    "\(context): settled verdicts differ from the pure function of settled inputs")
            }
        }
        return trace
    }

    /// The main fuzz: 80 deterministic seeds x 30 ops. Any failure message carries the seed + full op
    /// trace, so the exact interleaving is reproducible by pinning that seed in `test_singleSeed_repro`.
    func test_fuzz_interleavings_presentedAlwaysFaithful_andFailClosed() async {
        for seed: UInt64 in 1...80 {
            _ = await run(seed: seed, ops: 30)
        }
    }

    /// Repro hook: pin a failing seed from the fuzz run here for a single-interleaving debug loop.
    /// (Seed 42 doubles as a smoke test that the harness itself settles cleanly.)
    func test_singleSeed_repro() async {
        _ = await run(seed: 42, ops: 30)
    }
}
