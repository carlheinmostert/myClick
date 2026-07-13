import Foundation

/// The provenance stamp written into every developed photo (capture or import).
///
/// The SUBJECT context is identity-free — no subject name, no biometric, no location — only counts,
/// opaque Click ids, mode, time, and the app version. The ONE deliberately-identifying field is
/// `photographerEmail`: the accountable-photographer's account email (ADR-0025). It is not a subject
/// field and never describes anyone in the frame — it names the account that DEVELOPED this copy (who
/// is answerable for the leak-boundary write), and it is disclosed to that account before they can
/// opt into the photographer role. The subject fields stay nameless regardless.
///
/// The codec is pure (no I/O); `ProvenanceWriter`/`ProvenanceReader` carry it in/out of the JPEG. The
/// schema version is FIRST so a future build can drop in a signature or new field with no migration —
/// an unknown-version token still surfaces the fields this build understands.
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

    /// Whether the fake DEPTH-OF-FIELD option was applied to this render (Obscure Styles spec
    /// section 4.1 — a per-photo option, never a style; the style vocabulary in `style` stays
    /// unambiguous). Encoded as a `"dof": true` key ONLY when on; absent = off, so pre-DoF stamps
    /// and readers are untouched (the additive-field pattern — no schema bump). Identity-free:
    /// a look, not a person.
    let dof: Bool

    /// DoF quality tier when `dof` is true: `"depth"` (Mode A depth-guided) or omit / `"seg"` for
    /// segmentation. Present ONLY when `dof` and tier is depth-guided (`"depth"`). Absent on
    /// pre-tier / segmentation stamps. Additive; no schema bump. Identity-free.
    let dofTier: String?

    /// How many strangers were ERASED from this render by the removal option (Obscure Styles spec section 4.2 /
    /// section 10.1 "applied options"). Encoded as a `"removed": N` key ONLY when > 0 (absent = none), so
    /// pre-removal stamps and readers are untouched — the additive-field pattern, no schema bump. A removed face
    /// is counted HERE, never in `obscured` (it is gone, not obscured). Identity-free: a count, not a person.
    let removed: Int

    /// The accountable photographer's ACCOUNT EMAIL — the signed-in account that developed this copy (ADR-0025).
    /// This is the stamp's ONE deliberately-identifying field: it names WHO is answerable for the developed
    /// photo, distinct from the identity-free subject fields (`clickIDs`/`kept`/`obscured`/`removed`) which stay
    /// nameless. `nil` when no email could be resolved (signed out / offline) — the stamp still develops (it is
    /// a marker, not court-proof). Encoded as a `"photographer": "<email>"` key ONLY when a non-empty email is
    /// present; absent = none, so pre-email stamps and readers are untouched (the additive-field pattern, no
    /// schema bump). Disclosed to the account before they can opt into the photographer role — never silent.
    let photographerEmail: String?

    init(schemaVersion: Int = currentSchemaVersion, mode: Mode,
         style: String = ProvenanceStamp.legacyStyleToken, clickIDs: [UUID],
         kept: Int, obscured: Int, timestamp: Date, appVersion: String, dof: Bool = false,
         dofTier: String? = nil, removed: Int = 0, photographerEmail: String? = nil) {
        self.schemaVersion = schemaVersion
        self.mode = mode
        self.style = style
        self.clickIDs = clickIDs
        self.kept = kept
        self.obscured = obscured
        self.timestamp = timestamp
        self.appVersion = appVersion
        self.dof = dof
        self.dofTier = dofTier
        self.removed = removed
        self.photographerEmail = Self.normalisedEmail(photographerEmail)
    }

    /// Trim and reject an empty email so `nil` and `""` both mean "no photographer field" — a blank string
    /// must never be written as an identifying value, and must decode back to `nil` (not `""`). Centralised
    /// here so every construction path (init, `from(record:)`, `init?(token:)`) normalises identically.
    private static func normalisedEmail(_ email: String?) -> String? {
        guard let trimmed = email?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
        else { return nil }
        return trimmed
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
        var obj: [String: Any] = [
            "v": schemaVersion,
            "mode": mode.rawValue,
            "style": style,
            "clicks": clickIDs.map { $0.uuidString },
            "kept": kept,
            "obscured": obscured,
            "ts": Self.iso.string(from: timestamp),
            "app": appVersion,
        ]
        if dof { obj["dof"] = true }   // present ONLY when on — absent = off (additive field)
        // Depth-guided tier only — omit for segmentation / pre-tier (design §6).
        if dof, dofTier == CaptureDepthMap.Tier.depthGuided.rawValue {
            obj["dofTier"] = CaptureDepthMap.Tier.depthGuided.rawValue
        }
        if removed > 0 { obj["removed"] = removed }   // present ONLY when > 0 — absent = none (additive field)
        // The accountable photographer's account email — the ONE identifying field (ADR-0025). Present ONLY
        // when a non-empty email resolved; absent = none (additive field, no schema bump). `photographerEmail`
        // is already normalised (trimmed, empty -> nil) by the initializer, so this writes a real value or omits.
        if let photographerEmail { obj["photographer"] = photographerEmail }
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
        // Absent on every pre-DoF stamp -> off. Additive field: unknown to old readers, optional here.
        let dof = (obj["dof"] as? Bool) ?? false
        let dofTier = obj["dofTier"] as? String
        // Absent on every pre-removal stamp -> 0. Additive field, same forward/backward tolerance.
        let removed = (obj["removed"] as? Int) ?? 0
        // Absent on every pre-email stamp -> nil. Additive field; `init` re-normalises (empty -> nil).
        let photographerEmail = obj["photographer"] as? String
        self.init(schemaVersion: v, mode: mode, style: style,
                  clickIDs: clickStrings.compactMap(UUID.init(uuidString:)),
                  kept: kept, obscured: obscured, timestamp: ts, appVersion: app, dof: dof,
                  dofTier: dofTier, removed: removed, photographerEmail: photographerEmail)
    }
}

