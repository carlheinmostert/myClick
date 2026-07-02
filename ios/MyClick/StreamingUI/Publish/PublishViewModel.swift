import SwiftUI
import Combine

// MARK: - PublishViewModel — all Light Table publish logic (no business logic lives in the view)
//
// Owns: paging through captures, per-photo band arming driven by coverage, the downward-flick dispatch
// (one flick → every armed band, fail-loud if none), Shred, and the flowing-river band model (a
// published glyph drifts across its band on a timer; grabbing a still-drifting glyph back is the fast
// Retract). It talks to the relay ONLY through `StreamRelayApiClient` — swap the Mock for the real
// client and this view-model is unchanged.
//
// Rules encoded (docs/myclick-streaming.md §13, data-model §4.4):
//   - Bands are the photo's contributing Clicks + a My Photos band.
//   - Pre-arm the strictly-highest-coverage Click; an exact top tie arms nothing; My Photos off.
//   - The armed set is per-photo and never inherited across paging (cross-contamination guard).
//   - A no-armed flick fails loud (bounce + haptic + "Pick a stream to publish to").
//   - Publishing is instant + recallable; a published glyph flows downstream and off the edge.
//   - The fast Retract is grabbing a still-drifting glyph; durable Retract lives on the Stream Outbound.

/// A glyph drifting across a Click's flowing-river band: a freshly published copy heading downstream.
struct FlowingGlyph: Identifiable, Equatable {
    let id: BlobID
    let captureID: CaptureID
    let renderSeed: Int
    let faceCount: Int
    /// Wall-clock when it entered the head of the river.
    let bornAt: Date
    /// How long the visible drift takes end-to-end (paced to read as motion, not a crawl).
    let driftDuration: TimeInterval
    /// The CAS version to echo on a Retract.
    let version: Int

    /// 0 at the upstream head → 1 at the downstream edge, for a given `now`.
    func progress(at now: Date) -> Double {
        let elapsed = now.timeIntervalSince(bornAt)
        return max(0, min(1, elapsed / driftDuration))
    }
}

@MainActor
final class PublishViewModel: ObservableObject {

    private let api: StreamRelayApiClient

    // World
    @Published private(set) var clicks: [StreamClick] = []
    @Published private(set) var captures: [StreamCapture] = []

    // Paging
    @Published var index: Int = 0

    // Per-current-photo arming (band ids). Never inherited across paging.
    @Published private(set) var armed: Set<ClickID> = []

    // The flowing-river glyphs per band.
    @Published private(set) var flowing: [ClickID: [FlowingGlyph]] = [:]

    // Captures shredded from the table (local pocket deletion).
    @Published private(set) var shredded: Set<CaptureID> = []

    // A transient fail-loud / confirmation caption.
    @Published var status: String?
    // A one-shot bounce trigger for a rejected flick (the view animates on change).
    @Published private(set) var rejectionPulse: Int = 0

    // The "My Photos" pseudo-band id (not a Click; the one band that saves to Apple Photos).
    let myPhotosID = UUID(uuidString: "00000000-0000-0000-0000-00000000FA00")!

    /// Visible drift length — long enough to read as flow, short enough to demo a grab. Tunable.
    private let driftDuration: TimeInterval = 14

    /// Clicks already shown their one-time first-publish blast-radius confirm.
    private var confirmedClicks: Set<ClickID> = []
    /// Mock subscriber counts for the first-publish blast-radius line.
    private let blastRadius: [ClickID: Int]

    private var flashTask: Task<Void, Never>?

    init(api: StreamRelayApiClient, blastRadius: [ClickID: Int] = [:]) {
        self.api = api
        self.blastRadius = blastRadius
    }

    func load() async {
        clicks = (try? await api.subscribedClicks()) ?? []
        captures = (try? await api.lightTableCaptures()) ?? []
        for c in clicks { if flowing[c.id] == nil { flowing[c.id] = [] } }
        reArmForCurrent()
    }

    // MARK: Current capture + valid destinations

    var current: StreamCapture? {
        guard captures.indices.contains(index) else { return nil }
        return captures[index]
    }

    var currentIsZeroClick: Bool { current?.contributingClickIDs.isEmpty ?? true }

    /// The bands valid for the current photo: its contributing Clicks (in the global order) + My Photos.
    /// My Photos is appended as a synthetic `StreamClick` so the view treats every band uniformly.
    var validBands: [StreamClick] {
        guard let cap = current else { return [myPhotosBand] }
        let contributing = clicks.filter { cap.contributingClickIDs.contains($0.id) }
        return contributing + [myPhotosBand]
    }

    var myPhotosBand: StreamClick {
        StreamClick(id: myPhotosID, name: "My Photos", streamingEnabled: false, streamTTLDays: 0)
    }

    func isMyPhotos(_ id: ClickID) -> Bool { id == myPhotosID }

    // MARK: Arming

    /// Pre-arm the strictly-highest-coverage contributing Click. Exact top tie → arm nothing.
    /// My Photos never auto-armed. Per-photo; never inherited.
    func reArmForCurrent() {
        armed = []
        guard let cap = current else { return }
        let contributors = clicks
            .filter { cap.contributingClickIDs.contains($0.id) }
            .sorted { cap.coverage(in: $0.id) > cap.coverage(in: $1.id) }
        guard let top = contributors.first else { return }   // zero-Click → arm nothing
        if contributors.count > 1,
           cap.coverage(in: contributors[1].id) == cap.coverage(in: top.id) {
            return  // exact top-coverage tie → deliberate ambiguity, arm nothing
        }
        armed = [top.id]
    }

