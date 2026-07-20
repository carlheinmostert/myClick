#if DEBUG
import SwiftUI

/// THE CARD-PLATING PROBE RIG. Mounts several candidate `Section` plating treatments side by side in ONE
/// real `translucentCardList()` on the camera-less Simulator, so the "does a `Section` read as one card or
/// as N cards" question can be settled by looking at it rather than by reasoning about SwiftUI internals.
///
/// It was built to answer the load-bearing question that decided the plating architecture: **does the
/// system's inset-grouped `Section` container corner-CLIP a `.listRowBackground`, and does it draw the
/// hairlines between rows?** The PROBE section answers with a flat red fill, and the answer is YES to both
/// — which is why `CardPlate` is now a plain square-cornered rectangle and neither rounding nor separators
/// are drawn by hand. That result holds for any row count, so the 22 dynamic `ForEach` sections need no row
/// ever to know whether it is first or last.
///
/// The caption variants settled the second question the model raised — how a caption reads as belonging to
/// the control above it once a Section is one card with hairlines between its rows. Measured here:
///
///   * **A — `.listRowSeparator(.hidden, edges: .top)` on the caption: DOES NOTHING.** SwiftUI draws a
///     separator as the BOTTOM edge of the row above, so a row cannot suppress the line over its own head.
///     The obvious reading of the API is a silent no-op; this section is why we know.
///   * **B — `.hidden, edges: .bottom` on the CONTROL: works.** But a conditionally-rendered caption then
///     has to drive that modifier from the same condition, in two places.
///   * **C — both in ONE List row (a `VStack`): works, and is the house pattern** (`FeelSlider`,
///     `GatedOptInCard`). This is what the Streaming card's "Notify me" helper uses.
///
/// It stays in the tree as the regression probe for the whole model: PROBE pins the system behaviour the
/// design depends on, and the remaining sections cover the shapes that would break first — a multi-row
/// card, the three caption treatments, a swipe lane, a single-row section, and a deliberately unplated
/// note. Gated by `-PlatingRig`; DEBUG-only, never in a release build.
struct PlatingRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-PlatingRig")
    }

    @StateObject private var settings = AppSettings()
    @State private var rows = ["Ana", "Ben", "Cleo"]

    var body: some View {
        NavigationStack {
            List {
                // 1 — THE PROBE. A flat, square, edge-to-edge fill. Any rounding visible on this is the
                // system's own section-container clipping, not ours.
                Section {
                    ForEach(["one", "two", "three"], id: \.self) { Text($0) }
                } header: {
                    Text("PROBE — flat red listRowBackground").onFrostedBackdrop(.header)
                }
                .listRowBackground(Color.red)

                // 2 — TODAY. The per-row `CardPlate`: this is the bug — three rows read as three cards.
                Section {
                    Toggle("Stream this Click", isOn: .constant(true))
                    LabeledContent("Retention") { Text("30 days") }
                    LabeledContent("Receive") { Text("My family") }
                } header: {
                    Text("CURRENT — cardSurface(), 3 rows").onFrostedBackdrop(.header)
                }
                .cardSurface()

                // 3 — CAPTION CONTINUATION, four ways. The caption must sit tucked under the control with NO
                // hairline above it. Variant A (`.hidden, edges: .top` on the caption) is the obvious
                // reading of the API; B hides the CONTROL's bottom edge instead; C merges the two into one
                // List row (the `FeelSlider` / `GatedOptInCard` house pattern). Whichever suppresses the
                // line above "Turn Receive on…" without eating the line above "A peer row" is the mechanism.
                Section {
                    Toggle("A — hidden top on caption", isOn: .constant(false))
                    Text("Turn Receive on to be notified.")
                        .font(.caption).foregroundStyle(.secondary)
                        .listRowSeparator(.hidden, edges: .top)
                    LabeledContent("A peer row") { Text("wants a hairline") }
                } header: {
                    Text("VARIANT A — hidden top").onFrostedBackdrop(.header)
                }
                .cardSurface()

                Section {
                    Toggle("B — hidden bottom on control", isOn: .constant(false))
                        .listRowSeparator(.hidden, edges: .bottom)
                    Text("Turn Receive on to be notified.")
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent("A peer row") { Text("wants a hairline") }
                } header: {
                    Text("VARIANT B — hidden bottom on control").onFrostedBackdrop(.header)
                }
                .cardSurface()

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("C — merged into one row", isOn: .constant(false))
                        Text("Turn Receive on to be notified.")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    LabeledContent("A peer row") { Text("wants a hairline") }
                } header: {
                    Text("VARIANT C — merged row").onFrostedBackdrop(.header)
                }
                .cardSurface()

                // 4 — A swipe lane, so the probe also shows whether swipe survives the winning plating.
                Section {
                    ForEach(rows, id: \.self) { name in
                        Text(name)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    rows.removeAll { $0 == name }
                                } label: { Label("Delete", systemImage: "trash") }
                            }
                    }
                } header: {
                    Text("SWIPE LANE — ForEach + swipeActions").onFrostedBackdrop(.header)
                }
                .cardSurface()

                // 5 — A single-row section: the 35 sites that must render identically before and after.
                Section {
                    Text("Only one row here")
                } header: {
                    Text("SINGLE ROW").onFrostedBackdrop(.header)
                }
                .cardSurface()

                // 6 — The roster responsibility-note shape: a Section that calls `cardSurface()` but whose
                // child CANCELS it with `.listRowBackground(Color.clear)`. Must stay unplated.
                Section {
                    Text("This note is deliberately UNPLATED — it floats on the frosted backdrop.")
                        .onFrostedBackdrop(.body)
                        .listRowBackground(Color.clear)
                } header: {
                    Text("UNPLATED (roster note shape)").onFrostedBackdrop(.header)
                }
                .cardSurface()
            }
            .translucentCardList()
            .navigationTitle("Plating probe")
        }
        .cardSurfaceOpacity(settings.cardOpacity)
        .environmentObject(settings)
    }
}

#endif
