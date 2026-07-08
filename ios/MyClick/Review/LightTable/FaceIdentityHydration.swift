import Foundation

// MARK: - FaceIdentityHydration — a recognised face's person identity is DURABLE (build-1518 ledger fix)
//
// THE LEDGER-DIAGNOSED DEFECT (device build 1518, `lens-decisions.jsonl`): destination-lens resolves showed
// faces with `match:true` and resolved NAMES ("Carl", "Lauren") but `personID == nil` — so the fail-closed
// verdict rule (a035b521: only a positively-confirmed consented member stays clear) obscured KNOWN members
// with reason "id?" / mem "absent", including the device owner in his own Click. The engine keying and the
// distribute last-known-good fix were correct: the INPUT face records were wrong.
//
// ROOT CAUSE (per-photo persistent, proven by reading the ledger back — not a transient refresh race):
//   1. The "Who is this?" identify/unblur paths (`ReviewQueue.identify`, the loupe editor's `unblur`,
//      `LightTableSession.identifyDetectedFace`) re-labelled a face `isMatch = true` + `name` but NEVER
//      stamped the roster `personID` they were literally handed as a parameter — so an identified member
//      persisted as a named match with no id, which every consent lookup then fail-closed obscured, forever.
//      (`ReviewFace.setHidden` deliberately nils identity on blur; identify is the path that must RESTORE
//      the id, and didn't.)
//   2. Sidecars sealed before personID threading landed (c7ae3a5a, 2026-06-27) carry named matches with a
//      nil id by schema — the legacy-decode path — and nothing ever healed them.
//
// THE RULE: a recognised (matched, shown, named) face's person identity must be durable. This helper is the
// single place that re-derives it, from the SAME stable local source that produced the name in the first
// place — the roster/person store — plus a last-known-good merge so a rewrite of a photo's face set can
// never silently drop an id an earlier record for the same face carried.
//
// FAIL-CLOSED IS NOT WEAKENED: a genuinely-unknown face (stranger, manual blur, hidden, no name, or a name
// the roster cannot resolve UNIQUELY) keeps `personID == nil` and stays obscured by the untouched verdict
// rule ("id? => obscure"). Hydration only prevents KNOWN identities from vanishing; it never invents one:
// an ambiguous name (two roster members named alike) resolves to nothing, and a face the user chose to
// re-blur (`setHidden` cleared `isMatch`) is never resurrected — both merge and hydration require
// `isMatch == true`.
enum FaceIdentityHydration {

    /// Fill `personID` for recognised faces whose id is missing, from the roster names — the stable local
    /// source that produced the match. A face is hydrated ONLY when ALL hold:
    ///   - `isMatch == true` and `isHidden == false` (a face the review asserts as a known, shown person),
    ///   - `personID == nil` (nothing known is ever overwritten),
    ///   - it carries a non-empty `name`, and
    ///   - that name resolves to EXACTLY ONE roster member (an ambiguous or unknown name fills nothing —
    ///     fail-closed: the face stays obscured downstream rather than guessing between two people).
    /// Pure + idempotent: hydrating an already-hydrated set is a no-op (`changed == false`).
    static func hydrated(_ faces: [FaceRecord],
                         roster: [(id: UUID, name: String)]) -> (faces: [FaceRecord], changed: Bool) {
        guard !roster.isEmpty, faces.contains(where: needsHydration) else { return (faces, false) }
        // Unique-name index: a duplicated roster name is AMBIGUOUS and resolves to nothing — never guess
        // between two people (the ambiguous face stays id-less and therefore obscured, fail-closed).
        var idByName: [String: UUID] = [:]
        var ambiguous: Set<String> = []
        for member in roster {
            if idByName[member.name] != nil { ambiguous.insert(member.name) }
            idByName[member.name] = member.id
        }
        var out = faces
        var changed = false
        for i in out.indices where needsHydration(out[i]) {
            guard let name = out[i].name, !ambiguous.contains(name), let id = idByName[name] else { continue }
            out[i].personID = id
            changed = true
        }
        return (out, changed)
    }

    /// LAST-KNOWN-GOOD IDENTITY MERGE (the faces analogue of the distribute-map clobber fix, 57be119e):
    /// when a photo's face set is rewritten (face-fix persist), an incoming recognised face with a MISSING
    /// `personID` inherits the id a PREVIOUS record for the SAME face carried — provided both records still
    /// assert the same identity (`isMatch == true` on both sides AND the same non-empty name) and match by
    /// the stable per-face `id`. So a rewrite can never silently drop a known id.
    ///
    /// Deliberately narrow, so fail-closed stays intact:
    ///   - a face the user re-blurred (`setHidden` cleared `isMatch`/`name`/`personID`) has `isMatch == false`
    ///     incoming — NEVER restored (the user chose to stop asserting who it is);
    ///   - a brand-new face with no prior record keeps `personID == nil` (genuinely unknown — obscured);
    ///   - a face whose incoming name DIFFERS from the previous record's keeps nil (it is being re-asserted
    ///     as someone else — only an exact identity continuation inherits).
    static func mergingLastKnownGoodIdentity(into new: [FaceRecord],
                                             from previous: [FaceRecord]) -> [FaceRecord] {
        guard new.contains(where: needsHydration), !previous.isEmpty else { return new }
        var out = new
        for i in out.indices where needsHydration(out[i]) {
            guard let faceID = out[i].id,
                  let prior = previous.first(where: { $0.id == faceID }),
                  prior.isMatch, let priorID = prior.personID,
                  let name = out[i].name, !name.isEmpty, prior.name == name else { continue }
            out[i].personID = priorID
        }
        return out
    }

    /// A recognised, shown, named face missing its person id — the only records either pass touches.
    private static func needsHydration(_ face: FaceRecord) -> Bool {
        face.isMatch && !face.isHidden && face.personID == nil && !(face.name ?? "").isEmpty
    }
}
