import Foundation
import os

// MARK: - MockStreamRelayApiClient — the in-memory relay used until the backend RPCs land
//
// Conforms to `StreamRelayApiClient` entirely from in-memory data. It exists so the production-shaped
// views + view-models run TODAY on the camera-less simulator, with NO networking, NO crypto, NO
// Supabase. When the Family 9 RPCs (data-model §7.10) are built, we write a real conforming client and
// swap it in at the rig's composition root — the views never change.
//
// It models just enough of the relay's semantics to exercise the UI honestly:
//   - the five-clause delivery gate's *shape* (membership/entitlement/scope/liveness/withdrawal),
//   - per-blob CAS versions (so a Retract echoes the version),
//   - per-flick idempotency (a publishBatchID dedupes),
//   - instant landing + retraction for the whole window.
// It does NOT model the cryptography — that is the protocol-port layer's job and is protocol-gated.

@MainActor
public final class MockStreamRelayApiClient: StreamRelayApiClient, StreamArrivalSimulating {

    /// Loud diagnostic channel — used for fail-loud contract breaks (e.g. `.both` reaching a per-side fetch).
    private static let log = Logger(subsystem: "camera.myclick", category: "stream-relay-mock")

    // The world.
    private(set) var clicks: [StreamClick]
    private(set) var captures: [StreamCapture]
    /// All blobs the mock relay holds, keyed by id. Outbound = this viewer published; inbound = others.
    private var blobs: [BlobID: StreamEntry]
    /// Per-(batch, click) idempotency ledger (PROTOCOL.md §11.14): one blob per pair.
    private var publishedBatches: Set<String> = []
    /// Per-Click receive scope for this viewer (drives the gate's clause-3 shape in `listStream`).
    private var receiveScope: [ClickID: ReceiveScope]
    /// This viewer's entitlement — flip to `.lapsed` to exercise the count-only gated state.
    public var entitlement: EntitlementStatus

    // Stable ids so the rig + screenshots are deterministic across launches.
    public let familyID = UUID(uuidString: "00000000-0000-0000-0000-0000000000F1")!
    public let class3BID = UUID(uuidString: "00000000-0000-0000-0000-0000000000C3")!
    public let swimSquadID = UUID(uuidString: "00000000-0000-0000-0000-0000000000B5")!

    public init(entitlement: EntitlementStatus = .active) {
        self.entitlement = entitlement

        let family = StreamClick(id: familyID, name: "Family", streamTTLDays: 30)
        let class3B = StreamClick(id: class3BID, name: "Class 3B", streamTTLDays: 30,
                                  isAsymmetric: true, viewerIsStaff: false)
        let swim = StreamClick(id: swimSquadID, name: "Swim Squad", streamTTLDays: 14)
        self.clicks = [family, class3B, swim]

        self.receiveScope = [familyID: .mine, class3BID: .mine, swimSquadID: .all]

        // Coverage = recognised-subjects-sharing-on-in-that-Click. Tuned so the publish defaults bite:
        //   - capture 0: only Family → Family pre-armed (one contributing Click).
        //   - capture 1: Family(2) vs Class 3B(2) → exact tie → arm NOTHING (deliberate ambiguity).
        //   - capture 2: Family(3) strictly highest → Family pre-armed.
        //   - capture 3: Class 3B(2) vs Swim(1) → Class 3B pre-armed (strictly highest).
        //   - capture 4: zero-Click solo → only My Photos + inert placeholder.
        //   - capture 5: Swim only → Swim pre-armed.
        self.captures = [
            StreamCapture(contributingClickIDs: [family.id],
                          coverageByClick: [family.id: 2], faceCount: 2, renderSeed: 10),
            StreamCapture(contributingClickIDs: [family.id, class3B.id],
                          coverageByClick: [family.id: 2, class3B.id: 2], faceCount: 3, renderSeed: 11),
            StreamCapture(contributingClickIDs: [family.id, class3B.id, swim.id],
                          coverageByClick: [family.id: 3, class3B.id: 2, swim.id: 1], faceCount: 3, renderSeed: 12),
            StreamCapture(contributingClickIDs: [class3B.id, swim.id],
                          coverageByClick: [class3B.id: 2, swim.id: 1], faceCount: 2, renderSeed: 13),
            StreamCapture(contributingClickIDs: [],
                          coverageByClick: [:], faceCount: 1, renderSeed: 14),
            StreamCapture(contributingClickIDs: [swim.id],
                          coverageByClick: [swim.id: 2], faceCount: 2, renderSeed: 15),
        ]

        self.blobs = [:]
        seedInboundFeed()
    }