extension ProvenanceStamp {
    /// Assemble a stamp from a sealed pocket record at develop time. Counts are RECOMPUTED here from the
    /// record's final face set (kept = matched-and-not-hidden, obscured = hidden) — the SAME derivation as
    /// `ReviewItem.keptYoursCount` / `hiddenCount` — so the stamp reflects the photo as actually developed
    /// and nothing extra is persisted for counts. A legacy/unset `mode` is treated as a capture; nil
    /// `clickRefs` becomes the empty set.
    ///
    /// `photographerEmail` is the signed-in account's email, resolved by the develop caller (the leak-boundary
    /// site) and threaded through — the record itself never stores it (no PII at rest in the pocket sidecar).
    /// `nil` when it could not be resolved; the stamp still assembles (it is a marker, not court-proof).
    static func from(record: PocketRecord, appVersion: String,
                     photographerEmail: String? = nil) -> ProvenanceStamp {
        let kept = record.faces.filter { $0.isMatch && !$0.isHidden }.count
        let obscured = record.faces.filter { $0.isHidden }.count
        // Erased strangers are counted here, never in `obscured` — a removed face is `isHidden == false`.
        let removed = record.faces.filter { $0.isRemoved == true }.count
        let mode: Mode = (record.mode == "i") ? .import : .capture
        let dof = record.dof ?? false
        // Only surface depth-guided tier on the stamp; segmentation / nil omit (design §6).
        let tier = (dof && record.dofTier == CaptureDepthMap.Tier.depthGuided.rawValue)
            ? CaptureDepthMap.Tier.depthGuided.rawValue : nil
        return ProvenanceStamp(mode: mode, style: record.styleToken ?? Self.legacyStyleToken,
                               clickIDs: record.clickRefs ?? [],
                               kept: kept, obscured: obscured,
                               timestamp: record.createdAt, appVersion: appVersion,
                               dof: dof, dofTier: tier, removed: removed,
                               photographerEmail: photographerEmail)
    }

    /// The provenance stamp SEALED at PUBLISH for a copy distributed into ONE Click's stream (ADR-0040 §2.4;
    /// ADR-0016 §2.1). It is the accountable PHOTOGRAPHER's develop stamp — derived from `base`, the record-
    /// assembled stamp `from(record:)` produces (the SAME token the photographer's own saved copy carries: same
    /// mode, style, counts, timestamp, DoF, removed, app version) — re-scoped to the SINGLE target Click the
    /// copy is published into. A streamed copy goes to one Click at a time, so its opaque Click set is that one
    /// id, not the capture's full recognition-context set (matching the recipient-side single-Click stamp the
    /// interim path wrote). The photographer's account email is attached here, at the seal boundary — the record
    /// stores no PII at rest, so the developing/publishing account resolves it and threads it in.
    ///
    /// This complete stamp is sealed INSIDE the group-key-encrypted stream payload and baked VERBATIM into the
    /// recipient's Download; the recipient NEVER re-derives it (deriving `photographer` from the signed-in
    /// account on a recipient's device would name the recipient — the wrong, non-accountable party; ADR-0040
    /// §2.4 / alternative 7). The blind relay only ever sees the ciphertext, never this token in plaintext.
    ///
    /// The kept/obscured/removed counts are the photographer's develop-time counts (identical to their own
    /// saved copy); a per-recipient-Click sharing-off recount is the same "marker, not court-proof" precision
    /// the develop stamp already accepts (ADR-0040 §4) and never a source of subject identity.
    static func forPublishedStreamCopy(base: ProvenanceStamp, targetClick: UUID,
                                       photographerEmail: String?) -> ProvenanceStamp {
        ProvenanceStamp(schemaVersion: base.schemaVersion, mode: base.mode, style: base.style,
                        clickIDs: [targetClick], kept: base.kept, obscured: base.obscured,
                        timestamp: base.timestamp, appVersion: base.appVersion, dof: base.dof,
                        dofTier: base.dofTier, removed: base.removed, photographerEmail: photographerEmail)
    }
}
