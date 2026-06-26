import SwiftUI
import Combine

// MARK: - LightTablePublishModel — the §13 Publish model, bound to the REAL Light Table
//
// This is the production counterpart of `PublishViewModel` (StreamingUI/Publish), but it operates on the
// REAL Light Table's `LightTableFrame`s instead of the StreamingUI demo `StreamCapture`s, and its My Photos
// band routes through the SAME leak-boundary `develop`/`saver` gate the table already guards (writing to
// Apple Photos is the irreversible step — feedback_develop_is_the_leak_boundary). It encodes the §13 rules:
//
//   - Bands are the CURRENT photo's contributing Clicks (`LightTableFrame.contributingClickIDs`,
//     the ADR-0014 provenance set) + a synthetic My Photos band.
//   - Pre-arm the strictly-highest-coverage contributing Click; an exact top tie arms nothing; My Photos
//     is off by default. The armed set is PER-PHOTO and never inherited across paging.
//   - A downward flick dispatches to EVERY armed band at once. A no-armed flick FAILS LOUD (the view
//     bounces the photo, fires one rejection haptic, shows "Pick a stream to publish to", pulses the
//     tied bands) — never a silent no-op (CLAUDE.md "no silent fallbacks", fail-closed).
//   - Publishing into a Click is instant + recallable; a published glyph drifts down its band (the
//     flowing river). Catching a still-drifting glyph back onto the table is the FAST Retract.
//   - My Photos is DISTINCT from Publish: it is the rename of the old "Develop"-to-Photos action — there
//     is no "develop" verb or state any more (§13.4). The first publish into a Click shows a one-time
//     blast-radius confirm (modelled as a status note until the real subscriber count lands).
//
// HELD / FIRST-CUT NOTES (device review owed):
//   * COVERAGE. §13.2 defines coverage(C) = count of this photo's recognised subjects who are sharing-on
//     (OptIn.distribute == true) in C. The per-subject distribution-consent map is NOT yet plumbed into the
//     Light Table on-device, so as a STRUCTURAL placeholder coverage here = the count of this frame's
//     recognised (matched, not-hidden) faces — the faces that would stay clear. When the per-Click consent
//     map lands, swap `coverage(of:in:)` to filter by `OptIn.distribute`. Flagged for Carl.
//   * The relay seam is the SAME `StreamRelayApiClient` the StreamingUI surfaces use; on the real Light
//     Table it is wired to the live Supabase client. A real publish also needs the frame's sealed obscured
//     bytes + subject ids — that byte path already exists in `SupabaseStreamRelayApiClient` keyed by the
//     pocket capture id, which IS the `LightTableFrame.id`.

@MainActor
final class LightTablePublishModel: ObservableObject {

    // MARK: Injected world

    private let relay: StreamRelayApiClient
    /// Resolves an opaque Click id to its on-device display name (the relay never sees the name). The host
    /// passes the same `contributingClicks` name source the viewfinder chip + provenance report use.
    private let clickName: (UUID) -> String
    /// The My Photos save — the leak boundary. The host wires this to `session.develop(using:)` (or the
    /// per-frame saver), so the My Photos band inherits the table's existing irreversible-write gate; the
    /// model never writes to Apple Photos directly. Returns true on a successful save.
    private let saveToMyPhotos: (UUID) async -> Bool
    /// First-publish blast-radius copy: id -> subscriber count, for the one-time confirm. Empty until the
    /// real subscriber count lands; absent ids fall back to a generic "Published →" note.
    private let blastRadius: [UUID: Int]

    // MARK: Published per-photo state

    /// The current frame the rack is armed for. Set by the host as the loupe/strip pages; re-pre-arms on change.
    @Published private(set) var currentFrameID: UUID?

    /// Armed band ids for the CURRENT photo (Click ids or the My Photos pseudo-id). Never inherited across paging.
    @Published private(set) var armed: Set<UUID> = []

    /// The flowing-river glyphs per band id (a freshly published copy drifting downstream).
    @Published private(set) var flowing: [UUID: [LightTableFlowingGlyph]] = [:]

