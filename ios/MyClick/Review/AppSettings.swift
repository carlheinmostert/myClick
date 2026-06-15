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
    private static let micKey = "micEnabled"

    @Published var cardAdvanceStyle: CardAdvanceStyle {
        didSet { defaults.set(cardAdvanceStyle.rawValue, forKey: Self.advanceKey) }
    }

    /// Whether the microphone is claimed. Defaults to FALSE (muted): the camera then uses a polite
    /// mixing audio session so other apps' audio (music, YouTube, podcasts) keeps playing while the
    /// camera is open. The viewfinder mic toggle drives this; ViewfinderView applies it to the camera.
    @Published var micEnabled: Bool {
        didSet { defaults.set(micEnabled, forKey: Self.micKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let raw = defaults.string(forKey: Self.advanceKey) ?? CardAdvanceStyle.deck.rawValue
        self.cardAdvanceStyle = CardAdvanceStyle(rawValue: raw) ?? .deck
        // Absent key -> muted, so a fresh install never seizes the audio channel.
        self.micEnabled = (defaults.object(forKey: Self.micKey) as? Bool) ?? false
    }
}
