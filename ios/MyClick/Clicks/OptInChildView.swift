import SwiftUI
import RecognitionKit

/// THE CROSS-CLICK OPT-IN SHEET — a guardian brings one of their already-enrolled children into a
/// Click they're a member of (PROTOCOL.md §6.3). This is the privacy core of "sharing a child into a
/// Click": after this lands, the child's face becomes recognisable to every member of that Click —
/// IMMEDIATELY (migration 0053 / ADR-0018: the guardian's opt-in is authoritative, no admin pre-
/// approval). The copy is HONEST about exactly that, and about the forward-only limit of opting back out.
///
/// The flow: pick a child (defaults to the first — no blank selection to fill in), read the consent
/// copy while a ~5s read-back gate fills, then Accept (enabled only once the gate completes). Changing
/// the selected child RESETS the gate (you're consenting to a different child now). Accept runs the
/// orchestration in `OptInChildModel`: recover the child's content key, wrap it under the target Click's
/// key, opt them in (which lands APPROVED immediately). An admin curates afterwards by REMOVAL, never by
/// approval.
///
/// Monochrome throughout (state via words/weight, never colour); works in both orientations (a plain
/// scrolling form + a horizontal read-back bar, nothing edge-anchored to re-resolve). Fail-loud — a
/// failed opt-in shows a message and changes nothing.
struct OptInChildView: View {
    @StateObject private var model: OptInChildModel
    @StateObject private var gate: ConsentReadBackGate
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Fired ONCE the moment the opt-in lands (`model.didOptIn` flips true) — NOT on cancel, and NOT for
    /// the co-guardian request (a different queue). The host (the two-toggle Recognised-people screen)
    /// uses it to reload the roster immediately, so the now-recognised child shows with switch 1 ON without
    /// leaving and re-entering the Click detail screen. Defaults to a no-op.
    private let onOptedIn: () -> Void