    /// A transient fail-loud / confirmation caption (the view shows it as a banner, then it auto-clears).
    @Published var status: String?

    /// A one-shot bump on a rejected flick (tie / zero-armed), so the view can pulse the tied bands once.
    @Published private(set) var rejectionPulse: Int = 0
    /// The band ids tied at the top of coverage on the most recent rejected flick — the bands to pulse.
    @Published private(set) var tiedTopBands: [UUID] = []

    // MARK: Constants

    /// The My Photos pseudo-band id (not a Click; the one band that saves to Apple Photos — the leak boundary).
    static let myPhotosID = UUID(uuidString: "00000000-0000-0000-0000-00000000FA00")!
    var myPhotosID: UUID { Self.myPhotosID }

    /// Visible drift length — long enough to read as flow, short enough to catch a glyph. Tunable on device.
    private let driftDuration: TimeInterval = 14

    /// Clicks already shown their one-time first-publish blast-radius confirm this session.
    private var confirmedClicks: Set<UUID> = []

    private var flashTask: Task<Void, Never>?

    init(relay: StreamRelayApiClient,
         clickName: @escaping (UUID) -> String,
         saveToMyPhotos: @escaping (UUID) async -> Bool,
         blastRadius: [UUID: Int] = [:]) {
        self.relay = relay
        self.clickName = clickName
        self.saveToMyPhotos = saveToMyPhotos
        self.blastRadius = blastRadius
    }

    // MARK: Current photo + valid bands

    /// The valid destination bands for `frame`: its contributing Clicks (in stable order) + My Photos.
    /// Each band is a `LightTablePublishBand`; the view treats them uniformly.
    func validBands(for frame: LightTableFrame?) -> [LightTablePublishBand] {
        guard let frame else { return [myPhotosBand] }
        let clickBands = frame.contributingClickIDs.map {
            LightTablePublishBand(id: $0, name: clickName($0), isMyPhotos: false)
        }
        return clickBands + [myPhotosBand]
    }

    private var myPhotosBand: LightTablePublishBand {
        LightTablePublishBand(id: myPhotosID, name: "My Photos", isMyPhotos: true)
    }

    func isMyPhotos(_ id: UUID) -> Bool { id == myPhotosID }

    /// True when the current photo has NO contributing Click — only My Photos is valid, and the rack shows
    /// the inert "No Click to publish into" placeholder (§13.2 fail-closed).
    func isZeroClick(_ frame: LightTableFrame?) -> Bool {
        (frame?.contributingClickIDs.isEmpty) ?? true
    }

    // MARK: Coverage (on-device; the pre-arm driver)

    /// Coverage of Click `click` for `frame` (§13.2). PLACEHOLDER (held): the count of this frame's recognised
    /// (matched, not-hidden) faces — the faces that would stay clear. The real definition filters by per-Click
    /// `OptIn.distribute`; that consent map is not yet on-device here. Swap this body when it lands.
    func coverage(of frame: LightTableFrame, in click: UUID) -> Int {
        guard frame.contributingClickIDs.contains(click) else { return 0 }
        return frame.faces.filter { $0.isMatch && !$0.isHidden }.count
    }

    // MARK: Arming (per-photo; never inherited — the cross-contamination guard)

    /// Re-pre-arm for a freshly-centred frame: pre-arm the strictly-highest-coverage contributing Click; an
    /// exact top-coverage tie arms NOTHING (deliberate ambiguity); My Photos never auto-armed.
    func setCurrentFrame(_ frame: LightTableFrame?) {
        currentFrameID = frame?.id
        armed = []
        tiedTopBands = []
        guard let frame, !frame.contributingClickIDs.isEmpty else { return }
        let ranked = frame.contributingClickIDs
            .sorted { coverage(of: frame, in: $0) > coverage(of: frame, in: $1) }
        guard let top = ranked.first else { return }
        if ranked.count > 1, coverage(of: frame, in: ranked[1]) == coverage(of: frame, in: top) {
            return   // exact top-coverage tie → arm nothing (the flick will fail loud until the user picks)
        }
        armed = [top]
    }

