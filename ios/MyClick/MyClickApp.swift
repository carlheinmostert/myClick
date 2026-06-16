import SwiftUI
import RecognitionKit

@main
struct MyClickApp: App {
    @StateObject private var viewfinder = ViewfinderModel()
    @StateObject private var settings = AppSettings()
    // Placeholder affordance for the future "Clicks" feature (issue #71). The icon ships now to signal
    // the shared-face-data direction; tapping it just shows a "coming soon" note. No Clicks feature is
    // built yet — that is a separate, larger track.
    @State private var showClicksComingSoon = false

    /// Match threshold for the enrolment-side RosterListView pipeline. Production reads the calibrated
    /// `Matcher.defaultThreshold` constant; developer builds read the live Settings > Developer slider
    /// override so enrolment matching tracks the same value as the camera. Dev branch compiled out of release.
    private var rosterMatchThreshold: Double {
        #if MYCLICK_DEVELOPER
        settings.effectiveMatchThreshold
        #else
        RecognitionConfig.default.matchThreshold
        #endif
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-LoupeShapeRepro") {
                LoupeShapeReproHarness()
            } else if ProcessInfo.processInfo.arguments.contains("-LoupeChromeRepro") {
                LoupeChromeReproHarness()
            } else if CameraFlipProbe.enabled {
                // The device-truth camera-FLIP probe (issue #153 item 55 REVERT): builds the REAL CameraSession
                // (no SimRig) on the back camera, runs configure+start, waits for the first rear frame, flips to
                // front via switchCamera(), waits for a front frame, then writes a numbers-only JSON to Documents
                // (backGotFrame, frontAttached, frontGotFrame, sessionRunning, swapReason). DEVICE-ONLY — this is
                // how the flip fix gets verified on Carl's phone, since the wedge only ever reproduced on device
                // and the sim has no camera. Gated by `-CameraFlipProbe` and skipped under XCTest.
                CameraFlipProbeHarness()
            } else if CameraRapidFireProbe.enabled {
                // The device-truth RAPID-FIRE probe (capture-queue split + `.speed` quality fix): builds the REAL
                // CameraSession (no SimRig) on the back camera, runs configure+start, waits for the first frame,
                // then fires 8 capturePhoto calls ~120ms apart WHILE counting the live video-data-output frames that
                // keep arriving during the burst, and records each capture's trigger->completion latency. It writes a
                // numbers-only JSON to Documents (capturesRequested/Completed, avg/max latency, videoFramesDuringBurst,
                // burstDurationMs, sessionRunning). DEVICE-ONLY — this is how the freeze fix gets verified on Carl's
                // phone, since the jam only ever reproduced on device and the sim has no camera. Gated by
                // `-CameraRapidFireProbe` and skipped under XCTest.
                CameraRapidFireProbeHarness()
            } else if CameraLoadProbe.enabled {
                // The device-truth LIVE LOAD probe (build-417 `cpu_resource` fix): builds the REAL CameraSession
                // (no SimRig) on the back camera AND the REAL live-detection FrameProcessor against the real
                // roster, then runs the live preview + detection pipeline for ~20s with NO captures, sampling the
                // process's cumulative CPU time and physical footprint and the detection cadence. It writes a
                // numbers-only JSON to Documents (wallSeconds, cpuSecondsUsed, avgCpuPercent, peakResidentMB,
                // previewFramesProcessed, detectionsRun, avgDetectionMs). DEVICE-ONLY — the GPU/CPU saturation
                // only reproduces on Carl's phone and the sim has no camera; this is the baseline-vs-after on the
                // continuous live cost. Gated by `-CameraLoadProbe` and skipped under XCTest.
                CameraLoadProbeHarness()
            } else if CaptureBurstProbe.enabled {
                // The device-truth BURST-MEMORY probe (rapid-fire capture crash — the MEMORY one): seeds a
                // FULL-RES (~12MP) face still and runs the REAL still pipeline (`CapturePipeline` +
                // `CaptureProcessor`) AND the REAL person-segmentation obscurer against the real roster, N=10
                // times in a rapid burst (~120ms apart), HOLDING each capture's full-res original until its
                // obscured render lands. It samples the process's physical footprint and tracks how many
                // originals stack up at once, then writes a numbers-only JSON to Documents (capturesRequested/
                // Completed, peakResidentMB, maxInFlight, avgObscureMs, sessionRunning). This is the
                // face-seeded reproduction the earlier faceless rapid-fire probe lacked + the before/after
                // instrument for the in-flight cap + reduced-resolution segmentation fix. Footprint numbers
                // are only TRUTH on device. Gated by `-CaptureBurstProbe` and skipped under XCTest.
                CaptureBurstProbeHarness()
            } else if WhoIsThisRig.isActive {
                // The live-surface "Who is this?" teach-flow rig (item 52, PROTOCOL §4.7): mounts the REAL loupe
                // (`LightTableInspectEditor`) over a seeded blurred detected face with a two-member roster + a
                // deterministic teach collaborator, so the camera-less sim can real-tap the dialog, the un-blur,
                // and "Show anyway". Gated by `-WhoIsThisRig`.
                WhoIsThisRig()
            } else if CompassCardRig.isActive {
                // The compass pose-grid person-card rig (items 53/54): seeds a partial-pose person + a
                // two-look person through the real stores and lands on the first person's card, so the
                // camera-less sim can frame-grab and real-tap the compass. Gated by `-CompassCardRig`.
                CompassCardRig()
            } else if LightTableReproHarness.isActive {
                // The merged-toolbar + tool-card + loupe-manual-mask visual rig (AH feedback round): mounts the
                // REAL LightTableView from a seeded pocket on the camera-less sim, so the bar, the card's two-row
                // fit, and a placed manual mask's outline + handles can be screenshotted + real-tapped. Gated by
                // `-LightTableRepro`.
                LightTableReproHarness()
            } else if ProcessInfo.processInfo.arguments.contains("-ShutterFeedbackRig") {
                // The synchronous-shutter-feedback rig (item 55): the real viewfinder + shutter button over a
                // camera-less SimRig backend, with the event log on, so a rig can real-tap and assert timing.
                ShutterFeedbackRig()
            } else {
                mainScene
            }
            #else
            mainScene
            #endif
        }
    }

    @ViewBuilder
    private var mainScene: some View {
            NavigationStack {
                ViewfinderView(model: viewfinder, queue: viewfinder.reviewQueue, settings: settings)
                    // No coral anywhere (issue #135). The top-right People / Clicks / Settings glyphs
                    // sit on a transparent nav bar over the dark camera preview, so they are tinted plain
                    // white to match the rest of the viewfinder chrome (flip button, shutter stroke, build
                    // readout). White, not a new accent — the signature colour is still pending the brand
                    // sprint and must never be coral.
                    .tint(.white)
                    // Hide the People / Clicks / Settings chrome while the Light Table review surface is up
                    // (issue #153, Carl): that nav bar floats above the full-screen review overlay, so it
                    // must disappear when the table warms in and return when it powers off. Driven by the
                    // model's `showReview`, which flips inside the same warm-up / warm-down animation.
                    .toolbar(viewfinder.showReview ? .hidden : .visible, for: .navigationBar)
                    .toolbar {
                        // ONE nav-bar item holding all three glyphs in a tight HStack (Carl, build 465):
                        // three separate `ToolbarItem`s were spaced ~22pt apart by the system, which read as a
                        // loose, drifting cluster. Collapsing them into a single trailing item with an
                        // `HStack(spacing: 8)` cuts the gaps by roughly two-thirds while keeping each glyph's
                        // own tap target, destination, and counter-rotation. Not floating — still a normal
                        // nav-bar cluster, just denser.
                        ToolbarItem(placement: .topBarTrailing) {
                            HStack(spacing: 8) {
                                NavigationLink {
                                    RosterListView(
                                        store: viewfinder.store,
                                        // Production: the calibrated `Matcher.defaultThreshold` constant via
                                        // RecognitionConfig. Developer builds: the live Settings > Developer
                                        // slider override, so enrolment-side matching tracks the same value the
                                        // camera uses. The override branch is compiled out of release.
                                        pipeline: DefaultRecognitionPipeline(threshold: rosterMatchThreshold),
                                        onChange: { viewfinder.refreshRoster() }
                                    )
                                } label: {
                                    // Icon-only People glyph (issue #9, Carl: both orientations). The old
                                    // "People" Text clipped when counter-rotated inside the fixed-width nav-bar
                                    // chip (build 55). An SF Symbol fits its square slot cleanly at any rotation,
                                    // so the clip disappears by construction and it stays consistent with the
                                    // build-56 rule (glyphs counter-rotate, text labels don't). Counter-rotated
                                    // via the shared glyphRotation so it stays upright as the device turns.
                                    Image(systemName: "person.2")
                                        .rotationEffect(viewfinder.glyphRotation)
                                        .animation(.easeInOut(duration: 0.25), value: viewfinder.glyphRotation)
                                }
                                .accessibilityLabel("People")

                                // "Clicks" entry point (issue #71). Sits next to People and signals the future
                                // shared-face-data "Clicks" feature. Placeholder only — tapping it shows a
                                // "coming soon" note rather than opening anything, since no Clicks feature is
                                // built yet. Glyph counter-rotates like the rest of the chrome (build-56 rule).
                                Button {
                                    showClicksComingSoon = true
                                } label: {
                                    Image(systemName: "person.line.dotted.person")
                                        .rotationEffect(viewfinder.glyphRotation)
                                        .animation(.easeInOut(duration: 0.25), value: viewfinder.glyphRotation)
                                }
                                .accessibilityLabel("Clicks")
                                .accessibilityHint("Shared face-data circles. Coming soon.")

                                NavigationLink {
                                    // SettingsView's developer section (MYCLICK_DEVELOPER only) needs the live
                                    // RosterStore so "Export roster" dumps exactly what's enrolled now — hand it
                                    // the SAME shared store the recognition pipeline reads (viewfinder.store).
                                    // The init parameter only exists under the flag, so the call site is gated
                                    // to match: public release builds get the parameterless SettingsView.
                                    #if MYCLICK_DEVELOPER
                                    SettingsView(settings: settings, rosterStore: viewfinder.store)
                                    #else
                                    SettingsView(settings: settings)
                                    #endif
                                } label: {
                                    Image(systemName: "gearshape")
                                        .rotationEffect(viewfinder.glyphRotation)
                                        .animation(.easeInOut(duration: 0.25), value: viewfinder.glyphRotation)
                                }
                                .accessibilityLabel("Settings")
                            }
                        }
                    }
                    // Placeholder "coming soon" note for the Clicks icon (issue #71). Plain, honest copy
                    // in the founder voice; no feature behind it yet.
                    .alert("Clicks", isPresented: $showClicksComingSoon) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Clicks — shared circles of people who recognise each other's children — are coming soon.")
                    }
            }
            // Inject app settings into the whole navigation stack so destinations pushed from the toolbar
            // (People -> Enroll) can read the gated developer readout flag via @EnvironmentObject.
            .environmentObject(settings)
    }
}