    // MARK: Seed a believable inbound feed

    private func seedInboundFeed() {
        // "Now" reference; the feed reads relative to it.
        let now = Date()
        func ago(_ minutes: Int) -> Date { now.addingTimeInterval(-Double(minutes) * 60) }
        #if DEBUG
        // DEV-ONLY (gap-cluster + crop-relax sim harness): under `-StreamingUIGridAspectSeed` seed VARIED-DENSITY
        // content so the camera-less simulator can VISUALLY verify gap-based adaptive clustering:
        //   - a BURST of 15 class3B photos within ~2 minutes (consecutive ~8s gaps) — must collapse into ONE
        //     tight cluster with a "span · 15 photos" header;
        //   - then SPARSE photos hours apart — each must flow under day dividers WITHOUT artificial grouping.
        // The relay returns these timestamps so a reload preserves the spread (the model's render seed alone
        // would be overwritten by a reload).
        if ProcessInfo.processInfo.arguments.contains("-StreamingUIGridAspectSeed") {
            func agoSecs(_ s: Double) -> Date { now.addingTimeInterval(-s) }
            // 15 class3B photos within ~2 minutes (one burst → one tight cluster), then several sparse photos
            // hours apart (each its own cluster — they must NOT be forced together).
            let burst: [(ClickID, Date, Bool)] = (0..<15).map { (class3BID, agoSecs(Double($0) * 8), false) }
            let sparse: [(ClickID, Date, Bool)] = [
                (familyID, ago(77), false),       // ~1.3h ago
                (swimSquadID, ago(222), true),    // ~3.7h ago
                (class3BID, ago(339), true),      // ~5.7h ago
                (familyID, ago(1290), true),      // ~21.5h ago (yesterday)
                (swimSquadID, ago(1740), true),   // ~29h ago
            ]
            let clustered = burst + sparse
            for (i, r) in clustered.enumerated() {
                let id = UUID()
                let ttl = ttlDays(for: r.0)
                blobs[id] = StreamEntry(id: id, clickID: r.0, side: .inbound, uploadedAt: r.1,
                                        expiresAt: r.1.addingTimeInterval(Double(ttl) * 86400),
                                        faceCount: 1 + (i % 3), renderSeed: 100 + i, version: 0,
                                        seen: r.2, downloaded: false)
            }
            for (i, r) in [(familyID, 600), (swimSquadID, 1500)].enumerated() {
                let id = UUID()
                let ttl = ttlDays(for: r.0)
                blobs[id] = StreamEntry(id: id, clickID: r.0, side: .outbound, uploadedAt: ago(r.1),
                                        expiresAt: ago(r.1).addingTimeInterval(Double(ttl) * 86400),
                                        faceCount: 1 + (i % 2), renderSeed: 200 + i, version: 0,
                                        seen: true, downloaded: false)
            }
            return
        }
        #endif
        // (clickID, minutesAgo, seen)
        let raw: [(ClickID, Int, Bool)] = [
            (class3BID, 33, false), (class3BID, 34, false), (class3BID, 36, false), (class3BID, 37, false),
            (familyID, 77, false), (swimSquadID, 222, true),
            (class3BID, 339, true), (class3BID, 341, true), (class3BID, 343, true),
            (class3BID, 345, true), (class3BID, 347, true),
            (familyID, 1290, true), (class3BID, 1292, true), (familyID, 1298, true),
            (familyID, 1305, true), (class3BID, 1310, true), (familyID, 1318, true),
            (familyID, 1325, true), (familyID, 1330, true), (swimSquadID, 1840, true),
        ]
        for (i, r) in raw.enumerated() {
            let id = UUID()
            let ttl = ttlDays(for: r.0)
            blobs[id] = StreamEntry(id: id, clickID: r.0, side: .inbound,
                                    uploadedAt: ago(r.1),
                                    expiresAt: ago(r.1).addingTimeInterval(Double(ttl) * 86400),
                                    faceCount: 1 + (i % 3), renderSeed: 100 + i, version: 0,
                                    seen: r.2, downloaded: false)
        }
        // A couple of older OUTBOUND publishes so the Outbound side isn't empty before any local publish.
        for (i, r) in [(familyID, 600), (swimSquadID, 1500)].enumerated() {
            let id = UUID()
            let ttl = ttlDays(for: r.0)
            blobs[id] = StreamEntry(id: id, clickID: r.0, side: .outbound,
                                    uploadedAt: ago(r.1),
                                    expiresAt: ago(r.1).addingTimeInterval(Double(ttl) * 86400),
                                    faceCount: 1 + (i % 2), renderSeed: 200 + i, version: 0,
                                    seen: true, downloaded: false)
        }
    }

