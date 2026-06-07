// MyClick/Settings/SettingsView.swift
import SwiftUI

/// App settings. Laid out as a Form so more settings drop in as their own rows/sections later. The
/// review next-card style is no longer a setting (issue #71): review standardises on Exposé, so the
/// only section shipping today is the developer tooling (internal builds only).
struct SettingsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            // Developer tooling. The whole section is compiled out of the public App Store build via the
            // MYCLICK_DEVELOPER flag, so end users never see capture internals (ADR-0004).
            #if MYCLICK_DEVELOPER
            Section {
                Toggle("Capture quality readout", isOn: $settings.showCaptureDebug)
                Toggle("Camera diagnostic", isOn: $settings.showCameraDiagnostic)
                Toggle("Shutter latency", isOn: $settings.showShutterLatency)
            } header: {
                Text("Developer")
            } footer: {
                Text("Capture quality readout shows the per-capture quality breakdown and set summary during enrolment. Camera diagnostic shows the viewfinder cam line: the cached vs actual camera position, the applied orientation, and the last camera-switch result. Shutter latency appends the capture time to the build readout. Internal builds only.")
            }
            #endif
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}
