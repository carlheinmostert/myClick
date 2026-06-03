// MyClick/Settings/SettingsView.swift
import SwiftUI

/// App settings. One row today (the review next-card style); laid out as a Form so more settings
/// drop in as their own rows/sections later.
struct SettingsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Picker("Next-card style", selection: $settings.cardAdvanceStyle) {
                    ForEach(CardAdvanceStyle.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Review")
            } footer: {
                Text("How upcoming photos appear while you review. Deck stacks them behind the current photo; Exposé shows a filmstrip of what's next.")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}
