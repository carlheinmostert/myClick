// MyClick/Roster/ResponsibilityNote.swift
import Foundation

/// The biometric-responsibility note shown on the enrolled-people list. Enrolling a face is enrolling a
/// real person's biometric, so the first enrol attempt forces an acknowledgment of this note, and any time
/// the wording materially changes the acknowledgment is re-forced (versioned). After acknowledgment the
/// note still stands as a calm footer on the list.
///
/// This type is plain data + a version stamp; it carries no UI. The gate decision is `ResponsibilityGate`,
/// kept separate so it can be unit-tested without SwiftUI. Neither is dev-gated — this is product copy and
/// production logic that ships in every build.
enum ResponsibilityNote {
    /// The wording version. Bump this whenever the copy below changes *materially* (a wording change that a
    /// user should re-acknowledge, not a typo fix). Bumping it re-triggers the acknowledgment gate for
    /// everyone, because a stored `acknowledgedResponsibilityVersion` below this number reopens the sheet.
    /// Start at 1.
    static let version: Int = 1

    /// The full wording (option C — the firmer steward framing). Shown in full on the acknowledgment sheet,
    /// and revealed when the footer's "Why only family?" affordance is expanded.
    static let fullText: String =
        "These are people's faces. Enrol only your own kids and close family — you become the steward of "
        + "their biometric, governing where they're recognised now and how they flow through your Clicks "
        + "later."

    /// The footer one-liner — a calm distillation of the full text, always visible on the list. Tappable to
    /// expand to `fullText`.
    static let footerLine: String =
        "These are people's faces — enrol only your own kids and close family."
}

/// Pure gate logic for the responsibility acknowledgment, separated from the view so it is unit-testable.
/// The rule is simple and versioned: the gate fires (the sheet must be shown) whenever the version the user
/// last acknowledged is older than the current note version. Acknowledging records the current version, so
/// the next enrol attempt at the same version proceeds straight through.
enum ResponsibilityGate {
    /// Whether the acknowledgment sheet must be shown before enrolment may proceed.
    /// - Parameters:
    ///   - acknowledgedVersion: the note version the user last acknowledged (0 means never).
    ///   - currentVersion: the live `ResponsibilityNote.version`.
    /// - Returns: `true` when the user has not yet acknowledged the current wording.
    static func requiresAcknowledgment(acknowledgedVersion: Int,
                                       currentVersion: Int = ResponsibilityNote.version) -> Bool {
        acknowledgedVersion < currentVersion
    }
}