    private func ttlDays(for click: ClickID) -> Int { clicks.first { $0.id == click }?.streamTTLDays ?? 30 }

    // MARK: Read-side scaffolding

    public func subscribedClicks() async throws -> [StreamClick] { clicks }
    public func lightTableCaptures() async throws -> [StreamCapture] { captures }

    // MARK: Publish

    public func publishStreamBlob(capture: StreamCapture, into click: ClickID, publishBatchID: UUID,
                                  onProgress: (@Sendable (Double) -> Void)?) async throws -> PublishedBlob {
        // SIMULATED progress (feel-only, clearly the mock — NOT real bytes-on-the-wire). A smooth ramp to
        // 1.0 over ~1.2s so the Light Table's flowing glyph + ring can be exercised on the camera-less
        // simulator. Honours cancellation: a grabbed-back glyph cancels its task, which throws here.
        if let onProgress {
            let steps = 24
            for i in 1...steps {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: 50_000_000)   // 24 × 50ms ≈ 1.2s
                onProgress(Double(i) / Double(steps))
            }
        }
        // Idempotency: one blob per (batch, click).
        let key = "\(publishBatchID.uuidString):\(click.uuidString)"
        if publishedBatches.contains(key) {
            // Re-drive: return the existing blob for that batch+click.
            if let existing = blobs.values.first(where: { $0.side == .outbound && $0.clickID == click && $0.renderSeed == capture.renderSeed }) {
                return PublishedBlob(id: existing.id, clickID: click, captureID: capture.id,
                                     uploadedAt: existing.uploadedAt, expiresAt: existing.expiresAt, version: existing.version)
            }
        }
        publishedBatches.insert(key)
        let now = Date()
        let ttl = ttlDays(for: click)
        let id = UUID()
        let expires = now.addingTimeInterval(Double(ttl) * 86400)
        blobs[id] = StreamEntry(id: id, clickID: click, side: .outbound, uploadedAt: now,
                                expiresAt: expires, faceCount: capture.faceCount,
                                renderSeed: capture.renderSeed, version: 0, seen: true, downloaded: false)
        return PublishedBlob(id: id, clickID: click, captureID: capture.id,
                             uploadedAt: now, expiresAt: expires, version: 0)
    }

    public func retractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws {
        guard let blob = blobs[blobID] else { throw StreamRelayError.notLive }
        guard blob.version == expectedVersion else { throw StreamRelayError.versionConflict(currentVersion: blob.version) }
        // Crypto-shred: the blob leaves the relay entirely.
        blobs[blobID] = nil
        _ = blob // (state → shredded in the real relay; here we drop the row)
    }

    public func adminRetractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws {
        try await retractStreamBlob(blobID: blobID, expectedVersion: expectedVersion)
    }

    public func republishStreamBlob(oldBlobID: BlobID, correctedFrom capture: StreamCapture, expectedVersion: Int) async throws -> PublishedBlob {
        guard let old = blobs[oldBlobID] else { throw StreamRelayError.notLive }
        guard old.version == expectedVersion else { throw StreamRelayError.versionConflict(currentVersion: old.version) }
        // Successor inherits the predecessor's expiry (never a fresh TTL); predecessor is superseded/shredded.
        let id = UUID()
        blobs[oldBlobID] = nil
        blobs[id] = StreamEntry(id: id, clickID: old.clickID, side: old.side, uploadedAt: old.uploadedAt,
                                expiresAt: old.expiresAt, faceCount: capture.faceCount,
                                renderSeed: capture.renderSeed, version: 0, seen: old.seen, downloaded: old.downloaded)
        return PublishedBlob(id: id, clickID: old.clickID, captureID: capture.id,
                             uploadedAt: old.uploadedAt, expiresAt: old.expiresAt, version: 0)
    }

    // MARK: Receive

    public func listStream(clickID: ClickID, side: StreamSide, cursor: String?) async throws -> StreamPage {
        let all = blobs.values
            .filter { $0.clickID == clickID && $0.side == side }
            .sorted { $0.uploadedAt > $1.uploadedAt }
        // Clause 2 (entitlement): a lapsed member gets a count-only page on the inbound side.
        if side == .inbound && (entitlement == .lapsed || entitlement == .none) {
            return StreamPage(entries: [], waitingCount: all.count, nextCursor: nil, entitlementGated: true)
        }
        // Clause 3 (receive-scope): `off` delivers nothing.
        if side == .inbound && receiveScope[clickID] == .off {
            return StreamPage(entries: [], waitingCount: 0, nextCursor: nil, entitlementGated: false)
        }
        return StreamPage(entries: all, waitingCount: all.count, nextCursor: nil, entitlementGated: false)
    }

    /// Aggregate convenience the view-model uses: merge every subscribed Click's page for a side
    /// (now a `StreamRelayApiClient` protocol method — the real client fans `list_stream` the same way).
    ///
    /// FAIL LOUD on `.both` (no silent fallbacks): `.both` is a CLIENT display state only — the model fans it
    /// into two concrete `.inbound` / `.outbound` fetches BEFORE it ever reaches a per-side fetch, so `.both`
    /// arriving here is a fan-out contract break, not a runtime condition. Log it loudly and throw instead of
    /// returning an empty (silently wrong) feed.
    public func listAllStreams(side: StreamSide) async throws -> [StreamEntry] {
        guard side != .both else {
            Self.log.fault("listAllStreams received .both — must be fanned out upstream; no relay RPC takes .both")
            throw StreamRelayError.malformedResponse
        }
        var out: [StreamEntry] = []
        for c in clicks {
            let page = try await listStream(clickID: c.id, side: side, cursor: nil)
            out.append(contentsOf: page.entries)
        }
        return out.sorted { $0.uploadedAt > $1.uploadedAt }
    }

    public func fetchStreamBlobCiphertext(blobID: BlobID, knownClickID: ClickID? = nil) async throws -> StreamBlobCiphertextRef {
        _ = knownClickID   // the mock resolves the Click from its in-memory world; the hint is unused here.
        guard blobs[blobID] != nil else { throw StreamRelayError.notLive }
        if entitlement == .lapsed || entitlement == .none { throw StreamRelayError.noEntitlement }
        // Real client: this is READ-ONLY on entitlement. It used to stamp a 30-day streaming
        // trial open in the same transaction; that second clock is gone. The trial is now the
        // free photographer licence issued at signup, and receiving a photo never starts one.
        // The RPC's only write is the ADR-0042 once-per-recipient Flow delivery meter, which
        // the mock has no pool to debit.
        return StreamBlobCiphertextRef(blobID: blobID, ciphertextURL: "mock://blob/\(blobID.uuidString)")
    }

    public func fetchForReblur(blobID: BlobID) async throws -> StreamBlobCiphertextRef {
        guard blobs[blobID] != nil else { throw StreamRelayError.notLive }
        // Entitlement-exempt by construction.
        return StreamBlobCiphertextRef(blobID: blobID, ciphertextURL: "mock://reblur/\(blobID.uuidString)")
    }

    // MARK: Consent / scope / subscription

    public func setDistribution(personID: PersonID, clickID: ClickID, distribute: Bool) async throws { /* mock no-op */ }

    public func withdrawDistribution(personID: PersonID, clickID: ClickID) async throws {
        // Standing gate: deny that person's blobs in the Click. The mock has no per-subject tags, so
        // this is a structural no-op here; the real relay flips the marker.
    }

    public func setReceiveScope(clickID: ClickID, scope: ReceiveScope) async throws {
        guard let click = clicks.first(where: { $0.id == clickID }) else { throw StreamRelayError.notAMember }
        if scope == .all && !click.allowsEverythingScope { throw StreamRelayError.scopeNotPermitted }
        receiveScope[clickID] = scope
    }

    public func syncStreamSubscription(provider: String, externalRef: String, tier: String,
                                       renewsAt: Date?, trialEndsAt: Date?) async throws -> EntitlementStatus {
        entitlement = .active
        return entitlement
    }

    // MARK: Test/rig affordances (not part of the protocol)

    /// Inject a brand-new inbound arrival at the top of the feed (the anchor-preserving insertion demo).
    public func injectArrival() -> StreamEntry {
        let click = clicks[blobs.count % clicks.count]
        let now = Date()
        let id = UUID()
        let ttl = ttlDays(for: click.id)
        let entry = StreamEntry(id: id, clickID: click.id, side: .inbound, uploadedAt: now,
                                expiresAt: now.addingTimeInterval(Double(ttl) * 86400),
                                faceCount: 1 + (blobs.count % 3), renderSeed: 500 + blobs.count,
                                version: 0, seen: false, downloaded: false)
        blobs[id] = entry
        return entry
    }

    public func clickName(_ id: ClickID) -> String { clicks.first { $0.id == id }?.name ?? "Click" }
}
