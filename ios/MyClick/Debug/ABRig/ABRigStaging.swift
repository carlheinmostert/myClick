import Foundation

/// The A-B rig's on-device staging area, under the app's Documents container so the Group C
/// orchestrator can push fixtures / enrol images in and read the A→B handoff out with `xcrun simctl`
/// (no test biometrics ever ship in the app bundle; see the group NOTE). DEBUG + simulator only.
///
/// Layout (relative to `baseDirectory`, default `Documents/ab-rig`):
///   fixtures/<name>          — a Mode-B import fixture image (Task B5)
///   roster.json              — the staged `[EnrolledPerson]` the admin enrols person P from (Task B4)
///   enrol/<PersonName>.jpg   — a single face image (legacy enrol source; path still asserted by a test)
///   handoff/invite.json      — { inviteToken, clickID } written by A, relayed to B by the orchestrator
struct ABRigStaging {
    let baseDirectory: URL

    init(baseDirectory: URL = ABRigStaging.defaultBase) {
        self.baseDirectory = baseDirectory
    }

    static var defaultBase: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ab-rig", isDirectory: true)
    }

    func fixtureURL(_ name: String) -> URL {
        baseDirectory.appendingPathComponent("fixtures", isDirectory: true).appendingPathComponent(name)
    }

    /// The staged `[EnrolledPerson]` roster the admin enrols person P from (Task B4) — the same
    /// `roster.json` shape the recognition bench consumes, so P is enrolled from rich, pose-diverse
    /// captures (a bench-quality enrolment) rather than a single staged portrait.
    var rosterURL: URL {
        baseDirectory.appendingPathComponent("roster.json")
    }

    func enrolImageURL(personName: String) -> URL {
        baseDirectory.appendingPathComponent("enrol", isDirectory: true)
            .appendingPathComponent("\(personName).jpg")
    }

    struct Handoff: Codable, Equatable {
        let inviteToken: String
        let clickID: UUID
    }

    private var handoffURL: URL {
        baseDirectory.appendingPathComponent("handoff", isDirectory: true)
            .appendingPathComponent("invite.json")
    }

    func writeHandoff(_ handoff: Handoff) throws {
        try FileManager.default.createDirectory(
            at: handoffURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(handoff).write(to: handoffURL, options: .atomic)
    }

    func readHandoff() -> Handoff? {
        guard let data = try? Data(contentsOf: handoffURL) else { return nil }
        return try? JSONDecoder().decode(Handoff.self, from: data)
    }
}