    func toggleArm(_ id: UUID, for frame: LightTableFrame?) {
        let valid = Set(validBands(for: frame).map(\.id))
        guard valid.contains(id) else { return }
        if armed.contains(id) { armed.remove(id) } else { armed.insert(id) }
    }

    func isArmed(_ id: UUID) -> Bool { armed.contains(id) }

    // MARK: The downward flick — Publish to every armed band at once

    /// Dispatch the current photo to every armed band. Returns false (and fires the fail-loud path) when
    /// nothing is armed, so the view can spring the photo back. Click bands publish through the relay; the
    /// My Photos band routes through the leak-boundary save. A multi-band flick shares ONE idempotency batch
    /// (PROTOCOL §11.14).
    @discardableResult
    func flickPublish(_ frame: LightTableFrame) -> Bool {
        let targets = armed
        guard !targets.isEmpty else {
            // FAIL LOUD — never a silent no-op. The view bounces; here we set the caption + pulse the tie.
            rejectionPulse &+= 1
            tiedTopBands = topCoverageTie(for: frame)
            flash("Pick a stream to publish to")
            Haptics.cutTear()   // the one rejection cue (rigid) — distinct from the keep-landed publish cue
            return false
        }

        let batch = UUID()
        // Dispatch in the photo's contributing-Click order (the band order), so the announce label reads
        // left-to-right as the bands appear; My Photos is handled separately below.
        let clickTargets: [UUID] = frame.contributingClickIDs.filter { targets.contains($0) }
        let savesToPhotos = targets.contains(myPhotosID)
        let firstTime: [UUID] = clickTargets.filter { !confirmedClicks.contains($0) }

        Task {
            for clickID in clickTargets {
                do {
                    let capture = streamCapture(for: frame, into: clickID)
                    let blob = try await relay.publishStreamBlob(capture: capture, into: clickID,
                                                                 publishBatchID: batch)
                    addFlowingGlyph(blob: blob, frame: frame)
                } catch {
                    flash("Publish to \(clickName(clickID)) failed — \(describe(error))")
                    Haptics.cutTear()
                }
            }
            var savedPhotos = false
            if savesToPhotos {
                savedPhotos = await saveToMyPhotos(frame.id)
                if !savedPhotos {
                    flash("Couldn't save to My Photos — nothing was written.")
                    Haptics.cutTear()
                }
            }
            confirmedClicks.formUnion(firstTime)
            announce(clickTargets: clickTargets, firstTime: firstTime, savedPhotos: savedPhotos)
            if !clickTargets.isEmpty || savedPhotos { Haptics.keepLanded() }
        }
        return true
    }

    /// The ids tied at the strictly-highest coverage (>= 2 of them at the same top value), for the view to
    /// pulse on a rejected flick. Empty when there is a clear top or no contributing Click.
    private func topCoverageTie(for frame: LightTableFrame) -> [UUID] {
        let ids = frame.contributingClickIDs
        guard !ids.isEmpty else { return [] }
        let scored = ids.map { ($0, coverage(of: frame, in: $0)) }
        guard let top = scored.map(\.1).max() else { return [] }
        let tied = scored.filter { $0.1 == top }.map(\.0)
        return tied.count > 1 ? tied : []
    }

    private func announce(clickTargets: [UUID], firstTime: [UUID], savedPhotos: Bool) {
        let labels = clickTargets.map(clickName).joined(separator: ", ")
        if clickTargets.count > 1 {
            // An "all"/multi dispatch — show the COMBINED reach (§13.2).
            let reach = clickTargets.compactMap { blastRadius[$0] }.reduce(0, +)
            if reach > 0 {
                flash("Published → \(labels)  ·  reaches \(reach) members")
            } else {
                flash("Published → \(labels)")
            }
        } else if let only = clickTargets.first {
            if firstTime.contains(only), let n = blastRadius[only] {
                flash("Published → \(clickName(only))  ·  goes to the \(n) subscribing members of \(clickName(only))")
            } else if savedPhotos {
                flash("Published → \(clickName(only))  ·  saved to My Photos")
            } else {
                flash("Published → \(clickName(only))")
            }
        } else if savedPhotos {
            flash("Saved to My Photos")
        }
    }

