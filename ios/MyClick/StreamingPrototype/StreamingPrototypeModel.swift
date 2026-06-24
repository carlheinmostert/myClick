#if DEBUG
import SwiftUI

/// THROWAWAY PROTOTYPE — shared mock data + theme tokens for the Streaming prototype surfaces.
/// In-memory only. No crypto, no relay, no Supabase. Monochrome + single white accent (house rule).

// MARK: - Palette (prototype-local so it never collides with production Theme tokens)

enum ProtoColor {
    static let bg        = Color(red: 0x07/255, green: 0x08/255, blue: 0x09/255)
    static let panel     = Color(red: 0x0c/255, green: 0x0d/255, blue: 0x0e/255)
    static let panel2    = Color(red: 0x14/255, green: 0x17/255, blue: 0x1b/255)
    static let ink       = Color(red: 0xf3/255, green: 0xf3/255, blue: 0xf1/255)
    static let inkDim    = Color(red: 0xb9/255, green: 0xbc/255, blue: 0xc0/255)
    static let inkFaint  = Color(red: 0x74/255, green: 0x78/255, blue: 0x7e/255)
    static let hairline  = Color.white.opacity(0.14)
    static let hairline2 = Color.white.opacity(0.07)
    /// Armed / valid / target / unseen — WHITE, not a colour (house rule: no colour-coding in app UI).
    static let lit       = Color.white.opacity(0.95)

    /// Deterministic neutral "photo" gradient stops so each mock tile reads as a different scene without colour-coding.
    static let grads: [(Color, Color)] = [
        (Color(red: 0x3a/255, green: 0x42/255, blue: 0x50/255), Color(red: 0x1b/255, green: 0x20/255, blue: 0x26/255)),
        (Color(red: 0x4a/255, green: 0x3f/255, blue: 0x44/255), Color(red: 0x24/255, green: 0x1d/255, blue: 0x22/255)),
        (Color(red: 0x38/255, green: 0x4a/255, blue: 0x44/255), Color(red: 0x1a/255, green: 0x26/255, blue: 0x22/255)),
        (Color(red: 0x45/255, green: 0x41/255, blue: 0x52/255), Color(red: 0x21/255, green: 0x1f/255, blue: 0x2a/255)),
        (Color(red: 0x4a/255, green: 0x47/255, blue: 0x3a/255), Color(red: 0x23/255, green: 0x21/255, blue: 0x1a/255)),
        (Color(red: 0x3a/255, green: 0x46/255, blue: 0x50/255), Color(red: 0x1b/255, green: 0x22/255, blue: 0x28/255)),
        (Color(red: 0x4d/255, green: 0x3f/255, blue: 0x3a/255), Color(red: 0x24/255, green: 0x1d/255, blue: 0x1a/255)),
    ]
    static func grad(_ i: Int) -> LinearGradient {
        let (a, b) = grads[((i % grads.count) + grads.count) % grads.count]
        return LinearGradient(colors: [a, b], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// A mock face blob so each photo reads as a scene (neutral grey, no colour-coding).
struct ProtoFace: View {
    var body: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [Color(white: 0.82), Color(white: 0.55), Color(white: 0.37)],
                    center: UnitPoint(x: 0.4, y: 0.35), startRadius: 0, endRadius: 30)
            )
            .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
    }
}

/// A mock photo "subject" overlay — 1–3 faces placed deterministically.
struct ProtoScene: View {
    let seed: Int
    let faceCount: Int
    let big: Bool
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ProtoColor.grad(seed)
                ForEach(0..<max(1, faceCount), id: \.self) { f in
                    let sz: CGFloat = (big ? 38 : 20) + CGFloat(f) * 6
                    ProtoFace()
                        .frame(width: sz, height: sz)
                        .offset(
                            x: geo.size.width * (0.18 + CGFloat(f) * 0.22),
                            y: geo.size.height * (0.30 + CGFloat(f % 2) * 0.12)
                        )
                }
            }
        }
        .clipped()
    }
}

// MARK: - Publish surface mock model

/// A Click destination (a band) plus a priority used to pick the pre-armed default by "coverage".
struct ProtoClick: Identifiable, Equatable {
    let id = UUID()
    let name: String
    /// Higher = more coverage (more recognised subjects kept clear). Used to pick the strictly-highest default.
    let coverage: Int
    /// The "My Photos" band — always a valid destination, never auto-armed (download = save to Apple Photos).
    let isMyPhotos: Bool
}

