// MyClick/Settings/FeelTuningView.swift
import SwiftUI

#if MYCLICK_DEVELOPER

// MARK: - FeelTuningView — every feel value on one reachable screen (AF80)

/// The dev "Feel" screen: the dials that can only be judged by EYE, on real glass, grouped behind one
/// Settings > Developer row.
///
/// WHY THIS EXISTS AND THE SIM RIGS DID NOT WORK. The house rule is that feel values never get the
/// build → iPhone → guess loop; they get an on-screen variant flipper. AF69 and AF71 both built one — as SIM
/// rigs (`-LightTableGlazeRepro`, `-StreamSpineHandleRepro`). The simulator cannot sign in (AF75), so Carl
/// could not reach either: the glaze still cost two build-and-guess cycles, and the handle's five sliders have
/// never been touched. A flipper you cannot reach is the same as no flipper.
///
/// The precedent that DID work is Carl's own: the zoom-gain slider, in Settings > Developer, on the real signed-in
/// app — which is how gain 4.0 got picked ("Carl tuned the Stream zoom gain live and picked 4", 9a99de65). This
/// screen is that pattern, for every feel value, on one screen. Not a rig, not a launch argument: the real app,
/// the real surfaces, tuned in place, persisted across a force-quit so a value can be LIVED with rather than
/// stopwatched.
///
/// GROUPED because Developer is a flat list and, in Carl's words, "it is getting far too popular" — glaze (2) +
/// handle (5) + gain (1) is eight rows and climbing.
///
/// PERSISTENCE lives in `AppSettings` (`feel.*` keys), which seeds the shared tuning observables at launch and
/// writes through on every slider move. This screen holds no state of its own; it is a set of bindings.
struct FeelTuningView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        List {
            glazeSection
            markerSection
            streamsPanelSection
            handleSection
            zoomSection
        }
        .translucentCardList()
        .navigationTitle("Feel")
    }

    /// A92 — the Light Table face markers' at-rest smoothing floor. Born of a device Fail (A-T95/96, build
    /// 2584): the viewfinder's floor, measured best on the dump, still left a basically-still face jittering
    /// distractingly in replay. The right value is a feel call, so it is a dial: judge it mid-playback.
    private var markerSection: some View {
        Section {
            FeelSlider(title: "Floor", value: $settings.ltMarkerFloor,
                       range: 0.05...2.5, step: 0.05, defaultValue: MarkerSmoothingTuning.defaultFloor,
                       identifier: "feel-lt-marker-floor",
                       caption: "The marker's smoothing cutoff, and since the speed channel is OFF for replay (device-measured: the sealed boxes shimmer at motion speed, so a speed channel reads noise as motion and this dial goes dead) it governs EVERYTHING. LOWER IS CALMER at rest but trails genuine motion further; the top of the range is the tightest tracking and the most tremble. The crossover is the thing to find. Applies live, mid-playback, to the strip and the loupe alike.")
        } header: {
            Text("Light Table — face markers")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("Play a clip with a person holding fairly still and watch the marker while you slide. The jitter should die as you go down; stop before a slow head-turn starts trailing. Same value drives both marker surfaces.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
    }

    /// The Light Table's STREAMS band glaze (AF69/AF51/AF47). Judge it on the Light Table with the toolbar's
    /// publish branch open — the band is what recedes.
    private var glazeSection: some View {
        Section {
            FeelSlider(title: "Blur", value: $settings.glazeBlur,
                       range: 0...20, step: 0.5, defaultValue: Double(GlazeTuning.defaultBlur),
                       identifier: "feel-glaze-blur",
                       caption: "How FUZZY the band goes when it recedes — the Gaussian radius. Blur is what destroys the 10-12pt pill text while the panel stays recognisable as a panel; it is also the first thing to kill the matrix rain's motion, which is the cue that the panel is alive. Carl's boundary is between those two: \u{201C}recognise the panel but not read the content\u{201D}.")
            FeelSlider(title: "Dim", value: $settings.glazeDim,
                       range: 0...1, step: 0.01, defaultValue: GlazeTuning.defaultDim,
                       identifier: "feel-glaze-dim",
                       caption: "How DARK the band's black wash goes. It cannot darken the band's ground (already near-black), so it spends its whole effect on the pills and the top hairline — the panel's silhouette. That was mostly downside, and it now defaults to 0: the dim is OFF and blur carries the glaze alone. The dial stays so the question can be re-asked on glass.")
        } header: {
            Text("Light Table — STREAMS glaze")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("Open the Light Table and expand the toolbar's publish branch: the STREAMS band is what these two blur and dim. Applies live — no rebuild, no re-open.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
    }

    /// The fit-to-content STREAMS panel's motion. The panel resizes as you page between photos — that is the
    /// surface saying the options changed for THIS picture, and the whole question these three answer is whether
    /// the motion reads as deliberate or as instability. Judge it by paging the filmstrip with a mix of photos
    /// that have and have not got faces for an un-armed Click.
    private var streamsPanelSection: some View {
        Section {
            FeelSlider(title: "Edge ease", value: $settings.streamsEdgeDuration,
                       range: 0.05...0.80, step: 0.01,
                       defaultValue: StreamsPanelTuning.defaultEdgeDuration,
                       identifier: "feel-streams-edge",
                       caption: "How long the panel's TOP edge takes to settle at its new size. Slow and confident reads as deliberate; a fast snap reads as a glitch. The edge is the thing carrying the message that this photo's options are different, so it gets the time. Starts deliberately slower than the publish lanes' 0.22s.")
            FeelSlider(title: "Chip fade", value: $settings.streamsChipFade,
                       range: 0.05...0.60, step: 0.01,
                       defaultValue: StreamsPanelTuning.defaultChipFade,
                       identifier: "feel-streams-chip-fade",
                       caption: "How long an arriving Click chip takes to fade in once the edge has opened room for it. It fades and settles — it never slides.")
            FeelSlider(title: "Chip delay", value: $settings.streamsChipDelay,
                       range: 0...0.40, step: 0.01,
                       defaultValue: StreamsPanelTuning.defaultChipDelay,
                       identifier: "feel-streams-chip-delay",
                       caption: "How long the chip WAITS after the edge starts opening. At 0 the two move together and the read is \u{201C}the layout moved\u{201D}; with a lead the space exists before the chip lands in it and the read is \u{201C}a new option arrived\u{201D}. This dial is the difference between those two sentences.")
        } header: {
            Text("Light Table — STREAMS panel")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("Open the Light Table and page between photos. The panel fits its content, so it breathes as the live Clicks and this photo's candidates change. Applies live — no rebuild, no re-open.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
    }

    /// The Stream scrubber's thumb (AF71). Carl settled the DIRECTION of all five ("more handle-like", "not as
    /// transparent", "a bit more glazed") but never the AMOUNT — these are the five sliders he has never reached.
    private var handleSection: some View {
        Section {
            FeelSlider(title: "Width", value: $settings.spineHandleWidth,
                       range: 20...46, step: 1, defaultValue: Double(SpineHandleTuning.defaultWidth),
                       identifier: "feel-handle-width",
                       caption: "How WIDE the thumb is. Stops at 46 — the spine gutter — because past that the spine clips the thumb's edges and the dial would be lying about what it set. Narrower buys room for the shadow to read INSIDE the clip.")
            FeelSlider(title: "Fill", value: $settings.spineHandleFill,
                       range: 0...1, step: 0.01, defaultValue: SpineHandleTuning.defaultFill,
                       identifier: "feel-handle-fill",
                       caption: "How SOLID the interior is — white's opacity at rest. Grabbing the thumb still adds a fixed lift on top of whatever this is set to, so the drag keeps answering.")
            FeelSlider(title: "Rim", value: $settings.spineHandleRim,
                       range: 0...4, step: 0.1, defaultValue: Double(SpineHandleTuning.defaultRim),
                       identifier: "feel-handle-rim",
                       caption: "How heavy the RIM is, in points of stroke. The outline that makes it read as a discrete object rather than a smudge on the strip.")
            FeelSlider(title: "Gloss", value: $settings.spineHandleGloss,
                       range: 0...1, step: 0.01, defaultValue: SpineHandleTuning.defaultGloss,
                       identifier: "feel-handle-gloss",
                       caption: "How strong the GLOSS is — the specular face's white at the top edge. This is the \u{201C}a bit more glazed\u{201D} dial.")
            FeelSlider(title: "Shadow", value: $settings.spineHandleShadow,
                       range: 0...1, step: 0.01, defaultValue: SpineHandleTuning.defaultShadow,
                       identifier: "feel-handle-shadow",
                       caption: "How dark the SHADOW is — black's opacity in the outer shadow. What lifts the thumb off the heatmap strip behind it.")
        } header: {
            Text("Stream — scrubber handle")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("Open the Stream and grab the thumb in the left gutter. Applies live — the next render reads it, no re-open.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
    }

    /// The pinch ramp's one dial (#606) — MOVED here from the flat Developer list (AF80). It is a feel value,
    /// and collecting the feel values on one screen is the entire point of this group.
    private var zoomSection: some View {
        Section {
            FeelSlider(title: "Stream zoom gain", value: $settings.streamZoomGain,
                       range: 1.5...5.0, step: 0.1, defaultValue: AppSettings.defaultStreamZoomGain,
                       identifier: "feel-stream-zoom-gain",
                       caption: "How responsive the Stream grid pinch is: higher = snappier (less finger travel per column change), lower = calmer (wider, easier-to-hold column stops). Tunes the live grid pinch directly — applies to the very next pinch, no rebuild.")
        } header: {
            Text("Stream — pinch")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("Open the Stream and pinch the grid. Rungs advanced per finger-distance doubling.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
    }
}

// MARK: - FeelSlider — a dial whose label cannot drift from its constant (AF73)

/// One feel dial: a NUMERIC readout, a slider, and a reset whose label is DERIVED from the very value it
/// assigns.
///
/// THE BUG THIS SHAPE MAKES IMPOSSIBLE (AF73). The zoom-gain row used to read `Button("Reset to default (2.0)")`
/// while `AppSettings.defaultStreamZoomGain` had moved to 4.0 — so the button reset to 4.0 while telling you it
/// reset to 2.0, on the one screen whose whole job is judging values by eye. The label was TYPED and the
/// constant MOVED, and nothing connected them. Here `defaultValue` is one parameter feeding both the button's
/// title and the button's action: they cannot disagree, because there is only one of them. Every caller passes
/// the observable's own `default*` static, so the whole chain has a single home per number.
///
/// THE READOUT IS THE POINT, not decoration: Carl reads the number off the glass and reports it back, and that
/// number becomes the baked default. A slider with no readout cannot answer the question this screen exists for.
private struct FeelSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    /// The shipped default — ALWAYS the tuning observable's own `default*` constant, never a literal.
    let defaultValue: Double
    let identifier: String
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(title): \(formatted(value))")
                .monospacedDigit()
            Slider(value: $value, in: range, step: step)
                .accessibilityIdentifier(identifier)
            Button("Reset to default (\(formatted(defaultValue)))") { value = defaultValue }
                .font(.footnote)
                .accessibilityIdentifier("\(identifier)-reset")
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Both the readout and the reset label go through here, so the two numbers are always shown at the same
    /// precision — and always at a precision the slider can actually reach. Derived from `step` rather than
    /// passed, because a hand-passed precision is one more thing that can drift from the value it describes:
    /// a 2-decimal dial rendered at 1 decimal would show "0.2" for 0.22 and Carl would report back the wrong
    /// number, which is this screen failing at its only job.
    private var fractionDigits: Int {
        if step >= 1 { return 0 }
        if step >= 0.1 { return 1 }
        return 2
    }

    private func formatted(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(fractionDigits)))
    }
}

#endif