    /// Build the relay's `StreamCapture` for this frame + target Click. The publish byte path (in
    /// `SupabaseStreamRelayApiClient`) resolves the frame's sealed obscured bytes + subjects from the pocket
    /// by capture id — which is `frame.id` — so the capture id must be the frame id.
    private func streamCapture(for frame: LightTableFrame, into click: UUID) -> StreamCapture {
        StreamCapture(id: frame.id,
                      contributingClickIDs: frame.contributingClickIDs,
                      coverageByClick: Dictionary(uniqueKeysWithValues:
                        frame.contributingClickIDs.map { ($0, coverage(of: frame, in: $0)) }),
                      faceCount: frame.faces.count,
                      renderSeed: abs(frame.id.hashValue % 7))
    }

    private func addFlowingGlyph(blob: PublishedBlob, frame: LightTableFrame) {
        let g = LightTableFlowingGlyph(id: blob.id, frameID: frame.id,
                                       bornAt: blob.uploadedAt, driftDuration: driftDuration,
                                       version: blob.version)
        flowing[blob.clickID, default: []].append(g)
    }

    // MARK: The fast Retract — grab a still-drifting glyph back onto the table

    /// Pull a published glyph back out of its band before it flows off the edge (the quick, tactile recall).
    /// Crypto-shreds the unserved copies. The durable (post-edge) Retract lives on the Stream's Outbound side.
    func retractFlowing(_ glyph: LightTableFlowingGlyph, from band: UUID) {
        flowing[band]?.removeAll { $0.id == glyph.id }
        Task {
            do {
                try await relay.retractStreamBlob(blobID: glyph.id, expectedVersion: glyph.version)
                flash("Caught it — retracted from \(clickName(band))")
                Haptics.tap()
            } catch {
                flash("Too late to catch — Retract it from the Stream's Outbound side")
                Haptics.cutTear()
            }
        }
    }

    /// Drop glyphs that have fully flowed off the band edge so the band stays bounded (the render reaching its
    /// edge — the photo stays on the Stream until retention ends; this is purely the local flow render).
    func reapFlowed(at now: Date) {
        for (band, glyphs) in flowing {
            let live = glyphs.filter { $0.progress(at: now) < 1 }
            if live.count != glyphs.count { flowing[band] = live }
        }
    }

    // MARK: Helpers

    private func describe(_ error: Error) -> String {
        switch error {
        case StreamRelayError.staleGroupKeyVersion: return "group key out of date — re-sync"
        case StreamRelayError.groupKeyUnavailable:  return "couldn't get this Click's key"
        case StreamRelayError.notAMember:           return "not a member"
        case StreamRelayError.nothingToPublish:     return "nothing to publish"
        case StreamRelayError.cannotDecrypt:        return "couldn't seal this photo"
        default:                                    return "error"
        }
    }

    func flash(_ text: String) {
        status = text
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            await MainActor.run { self?.status = nil }
        }
    }
}

// MARK: - LightTablePublishBand — one destination band (a contributing Click, or My Photos)

struct LightTablePublishBand: Identifiable, Equatable {
    let id: UUID
    let name: String
    let isMyPhotos: Bool
}

// MARK: - LightTableFlowingGlyph — a freshly published copy drifting across its band (the flowing river)

struct LightTableFlowingGlyph: Identifiable, Equatable {
    let id: UUID            // the relay BlobID (the Retract handle)
    let frameID: UUID
    let bornAt: Date
    let driftDuration: TimeInterval
    let version: Int

    /// 0 at the upstream head → 1 at the downstream edge, for a given `now`. Position = how recently published.
    func progress(at now: Date) -> Double {
        let elapsed = now.timeIntervalSince(bornAt)
        return max(0, min(1, elapsed / driftDuration))
    }
}