/// A capture on the Light Table, with the set of contributing Clicks that gave it its recognition context.
struct ProtoCapture: Identifiable, Equatable {
    let id = UUID()
    let seed: Int
    /// Names of the contributing Clicks (subset of the global set). Empty = a zero-Click / Normal-Mode shot.
    let clickNames: [String]
    let faceCount: Int
}

/// In-memory state for the Publish (Light Table) prototype.
@MainActor
final class PublishModel: ObservableObject {
    /// The global Clicks (bands). "My Photos" last, never auto-armed.
    let clicks: [ProtoClick] = [
        ProtoClick(name: "Family",     coverage: 3, isMyPhotos: false),
        ProtoClick(name: "Class 3B",   coverage: 2, isMyPhotos: false),
        ProtoClick(name: "Swim Squad", coverage: 1, isMyPhotos: false),
        ProtoClick(name: "My Photos",  coverage: 0, isMyPhotos: true),
    ]

    /// The captures, paged sideways. Includes a zero-Click solo shot to exercise the "No Click" placeholder.
    @Published var captures: [ProtoCapture] = [
        ProtoCapture(seed: 0, clickNames: ["Family"], faceCount: 2),
        ProtoCapture(seed: 1, clickNames: ["Family", "Class 3B"], faceCount: 3),
        ProtoCapture(seed: 2, clickNames: ["Family", "Class 3B", "Swim Squad"], faceCount: 3),
        ProtoCapture(seed: 3, clickNames: ["Class 3B", "Swim Squad"], faceCount: 2),
        ProtoCapture(seed: 4, clickNames: [], faceCount: 1), // solo / Normal-Mode shot — no Click to publish into
        ProtoCapture(seed: 5, clickNames: ["Swim Squad"], faceCount: 2),
    ]

    @Published var index: Int = 0
    /// Per-current-photo armed band names (never carries across when paging).
    @Published var armed: Set<String> = []
    /// Published glyphs per band: bandName -> set of capture ids deposited there.
    @Published var deposits: [String: [UUID]] = [:]
    /// Capture ids that have been shredded (removed from the table).
    @Published var shredded: Set<UUID> = []
    /// A transient status line surfaced at the bottom (fail-loud messages, sent confirmations).
    @Published var status: String?
    /// True while the "Pick a stream to publish to" rejection bounce should play.
    @Published var rejectionPulse: Int = 0

    /// Clicks that already had a first-publish confirm shown (so we only show the blast-radius once per Click).
    private var confirmedClicks: Set<String> = []
    /// Mock subscriber counts for the first-publish blast-radius confirm.
    private let blastRadius: [String: Int] = ["Family": 4, "Class 3B": 22, "Swim Squad": 9]

    init() {
        for c in clicks { deposits[c.name] = [] }
        reArmForCurrent()
    }

    /// The currently centred capture (skipping shredded ones is handled by paging logic).
    var current: ProtoCapture? {
        guard captures.indices.contains(index) else { return nil }
        return captures[index]
    }

    /// The bands valid for the current photo (its contributing Clicks + My Photos). My Photos always present.
    func validClicks(for capture: ProtoCapture?) -> [ProtoClick] {
        guard let capture else { return clicks.filter { $0.isMyPhotos } }
        return clicks.filter { $0.isMyPhotos || capture.clickNames.contains($0.name) }
    }

    /// Pre-arm the strictly-highest-coverage contributing Click. Exact tie at the top -> arm nothing.
    /// My Photos is never auto-armed. The armed set is per-photo and never inherited.
    func reArmForCurrent() {
        armed = []
        guard let capture = current else { return }
        let contributors = clicks
            .filter { !$0.isMyPhotos && capture.clickNames.contains($0.name) }
            .sorted { $0.coverage > $1.coverage }
        guard let top = contributors.first else { return } // zero-Click photo: arm nothing
        // Strictly-highest only: if the next one ties the top, arm nothing (deliberate ambiguity).
        if contributors.count > 1, contributors[1].coverage == top.coverage { return }
        armed = [top.name]
    }

    func toggleArm(_ name: String) {
        guard let capture = current else { return }
        let valid = validClicks(for: capture).map(\.name)
        guard valid.contains(name) else { return }
        if armed.contains(name) { armed.remove(name) } else { armed.insert(name) }
    }

