// MyClick/Settings/SettingsView.swift
import SwiftUI
#if MYCLICK_DEVELOPER
import RecognitionKit
import UniformTypeIdentifiers
#endif

/// App settings. Laid out as a Form so more settings drop in as their own rows/sections later. The
/// review next-card style is no longer a setting (issue #71): review standardises on Exposé, so the
/// only section shipping today is the developer tooling (internal builds only).
struct SettingsView: View {
    @ObservedObject var settings: AppSettings

    /// The release ledger, loaded once from the bundle. Backs the user-facing "What's New" row (its unread
    /// dot + the timeline it pushes). Ships in every build; the pending "Coming next" card inside the timeline
    /// is the only dev-gated part, and that gating lives in the service.
    @StateObject private var versionHistory = VersionHistory()

    /// The auth session, injected from the app root (same model `onOpenURL` refreshes
    /// after the magic-link callback). Backs the "Sign in / Account" row below so its
    /// label tracks the signed-in state without this view holding any session logic.
    @EnvironmentObject private var session: AuthSessionModel

    #if MYCLICK_DEVELOPER
    /// The SAME live `RosterStore` the recognition pipeline reads from (injected from the app root via
    /// `viewfinder.store`), so "Export roster" dumps exactly what is enrolled right now. Dev-only: this
    /// reference exists solely to back the JSON-export affordance below; gated on MYCLICK_DEVELOPER, which
    /// ships in Release (ADR-0047), so it is present in the public build but hidden at runtime — not compiled out.
    let rosterStore: RosterStore

    /// The shared viewfinder model, handed to the dev-only "Accounts (dev)" switcher so a switch can
    /// refresh the camera roster for the now-active recognition context. Dev-only; gated on MYCLICK_DEVELOPER,
    /// which ships in Release (ADR-0047), so it is present in the public build but hidden at runtime — not
    /// compiled out.
    let viewfinder: ViewfinderModel

    /// The app-wide roster authority, read from the environment (injected at the app root alongside every
    /// other roster surface). Backs the outstanding-server-purge readout below — the ONLY thing this view
    /// uses it for. Dev-only, matching the section it renders in.
    @EnvironmentObject private var roster: RosterAuthority

    /// Temp-file URL of the most recent export, set when "Export roster" is tapped. Drives the
    /// `ShareLink` so Carl can AirDrop / Save the file. `nil` until the first successful export.
    @State private var exportURL: URL?
    /// The outcome of the last "Export roster (JSON)" — a REFUSAL (empty / undecryptable roster), a
    /// failure (encode / write threw), or the success line naming who actually went into the file. Every
    /// outcome is stated: an export of nothing must never look like an export of something, because this
    /// file becomes the bench's ground truth. No silent fallback; the dev always sees what happened.
    @State private var exportStatus: String?

    /// Drives the `.fileImporter` for "Import roster (JSON)". Symmetric to Export: pick a plaintext
    /// `[EnrolledPerson]` JSON file (the same shape Export writes) and add each person via the encrypting
    /// `RosterStore.add` so they land encrypted at rest. Dev-only; gated on MYCLICK_DEVELOPER, which ships in
    /// Release (ADR-0047), so it is present in the public build but hidden at runtime — not compiled out.
    @State private var showImporter = false
    /// Outcome of the most recent import — a plain sentence (added N, skipped M duplicates) or a loud
    /// failure reason. No silent fallback; the dev always sees what happened.
    @State private var importResult: String?

    #if DEBUG
    /// Outcome of the most recent "Sweep-cadence replay" — the file path and what went into it, or a loud
    /// failure reason. Stated either way: a run that found no clips must never look like a run that found
    /// some, because the report file it wrote would then be read as "no faces are ever lost".
    ///
    /// `#if DEBUG` on top of the enclosing `#if MYCLICK_DEVELOPER`, matching `VideoSweepCadenceDump` itself —
    /// see that type's header for why this ONE dev tool is compiled out of Release rather than merely hidden.
    @State private var sweepCadenceStatus: String?

    /// Outcome of the most recent "Association-metric probe" (A83) — the file path, what went into it, and
    /// above all whether the CONTROL reproduced the sealed timelines. A run whose control failed wrote a
    /// file full of numbers that mean nothing, and it must never read as a successful measurement.
    ///
    /// `#if DEBUG` on top of the enclosing `#if MYCLICK_DEVELOPER`, matching `VideoAssociationProbeDump`
    /// itself — see that type's header, and `VideoSweepCadenceDump`'s, for why these two dev tools are
    /// compiled out of Release rather than merely hidden.
    @State private var associationProbeStatus: String?

    /// Outcome of the most recent "Track identity progression" — the file path, how many tracks were
    /// promoted to an identity, and how many hold a box jump too large for one person. A run that found no
    /// promoted track says so: it means no clip in the pocket has an identity decision to explain, which is
    /// not the same fact as a clean one.
    ///
    /// `#if DEBUG` on top of the enclosing `#if MYCLICK_DEVELOPER`, matching `VideoIdentityProgressionDump`
    /// itself — the third of the three video-timeline dev tools compiled out of Release rather than hidden.
    @State private var identityProgressionStatus: String?
    #endif

    /// Whether the developer section's tools are revealed. Default false: only the "Build" row shows.
    /// A triple-tap on the Build row flips this true, exposing the rest. Reset to false on the
    /// Section's `onAppear` so the section re-collapses every time Settings is reopened — the tools
    /// don't loiter on screen for an end user who happens to be on an internal build.
    @State private var devToolsRevealed = false

    /// The current LIVE-PREVIEW orientation probe label (item 5 harness) — "off (device orientation)" or the
    /// pinned candidate enum name. Shown next to the "Cycle preview orientation" button so the dev can read
    /// which candidate is live without checking the log. Transient (not persisted): the probe always starts off.
    @State private var orientationProbeLabel = "off (device orientation)"

    #if DEBUG
    /// Presents the three-surface RING navigation prototype (Stream — Camera — Light Table) as a full-screen
    /// cover, so it is reachable on-device without relaunching with `-RingNav`. This ROW is `#if DEBUG`;
    /// `RingNavShell` itself is NOT — it compiles unconditionally by design (it was deliberately lifted out of
    /// the `#if DEBUG` `StreamingUIRig` so it can compile into a Release archive; see the header of
    /// `RingNavShell.swift`). Only the Settings entry point is DEBUG-gated.
    @State private var showRingNav = false
    @State private var ringNavStreamRoute: StreamDeepLink?
    @StateObject private var ringNavStreamHolder = StreamHolder()
    /// The TRUE GLASS WIDTH for the in-app Ring-nav cover, measured at the cover's ROOT (a fullScreenCover
    /// presents at the window level, so this reader, with `.ignoresSafeArea()` applied before the read, captures
    /// the device-true glass) and injected into `RingNavShell` so its panels + offset full-bleed the camera.
    /// Re-measured on interface-size change (rotation) — correct in both orientations. See RingNavShell.glassWidth.
    @State private var ringNavGlassWidth: CGFloat = 0
    #endif

    #if DEBUG
    /// The session peak-memory readout (wave-suspend-detect — the measurement instrument). Bumped on the
    /// Reset tap so the `Peak memory` row re-reads the watchdog; the watchdog is the source of truth, this
    /// is just a refresh nudge. `#if DEBUG` because the watchdog itself is DEBUG-only (the row degrades to
    /// an "unavailable" line in a release-with-MYCLICK_DEVELOPER build, where DEBUG is absent).
    @State private var peakMemoryRefresh = 0