    init(model: OptInChildModel, onOptedIn: @escaping () -> Void = {}) {
        _model = StateObject(wrappedValue: model)
        self.onOptedIn = onOptedIn
        // The gate reads the live `accessibilityReduceMotion` on each `start(reduceMotion:)` below
        // (the environment isn't available here in `init`), so the initial value is irrelevant.
        _gate = StateObject(wrappedValue: ConsentReadBackGate())
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.didOptIn {
                    confirmation
                } else if model.didRequestCoGuardian {
                    coGuardianRequested
                } else if model.duplicateMatch != nil {
                    duplicateNudge
                } else if model.children.isEmpty {
                    noChildren
                } else {
                    form
                }
            }
            .navigationTitle("Bring someone in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.didOptIn || model.didRequestCoGuardian ? "Done" : "Cancel") { dismiss() }
                }
            }
        }
        // Start the read-back when the sheet appears (for the default selection).
        .task { gate.start(reduceMotion: reduceMotion) }
        // SUCCESS SIGNAL: the moment the opt-in lands (and the child is recognised immediately), tell the
        // host so it can reload its roster right away — the now-recognised child then reads switch-1 ON
        // without leaving and re-entering the Click. Fires on success only — a cancel never sets
        // `didOptIn`, so it never triggers a needless reload. `didOptIn` only ever goes false→true here.
        .onChange(of: model.didOptIn) { _, didOptIn in
            if didOptIn { onOptedIn() }
        }
        // Changing the selected child RESETS the gate — the read-back they were partway through was
        // for the OLD child; they must read THIS one before Accept unlocks again (the house rule).
        // It also clears any duplicate nudge / override: those were for the OLD child (#339).
        .onChange(of: model.selectedChildID) { _, _ in
            gate.start(reduceMotion: reduceMotion)
            model.resetForNewSelection()
        }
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
            // WHO — pick the person. Defaults to the first, so there's never a blank selection.
            //
            // NOTE for anything that reasons about plating by counting rows: `.pickerStyle(.inline)` expands
            // each option into its OWN List row, so this section is a DYNAMIC N-row list (one row per
            // enrolled child) even though it greps as a single `Picker`. It is one card with a row per
            // child, not one card per child.
            Section {
                Picker("Who", selection: Binding(
                    get: { model.selectedChildID ?? model.children.first?.id },
                    set: { model.selectedChildID = $0 })) {
                    ForEach(model.children) { person in
                        Text(person.name).tag(Optional(person.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Who")
                    .onFrostedBackdrop(.header)
            } footer: {
                Text("One of your people you've enrolled. You stay their steward — this doesn't hand them over.")
                    .onFrostedBackdrop()
            }
            .cardSurface()

            // WHAT THIS MEANS — the honest consent copy. This is the load-bearing truth-telling.
            Section {
                consentLine("Their face becomes recognisable to everyone in \(model.targetClickName).",
                            "Members' cameras will keep \(selectedName) visible instead of blurring them — that's the whole point of bringing them in.")
                consentLine("Only this Click's members can recognise them.",
                            "No one outside \(model.targetClickName) can recognise them through this, and the server never sees their face.")
                consentLine("You can opt them back out later, but it's forward-only.",
                            "New photos will blur them again within seconds. Photos already taken stay where they are — we can't reach into anyone's library.")
            } header: {
                Text("What this means")
                    .onFrostedBackdrop(.header)
            }
            .cardSurface()

            // THE READ-BACK GATE — Accept unlocks only once this fills.
            Section {
                ConsentReadBackBar(gate: gate)
                acceptButton
            } footer: {
                Text("\(selectedName) is recognised in \(model.targetClickName) straight away — there's no waiting on anyone. If you change your mind, you can switch it back off.")
                    .onFrostedBackdrop()
            }
            .cardSurface()
        }
        .translucentCardList()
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
    /// prominent action; the app's BLUE action accent (house rule: blue = actions) so it reads as a solid
    /// blue fill with a white label in both schemes — `.primary` would be a white-on-white invisible button
    /// in dark mode.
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
        // Static accent fill (NOT `.borderedProminent`): the card screens repaint the live camera frame as
        // their backdrop every frame, and the system prominent material re-animates its fill on each repaint
        // = a blue FLICKER. A plain fill stays steady. See `StableProminentButtonStyle`.
        .buttonStyle(StableProminentButtonStyle())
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
            Text("\(selectedName) is recognised in \(model.targetClickName).")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Members' cameras will keep \(selectedName) clear from now on instead of blurring them. You can switch this back off any time — it's forward-only, so it won't reach photos already taken.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Co-guardian nudge (#339 — the same face is already in this Click)

    /// The CO-GUARDIAN NUDGE: the Click-scoped duplicate check found the same face already enrolled in
    /// this Click by ANOTHER guardian. Rather than silently mint a duplicate (which would quietly break
    /// revocation and inflate consent counts), offer the right move — join the existing record as a
    /// co-guardian — while still honestly letting the guardian say "this is a different child" and
    /// proceed. Monochrome throughout; no colour, state via words + weight.
    @ViewBuilder private var duplicateNudge: some View {
        VStack(spacing: 18) {
            Image(systemName: "person.2")
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(.primary)
            VStack(spacing: 10) {
                Text("\(selectedName) looks already enrolled in \(model.targetClickName).")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text("Someone else in \(model.targetClickName) seems to have already brought this child in. You can join their record as a co-guardian instead of adding a second one — that keeps a single record, so opting out later works as expected.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 12) {
                Button {
                    Task { await model.requestCoGuardian() }
                } label: {
                    HStack {
                        if model.isWorking { ProgressView().padding(.trailing, 4) }
                        Text("Join as co-guardian")
                            .font(.body.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                }
                // Static accent fill — see `StableProminentButtonStyle` (no live-backdrop flicker).
                .buttonStyle(StableProminentButtonStyle())
                .disabled(model.isWorking)
                .accessibilityIdentifier("optin.coguardian.join")

                Button {
                    Task { await model.proceedAsDifferentChild() }
                } label: {
                    Text("This is a different child")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(model.isWorking)
                .accessibilityIdentifier("optin.coguardian.different")
            }
            Text("Only members of \(model.targetClickName) can see this — the check never leaves this Click, and the server can't read any of it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The co-guardian request landed: the honest "waiting for the other guardian" state. Nothing is
    /// recognised differently yet — the canonical guardian must accept before co-guardianship exists.
    @ViewBuilder private var coGuardianRequested: some View {
        VStack(spacing: 16) {
            Image(systemName: "paperplane")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(.primary)
            Text("Request sent.")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("The other guardian of this child needs to accept before you're a co-guardian. Until then nothing's changed — no second record was added.")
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
            Text("You haven't enrolled anyone yet.")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Enrol someone first — then you can bring them into a Click.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The selected person's name (or a calm fallback), for the copy.
    private var selectedName: String { model.selectedChild?.name ?? "your person" }
}
