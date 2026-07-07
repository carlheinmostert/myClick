import SwiftUI
import RecognitionKit

/// The review-screen affordance to add named eyewear variants (Refs #92), lifted out of `EnrolmentView`
/// as a self-contained subview (issue #344, phase 2). Collapsed it's a single "Add glasses or sunglasses"
/// button; expanded it shows quick-pick chips for the common cases plus a free-text field so any eyewear can
/// be named (Carl's ask: reading glasses AND "NASA sunglasses" are separate variants). Choosing one starts an
/// additive six-look pass wearing that eyewear — the base set stays untouched.
///
/// This is a PURE structural extraction: the whole picker owns four pieces of `@State` (`addingVariant`,
/// `customVariantName`, `variantOccludesEyes`, `selectedQuickPick`) that nothing else in `EnrolmentView` read,
/// so they moved here wholesale. It reads the `EnrolmentModel` as an `@ObservedObject` (the parent keeps
/// ownership) and receives the parent's single `commit()` chokepoint as a closure — `startVariant` fires it to
/// bank the just-finished pass before the slots clear, exactly as the inline version did. Behaviour and layout
/// are byte-identical to the methods it replaces.
struct EyewearVariantPicker: View {
    @ObservedObject var model: EnrolmentModel
    /// The parent's single commit chokepoint. `startVariant` calls this to persist the base/previous pass's
    /// templates to disk before the slots are cleared for the new variant — the exact behaviour the inline
    /// `startVariant` had (the chokepoint stays owned by `EnrolmentView`; this view only invokes it).
    let commit: () -> Void

    /// Whether the "add an eyewear variant" picker is expanded on the review screen (Refs #92). Collapsed by
    /// default so the review screen stays quiet; expands to the quick-picks + custom-name field on tap.
    @State private var addingVariant = false
    /// The custom eyewear-variant name being typed in the review picker's free-text field (Refs #92). Lets
    /// the user name any eyewear ("NASA sunglasses", "reading glasses") beyond the quick-picks. Cleared once
    /// a variant pass starts.
    @State private var customVariantName = ""
    /// Whether the eyewear being added COVERS THE EYES (sunglasses, ski goggles; spec §13, the sunglasses
    /// trust tier). The user's explicit one-bit declaration — there is no glasses detector and the name is
    /// open-ended, so the operator tells us. A `true` here holds every capture in that pass to the matcher's
    /// stricter bar so it can never wave a stranger through. This single toggle governs EVERY pass — both
    /// quick-picks and the custom free-text name. A quick-pick pre-sets it to a sensible default (Sunglasses
    /// -> on, Reading glasses -> off) but the operator can still flip it before the pass starts (tinted
    /// reading glasses, clear "sunglasses" frames). Whatever it reads the instant the pass starts is what we
    /// pass to `beginVariant`. Reset to `false` whenever the picker is dismissed or a pass starts.
    @State private var variantOccludesEyes = false
    /// The quick-pick name the operator has tapped but not yet started (Refs #92). Holds the selection so the
    /// shared eyes-occluded toggle is visible and overridable before the pass begins, instead of a quick-pick
    /// firing on the first tap with a hard-coded answer. `nil` when no quick-pick is selected (the custom
    /// free-text field is the active intent). Cleared once a pass starts or the picker is dismissed.
    @State private var selectedQuickPick: String?

    var body: some View {
        eyewearVariantSection
    }

    // MARK: - Eyewear variants (review screen, Refs #92)