    /// The VM-category breakdown shown under "Peak memory" (wave-membreakdown — the leak-locator). Holds the
    /// lines currently displayed; `breakdownIsLive` says whether they are the AT-PEAK breakdown (read from the
    /// persisted peak file — the breakdown that explains the peak number and matches what's pulled off-device)
    /// or a fresh LIVE walk of the present moment. Defaults to the at-peak breakdown so the readout maps to the
    /// "Peak memory" number directly above it. Held in `@State` so the readout is stable between taps.
    @State private var breakdownLines: [(name: String, mb: Double)] = []
    /// false = showing the at-peak breakdown (matches the peak number); true = showing a live walk of now.
    @State private var breakdownIsLive = false
    @State private var nseWarmResult: String?
    @State private var showNseWarmAlert = false
    #endif
    #endif

    var body: some View {
        Form {
            // Account (ships in every build). A reachable entry point to the email magic-link
            // sign-in flow — it does NOT gate the camera or any local flow (the app opens
            // straight to the camera with a local roster). The row label tracks the session:
            // "Account" once signed in, "Sign in" otherwise. Tapping pushes SignInView.
            Section {
                NavigationLink {
                    SignInView(session: session)
                } label: {
                    LabeledContent(session.isSignedIn ? "Account" : "Sign in") {
                        Text(session.isSignedIn ? "Signed in" : "Signed out")
                            .foregroundStyle(.secondary)
                    }
                }

                // Your name (server-blind account display name, migration 0027). Signed-in only —
                // the name is sealed under the account vault key (self) + each Click group key
                // (co-members) and written via RPCs that resolve auth.uid(). Inline-editable with a
                // dashed-underline affordance and a sensible default ("You") — never a blank form, no
                // Save button (the house rule); it auto-persists on focus-out and seals before any RPC,
                // so a plaintext name never leaves the device.
                if let accountID = session.accountID {
                    YourNameRow(accountID: accountID)
                }
            } footer: {
                Text("Sign in with an email magic link to connect this device to your account. The camera and your local people work without signing in. Your name is end-to-end encrypted — we store it sealed, and only you and the people in your Clicks can read it.")
                    .onFrostedBackdrop(.body)
            }
            .task { await session.refresh() }
            .cardSurface()

            // Enrolment (ships in every build — a real end-user setting, not dev tooling).
            Section {
                // Spoken pose prompts. ON by default: during guided enrolment the on-device voice reads each
                // prompt aloud — the pose nudge, the "Find <name> again" line, the get-ready countdown — so
                // the instruction lands by ear when you can't see the screen (turning your head, or holding
                // the phone front-camera for a selfie enrolment). On-device only; the voice steps aside when
                // VoiceOver is on. Applies to first enrolment and recapture alike.
                Toggle("Read prompts aloud", isOn: $settings.spokenPosePrompts)
            } header: {
                Text("Enrolment")
                    .onFrostedBackdrop(.header)
            } footer: {
                Text("During guided enrolment, a voice reads each instruction aloud — \u{201C}turn your head to the left\u{201D}, \u{201C}find them again\u{201D}, the get-ready count — so you can follow it without watching the screen. Handy when you're enrolling yourself on the front camera. It's on-device, nothing is recorded, and it stays quiet while VoiceOver is running.")
                    .onFrostedBackdrop(.body)
            }
            .cardSurface()

            // Viewfinder (ships in every build — camera chrome preference, not dev tooling).
            // Variant G: the zoom factor capsule can stay always-on, or hide at rest and only
            // appear while the user is actively zooming.
            Section {
                Toggle("Show zoom pill", isOn: $settings.showZoomPill)
            } header: {
                Text("Viewfinder")
                    .onFrostedBackdrop(.header)
            } footer: {
                Text("Keep the zoom capsule visible on the viewfinder. Off: hide it at rest \u{2014} it only appears while you drag or pinch, then goes away when you let go (even if still zoomed).")
                    .onFrostedBackdrop(.body)
            }
            .cardSurface()

            // Stranger style (Obscure Styles v2) — the app default, picked from live-rendered
            // swatches on a synthetic sample face (never a real person). Ships in every build.
            ObscureStyleSection(settings: settings)

            // What's New (ships in every build — a real end-user surface, not dev tooling). Pushes the
            // version-history timeline; an accent dot marks an unseen latest release and clears when the
            // screen opens (stamping lastSeenReleaseVersion). Opening the timeline is the single tappable
            // action, so the dot rides on the (blue) navigation row.
            Section {
                NavigationLink {
                    VersionHistoryView(history: versionHistory)
                        .onAppear { settings.lastSeenReleaseVersion = versionHistory.latest?.version }
                } label: {
                    HStack(spacing: 8) {
                        Text("What's New")
                        Spacer(minLength: 8)
                        if versionHistory.hasUnseenRelease(lastSeen: settings.lastSeenReleaseVersion) {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 8, height: 8)
                                .accessibilityLabel("New")
                        }
                    }
                }
            }
            .cardSurface()

            // Stream (ships in every build — a real end-user viewing preference, not dev tooling). Autoplay is a
            // STANDING preference (Carl's call: it belongs in Settings, not the Stream toolbar which holds per-session
            // view toggles). Default ON. When off, the Stream grid stops auto-playing motion cells; an explicit tap
            // still plays one, and full-screen (1-up) playback is unaffected.
            //
            // NEXT-LAUNCH, AND THE FOOTER SAYS SO (AF99). Device-tested on build 1919: the flip does NOT reach an
            // already-running session — the grid's autoplay decision is resolved from the persisted value earlier
            // than a re-open re-reads it. Carl accepted that behaviour as-is and declined a live binding, so the
            // honest repair was the COPY, not the wiring: the footer now states the restart plainly rather than
            // leaving the user to discover it. Do not "fix" this into a live binding without asking him first.
            Section {
                Toggle("Autoplay in the grid", isOn: $settings.streamAutoplay)
            } header: {
                Text("Stream")
                    .onFrostedBackdrop(.header)
            } footer: {
                Text("Live Photos and videos play automatically, muted, right in the Stream grid. Turn this off to keep the grid still — you can still tap any one to play it, and opening a photo full-screen always plays. Takes effect next time you open the app.")
                    .onFrostedBackdrop(.body)
            }
            .cardSurface()

            // Developer tooling. Gated on MYCLICK_DEVELOPER, which ships in the public App Store build (ADR-0047),
            // so the whole section is present but HIDDEN AT RUNTIME behind the triple-tap-on-Build reveal — end
            // users never see capture internals unless they deliberately unlock the section. Not compiled out.
            #if MYCLICK_DEVELOPER
            Section {
                // Build number (issue #71). Moved here off the viewfinder corner (Carl's request) where it
                // overlapped the Light Table button. Stamped from the git commit count at build time.
                //
                // The backend environment is appended after the build number so a Debug build reads
                // "NNN · staging" and is never mistaken for production. Debug → staging (carries the
                // in-progress Clicks migrations); Release → production (see SupabaseConfig). Monochrome,
                // .secondary, tiny — non-intrusive.
                LabeledContent("Build") {
                    Text("\(BuildInfo.number) · \(SupabaseConfig.environmentName)")
                        .foregroundStyle(.secondary)
                }
                // Triple-tap the Build row to reveal the rest of the developer tools. They stay
                // hidden by default (and re-hide on every reopen via the Section's onAppear), so the
                // section reads as just a build stamp until you deliberately open it.
                .contentShape(Rectangle())
                .onTapGesture(count: 3) { devToolsRevealed = true }

                if devToolsRevealed {

                // Multi-account switcher (DEBUG-only). Lets this one phone hold several signed-in
                // accounts and switch the live one, so the two-user Clicks flow (admit / opt-in /
                // approve) can be tested on a single device. Each account keeps its own
                // Secure-Enclave identity key, so a switch genuinely re-keys the principal.
                // Gated on the dedicated DEBUG-only MYCLICK_ACCOUNT_SWITCHER condition (ADR-0047), NOT
                // MYCLICK_DEVELOPER: unlike the rest of this section it must NOT ship in Release, because
                // it changes auth + deep-link behaviour. So this row is genuinely absent from Release.
                #if MYCLICK_ACCOUNT_SWITCHER
                NavigationLink("Accounts (dev)") {
                    DevAccountSwitcherView(viewfinder: viewfinder)
                }
                devCaption("Hold several signed-in accounts on this one phone and switch the live one, so the two-user Clicks flow (admit / opt-in / approve) can be tested on a single device. Each account keeps its own Secure-Enclave identity key.")
                #endif

                #if DEBUG
                // myClick Streaming (live) — the in-app entry into the PRODUCTION Streaming surfaces
                // (Publish / Stream), reachable on a DEVICE build with no launch args. It mounts the SAME
                // live composition the `-StreamingLive -StreamingLiveRealPocket` rig builds (the real
                // Supabase relay + real encrypted-pocket byte path), targeting the Debug backend (staging,
                // see SupabaseConfig), so the streaming surfaces can be reached over USB / TestFlight where
                // launch arguments can't be passed. DEBUG-only (StreamingUIRig is `#if DEBUG`), so it never
                // ships in an App Store / Release build.
                NavigationLink("myClick Streaming (live)") {
                    StreamingUIRig.liveEntry()
                }
                devCaption("Opens the production myClick Streaming Publish / Stream surfaces against the live staging relay, on-device, with no launch args. Streaming is post-v1.0 and gated; publishing real bytes still needs an account that's a can_capture member of a streaming-enabled Click with a provisioned group key.")

                // Ring nav (prototype) — the three-surface RING navigation (Stream — Camera — Light Table) with
                // the new PeanutHandle edge handles, presented full-screen so the nav + handles can be FELT on
                // device without relaunching with `-RingNav`. Throwaway prototype; the default camera path is
                // untouched. THIS BUTTON is DEBUG-only; `RingNavShell` is not — it compiles unconditionally
                // (lifted out of `#if DEBUG` deliberately so it can ship in Release). See `showRingNav`.
                Button("Ring nav (prototype)") { showRingNav = true }
                    .fullScreenCover(isPresented: $showRingNav) {
                        RingNavShell(model: viewfinder,
                                     queue: viewfinder.reviewQueue,
                                     settings: settings,
                                     streamHolder: ringNavStreamHolder,
                                     pendingStreamRoute: $ringNavStreamRoute,
                                     onClose: { showRingNav = false },
                                     // The TRUE-glass width measured at the cover root below, so the camera
                                     // full-bleeds and the neighbour panels stay off-screen.
                                     glassWidth: ringNavGlassWidth)
                            // Measure the true glass at the cover ROOT (window-level), `.ignoresSafeArea()` before
                            // the read — same pattern as ViewfinderView's deviceScreenSize. Re-measures on rotation.
                            .background(
                                GeometryReader { proxy in
                                    Color.clear
                                        .onAppear { ringNavGlassWidth = proxy.size.width }
                                        .onChange(of: proxy.size) { _, new in ringNavGlassWidth = new.width }
                                }
                                .ignoresSafeArea()
                            )
                            .environmentObject(session)
                            .liveFrameStore(viewfinder.liveFrameStore)
                    }
                devCaption("Mounts the three-surface RING navigation prototype: Stream — Camera — Light Table arranged as a wrapping ring, with the new peanut edge handles (destination icon + notification count). The camera is the real viewfinder; the Light Table is a seeded sample session. The real drag feel and the camera orientation are device-only — the sim can't prove them. Same gate as `-RingNav` at launch.")

                // Session peak memory (wave-suspend-detect — the measurement instrument). The highest
                // process `phys_footprint` seen this session, the metric Jetsam scores. The watchdog
                // persists it so a value SURVIVES a Jetsam kill — after a crash the row shows the last-
                // written peak on relaunch. Reset lowers the tracked peak to the current footprint so a
                // fresh A/B measurement starts from now. DEBUG-only (the watchdog is DEBUG-gated); in a
                // release-with-MYCLICK_DEVELOPER build this row is simply absent.
                LabeledContent("Peak memory") {
                    Text("\(Int(MemoryWatchdog.shared.peakMB.rounded())) MB")
                        .monospacedDigit()
                        .id(peakMemoryRefresh)   // re-read after a Reset tap
                }
                Button("Reset peak memory") {
                    MemoryWatchdog.shared.reset()
                    peakMemoryRefresh &+= 1
                }
                .font(.footnote)
                devCaption("Peak memory is the highest process footprint seen this session — the metric the system uses to decide a memory kill — and it survives a kill, so the value is still there after a crash. Reset clears it to the current footprint.")

                // NSE key-cache warm (live notifications) — manual trigger for device verify when push
                // enrichment shows `exists=false` in NSE logs. Syncs hub wraps, unwraps held group keys,
                // writes notif-key-cache.json + warm.ok probe into the App Group.
                Button("Warm NSE cache now") {
                    Task {
                        nseWarmResult = await NotifKeyCacheRefresher.warmNowForSettings()
                        showNseWarmAlert = true
                    }
                }
                .alert("NSE cache warm", isPresented: $showNseWarmAlert) {
                    Button("OK") {}
                } message: {
                    Text(nseWarmResult ?? "No result")
                }
                if let nseWarmResult {
                    Text(nseWarmResult)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                devCaption("Fetches held group keys for every streaming Click and writes the wrapped-key cache the Notification Service Extension reads. Check Settings after tapping — entries should be >0 and warm.ok=true.")

                // VM-category breakdown (wave-membreakdown — the leak-locator). Splits the resident footprint
                // by the kernel's VM user-tag (the same breakdown Instruments' VM Tracker shows) so the leak's
                // CATEGORY is visible on-device without a profiler: a stuck pile under "IOSurface" means GPU /
                // CoreImage image buffers aren't released; under "CGImage" a retained CGImage; under "malloc
                // heap" a retained Swift object.
                //
                // TWO MODES, clearly labelled so the readout never lies about WHICH MOMENT it measures:
                //  - PEAK (default): the breakdown captured at the session peak, read from the persisted peak
                //    file — it EXPLAINS the "Peak memory" number above and is byte-identical to what the parent
                //    pulls with devicectl. This is what survives a Jetsam kill.
                //  - CURRENT (live): a fresh VM walk of right now. After a crash + relaunch the app is idle, so
                //    this ranks completely differently from the peak — useful only to inspect a pile that is
                //    still stuck while the app stays foregrounded.
                // Numbers only.
                VStack(alignment: .leading, spacing: 4) {
                    Text(breakdownIsLive ? "Memory breakdown — current (live)" : "Memory breakdown — at peak")
                        .font(.subheadline.weight(.semibold))
                    if breakdownLines.isEmpty {
                        Text(breakdownIsLive ? "Tap to walk the VM regions."
                                             : "No peak recorded yet — burst, then reopen.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(breakdownLines.prefix(8).enumerated()), id: \.offset) { _, cat in
                            HStack {
                                Text(cat.name)
                                Spacer()
                                Text("\(Int(cat.mb.rounded())) MB").monospacedDigit()
                            }
                            .font(.caption.monospaced())
                        }
                    }
                    HStack(spacing: 12) {
                        Button("At peak") { showPeakBreakdown() }
                            .disabled(!breakdownIsLive)
                        Button("Current (live)") { showLiveBreakdown() }
                            .disabled(breakdownIsLive)
                    }
                    .font(.footnote)
                    .padding(.top, 2)
                }
                .onAppear {
                    if breakdownLines.isEmpty { showPeakBreakdown() }
                }
                devCaption("Memory breakdown splits the footprint by category (IOSurface, malloc heap, CoreImage, CGImage, and so on) the same way Instruments' VM Tracker does, so you can see WHICH kind of memory is stuck after a burst without a profiler. At peak explains the peak number above; Current (live) walks the present moment. The breakdown is also written to files in the app's Documents so it can be pulled off the device.")

                // Memory watchdog MASTER SWITCH (wave-lazy-render). When ON, the DEBUG watchdog samples the
                // process footprint on a ~0.5s background timer, tracks + persists the session peak (survives a
                // kill), and rides a small "current / peak MB" readout on the bottom-LEFT of the viewfinder and
                // the Light Table. When OFF the timer is not scheduled at all — no sampling, no VM walks, no
                // HUD. Flips live (no relaunch). DEBUG-only (the watchdog is). Default OFF.
                FeelToggle(title: "Memory watchdog", isOn: $settings.memoryWatchdog,
                           defaultValue: AppSettings.memoryWatchdogDefault, identifier: "dev-memory-watchdog")
                devCaption("Master switch for the DEBUG memory watchdog. On: it samples the process footprint ~twice a second, tracks and persists the session peak (the value above survives a kill), and rides a small \u{201C}current / peak MB\u{201D} readout on the bottom-left of the viewfinder and the Light Table. Off: it does not run at all. Flips live, no relaunch. The persisted peak is kept across an off/on.")
                #endif

                FeelToggle(title: "Capture quality readout", isOn: $settings.showCaptureDebug,
                           defaultValue: AppSettings.showCaptureDebugDefault, identifier: "dev-capture-quality-readout")
                devCaption("Shows the per-capture quality breakdown and set summary during enrolment.")
                FeelToggle(title: "Camera diagnostic", isOn: $settings.showCameraDiagnostic,
                           defaultValue: AppSettings.showCameraDiagnosticDefault, identifier: "dev-camera-diagnostic")
                devCaption("Shows the viewfinder cam line: the cached vs actual camera position, the applied orientation, and the last camera-switch result.")

                // Camera orientation diagnosis (item 5 — instrument, not blind-fix). The live-preview landscape
                // mapping is unverifiable in the simulator (no camera), so this harness collects the evidence on
                // device: ON logs the live RotationCoordinator preview angle alongside the orientation actually
                // applied (os_log, subsystem "camera.myclick", category "session"), continuously as the phone
                // rotates; the Cycle button below pins the preview to each of the four candidate orientations in
                // turn so the correct landscape value can be read off in ONE build. The toggle drives the camera
                // diagnostics directly; nothing about the default preview changes until the probe is used.
                FeelToggle(title: "Camera orientation diagnosis", isOn: $settings.showOrientationDiagnostics,
                           defaultValue: AppSettings.showOrientationDiagnosticsDefault,
                           identifier: "dev-camera-orientation-diagnosis")
                    .onChange(of: settings.showOrientationDiagnostics) { _, on in
                        viewfinder.camera.setOrientationDiagnosticsEnabled(on)
                        if !on { orientationProbeLabel = viewfinder.camera.setPreviewOrientationOverride(candidateIndex: nil) }
                    }
                devCaption("Logs the live camera rotation angle and the preview orientation actually applied, as the phone rotates, so the landscape mapping can be fixed from device evidence. Device-only (the simulator has no camera).")
                if settings.showOrientationDiagnostics {
                    Button("Cycle preview orientation") {
                        orientationProbeLabel = viewfinder.camera.cyclePreviewOrientationOverride()
                    }
                    .font(.footnote)
                    LabeledContent("Preview pinned to") {
                        Text(orientationProbeLabel).foregroundStyle(.secondary)
                    }
                    devCaption("Pins the LIVE preview to one of the four candidate orientations and cycles through them (off -> right -> up -> down -> left -> off). Whichever reads upright in landscape is the correct mapping for orientation(for:position:).")
                }

                FeelToggle(title: "Shutter latency", isOn: $settings.showShutterLatency,
                           defaultValue: AppSettings.showShutterLatencyDefault, identifier: "dev-shutter-latency")
                devCaption("Appends the capture time to the build readout.")

                // FEEL (AF80) — the dials judged by EYE, on real glass, grouped behind one row. Developer is a
                // flat list and "it is getting far too popular" (Carl): the glaze's 2, the scrubber handle's 5
                // and the pinch gain are eight rows and climbing, so they group.
                //
                // The zoom-gain slider USED to sit right here as a flat row. It MOVED into the group rather
                // than being duplicated there — it is a feel value, and collecting them is the point. Its
                // reset button also used to read "Reset to default (2.0)" while the constant said 4.0; the
                // group's `FeelSlider` derives every reset label from the constant it assigns, so that drift
                // is now structurally impossible (AF73).
                NavigationLink("Feel") {
                    FeelTuningView(settings: settings)
                }
                devCaption("The feel values, tuned on real glass and persisted: the Light Table's STREAMS glaze (blur, dim), the Stream scrubber handle (width, fill, rim, gloss, shadow), and the Stream pinch gain. Every slider shows its number and applies live — read the value off the screen and report it back to bake it as the default.")

                // TICKS (AF99b) — the periodic-ticker A/B rig, grouped behind one row for the same reason Feel
                // is: Developer is a flat list and "it is getting far too popular" (Carl). Four switches, each
                // disarming ONE repeating timer, all defaulting ON. Flipped one at a time against a live bean-
                // handle drag, they identify a rhythmic stutter by elimination instead of by a third guess.
                NavigationLink("Ticks") {
                    TicksView(settings: settings)
                }
                devCaption("Also holds the Shell render probe — the instrument that NAMES what redraws the whole screen while you drag, instead of narrowing by elimination. Below it, one switch per repeating timer in the app, all on by default: drag a bean handle until you feel the beat, turn one off, drag again. Off stops the timer itself, not just its readout, and every switch applies immediately without a relaunch.")

                FeelToggle(title: "Stream beans diagnostic HUD", isOn: $settings.showStreamBeansDiagnostic,
                           defaultValue: AppSettings.showStreamBeansDiagnosticDefault,
                           identifier: "dev-stream-beans-diagnostic")
                devCaption("On-screen badge on the Stream tab: streamBeansHidden, peek, Focus, spine state, grid path, ViewModel id. Logs every flip to Console (subsystem camera.myclick, category stream-beans). For E2/E7/E10 third-failure debug — if badge shows hidden=1 but beans still visible, the render path is wrong, not the state machine.")

                // Lens decision overlay (build-1513 verdict-nondeterminism root-cause). Badges every face
                // in an ACTIVE destination lens with its live fail-closed verdict + reason, computed by the
                // SAME pure function the pixels come from. A badge that disagrees with the visible render
                // means the presented pixels were computed from DIFFERENT inputs than the current ones.
                FeelToggle(title: "Lens decision overlay", isOn: $settings.lensDecisionOverlay,
                           defaultValue: AppSettings.lensDecisionOverlayDefault, identifier: "dev-lens-decision-overlay")
                devCaption("While viewing a destination lens on the Light Table, badges each face with its live verdict — e.g. \"L: member -> keep\", \"L: no-mem -> obscure\", \"L: id? -> obscure\" — plus the destination's consent-map status. On-screen only; the on-disk ledger is armed by the separate toggle below.")

                // Lens decision LEDGER (build-1513) — the ON-DISK companion to the overlay. OFF by default:
                // its records carry typed display names, and MYCLICK_DEVELOPER ships in Release (ADR-0047),
                // so the writer must be armed deliberately. The file carries the ADR-0005 scratch posture
                // (complete-protection + backup-excluded) so it never reaches iCloud.
                FeelToggle(title: "Lens decision ledger", isOn: $settings.lensDecisionLedger,
                           defaultValue: AppSettings.lensDecisionLedgerDefault, identifier: "dev-lens-decision-ledger")
                devCaption("When ON, every lens resolve is appended to lens-decisions.jsonl in Application Support (opaque ids, typed names, keep/obscure verdicts) for a devicectl pull. OFF by default — no name ever reaches disk unless you arm it. The file is complete-protection + excluded from iCloud backup.")

                // Pause live detection during a burst (wave-suspend-detect — the rapid-fire MEMORY lever).
                // ON (the default) skips the LIVE PREVIEW overlay detection while a capture burst is being
                // obscured, freeing its Vision + MobileFaceNet working set for the obscure pass that tips
                // the process over the Jetsam ceiling; the preview image keeps drawing and capture-time
                // obscuring is untouched (every captured photo is still fully obscured). OFF restores the
                // old every-burst-runs-detection behaviour — the A/B baseline. Applies live.
                FeelToggle(title: "Pause detection during burst", isOn: $settings.pauseDetectionDuringBurst,
                           defaultValue: AppSettings.pauseDetectionDuringBurstDefault,
                           identifier: "dev-pause-detection-during-burst")
                devCaption("Skips the live preview face overlay while a capture burst is being obscured, freeing memory for the obscure pass (captured photos are still fully obscured). Turn it off to A/B against the old behaviour.")

                // Match threshold override (dev-only). Live value label + slider over the calibrated
                // working band, plus a one-tap reset to the single canonical operating point
                // (`Matcher.defaultThreshold`, 0.47 as of AF87 — the one number stills AND video both read).
                // Re-sourced by the camera on its next open (see ViewfinderModel.start), so no per-frame
                // live wiring is needed.
                VStack(alignment: .leading, spacing: 6) {
                    Text("Match threshold: \(settings.matchThresholdOverride, format: .number.precision(.fractionLength(2)))")
                    Slider(value: $settings.matchThresholdOverride, in: 0.20...0.70, step: 0.01)
                    resetButton(AppSettings.matchThresholdDevSeed) { settings.matchThresholdOverride = $0 }
                }
                devCaption("The recognition match cutoff. Lower = recognises more (and risks strangers); higher = stricter. Applies on next camera open.")

                // Min face-in-tile floor (dev-only, issue #130 / closing #51). The smallest a detected
                // face may be relative to its tile before the still path's tiled detector rejects it.
                // Lower = recovers smaller frontal faces (and risks edge-crop false positives). Re-sourced
                // by the camera on its next open (see ViewfinderModel.start), like the match threshold.
                VStack(alignment: .leading, spacing: 6) {
                    Text("Min face-in-tile: \(settings.minFaceRatioOverride, format: .number.precision(.fractionLength(2)))")
                    Slider(value: $settings.minFaceRatioOverride, in: 0.0...0.30, step: 0.01)
                    resetButton(TiledFaceDetector.defaultMinFaceRatioInTile) { settings.minFaceRatioOverride = $0 }
                }
                devCaption("The smallest a detected face may be relative to its tile before the still path's tiled detector rejects it. Lower = recovers smaller frontal faces (and risks edge-crop false positives). Applies on next camera open.")

                // Capture threshold (dev-only). The composite quality bar the enrolment harvest loop uses
                // to decide whether a frame fills a slot. Unlike the match threshold, this is read LIVE on
                // the camera queue every frame, so dragging it takes effect immediately without re-arming.
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recognition confidence: \(settings.captureThreshold, format: .number.precision(.fractionLength(2)))")
                    Slider(value: $settings.captureThreshold, in: 0.0...1.0, step: 0.01)
                    resetButton(AppSettings.captureThresholdDefault) { settings.captureThreshold = $0 }
                }
                devCaption("The quality bar a frame must clear to fill an enrolment slot. Lower = fills faster (and accepts softer shots); higher = stricter. Applies live while enrolling.")

                // Export the current decrypted roster as plaintext `[EnrolledPerson]` JSON so it can be
                // dropped into the test bench at `ios/testbench/fixtures/roster.json`. The file is written
                // to the temporary directory ONLY (never the persistent app container) — no plaintext
                // biometric lands in durable storage. Two-step: build the file, then share it.
                Button("Export roster (JSON)") { exportRoster() }
                devCaption("Writes the current decrypted roster as plaintext [EnrolledPerson] JSON to a temporary file you can AirDrop to the Mac and drop into the test bench's fixtures/roster.json.")

                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("Share roster.json", systemImage: "square.and.arrow.up")
                    }
                }

                if let exportStatus {
                    Text(exportStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                // Import the symmetric counterpart: a plaintext [EnrolledPerson] JSON file (the exact shape
                // Export writes) is decoded and each person is added via RosterStore.add, so they are
                // encrypted at rest. Generic importer only — no roster/biometric data is bundled or committed.
                Button("Import roster (JSON)") { showImporter = true }
                devCaption("Decodes a plaintext [EnrolledPerson] JSON file (the exact shape Export writes) and adds each person via the encrypting RosterStore.add, so they land encrypted at rest. Duplicates are merged by id.")

                if let importResult {
                    Text(importResult)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                // On-demand provenance report (Mode B Plan 2). Reads the in-file stamp back from developed
                // photos and folds a batch aggregate. Dev-only; the read path promotes to a parent/school
                // surface later with no change. Click ids resolve to names locally — the file stamp stays
                // name-free.
                NavigationLink("Provenance report (dev)") {
                    ProvenanceReportView(clickName: { id in
                        viewfinder.contributingClicks.first(where: { $0.clickID == id })?.name
                            ?? String(id.uuidString.prefix(8))
                    })
                }
                devCaption("Reads the in-file provenance stamp back from developed photos and folds a batch aggregate. Click ids resolve to names locally — the file stamp stays name-free.")

                #if DEBUG
                // Sweep-cadence replay. Answers "how small a face would a sweep-every-Nth-frame Pass 1 stop
                // finding" using clips that have ALREADY been rendered — no re-render, no camera, no model.
                // It has to run here because the sealed Pass-1 timelines it replays live inside the encrypted
                // pocket and nothing off-device can read them. Read-only: it writes one text file and touches
                // no pocket record. See `VideoSweepCadenceDump` for the retrieval command.
                //
                // THIS ROW IS `#if DEBUG`, unlike the rest of this section, which is MYCLICK_DEVELOPER-only and
                // therefore ships in Release hidden behind the reveal (ADR-0047). This one tool decrypts every
                // clip's metadata sidecar in one action and writes face geometry to a plaintext file — a broader
                // read than any of its neighbours — so it is compiled OUT of Release and out of ReleaseDev (the
                // dev-TestFlight config, which has no DEBUG), not merely hidden. The full argument is in the
                // header of `VideoSweepCadenceDump`. Run it from a local Debug device build.
                Button("Sweep-cadence replay (dev)") { runSweepCadenceReplay() }
                devCaption("Replays every rendered clip's sealed Pass-1 timeline as if the full detector ensemble had run only every Nth frame, and writes which faces would have been missed and how wide they were. Reads only; changes nothing about what gets blurred.")

                if let sweepCadenceStatus {
                    Text(sweepCadenceStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                // Association-metric probe (A83). Re-runs Pass-1 association over the SAME sealed timelines
                // the sweep-cadence replay reads, under a sweep of candidate rules, and reports the track
                // count each would have produced. It answers whether the tracker's fragmentation is caused
                // by the IoU METRIC (which has a hard 1/k^2 ceiling under scale change) or by the region
                // shape — which decides whether a per-frame person-segmentation request is needed for
                // correctness at all. Read-only: it writes one text file and touches no pocket record.
                //
                // Same `#if DEBUG` posture, and for the same reason, as the sweep-cadence row above: it
                // decrypts every clip's metadata sidecar in one action and writes face geometry to a
                // plaintext file, so it is compiled OUT of Release and ReleaseDev rather than merely hidden.
                Button("Association-metric probe (dev)") { runAssociationProbe() }
                devCaption("Re-runs Pass-1 association over every rendered clip's sealed timeline under alternative rules (IoU at several thresholds, and a predict-forward scale-normalised gate) and reports how many tracks each would have produced. The control row is today's rule and must reproduce the sealed timelines exactly. Reads only; changes nothing about what gets blurred.")

                if let associationProbeStatus {
                    Text(associationProbeStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                // Track identity progression. Prints every sealed track's observations in order with the
                // identity decision attached, so the ONE field that separates an association error from a
                // false accept — the first matched observation on the track, the one its identity came
                // from — can be read directly. Built for the live defect where a marker read "Carl (0.16)" on somebody
                // who is not Carl: the name comes from the track, the score from one observation, and both
                // an association error and a false accept produce that identical marker.
                //
                // Same `#if DEBUG` posture, and for the same reason, as the two rows above: it decrypts every
                // clip's metadata sidecar in one action and writes face geometry to a plaintext file, so it is
                // compiled OUT of Release and ReleaseDev rather than merely hidden. This one ALSO writes the
                // roster name on every promoted track — see the dump's header for why that is the point.
                Button("Track identity progression (dev)") { runIdentityProgression() }
                devCaption("Prints every rendered clip's sealed Pass-1 tracks and, inside each, every observation in order: box, match, score. The first matched observation is the one the track's identity came from, which is what separates a tracker association error from a recognition false accept. Reads only; changes nothing about what gets blurred.")

                if let identityProgressionStatus {
                    Text(identityProgressionStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                #endif

                // Encrypted face-crop sidecar readout (ADR-0007). Sidecars are default-on with NO user
                // toggle (Carl's call: the gallery IS the transparency story), so the only surface here
                // is a passive count/size line for the developer. Reads the journal, decrypts nothing.
                Text(sidecarReadout)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                devCaption("A passive count/size line for the encrypted face-crop sidecars (ADR-0007). Reads the journal, decrypts nothing.")

                // Outstanding SERVER purges for deleted people. This is the honest surface for a
                // fail-open that used to be invisible: when `delete_person` failed, the person vanished
                // from My Family while staying fully live on the server — still recognised by the camera —
                // and NOTHING retried, in this launch or any later one. The retry now exists
                // (`RosterAuthority.reconcilePendingPurges`, driven at launch / foreground / reconnect);
                // this line is what makes a retry that keeps failing visible rather than an os_log entry
                // nobody reads. Zero pending is the healthy resting state and says so.
                Text(pendingPurgeReadout)
                    .font(.footnote)
                    .foregroundStyle(roster.unconfirmedPurgeCount == 0 ? .secondary : .primary)
                devCaption("Deleted people whose server purge has not been confirmed. Retried on every launch, foreground and reconnect; the purge RPC is idempotent, so a retry is safe. Anything other than zero means those people may still be live on the server.")

                }   // end if devToolsRevealed
            } header: {
                Text("Developer")
                    .onFrostedBackdrop(.header)
            } footer: {
                // The per-control explanations now live as inline captions under each control
                // (above), so this section has no monolithic footer. "Internal builds only" is the
                // one section-level note worth keeping.
                Text("Internal builds only. Triple-tap the Build row to reveal the tools.")
                    .onFrostedBackdrop(.body)
            }
            // Re-collapse the tools every time Settings is reopened: the section reads as just a
            // build stamp until a deliberate triple-tap reveals the rest again.
            .onAppear { devToolsRevealed = false }
            .cardSurface()
            #endif
        }
        .translucentCardList()
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        #if MYCLICK_DEVELOPER
        // Document picker for "Import roster (JSON)". Reads a plaintext [EnrolledPerson] JSON file and adds
        // each person via the encrypting RosterStore.add. Restricted to JSON; security-scoped access is
        // opened around the read so a file outside the sandbox can be decoded.
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.json],
                      allowsMultipleSelection: false) { result in
            importRoster(result)
        }
        #endif
    }

    #if MYCLICK_DEVELOPER
    /// A small, secondary inline caption rendered directly under a developer control — the
    /// per-control replacement for the old monolithic section footer. One sentence each, so the
    /// explanation sits beside the thing it explains rather than in a wall of text at the bottom.
    @ViewBuilder private func devCaption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    /// A reset button whose LABEL IS DERIVED from the very value it assigns (AF73).
    ///
    /// The constant is named ONCE, at the call site, and feeds both the title and the action — so they cannot
    /// disagree. The typed-literal version of this is what had the zoom gain's button announcing "Reset to
    /// default (2.0)" while `defaultStreamZoomGain` had moved to 4.0: the label was typed, the constant moved,
    /// and nothing connected them. On dev screens whose whole purpose is judging a value, a dial that misreports
    /// itself is the worst possible failure. The three thresholds below were TRUTHFUL when this was written —
    /// this is about making them unable to stop being truthful.
    ///
    /// (The `Feel` group's sliders get the same guarantee from `FeelSlider`, which additionally derives its
    /// readout precision from the slider's own step.)
    @ViewBuilder private func resetButton(_ value: Double, _ apply: @escaping (Double) -> Void) -> some View {
        Button("Reset to default (\(value.formatted(.number.precision(.fractionLength(2)))))") { apply(value) }
            .font(.footnote)
    }

    /// The face-crop sidecar count/size line, e.g. "Face-crop sidecars: 20 crops, 96 KB on disk
    /// (encrypted)". Counts journal records and ciphertext bytes only — nothing is decrypted to render
    /// this. "none wired" appears only if a store was constructed without the sidecar integration.
    /// The outstanding-server-purge line. States the healthy case explicitly ("none outstanding") rather
    /// than rendering nothing, so an empty readout can never be confused with a missing one — the same
    /// reason the export path refuses to report an export of nothing as success. Names the last failure
    /// when there is one, because "3 pending" without a reason sends the reader back to the log.
    private var pendingPurgeReadout: String {
        let count = roster.unconfirmedPurgeCount
        guard count > 0 else { return "Server purges: none outstanding" }
        let line = "Server purges: \(count) deleted \(count == 1 ? "person" : "people") NOT yet confirmed purged"
        guard let failure = roster.lastPurgeFailure else { return line }
        let when = failure.at.formatted(date: .omitted, time: .shortened)
        return "\(line) — last attempt \(when) failed: \(failure.reason)"
    }

    private var sidecarReadout: String {
        guard let sidecars = rosterStore.sidecars else { return "Face-crop sidecars: none wired" }
        let (count, bytes) = sidecars.stats()
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return "Face-crop sidecars: \(count) crop\(count == 1 ? "" : "s"), \(size) on disk (encrypted)"
    }

    /// Encode the live roster as pretty-printed `[EnrolledPerson]` JSON — the EXACT shape the test bench
    /// decodes from `fixtures/roster.json` — and write it to a temp file for sharing. Writes nowhere
    /// durable; fails loud into `exportStatus` rather than silently.
    ///
    /// REFUSES rather than exporting an empty or unreadable roster. This used to encode `rosterStore.all()`
    /// unconditionally, so a store that was empty — or that had FAILED to decrypt and returned `[]` for
    /// exactly that reason — produced a valid-looking `[]` file and a Share button: an export
    /// indistinguishable from a successful one. Dropped into `fixtures/roster.json`, that empty file
    /// silently zeroes every recognition measurement the bench makes, which is how a roster problem stays
    /// invisible while corrupting the numbers downstream. An export of nothing is never reported as success.
    private func exportRoster() {
        exportStatus = nil
        // 1. A roster that EXISTS but could not be decrypted also reports `all() == []`. Never let that
        //    masquerade as "nobody is enrolled" — the original bytes are preserved aside by the store.
        if let failure = rosterStore.loadFailure {
            exportURL = nil
            exportStatus = "Export refused: this device HAS a roster but it could not be decrypted, so there is nothing truthful to export. Nothing was written. (\(failure.localizedDescription))"
            return
        }
        let people = rosterStore.all()
        // 2. A genuinely empty roster is not an error, but exporting it IS a trap: a 0-person
        //    fixtures/roster.json recognises nobody, so every bench verdict silently reads as a miss.
        //    Refuse, and name which of the two empties this is.
        guard !people.isEmpty else {
            exportURL = nil
            exportStatus = "Export refused: no one is enrolled on this device, so this would write an EMPTY roster (0 people). In the bench that silently zeroes every recognition result. Nothing was written."
            return
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(people)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("roster.json")
            try data.write(to: url, options: .atomic)
            exportURL = url
            // Report who actually went in: the cheapest possible check that this is the roster you meant
            // to export, BEFORE it becomes the bench's ground truth.
            let names = people.map(\.name).joined(separator: ", ")
            exportStatus = "Exported \(people.count) \(people.count == 1 ? "person" : "people"): \(names)."
        } catch {
            exportURL = nil
            exportStatus = "Export failed: \(error.localizedDescription)"
        }
    }

    #if DEBUG
    /// Run the sweep-cadence replay over every sealed Pass-1 timeline in the pocket and write the report.
    ///
    /// `#if DEBUG` on top of the enclosing `#if MYCLICK_DEVELOPER` — this is the only tool in the Developer
    /// section compiled out of Release rather than hidden at runtime. See `VideoSweepCadenceDump`'s header.
    ///
    /// OFF THE MAIN THREAD. It decrypts one small sidecar per pocket item, which on a full table is enough
    /// work to stutter the Settings list if it ran inline. The store is `Sendable` by construction (it holds
    /// only immutable value types) so it crosses the `Task.detached` boundary legitimately.
    ///
    /// REFUSES QUIETLY-EMPTY OUTCOMES. A pocket with no rendered clips produces a report whose every cadence
    /// row reads "0 lost", which is exactly what a report saying "this cadence is safe" looks like. The status
    /// line says which of the two happened, so nobody reads an empty run as a clean one.
    private func runSweepCadenceReplay() {
        guard let store = viewfinder.pocketStore else {
            sweepCadenceStatus = "Replay unavailable: the encrypted pocket did not open on this launch, so there are no sealed timelines to read."
            return
        }
        sweepCadenceStatus = "Replaying…"
        Task.detached {
            let result: String
            do {
                let outcome = try VideoSweepCadenceDump.write(store: store)
                if outcome.clipCount == 0 {
                    result = "Wrote \(VideoSweepCadenceDump.fileName), but NO clip in the pocket carries a sealed Pass-1 timeline — every cadence in it reads \"0 lost\" because there was nothing to lose. Shoot and let a clip finish rendering, then run it again."
                } else {
                    result = "Wrote \(VideoSweepCadenceDump.fileName): \(outcome.clipCount) clip\(outcome.clipCount == 1 ? "" : "s"), \(outcome.trackCount) track\(outcome.trackCount == 1 ? "" : "s"). Copy it off with devicectl (see VideoSweepCadenceDump)."
                }
            } catch {
                result = "Replay failed: \(error.localizedDescription). Nothing was written."
            }
            await MainActor.run { sweepCadenceStatus = result }
        }
    }

    /// Run the A83 association-metric probe over every sealed Pass-1 timeline and write
    /// `association-probe.txt`. Mirrors `runSweepCadenceReplay` — same store guard, same detached task, same
    /// "state every outcome" discipline — with ONE addition: the control verdict leads the status line.
    ///
    /// A failed control is reported as a FAILURE even though the file was written successfully, because the
    /// file it wrote is a table of numbers measuring something other than what the renderer did. Reporting
    /// "wrote N clips" for that run would be the silent fallback this project does not do.
    private func runAssociationProbe() {
        guard let store = viewfinder.pocketStore else {
            associationProbeStatus = "Probe unavailable: the encrypted pocket did not open on this launch, so there are no sealed timelines to replay."
            return
        }
        associationProbeStatus = "Replaying association…"
        Task.detached {
            let result: String
            do {
                let outcome = try VideoAssociationProbeDump.write(store: store)
                if outcome.clipCount == 0 {
                    result = "Wrote \(VideoAssociationProbeDump.fileName), but NO clip in the pocket carries a sealed Pass-1 timeline — there was nothing to replay, so every rule in it reads zero tracks. Shoot and let a clip finish rendering, then run it again."
                } else if !outcome.controlPassed {
                    // TWO DISTINCT FAILURES, NAMED APART. A partition mismatch says the replay associated
                    // differently from Pass 1; a fail-closed conflict says the replay is known to have run
                    // some frames a way Pass 1 never could, whether or not the partitions happened to agree.
                    // Both invalidate the file, and telling the reader which one fired is the difference
                    // between a lead and a shrug.
                    let reason = outcome.failClosedFrameConflicts > 0
                        ? "the fail-closed heuristic misfired on \(outcome.failClosedFrameConflicts) frame(s) that also carried real detections, so those frames were replayed differently from the way Pass 1 ran them"
                        : "the control rule did not reproduce the sealed timelines"
                    result = "CONTROL FAILED. \(VideoAssociationProbeDump.fileName) was written, but \(reason), so every number in it is worthless. Read the CONTROL CHECK block at the top of the file, not the sweep."
                } else {
                    result = "Wrote \(VideoAssociationProbeDump.fileName): \(outcome.clipCount) clip\(outcome.clipCount == 1 ? "" : "s"), \(outcome.sealedTrackCount) sealed track\(outcome.sealedTrackCount == 1 ? "" : "s"), control PASSED (reproduced \(outcome.controlTrackCount)). Copy it off with devicectl (see VideoAssociationProbeDump)."
                }
            } catch {
                result = "Probe failed: \(error.localizedDescription). Nothing was written."
            }
            await MainActor.run { associationProbeStatus = result }
        }
    }

    /// Write `identity-progression.txt` — every sealed track's observations in order, with the identity
    /// decision attached. Mirrors the two runners above: same store guard, same detached task, same "state
    /// every outcome" discipline.
    ///
    /// A RUN WITH NO PROMOTED TRACK IS REPORTED AS SUCH, not as a clean run. The whole file exists to explain
    /// how a track came by an identity; if no track in the pocket has one, there is nothing in it to read and
    /// a status line saying "wrote N clips" would send the reader looking for an answer that is not there.
    private func runIdentityProgression() {
        guard let store = viewfinder.pocketStore else {
            identityProgressionStatus = "Readout unavailable: the encrypted pocket did not open on this launch, so there are no sealed timelines to read."
            return
        }
        identityProgressionStatus = "Reading timelines…"
        Task.detached {
            let result: String
            do {
                let outcome = try VideoIdentityProgressionDump.write(store: store)
                if outcome.clipCount == 0 {
                    result = "Wrote \(VideoIdentityProgressionDump.fileName), but NO clip in the pocket carries a sealed Pass-1 timeline — there was nothing to read. Shoot and let a clip finish rendering, then run it again."
                } else {
                    let head = "Wrote \(VideoIdentityProgressionDump.fileName): \(outcome.clipCount) clip\(outcome.clipCount == 1 ? "" : "s"), \(outcome.trackCount) track\(outcome.trackCount == 1 ? "" : "s"), \(outcome.observationCount) observation\(outcome.observationCount == 1 ? "" : "s")."
                    let identity = outcome.promotedTrackCount == 0
                        ? " NO track in any clip was promoted to an identity, so there is no name in the file to explain — that is a different fact from a clean run."
                        : " \(outcome.promotedTrackCount) track\(outcome.promotedTrackCount == 1 ? "" : "s") promoted to an identity; \(outcome.twoPeopleTrackCount) hold a box jump too large for one person (read those first)."
                    result = head + identity + " Copy it off with devicectl (see VideoIdentityProgressionDump)."
                }
            } catch {
                result = "Readout failed: \(error.localizedDescription). Nothing was written."
            }
            await MainActor.run { identityProgressionStatus = result }
        }
    }
    #endif

    /// Decode a picked plaintext `[EnrolledPerson]` JSON file (the exact shape `exportRoster` writes) and
    /// add each person to the live `RosterStore` (which encrypts at rest). Duplicates are merged by id:
    /// a person whose id already exists is skipped, never duplicated. Fails loud into `importResult`; no
    /// silent fallback. Generic importer — it carries no bundled data and writes nothing to git.
    private func importRoster(_ result: Result<[URL], Error>) {
        importResult = nil
        do {
            let urls = try result.get()
            guard let url = urls.first else { return }   // user cancelled

            // The picked file is outside the sandbox; open security-scoped access around the read.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            let data = try Data(contentsOf: url)
            let people = try JSONDecoder().decode([EnrolledPerson].self, from: data)

            let existingIDs = Set(rosterStore.all().map(\.id))
            var added = 0
            var skipped = 0
            for person in people {
                if existingIDs.contains(person.id) {
                    skipped += 1   // merge by id: an already-present person is skipped, not duplicated
                    continue
                }
                try rosterStore.add(person)   // encrypts at rest
                added += 1
            }
            let peopleWord = added == 1 ? "person" : "people"
            importResult = skipped > 0
                ? "Imported \(added) \(peopleWord), skipped \(skipped) already present."
                : "Imported \(added) \(peopleWord)."
        } catch {
            importResult = "Import failed: \(error.localizedDescription)"
        }
    }

    #if DEBUG
    /// Load the AT-PEAK breakdown (from the persisted peak file) into the readout — the breakdown that
    /// explains the "Peak memory" number above it and is identical to what's pulled off-device. Default view.
    private func showPeakBreakdown() {
        breakdownIsLive = false
        breakdownLines = MemoryWatchdog.shared.peakBreakdown().map { (name: $0.name, mb: $0.mb) }
    }

    /// Walk the VM regions LIVE and show the present moment's breakdown — useful only to inspect a pile that
    /// is still stuck while the app stays foregrounded (after a crash + relaunch this is just the idle app).
    private func showLiveBreakdown() {
        breakdownIsLive = true
        breakdownLines = MemoryWatchdog.shared.currentBreakdown.categories.map { (name: $0.name, mb: $0.mb) }
    }
    #endif
    #endif
}

/// The "Your name" inline-editable row in Settings' Account section (server-blind account display
/// name, migration 0027). Matches the house inline-rename pattern (Click / person rename): a
/// `TextField` over a `DashedUnderline`, auto-committing on focus-out — no Save button, no blank form
/// (it seeds a sensible default, "You"). On commit the model seals the name under the vault key (self)
/// and each Click group key (co-members) and persists locally; a plaintext name never leaves the device.
private struct YourNameRow: View {
    @StateObject private var model: ProfileNameModel
    @FocusState private var focused: Bool

    /// The rendered width of the name text, so the dash HUGS the name instead of spanning the whole
    /// value column and overshooting far to the LEFT of a short, trailing-aligned name. Seeded ~80 so
    /// the dash shows from first paint; floored at 24 below so it never vanishes for a tiny name. Same
    /// measure-and-hug the Click / Roster / Premises inline-rename fields use.
    @State private var underlineWidth: CGFloat = 80

    init(accountID: UUID) {
        _model = StateObject(wrappedValue: ProfileNameModel(accountID: accountID))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Your name") {
                // The dashed-underline affordance is scoped to the VALUE column only (not the whole
                // row under the "Your name" label) — it signals "tap to edit" on the editable value,
                // which is the field, nowhere else. Field + underline stacked, trailing-aligned.
                VStack(alignment: .trailing, spacing: 2) {
                    // `.fixedSize()` renders the field at its intrinsic text width (staying trailing-
                    // aligned in the trailing VStack), and `.measuresInlineNameWidth()` publishes that
                    // width so the dash below hugs the name rather than overshooting to its left.
                    TextField("Your name", text: $model.name)
                        .multilineTextAlignment(.trailing)
                        .fixedSize()
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit { Task { await model.commit() } }
                        .foregroundStyle(.secondary)
                        .measuresInlineNameWidth()
                    // Dashed-underline affordance (the house inline-editable signal), sized to hug the
                    // name text. Subtle — it signals "tap to edit" without colour.
                    DashedUnderline().frame(width: underlineWidth)
                }
            }
            if let saveFailure = model.saveFailure {
                Text(saveFailure)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        // Track the rendered name width so the dash hugs it; floor it so the dash never vanishes.
        .onPreferenceChange(InlineNameWidthKey.self) { underlineWidth = max($0, 24) }
        // Auto-persist on focus-out (no Save button — the house rule).
        .onChange(of: focused) { _, isFocused in
            if !isFocused { Task { await model.commit() } }
        }
    }
}