    /// The downward flick: publish the current photo to every armed band at once. Fail-loud if nothing armed.
    func flickPublish() {
        guard let capture = current else { return }
        let targets = Array(armed)
        guard !targets.isEmpty else {
            rejectionPulse &+= 1
            flash("Pick a stream to publish to")
            Haptics.cutTear() // a single rejection buzz
            return
        }
        // First-publish blast-radius confirm is modelled as a status note (the prototype keeps it lightweight).
        let firstTimeClicks = targets.filter { !confirmedClicks.contains($0) && $0 != "My Photos" }
        for name in targets where !(deposits[name]?.contains(capture.id) ?? false) {
            deposits[name, default: []].append(capture.id)
        }
        confirmedClicks.formUnion(firstTimeClicks)
        let labels = targets.map(Self.abbr).joined(separator: ", ")
        if let first = firstTimeClicks.first {
            let n = blastRadius[first] ?? 0
            flash("Published → \(labels)  ·  reaches \(n) members of \(Self.abbr(first))")
        } else {
            flash("Published → \(labels)")
        }
        Haptics.keepLanded()
    }

    /// The up flick: shred the local on-device copy of the current photo (does NOT recall publishes, but
    /// for this prototype's table view we also drop its glyphs so the table stays consistent).
    func shredCurrent() {
        guard let capture = current else { return }
        shredded.insert(capture.id)
        for c in clicks { deposits[c.name]?.removeAll { $0 == capture.id } }
        flash("Shredded")
        Haptics.cutTear()
        // page to a still-present capture
        normalizeIndexAfterRemoval()
        reArmForCurrent()
    }

    /// Retract a published glyph back out of a band (the inverse of publish; the safe direction).
    func retract(captureID: UUID, from band: String) {
        deposits[band]?.removeAll { $0 == captureID }
        flash("Retracted from \(Self.abbr(band))")
        Haptics.tap()
    }

    func page(to newIndex: Int) {
        let clamped = max(0, min(captures.count - 1, newIndex))
        guard clamped != index else { return }
        index = clamped
        reArmForCurrent()
    }

    /// Live (non-shredded) captures, used to know how far paging can go.
    var liveCaptures: [ProtoCapture] { captures.filter { !shredded.contains($0.id) } }

    private func normalizeIndexAfterRemoval() {
        // Keep the index pointing at a live capture if possible.
        if let cur = current, shredded.contains(cur.id) {
            // move to the next live one
            if let next = (index..<captures.count).first(where: { !shredded.contains(captures[$0].id) }) {
                index = next
            } else if let prev = (0..<index).reversed().first(where: { !shredded.contains(captures[$0].id) }) {
                index = prev
            }
        }
    }

    func depositCount(_ band: String) -> Int { deposits[band]?.count ?? 0 }
    func sentCount(_ id: UUID) -> Int { clicks.reduce(0) { $0 + ((deposits[$1.name]?.contains(id) ?? false) ? 1 : 0) } }

    private var flashTask: Task<Void, Never>?
    func flash(_ text: String) {
        status = text
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            await MainActor.run { self?.status = nil }
        }
    }

    static func abbr(_ name: String) -> String {
        switch name {
        case "Class 3B": return "3B"
        case "Swim Squad": return "Swim"
        default: return name
        }
    }

    func reset() {
        for c in clicks { deposits[c.name] = [] }
        shredded = []
        index = 0
        confirmedClicks = []
        reArmForCurrent()
        flash("Reset")
    }
}

// MARK: - Stream surface mock model

enum StreamDirection { case inbound, outbound }

enum StreamZoom: Int, CaseIterable {
    case feed = 0, fiveMin = 1, thirtyMin = 2, day = 3
    var name: String {
        switch self {
        case .feed: return "Feed"
        case .fiveMin: return "5-min"
        case .thirtyMin: return "30-min"
        case .day: return "Day"
        }
    }
    /// Minutes per time bucket (0 = no bucketing, the feed level).
    var bucketMinutes: Int {
        switch self {
        case .feed: return 0
        case .fiveMin: return 5
        case .thirtyMin: return 30
        case .day: return 1440
        }
    }
}

/// A received / published photo in the Stream. `t` is minutes since "yesterday 00:00".
struct StreamPhoto: Identifiable, Equatable {
    let id: Int
    let click: String
    let dir: StreamDirection
    let t: Int
    var seen: Bool
    let faceCount: Int
}

@MainActor
final class StreamModel: ObservableObject {
    let clicks = ["Family", "Class 3B", "Swim Squad"]
    /// "Now" = today 14:47 (minutes since yesterday 00:00). Used for new-arrival timestamps.
    static let now = 1440 + 14 * 60 + 47

    @Published var photos: [StreamPhoto] = StreamModel.seed()
    @Published var zoom: StreamZoom = .feed
    @Published var dir: StreamDirection = .inbound
    @Published var hidden: Set<String> = []
    @Published var selectedID: Int?
    @Published var status: String?

    private var arrivals = 0

