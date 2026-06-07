// MyClick/Settings/SettingsView.swift
import SwiftUI
#if MYCLICK_DEVELOPER
import RecognitionKit
#endif

/// App settings. Laid out as a Form so more settings drop in as their own rows/sections later. The
/// review next-card style is no longer a setting (issue #71): review standardises on Exposé, so the
/// only section shipping today is the developer tooling (internal builds only).
struct SettingsView: View {
    @ObservedObject var settings: AppSettings

    #if MYCLICK_DEVELOPER
    /// The SAME live `RosterStore` the recognition pipeline reads from (injected from the app root via
    /// `viewfinder.store`), so "Export roster" dumps exactly what is enrolled right now. Dev-only: this
    /// reference exists solely to back the JSON-export affordance below and is compiled out of release.
    let rosterStore: RosterStore

    /// Temp-file URL of the most recent export, set when "Export roster" is tapped. Drives the
    /// `ShareLink` so Carl can AirDrop / Save the file. `nil` until the first successful export.
    @State private var exportURL: URL?
    /// Surfaced if encoding/writing the export fails — no silent fallback; the dev sees why.
    @State private var exportError: String?
    #endif

    var body: some View {
        Form {
            // Developer tooling. The whole section is compiled out of the public App Store build via the
            // MYCLICK_DEVELOPER flag, so end users never see capture internals (ADR-0004).
            #if MYCLICK_DEVELOPER
            Section {
                Toggle("Capture quality readout", isOn: $settings.showCaptureDebug)
                Toggle("Shutter latency", isOn: $settings.showShutterLatency)

                // Match threshold override (dev-only). Live value label + slider over the calibrated
                // working band, plus a one-tap reset to the 0.40 default. Re-sourced by the camera on its
                // next open (see ViewfinderModel.start), so there is no per-frame live wiring to do here.
                VStack(alignment: .leading, spacing: 6) {
                    Text("Match threshold: \(settings.matchThresholdOverride, format: .number.precision(.fractionLength(2)))")
                    Slider(value: $settings.matchThresholdOverride, in: 0.20...0.70, step: 0.01)
                    Button("Reset to default (0.40)") {
                        settings.matchThresholdOverride = Matcher.defaultThreshold
                    }
                    .font(.footnote)
                }

                // Export the current decrypted roster as plaintext `[EnrolledPerson]` JSON so it can be
                // dropped into the test bench at `ios/testbench/fixtures/roster.json`. The file is written
                // to the temporary directory ONLY (never the persistent app container) — no plaintext
                // biometric lands in durable storage. Two-step: build the file, then share it.
                Button("Export roster (JSON)") { exportRoster() }

                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("Share roster.json", systemImage: "square.and.arrow.up")
                    }
                }

                if let exportError {
                    Text(exportError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Developer")
            } footer: {
                Text("Capture quality readout shows the per-capture quality breakdown and set summary during enrolment, plus a live camera-state line in the viewfinder. Shutter latency appends the capture time to the build readout. Recognition match cutoff. Lower = recognises more (and risks strangers); higher = stricter. Applies on next camera open. Export roster writes the current decrypted roster as plaintext [EnrolledPerson] JSON to a temporary file you can AirDrop to the Mac and drop into the test bench's fixtures/roster.json. Internal builds only.")
            }
            #endif
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    #if MYCLICK_DEVELOPER
    /// Encode the live roster as pretty-printed `[EnrolledPerson]` JSON — the EXACT shape the test bench
    /// decodes from `fixtures/roster.json` — and write it to a temp file for sharing. Writes nowhere
    /// durable; fails loud into `exportError` rather than silently.
    private func exportRoster() {
        exportError = nil
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(rosterStore.all())
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("roster.json")
            try data.write(to: url, options: .atomic)
            exportURL = url
        } catch {
            exportURL = nil
            exportError = "Export failed: \(error.localizedDescription)"
        }
    }
    #endif
}