    func toggleArm(_ id: ClickID) {
        let valid = Set(validBands.map(\.id))
        guard valid.contains(id) else { return }
        if armed.contains(id) { armed.remove(id) } else { armed.insert(id) }
    }

    func isArmed(_ id: ClickID) -> Bool { armed.contains(id) }

    // MARK: Paging

    func page(by delta: Int) {
        let clamped = max(0, min(captures.count - 1, index + delta))
        guard clamped != index else { return }
        index = clamped
        reArmForCurrent()   // re-pre-arm from THIS photo's coverage; never inherit
    }

    // MARK: The downward flick — Publish to every armed band at once

    /// Returns `false` and fires the fail-loud path when nothing is armed (so the view can bounce).
    @discardableResult
    func flickPublish() -> Bool {
        guard let cap = current else { return false }
        let targets = armed
        guard !targets.isEmpty else {
            rejectionPulse &+= 1
            flash("Pick a stream to publish to")
            Haptics.cutTear()
            return false
        }
        // One idempotency key for the whole multi-band flick (PROTOCOL.md §11.14).
        let batch = UUID()
        let clickTargets = targets.filter { !isMyPhotos($0) }
        let savesToPhotos = targets.contains(myPhotosID)

        // First-publish blast-radius confirm (one-time per Click) — modelled as a status note here.
        let firstTime = clickTargets.filter { !confirmedClicks.contains($0) }

        Task {
            for clickID in clickTargets {
                do {
                    let blob = try await api.publishStreamBlob(capture: cap, into: clickID, publishBatchID: batch, onProgress: nil)
                    addFlowingGlyph(blob: blob, capture: cap)
                } catch {
                    flash("Publish to \(name(clickID)) failed — \(describe(error))")
                    Haptics.cutTear()
                }
            }
            confirmedClicks.formUnion(firstTime)
            let labels = clickTargets.map(name).joined(separator: ", ")
            if let first = firstTime.first, let n = blastRadius[first] {
                flash("Published → \(labels)  ·  reaches \(n) members of \(name(first))")
            } else if !clickTargets.isEmpty && savesToPhotos {
                flash("Published → \(labels)  ·  saved to My Photos")
            } else if !clickTargets.isEmpty {
                flash("Published → \(labels)")
            } else if savesToPhotos {
                flash("Saved to My Photos")
            }
            Haptics.keepLanded()
        }
        return true
    }

    private func addFlowingGlyph(blob: PublishedBlob, capture: StreamCapture) {
        let g = FlowingGlyph(id: blob.id, captureID: capture.id, renderSeed: capture.renderSeed,
                             faceCount: capture.faceCount, bornAt: blob.uploadedAt,
                             driftDuration: driftDuration, version: blob.version)
        flowing[blob.clickID, default: []].append(g)
    }

    // MARK: The up flick — Shred (local only; does NOT recall publishes)

    func shredCurrent() {
        guard let cap = current else { return }
        shredded.insert(cap.id)
        flash("Shredded — local copy only")
        Haptics.cutTear()
        normalizeIndexAfterRemoval()
        reArmForCurrent()
    }

    // MARK: The fast Retract — grab a still-drifting glyph back onto the table

    /// Pull a published glyph back out of its band before it flows off (the quick, tactile recall).
    func retractFlowing(_ glyph: FlowingGlyph, from band: ClickID) {
        flowing[band]?.removeAll { $0.id == glyph.id }
        Task {
            do {
                try await api.retractStreamBlob(blobID: glyph.id, expectedVersion: glyph.version)
                flash("Caught it — retracted from \(name(band))")
                Haptics.tap()
            } catch {
                // Already flowed off / window-conflict → durable Retract lives on the Stream Outbound.
                flash("Too late to catch — Retract it from the Stream's Outbound side")
                Haptics.cutTear()
            }
        }
    }

    /// Drop glyphs that have fully flowed off the band edge so the band stays bounded.
    func reapFlowed(at now: Date) {
        for (band, glyphs) in flowing {
            let live = glyphs.filter { $0.progress(at: now) < 1 }
            if live.count != glyphs.count { flowing[band] = live }
        }
    }

    // MARK: Helpers

    var liveCaptures: [StreamCapture] { captures.filter { !shredded.contains($0.id) } }

    private func normalizeIndexAfterRemoval() {
        guard let cur = current, shredded.contains(cur.id) else { return }
        if let next = (index..<captures.count).first(where: { !shredded.contains(captures[$0].id) }) {
            index = next
        } else if let prev = (0..<index).reversed().first(where: { !shredded.contains(captures[$0].id) }) {
            index = prev
        }
    }

    func name(_ id: ClickID) -> String {
        if isMyPhotos(id) { return "My Photos" }
        return clicks.first { $0.id == id }?.name ?? "Click"
    }

    private func describe(_ error: Error) -> String {
        switch error {
        case StreamRelayError.staleGroupKeyVersion: return "group key out of date — re-sync"
        case StreamRelayError.groupKeyUnavailable: return "couldn't get this Click's key"
        case StreamRelayError.notAMember: return "not a member"
        case StreamRelayError.streamingDisabled: return "streaming is off for this Click"
        case StreamRelayError.forbidden: return "not allowed to publish here"
        case StreamRelayError.nothingToPublish: return "nothing to publish"
        default: return "error"
        }
    }

    func flash(_ text: String) {
        status = text
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { self?.status = nil }
        }
    }
}
