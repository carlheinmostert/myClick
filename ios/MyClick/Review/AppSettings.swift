// MyClick/Review/AppSettings.swift
import SwiftUI

/// How the next card arrives in review. Evaluation toggle for now; graduates to a real user
/// setting only if both styles are loved on device (see spec §7).
enum CardAdvanceStyle: String, CaseIterable, Identifiable {
    case deck, expose
    var id: String { rawValue }
    var label: String { self == .deck ? "Deck" : "Exposé" }
}

/// App-level settings. UserDefaults-backed and injectable for tests.
final class AppSettings: ObservableObject {
    private let defaults: UserDefaults
    private static let advanceKey = "cardAdvanceStyle"
    private static let captureDebugKey = "showCaptureDebug"

    @Published var cardAdvanceStyle: CardAdvanceStyle {
        didSet { defaults.set(cardAdvanceStyle.rawValue, forKey: Self.advanceKey) }
    }

    /// Developer-only: show the per-capture quality breakdown and set summary during enrolment. The UI that
    /// reads this is itself compiled out of release builds (`#if MYCLICK_DEVELOPER`), so this only gates the
    /// readout inside an internal build. Default OFF.
    @Published var showCaptureDebug: Bool {
        didSet { defaults.set(showCaptureDebug, forKey: Self.captureDebugKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let raw = defaults.string(forKey: Self.advanceKey) ?? CardAdvanceStyle.deck.rawValue
        self.cardAdvanceStyle = CardAdvanceStyle(rawValue: raw) ?? .deck
        self.showCaptureDebug = defaults.bool(forKey: Self.captureDebugKey)   // absent key -> false
    }
}
