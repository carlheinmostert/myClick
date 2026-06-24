import Foundation

/// Abstracts the active-context lookup so the importer is testable. Production wraps the same
/// `BackendRosterProvider` the camera uses, so Mode B and Mode A resolve context identically.
protocol ModeBContextProviding {
    func currentContext() async -> BackendRosterProvider.RosterSnapshot
}

struct BackendModeBContextProvider: ModeBContextProviding {
    let provider: BackendRosterProvider
    func currentContext() async -> BackendRosterProvider.RosterSnapshot {
        await provider.currentRoster()
    }
}