    /// The review-screen affordance to add named eyewear variants. Collapsed it's a single "Add glasses or
    /// sunglasses" button; expanded it shows quick-pick chips for the common cases plus a free-text field so
    /// any eyewear can be named (Carl's ask: reading glasses AND "NASA sunglasses" are separate variants).
    /// Choosing one starts an additive six-look pass wearing that eyewear — the base set stays untouched.
    @ViewBuilder
    private var eyewearVariantSection: some View {
        VStack(spacing: 10) {
            // Variants already recorded this session, so the operator sees what's banked (base is implicit).
            if !model.completedVariants.isEmpty {
                Text("Added: " + model.completedVariants.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if addingVariant {
                eyewearVariantPicker
            } else {
                Button {
                    Haptics.tap()
                    variantOccludesEyes = false   // start each entry from the safe default (eyes visible)
                    selectedQuickPick = nil       // nothing pre-selected; the operator picks or types next
                    addingVariant = true
                } label: {
                    Label(model.completedVariants.isEmpty ? "Add glasses or sunglasses"
                                                           : "Add another eyewear look",
                          systemImage: "eyeglasses")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
            }

            Text("Wears glasses sometimes? Add each pair as an extra set of looks — recognition then works whether they have them on or not.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .padding(.top, 4)
    }

    /// The expanded picker: quick-pick chips for the two common variants plus a free-text field for any custom
    /// eyewear name. A quick-pick is hidden once that name is already recorded. Tapping a quick-pick SELECTS it
    /// (pre-setting the shared eyes-occluded toggle to that pick's sensible default) rather than firing the
    /// pass outright, so the operator can see and override the toggle first; "Start" then begins the pass with
    /// whatever the toggle currently reads. Starting a variant collapses the picker and clears the field.
    private var eyewearVariantPicker: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(Self.quickVariantNames, id: \.self) { suggestion in
                    if !model.isVariantNameTaken(suggestion) {
                        let isSelected = selectedQuickPick == suggestion
                        Button {
                            selectQuickPick(suggestion)
                        } label: {
                            Text(suggestion)
                                .font(.subheadline)
                                .fontWeight(isSelected ? .semibold : .regular)
                                .padding(.vertical, 8).padding(.horizontal, 12)
                                .frame(maxWidth: .infinity)
                                .background(Color(.secondarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(isSelected ? Color.accentColor : .clear,
                                                      lineWidth: isSelected ? 2 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("Name another (e.g. ski goggles)", text: $customVariantName)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.done)
                    // Typing a custom name is its own intent — drop any quick-pick selection so the toggle
                    // and "Add" govern the custom pass.
                    .onChange(of: customVariantName) { _, newValue in
                        if !newValue.isEmpty { selectedQuickPick = nil }
                    }
                    .onSubmit { startVariant(customVariantName, occludesEyes: variantOccludesEyes) }
                Button("Add") { startVariant(customVariantName, occludesEyes: variantOccludesEyes) }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedQuickPick != nil || !canAddCustomVariant)
            }

            // The eyes-occluded declaration — one toggle for EVERY pass (quick-pick or custom name). No glasses
            // detector + an open-ended name ("ski goggles", "NASA sunglasses") means the operator tells us. A
            // quick-pick pre-sets it (Sunglasses on, Reading glasses off) but it stays overridable. ON holds
            // this pass to the matcher's stricter bar so a sunglasses template can't wave a stranger through
            // (spec §13).
            Toggle(isOn: $variantOccludesEyes) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("These cover the eyes (sunglasses)").font(.subheadline)
                    Text("Held to a stricter match so they never recognise the wrong person.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }

            if isCustomVariantDuplicate {
                Text("That eyewear is already added").font(.caption).foregroundStyle(.secondary)
            }

            // The start button for a selected quick-pick — begins the pass with whatever the toggle reads now.
            if let quickPick = selectedQuickPick {
                Button("Start \(quickPick)") {
                    startVariant(quickPick, occludesEyes: variantOccludesEyes)
                }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
            }

            Button("Cancel") {
                addingVariant = false
                customVariantName = ""
                variantOccludesEyes = false
                selectedQuickPick = nil
            }
            .font(.footnote)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }

    /// Select a quick-pick (or deselect it if already selected) and pre-set the shared eyes-occluded toggle to
    /// that pick's sensible default — Sunglasses on, Reading glasses off (spec §13) — leaving it overridable.
    /// Selecting clears any half-typed custom name so the two intents don't conflict.
    private func selectQuickPick(_ name: String) {
        Haptics.tap()
        if selectedQuickPick == name {
            selectedQuickPick = nil
            return
        }
        selectedQuickPick = name
        customVariantName = ""
        variantOccludesEyes = Self.quickPickOccludesEyes(name)
    }

    /// The common eyewear quick-picks offered first. Free text covers everything else.
    private static let quickVariantNames = ["Reading glasses", "Sunglasses"]

    /// Whether a quick-pick name covers the eyes (spec §13, the sunglasses trust tier). "Sunglasses"
    /// does; "Reading glasses" (eyes still visible) does not. Only the two built-in quick-picks pass
    /// through here — any custom name uses the explicit `variantOccludesEyes` toggle instead, never a
    /// name-sniff, because the free-text name is open-ended.
    private static func quickPickOccludesEyes(_ name: String) -> Bool {
        name.caseInsensitiveCompare("Sunglasses") == .orderedSame
    }

    private var trimmedCustomVariant: String {
        customVariantName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var isCustomVariantDuplicate: Bool {
        !trimmedCustomVariant.isEmpty && model.isVariantNameTaken(trimmedCustomVariant)
    }
    private var canAddCustomVariant: Bool {
        !trimmedCustomVariant.isEmpty && !isCustomVariantDuplicate
    }

    /// Start an additive eyewear-variant pass under `name`: commit the just-finished pass first (so its
    /// templates are banked to disk before the slots clear), then hand off to the model, collapse the picker,
    /// and clear the field. `occludesEyes` is the user's explicit eyes-covered declaration (spec §13, the
    /// sunglasses trust tier) — `true` holds every capture in this pass to the matcher's stricter bar. A
    /// no-op on a blank/duplicate name (the model guards too).
    private func startVariant(_ name: String, occludesEyes: Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !model.isVariantNameTaken(trimmed) else { return }
        commit()   // persist the base/previous pass before its slots are cleared for the new variant
        Haptics.tap()
        model.beginVariant(named: trimmed, occludesEyes: occludesEyes)
        addingVariant = false
        customVariantName = ""
        variantOccludesEyes = false
        selectedQuickPick = nil
    }
}
