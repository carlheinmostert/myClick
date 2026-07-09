import Foundation

/// Why a Light Table item needs the photographer's eye (#668 / design note §5 / D10–D11).
/// Carried in the encrypted sidecar; privacy-inert (no biometric, no name).
enum AttentionReason: String, Codable, Equatable, Sendable, CaseIterable {
    /// Render finished (or still arrived) and the photographer has not yet tap→read→OK'd.
    case awaitingReview
    /// Roster moved since the cached render's stamp — consent re-evaluated; user must review
    /// the re-consented render before develop.
    case consentChanged
    /// A video track stayed unresolved-and-hidden (Pass-1 never confirmed identity). Surfaced
    /// so the photographer can correct in the loupe; develop still gated on acknowledgement.
    case unresolvedTrack
}

/// Pure develop / attention gate (PROTOCOL §8.16, ADR-0034 §2.8, issue #668).
/// No I/O — the store and session call into this; UI reads the same predicates.
enum AttentionGate {
    /// An item needs the attention badge when it is reviewable (not still `.rendering`) and
    /// either has never been acknowledged, or carries an unacknowledged reason.
    /// Acknowledgement is tap→OK **or** film-strip front-and-centre dwell ≥1s (`AttentionDwellAck`).
    static func needsAttention(
        state: PocketState,
        reasons: [AttentionReason]?,
        acknowledgedAt: Date?
    ) -> Bool {
        guard state != .rendering else { return false }
        let active = reasons ?? []
        if active.isEmpty {
            // Legacy / pre-#668 records: treat as needing review until explicitly OK'd so
            // develop cannot slip past the gate on old sidecars.
            return acknowledgedAt == nil
        }
        return acknowledgedAt == nil
    }

    /// Whether develop (Apple Photos write) is allowed. Requires an acknowledgement AND a
    /// matching roster-version stamp. Fail-closed: any uncertainty blocks.
    static func canDevelop(
        state: PocketState,
        reasons: [AttentionReason]?,
        acknowledgedAt: Date?,
        cachedRosterStamp: String?,
        liveRosterStamp: String?,
        rosterKnown: Bool
    ) -> DevelopPermission {
        guard state != .rendering else { return .blocked(.stillRendering) }
        guard needsAttention(state: state, reasons: reasons, acknowledgedAt: acknowledgedAt) == false
        else { return .blocked(.attentionRequired) }
        // Hard roster re-check (PROTOCOL §8.16): uncertain roster ⇒ fail-closed.
        guard rosterKnown, let live = liveRosterStamp, !live.isEmpty else {
            return .blocked(.rosterUncertain)
        }
        guard RosterVersionStamp.matches(cached: cachedRosterStamp, live: live) else {
            return .blocked(.rosterChanged)
        }
        return .allowed
    }

    /// Recompute attention reasons after a consent / roster evaluation.
    /// Consent-change evaluation runs BEFORE the OK gate so the user reviews the correct render.
    static func reasonsAfterConsentEvaluation(
        previous: [AttentionReason]?,
        cachedRosterStamp: String?,
        liveRosterStamp: String?,
        rosterKnown: Bool,
        hasUnresolvedTracks: Bool,
        wasAcknowledged: Bool
    ) -> (reasons: [AttentionReason], clearAcknowledgement: Bool) {
        var reasons: [AttentionReason] = previous ?? [.awaitingReview]
        // Drop stale awaitingReview once acknowledged — unless something else re-raises.
        if wasAcknowledged {
            reasons.removeAll { $0 == .awaitingReview }
        } else if !reasons.contains(.awaitingReview) {
            reasons.append(.awaitingReview)
        }

        var clearAck = false
        if !rosterKnown {
            // Uncertain roster: keep / raise consentChanged and force re-ack (fail-closed).
            if !reasons.contains(.consentChanged) { reasons.append(.consentChanged) }
            clearAck = wasAcknowledged
        } else if let live = liveRosterStamp,
                  !RosterVersionStamp.matches(cached: cachedRosterStamp, live: live) {
            if !reasons.contains(.consentChanged) { reasons.append(.consentChanged) }
            clearAck = wasAcknowledged
        } else if wasAcknowledged {
            // Stamp matches and already OK'd — drop a stale consentChanged.
            // If NOT yet acknowledged (e.g. auto re-render just rewrote pixels and stamped
            // the live roster), keep consentChanged so the OK sheet still says consent moved.
            reasons.removeAll { $0 == .consentChanged }
        }

        if hasUnresolvedTracks {
            if !reasons.contains(.unresolvedTrack) { reasons.append(.unresolvedTrack) }
        } else {
            reasons.removeAll { $0 == .unresolvedTrack }
        }

        // Always leave at least awaitingReview for a never-acked item.
        if !wasAcknowledged || clearAck {
            if !reasons.contains(.awaitingReview) { reasons.insert(.awaitingReview, at: 0) }
        }

        // Deduplicate while preserving order.
        var seen = Set<AttentionReason>()
        reasons = reasons.filter { seen.insert($0).inserted }
        return (reasons, clearAck)
    }

    /// Human-readable copy for the tap→read→OK sheet (founder voice).
    static func copy(for reasons: [AttentionReason]) -> (title: String, body: String) {
        let set = Set(reasons)
        if set.contains(.consentChanged) {
            return (
                "Consent changed",
                "Someone's recognition rights changed since this was rendered. Review the updated version, then tap OK before developing to Photos."
            )
        }
        if set.contains(.unresolvedTrack) {
            return (
                "Needs a closer look",
                "At least one person in this clip could not be confirmed. Review the obscured result, then tap OK before developing to Photos."
            )
        }
        return (
            "Ready to review",
            "This render is finished. Look it over, then tap OK. Developing to Photos is only available after you acknowledge it."
        )
    }
}

/// Result of the develop gate.
enum DevelopPermission: Equatable {
    case allowed
    case blocked(DevelopBlockReason)
}

enum DevelopBlockReason: String, Equatable, Sendable {
    case stillRendering
    case attentionRequired
    case rosterUncertain
    case rosterChanged
}