    static func t(_ today: Bool, _ h: Int, _ m: Int) -> Int { (today ? 1440 : 0) + h * 60 + m }

    static func seed() -> [StreamPhoto] {
        let raw: [(String, StreamDirection, Int, Bool)] = [
            // today — Class 3B pool burst, unseen
            ("Class 3B", .inbound, t(true, 14, 14), false),
            ("Class 3B", .inbound, t(true, 14, 13), false),
            ("Class 3B", .inbound, t(true, 14, 11), false),
            ("Class 3B", .inbound, t(true, 14, 10), false),
            // today singles
            ("Family", .inbound, t(true, 13, 30), false),
            ("Swim Squad", .inbound, t(true, 11, 5), true),
            // your own sends (outbound) mid-morning
            ("Family", .outbound, t(true, 10, 1), true),
            ("Family", .outbound, t(true, 10, 0), true),
            // sports warm-up burst (Class 3B)
            ("Class 3B", .inbound, t(true, 9, 8), true),
            ("Class 3B", .inbound, t(true, 9, 6), true),
            ("Class 3B", .inbound, t(true, 9, 4), true),
            ("Class 3B", .inbound, t(true, 9, 2), true),
            ("Class 3B", .inbound, t(true, 9, 0), true),
            // yesterday — party (Family + Class 3B)
            ("Family", .inbound, t(false, 17, 10), true),
            ("Class 3B", .inbound, t(false, 17, 8), true),
            ("Family", .inbound, t(false, 17, 2), true),
            ("Family", .inbound, t(false, 16, 55), true),
            ("Class 3B", .inbound, t(false, 16, 50), true),
            ("Family", .inbound, t(false, 16, 42), true),
            ("Family", .inbound, t(false, 16, 35), true),
            ("Family", .inbound, t(false, 16, 30), true),
            ("Swim Squad", .inbound, t(false, 8, 0), true),
            // a couple of older outbound so the Outbound side isn't empty
            ("Swim Squad", .outbound, t(false, 12, 0), true),
            ("Family", .outbound, t(false, 9, 30), true),
        ]
        return raw.enumerated().map { (i, r) in
            StreamPhoto(id: i + 1, click: r.0, dir: r.1, t: r.2, seen: r.3, faceCount: 1 + (i % 3))
        }
    }

    /// Visible photos for the current direction + filter, newest first.
    var visible: [StreamPhoto] {
        photos
            .filter { $0.dir == dir }
            .filter { !hidden.contains($0.click) }
            .sorted { $0.t > $1.t }
    }

    var unseenCount: Int { visible.filter { !$0.seen }.count }

    func markSeen(_ id: Int) {
        guard let i = photos.firstIndex(where: { $0.id == id }), !photos[i].seen else { return }
        photos[i].seen = true
    }

    func toggleHidden(_ click: String) {
        if hidden.contains(click) { hidden.remove(click) } else { hidden.insert(click) }
    }

    func newArrival() {
        arrivals += 1
        let click = clicks[arrivals % clicks.count]
        photos.append(StreamPhoto(id: 1000 + arrivals, click: click, dir: .inbound,
                                  t: StreamModel.now + arrivals, seen: false, faceCount: 1 + (arrivals % 3)))
        if dir != .inbound { dir = .inbound }
        flash("New \(click) photo arrived — top of the feed, unseen")
    }

    func selectedPhoto() -> StreamPhoto? { photos.first { $0.id == selectedID } }

    func download() {
        guard let p = selectedPhoto() else { return }
        flash("Downloaded \(p.click) to Photos")
        Haptics.keepLanded()
    }

    func retract() {
        guard let p = selectedPhoto(), p.dir == .outbound else { return }
        photos.removeAll { $0.id == p.id }
        selectedID = nil
        flash("Retracted your \(p.click) photo")
        Haptics.tap()
    }

    func reset() {
        photos = StreamModel.seed()
        arrivals = 0
        hidden = []
        selectedID = nil
        dir = .inbound
        zoom = .feed
        flash("Reset")
    }

    private var flashTask: Task<Void, Never>?
    func flash(_ text: String) {
        status = text
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            await MainActor.run { self?.status = nil }
        }
    }

    static func fmt(_ t: Int) -> String {
        let mm = t % 1440
        let h = mm / 60, m = mm % 60
        let ap = h >= 12 ? "pm" : "am"
        let hh = ((h + 11) % 12) + 1
        return "\(hh):\(String(format: "%02d", m))\(ap)"
    }
    static func dayOf(_ t: Int) -> String { t >= 1440 ? "Today" : "Yesterday" }
}
#endif
