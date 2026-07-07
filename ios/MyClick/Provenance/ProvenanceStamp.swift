import Foundation

/// The identity-free provenance stamp written into every developed photo (capture or import).
/// No name, no biometric, no location — only counts, opaque Click ids, mode, time, and the app
/// version. The codec is pure (no I/O); `ProvenanceWriter`/`ProvenanceReader` carry it in/out of
/// the JPEG. The schema version is FIRST so a future build can drop in a signature or new field with
/// no migration — an unknown-version token still surfaces the fields this build understands.
struct ProvenanceStamp: Equatable {

    /// `c` (Mode A capture) or `i` (Mode B import). The compact wire token uses the single-letter form.
    enum Mode: String, Equatable {
        case capture = "c"
        case `import` = "i"
    }

    /// Bump only on a breaking schema change. Adding a field (e.g. a signature) does NOT bump it — a
    /// new optional field is forward/backward tolerant via the codec below.
    static let currentSchemaVersion = 1

    /// The legacy style vocabulary value: photos developed BEFORE Obscure Styles v2 were Gaussian-
    /// blurred; their stamps have no "style" key and decode as this. Kept so old photos always
    /// resolve to a name (spec section 1). Never written by new develops.
    static let legacyStyleToken = ObscureStyle.legacyToken

    let schemaVersion: Int
    let mode: Mode
    /// The obscure-style vocabulary token the render was developed in (e.g. "mosaic.square");
    /// `legacyStyleToken` for pre-styles photos. Identity-free — a look, not a person.
    let style: String
    /// The FULL set of contributing Click ids (opaque UUIDs, no names). Empty when nothing contributed.
    let clickIDs: [UUID]
    let kept: Int
    let obscured: Int
    let timestamp: Date
    /// `BuildInfo.number` + environment, e.g. "734 · staging". Free-form; carried verbatim.
    let appVersion: String

    init(schemaVersion: Int = currentSchemaVersion, mode: Mode,
         style: String = ProvenanceStamp.legacyStyleToken, clickIDs: [UUID],
         kept: Int, obscured: Int, timestamp: Date, appVersion: String) {
        self.schemaVersion = schemaVersion
        self.mode = mode
        self.style = style
        self.clickIDs = clickIDs
        self.kept = kept
        self.obscured = obscured
        self.timestamp = timestamp
        self.appVersion = appVersion
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Raised when the stamp could not be serialised to its JSON token. Fail-loud, never a silent empty
    /// string: an empty token is indistinguishable from an unstamped photo (`init?(token:)` returns nil for
    /// it), so a serialization failure MUST propagate — `ProvenanceWriter.embed(_:into:)` already throws, so
    /// the failure surfaces up the develop chain rather than writing an absent stamp (CLAUDE.md "no silent
    /// fallbacks"). In practice the fields are all JSON-serialisable primitives, so this cannot fire — but
    /// the throw closes the door on a future field slipping in a non-serialisable value silently.
    struct EncodeError: Error {}

    /// Encode to a compact, self-contained JSON token. `v` first by convention (the reader keys on it).
    /// THROWS rather than returning an empty string on a serialization failure (#550): an empty token reads
    /// back as "no stamp", so swallowing the error would silently drop the provenance claim with no signal.
    func encode() throws -> String {
        let obj: [String: Any] = [
            "v": schemaVersion,
            "mode": mode.rawValue,
            "style": style,
            "clicks": clickIDs.map { $0.uuidString },
            "kept": kept,
            "obscured": obscured,
            "ts": Self.iso.string(from: timestamp),
            "app": appVersion,
        ]
        // sortedKeys keeps `v` deterministically placed and the token stable for tests. A serialization
        // failure throws (fail loud) — never a silent empty-string token that reads back as "unstamped".
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
            throw EncodeError()
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Parse a token. Returns nil on any malformation — never throws — so a reader treats an absent or
    /// foreign stamp as "no stamp", not an error. An unknown future `v` still parses the known fields.
    init?(token: String) {
        guard let data = token.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let v = obj["v"] as? Int,
              let modeRaw = obj["mode"] as? String, let mode = Mode(rawValue: modeRaw),
              let kept = obj["kept"] as? Int,
              let obscured = obj["obscured"] as? Int,
              let tsRaw = obj["ts"] as? String, let ts = Self.iso.date(from: tsRaw),
              let app = obj["app"] as? String
        else { return nil }
        let clickStrings = (obj["clicks"] as? [String]) ?? []
        // A pre-styles stamp has no "style" key: it decodes as the legacy Gaussian so old photos
        // always resolve to a name (never "tampered").
        let style = (obj["style"] as? String) ?? Self.legacyStyleToken
        self.init(schemaVersion: v, mode: mode, style: style,
                  clickIDs: clickStrings.compactMap(UUID.init(uuidString:)),
                  kept: kept, obscured: obscured, timestamp: ts, appVersion: app)
    }
}

extension ProvenanceStamp {
    /// Assemble a stamp from a sealed pocket record at develop time. Counts are RECOMPUTED here from the
    /// record's final face set (kept = matched-and-not-hidden, obscured = hidden) — the SAME derivation as
    /// `ReviewItem.keptYoursCount` / `hiddenCount` — so the stamp reflects the photo as actually developed
    /// and nothing extra is persisted for counts. A legacy/unset `mode` is treated as a capture; nil
    /// `clickRefs` becomes the empty set.
    static func from(record: PocketRecord, appVersion: String) -> ProvenanceStamp {
        let kept = record.faces.filter { $0.isMatch && !$0.isHidden }.count
        let obscured = record.faces.filter { $0.isHidden }.count
        let mode: Mode = (record.mode == "i") ? .import : .capture
        return ProvenanceStamp(mode: mode, style: record.styleToken ?? Self.legacyStyleToken,
                               clickIDs: record.clickRefs ?? [],
                               kept: kept, obscured: obscured,
                               timestamp: record.createdAt, appVersion: appVersion)
    }
}
