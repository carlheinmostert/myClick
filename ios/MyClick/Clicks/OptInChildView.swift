import SwiftUI
import RecognitionKit

/// THE CROSS-CLICK OPT-IN SHEET — a guardian brings one of their already-enrolled children into a
/// Click they're a member of (PROTOCOL.md §6.3). This is the privacy core of "sharing a child into a
/// Click": after this lands AND a Click admin approves, the child's face becomes recognisable to every
/// member of that Click. The copy is HONEST about exactly that, and about the forward-only limit of
/// opting back out.
///
/// The flow: pick a child (defaults to the first — no blank selection to fill in), read the consent
/// copy while a ~5s read-back gate fills, then Accept (enabled only once the gate completes). Changing
/// the selected child RESETS the gate (you're consenting to a different child now). Accept runs the
/// orchestration in `OptInChildModel`: recover the child's content key, opt them in (PENDING), wrap it
/// under the target Click's key — and DELIBERATELY does NOT approve (a different admin approves later).
///
/// Monochrome throughout (state via words/weight, never colour); works in both orientations (a plain
/// scrolling form + a horizontal read-back bar, nothing edge-anchored to re-resolve). Fail-loud — a
/// failed opt-in shows a message and changes nothing.
struct OptInChildView: View {
    @StateObject private var model: OptInChildModel
    @StateObject private var gate: ConsentReadBackGate
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: OptInChildModel) {
        _model = StateObject(wrappedValue: model)
        // The gate reads the live `accessibilityReduceMotion` on each `start(reduceMotion:)` below
        // (the environment isn't available here in `init`), so the initial value is irrelevant.
        _gate = StateObject(wrappedValue: ConsentReadBackGate())
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.didOptIn {
                    confirmation
                } else if model.children.isEmpty {
                    noChildren
                } else {
                    form
                }
            }
            .navigationTitle("Bring a child in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.didOptIn ? "Done" : "Cancel") { dismiss() }
                }
            }
        }
        // Start the read-back when the sheet appears (for the default selection).
        .task { gate.start(reduceMotion: reduceMotion) }
        // Changing the selected child RESETS the gate — the read-back they were partway through was
        // for the OLD child; they must read THIS one before Accept unlocks again (the house rule).
        .onChange(of: model.selectedChildID) { _, _ in gate.start(reduceMotion: reduceMotion) }
        // A failed opt-in fails loud; nothing changed, so the form stays as it was.
        .alert("Couldn't bring them in",
               isPresented: Binding(get: { model.failure != nil },
                                    set: { if !$0 { model.failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.failure ?? "")
        }
    }

    // MARK: - The pick + consent form

    @ViewBuilder private var form: some View {
        List {
            // WHO — pick the child. Defaults to the first, so there's never a blank selection.
            Section {
                Picker("Child", selection: Binding(
                    get: { model.selectedChildID ?? model.children.first?.id },
                    set: { model.selectedChildID = $0 })) {
                    ForEach(model.children) { child in
                        Text(child.name).tag(Optional(child.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Who")
            } footer: {
                Text("One of the children you've enrolled. You stay their steward — this doesn't hand them over.")
                    .font(.caption)
            }

            // WHAT THIS MEANS — the honest consent copy. This is the load-bearing truth-telling.
            Section {
                consentLine("Their face becomes recognisable to everyone in \(model.targetClickName).",
                            "Members' cameras will keep \(selectedName) visible instead of blurring them — that's the whole point of bringing them in.")
                consentLine("Only this Click's members — and only on its premises.",
                            "No one outside \(model.targetClickName) can recognise them through this, and the server never sees their face.")
                consentLine("You can opt them back out later, but it's forward-only.",
                            "New photos will blur them again within seconds. Photos already taken stay where they are — we can't reach into anyone's library.")
            } header: {
                Text("What this means")
            }

            // THE READ-BACK GATE — Accept unlocks only once this fills.
            Section {
                ConsentReadBackBar(gate: gate)
                acceptButton
            } footer: {
                Text("An admin of \(model.targetClickName) approves before \(selectedName) is recognised — bringing them in asks; it doesn't switch recognition on by itself.")
                    .font(.caption)
            }
        }
    }

    /// One honest consent line: a headline truth + a plain-English expansion. Monochrome — a small
    /// dot bullet, weight for the headline, secondary for the detail.
    @ViewBuilder private func consentLine(_ headline: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(headline).font(.callout.weight(.medium))
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    /// Accept — DISABLED until the read-back gate completes, and while the opt-in is in flight. The one
    /// prominent action; accent-independent (primary fill) so it reads in both schemes and under a rig.
    @ViewBuilder private var acceptButton: some View {
        Button {
            Task { await model.optInSelectedChild() }
        } label: {
            HStack {
                if model.isWorking { ProgressView().padding(.trailing, 4) }
                Text("Bring \(selectedName) into \(model.targetClickName)")
                    .font(.body.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.primary)
        .controlSize(.large)
        .disabled(!gate.isAccepted || model.isWorking)
        .accessibilityIdentifier("optin.accept")
        .accessibilityHint(gate.isAccepted ? "" : "Available once the reading time finishes")
    }

    // MARK: - Confirmation (opted in, waiting on approval)

    @ViewBuilder private var confirmation: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(.primary)
            Text("\(selectedName) is on their way into \(model.targetClickName).")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("An admin of \(model.targetClickName) needs to approve before \(selectedName) is recognised. Until then nothing's changed — they're not yet visible to anyone's camera.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - No children to bring in

    @ViewBuilder private var noChildren: some View {
        VStack(spacing: 14) {
            Text("You haven't enrolled any children yet.")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Enrol a child first — then you can bring them into a Click.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The selected child's name (or a calm fallback), for the copy.
    private var selectedName: String { model.selectedChild?.name ?? "your child" }
}
