import SwiftUI
import UIKit
import RecognitionKit

/// Per-person management surface: rename inline, audit each set's captures by eye in the sidecar-crop
/// gallery, recapture a set, or remove the person. Since ADR-0007 each owned capture carries one
/// encrypted image — the tight aligned matcher crop its embedding was computed from — decrypted here,
/// and only here, for display to the capture's owner (decrypt-use (a) of PROTOCOL §4.8's two). The
/// gallery is the roster's transparency story: what the app actually learned, auditable by eye,
/// default-on. Decoded crops are held in view state only and released when the screen disappears.
struct PersonDetailView: View {
    @State var person: EnrolledPerson
    let store: RosterStore
    let pipeline: RecognitionPipeline
    let onChange: () -> Void
    /// The Slice-2 backend writer — used here ONLY for its `syncDisplayName` seam, so an inline
    /// rename in this screen reaches the server (and every other account), not just the local
    /// roster. Defaults to the shared writer; injectable for previews/tests.
    let enrolmentWriter: EnrolmentBackendWriter

    @Environment(\.dismiss) private var dismiss
    // Injected over the same navigation stack as RosterListView (the app root provides it). Read ONLY to gate
    // the developer per-look cohesion readout (#282) behind the "Capture quality readout" toggle; the UI that
    // reads it is gated on MYCLICK_DEVELOPER, which ships in Release (ADR-0047), so a public build contains it
    // but keeps it hidden at runtime behind the triple-tap reveal — not compiled out.
    @EnvironmentObject private var settings: AppSettings
    // The signed-in auth session, injected at the app root over the whole nav stack (same source as
    // RosterListView). Read for the account id the biometric re-sync needs when a look is added /
    // re-captured / removed in this screen — so the changed set reaches the server, not just the
    // local roster.
    @EnvironmentObject private var session: AuthSessionModel

    // The single roster publisher (Phase 1 RosterAuthority), injected at the app root over the whole nav
    // stack (same source as RosterListView). "Remove from roster" routes through THIS so it purges the
    // SERVER too (migration 0056) — without the server purge the #473 reinstall-heal resurrected the
    // person on next launch — and refreshes the published people. The `store` is the authority's own store.
    @EnvironmentObject private var roster: RosterAuthority
    /// The person-name edit buffer bound into the app-bar `InlineNameField`; `commitName` reads it. The
    /// field's focus + dashed-underline width now live inside that shared component, not here.
    @State private var editedName: String

    /// #813 — the SURNAME edit buffer bound into the app-bar's second `InlineNameField`; `commitSurname`
    /// reads it (migration 0079). Empty string is the ordinary resting state — the surname is OPTIONAL and
    /// is normalised to `nil` at the `EnrolledPerson` boundary, so "no surname" is stored as an absent
    /// value rather than a blank one.
    @State private var editedSurname: String

    /// The inline-editable name of the SELECTED variant look (item 53: a named look is renamed in place,
    /// no blank form, no Save button). Empty/unused for the bare base set, which carries no name. Seeded
    /// from the selection and committed when its field loses focus, via `RosterStore.renameVariant`. The
    /// look-name field's focus + underline width live inside the shared `InlineNameField` component.
    @State private var editedLookName: String = ""
    /// A FAILED variant rename (a clash with an existing look), surfaced loudly — never a silent merge.
    @State private var lookRenameFailure: String?

    /// Decrypted sidecars by capture id (image + matcher rect), loaded when the screen appears and
    /// RELEASED when it disappears (the in-memory exposure lasts only while the owner is actually
    /// looking).
    @State private var crops: [UUID: SidecarImage] = [:]
    /// Which set's constellation the card is showing (the card chips, item 8's unification):
    /// `nil` = the bare base set — the default selection.
    @State private var selectedSetVariant: String?
    /// The constellation cell expanded to a larger look (tap a cell), or nil when none is. Contested
    /// cells (both seats held) expand to the two-up; solo cells expand to the single look.
    @State private var expandedCell: ExpandedCell?
    /// Drives the programmatic push into the scoped recapture for the SELECTED set — set by the
    /// Recapture row and by Re-take on an expanded contested cell.
    @State private var startScopedRecapture = false
    /// The pose tile the operator tapped to redo (item 53), pre-targeting the scoped recapture at that
    /// one look. nil for the whole-set recapture row. Read when `startScopedRecapture` fires.
    @State private var recaptureTargetPose: EnrolmentPose?
    /// Deferred Re-take handoff: the expanded sheet's Re-take sets this so the recapture push fires
    /// AFTER the sheet has dismissed (pushing mid-dismiss races the presentation).
    @State private var pendingRecapture = false
    /// Drives the programmatic push into the ADD-A-LOOK journey (item 53): a scoped recapture of a NEW
    /// variant set, minted with a sensible default name the user renames inline. Set by the dashed
    /// "Add a look" chip.
    @State private var startAddALook = false
    /// The default name minted for the new variant the "Add a look" chip is starting, so the journey
    /// never shows a blank form (house rule: mint-with-default, rename inline). Recomputed each time the
    /// chip is tapped so two adds in one visit don't collide on the same default.
    @State private var newLookName = ""
    /// A FAILED taught-look removal, surfaced loudly (never silently): nil = no failure pending.
    @State private var removeFailure: String?
    /// A FAILED look removal, surfaced loudly (never silently): nil = no failure pending. Distinct from
    /// `removeFailure` (the taught-seat removal) so the two destructive paths never cross wires.
    @State private var removeLookFailure: String?
    /// A FAILED WHOLE-PERSON removal ("Remove from roster"), surfaced loudly: nil = no failure pending.
    /// A third, separate state deliberately — `removeFailure` is the taught-seat removal and
    /// `removeLookFailure` is the variant-set removal; all three destructive paths keep their own wire so
    /// one failing can never be reported as another. Was a swallowed `try?` that dismissed the screen as
    /// though the purge had worked.
    @State private var removePersonFailure: String?

    // `ExpandedCell` (and its `Seat`) is a top-level value type in `ExpandedLookSheets.swift`:
    // `CompassPoseGrid` constructs it on a cell tap and hands it to this parent's `expandedCell` state,
    // which drives the `ExpandedLookSheets` sheet. Both surfaces reference the same shared shape.

    init(person: EnrolledPerson, store: RosterStore, pipeline: RecognitionPipeline,
         onChange: @escaping () -> Void,
         enrolmentWriter: EnrolmentBackendWriter = Backend.enrolmentWriter) {
        _person = State(initialValue: person)
        self.store = store
        self.pipeline = pipeline
        self.onChange = onChange
        self.enrolmentWriter = enrolmentWriter
        _editedName = State(initialValue: person.name)
        // #813 — seed the surname buffer from the family record; `nil` (no surname captured) shows the
        // field's "Surname" placeholder rather than a blank form.
        _editedSurname = State(initialValue: person.surname ?? "")
    }

    /// A trimmed name that collides with a *different* person (case-insensitive). The person's own
    /// current name never counts as a clash.
    private var nameClashes: Bool {
        let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return store.all().contains {
            $0.id != person.id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    private var nameEmpty: Bool {
        editedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    #if MYCLICK_DEVELOPER
    /// The DEV per-look set-cohesion readout (#282, Signal A) for THIS person: the person's stored captures
    /// grouped by variant (the SHARED `EnrolmentModel.perLookCohesion`, so the card, the enrolment review, and
    /// the dev log line all compute it identically), rendered as a headline ("Cohesion — base 0.612 · reading
    /// glasses 0.588") with the POOLED cross-look number appended as a secondary diagnostic when more than one
    /// look is on file. A look with fewer than two captures reads "n/a". nil when the person has no captures.
    /// Display-only; only ever shown behind the dev gate.
    private var cohesionReadout: String? {
        let perLook = EnrolmentModel.perLookCohesion(person.captures)
        guard !perLook.isEmpty else { return nil }
        let headline = "Cohesion — " + perLook.map(\.line).joined(separator: " · ")
        guard perLook.count > 1 else { return headline }
        let pooled = SetCohesionReadout.fmt(SetQuality.cohesion(person.captures))
        return headline + "\nAcross looks \(pooled)"
    }
    #endif

    var body: some View {
        List {
            Section {
                // The honest post-ADR-0007 claim, in the founder voice: the math signature plus exactly
                // one small encrypted picture per look, device-local, lifecycle-locked to its capture.
                // Since the b2 wave the picture is the masked context crop, so the wording covers both
                // forms honestly: the learned crop, with anything around it blurred.
                Text("\(person.captures.count) looks on file. Each look is a math signature plus one small encrypted picture — the crop it was learned from, with anything around it blurred. Pictures never leave this phone: encrypted at rest, excluded from backups, and deleted the moment their look is replaced or removed.")
                    .font(.footnote).foregroundStyle(.secondary)

                // Variant-aware breakdown: name each set and its sweep count, plus the taught count when
                // any deliberate corrections are on file ("bare 10 · reading glasses 10 · taught 3"), so a
                // base + glasses + taught person reads as the full picture, never a flat total.
                if PersonCardModel.showsBreakdown(person) {
                    Text(PersonCardModel.captureBreakdown(person))
                        .font(.caption).foregroundStyle(.secondary)
                }

                // PER-LOOK set-cohesion readout (#282, Signal A), DEV-GATED exactly like the enrolment review's
                // readout (MYCLICK_DEVELOPER + the "Capture quality readout" toggle). Computed from THIS person's
                // stored captures via SetQuality.cohesion grouped by variant — one line per look ("Cohesion —
                // base 0.612"), "n/a" for a look with fewer than two captures. No gate, no threshold, no
                // blocking; a display-only number off the same RecognitionKit math the bench uses. Absent from
                // release builds and off by default; the card is unchanged when off.
                #if MYCLICK_DEVELOPER
                if settings.showCaptureDebug, let cohesion = cohesionReadout {
                    Text(cohesion)
                        .font(.caption).foregroundStyle(.secondary)
                }
                #endif
            } header: {
                // K9: an explicit header closure (not the plain Section("Face") string init) so the
                // header can carry the app's standard onFrostedBackdrop(.header) legibility treatment —
                // the same one this screen already uses for "Enrolled people" above (RosterListView).
                Text("Face")
                    .onFrostedBackdrop(.header)
            }
            .cardSurface()

            // THE COMPASS POSE-GRID (Carl item 53). One fixed 3x3 grid, chip-switched between looks. The
            // chip row is ALWAYS present (even for a single bare look — the root cause of the device "no
            // labels at all": the old `count > 1` guard hid every chip for a one-look person), and it always
            // carries the dashed "Add a look" chip so a new variant set can be started from here. Below the
            // chips sits the compass: Front dead-centre, every other look in its geometric cell
            // (`CompassGrid`, the law the in-session review grid now shares), well-sized crops, NEVER
            // re-flowing — an uncaptured or irrelevant look renders greyed in its own slot. ONE TAP on a
            // captured tile re-takes just that look; a contested cell keeps the §4.7 stacked peek inside the
            // grid and taps through to the two-up. Shape/fill carry state, never colour (house rule).
            Section {
                LookSwitcherChipRow(variants: person.captureSets.map(\.variant),
                                    existingVariants: person.eyewearVariants,
                                    selected: $selectedSetVariant) { mintedName in
                    newLookName = mintedName
                    startAddALook = true
                }
                .padding(.vertical, 4)

                // Inline rename of the SELECTED named look (item 53). Shown only for a variant set — the
                // bare base set has no name. Dashed-underline edit, auto-persist on focus-out, no Save
                // button (house rule); a clash with another look fails loud below the field.
                if !selectedSet.isBase {
                    lookNameField
                }

                // The compass pose-grid is `CompassPoseGrid`; it renders from the read-only captures + the
                // parent-owned decrypted `crops`, and requests actions through callbacks. A contested-cell tap
                // hands up a built `ExpandedCell` for `expandedCell`; a captured/greyed tap hands up the pose
                // for the parent's per-tile recapture routing (haptic fires inside the grid, unchanged).
                CompassPoseGrid(captures: person.captures,
                                crops: crops,
                                selectedSet: selectedSet,
                                onExpand: { cell in expandedCell = cell },
                                onRecaptureTile: { pose in
                                    recaptureTargetPose = pose
                                    startScopedRecapture = true
                                })
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)

                // Whole-set recapture stays as a secondary affordance: redo JUST the selected set and keep
                // the others — never the old full-overwrite. Per-tile recapture (one tap above) is the
                // primary path; this redoes every look in the set in one sweep when that is what's wanted.
                // Clear any pre-target left by a tile tap so this row enters with a clean whole-set intent.
                Button {
                    recaptureTargetPose = nil
                    startScopedRecapture = true
                } label: {
                    Label(Self.recaptureLabel(for: selectedSet),
                          systemImage: "arrow.triangle.2.circlepath.camera")
                        .foregroundStyle(.white)
                }
                .accessibilityIdentifier("recapture-set")

                // REMOVE THIS LOOK (item B): prune the SELECTED named variant set whole — keep the bare set
                // and every other look. Shown ONLY for a named variant; the bare base set is the recognition
                // foundation and is NOT removable here (to redo it you Recapture; to drop everything you
                // "Remove from roster" below). Destructive, with an honest confirm that names the shred.
                if !selectedSet.isBase {
                    // X45 — arm-then-confirm INLINE (no modal popup): first tap arms the row (it names the
                    // shred beneath), a second tap prunes the look. Reads `removeLookDialogMessage` for copy.
                    InlineConfirmButton(
                        title: "Remove this look",
                        systemImage: "trash",
                        confirmVerb: "remove",
                        message: removeLookDialogMessage,
                        accessibilityID: "remove-this-look",
                        action: { removeSelectedLook() })
                }
            } header: {
                // K9: explicit header closure (matching the "Face" section above) so this legible-header
                // treatment covers the set title too — e.g. "Bare Looks".
                Text(Self.setTitle(for: selectedSet))
                    .onFrostedBackdrop(.header)
            }
            .cardSurface()

            Section {
                // X45 — arm-then-confirm INLINE (no modal popup), exactly like "Remove this look" above:
                // the first tap arms the row and states the consequence plainly, the second tap purges the
                // person. This is the most irreversible action in the app and it used to fire on a single
                // tap; it now shares the app-wide destructive gate, and the shared `RosterRemoval` copy, with
                // the My Family swipe.
                InlineConfirmButton(
                    title: "Remove from roster",
                    systemImage: "trash",
                    confirmVerb: "remove",
                    message: RosterRemoval.confirmMessage,
                    accessibilityID: "remove-from-roster",
                    action: { removeFromRoster() })
            }
            .cardSurface()
        }
        .translucentCardList()
        .navigationBarTitleDisplayMode(.inline)
        // K8 — INLINE-EDIT THE PERSON NAME IN THE APP-BAR TITLE (mirrors ClickDetailView / PremisesEditorView:
        // the app's one standard inline-edit affordance — a dashed underline, no Save button, auto-commits
        // when focus leaves, house rule). This replaces the old body "Name" Section entirely.
        .toolbar {
            ToolbarItem(placement: .principal) {
                // The shared inline-name editor owns the focus, the dashed-underline width measurement,
                // and commit-on-blur/return; the commit LOGIC stays here in `commitName` (roster.rename +
                // backend syncDisplayName), which reads the `editedName` buffer exactly as before. The
                // name-clash caption keeps its own wording + red styling in the caption slot.
                // #813 — the STRUCTURED name (migration 0079): first name + SURNAME, each its own inline
                // field with its own dashed underline, side by side in the app bar. THIS IS THE FAMILY
                // RECORD, and the spec is explicit that the surname is filled here: a school Click that
                // finds a missing surname prompts the GUARDIAN, who fills it on the family record — the
                // school never captures it, it inherits it. Because every inheriting Click reads this one
                // person row, committing here IS the propagation.
                //
                // Two `InlineNameField`s rather than one field plus a body row: each self-measures its own
                // dash width internally (its `.onPreferenceChange` is scoped to its own subtree), so they
                // cannot fight over `InlineNameWidthKey`, and the surname keeps the house affordance —
                // dashed underline, no Save button, commit on blur.
                HStack(alignment: .top, spacing: 6) {
                    InlineNameField(text: $editedName,
                                    onCommit: { _ in commitName() },
                                    placeholder: "Name",
                                    font: .headline,
                                    alignment: .center,
                                    spacing: 2) {
                        if nameClashes {
                            Text("Another person already uses that name")
                                .font(.caption2).foregroundStyle(.red)
                        }
                    }
                    // Optional by design — a blank surname is a complete capture, so there is no clash
                    // caption, no validation, and nothing gates on it. It becomes required only where it is
                    // earned: when this person enters a verification-required school Click (a later slice).
                    // No caption slot here, so this resolves to the no-caption convenience init, whose
                    // `onCommit` is the LAST parameter (trailing-closure form) — unlike the memberwise
                    // init used by the captioned field above, where it comes second.
                    InlineNameField(text: $editedSurname,
                                    placeholder: "Surname",
                                    font: .headline,
                                    alignment: .center,
                                    spacing: 2) { _ in commitSurname() }
                }
            }
        }
        // Decrypt the sidecar crops for display ONLY while the owner is on this screen: load on appear,
        // RELEASE on disappear (the decoded buffers go with the dictionary; nothing is cached beyond the
        // visit). Decrypt-use (a) of PROTOCOL §4.8's two named uses.
        .onAppear {
            reloadCrops()
            seedLookName()
        }
        // Keep the inline look-name field in step with the selected chip, so renaming always targets the
        // look the compass is showing.
        .onChange(of: selectedSetVariant) { _, _ in seedLookName() }
        .onDisappear {
            crops = [:]
            expandedCell = nil
        }
        // The recapture for the SELECTED set, pushed programmatically so every entry point — the whole-set
        // Recapture row, a tap on a compass pose tile (item 53), and Re-take on an expanded contested cell —
        // shares one destination. The `recaptureTargetPose` value decides which kind:
        //   - nil  (whole-set Recapture row) -> redo every look in the set, keep every OTHER set.
        //   - pose (a tile tap / contested Re-take) -> redo JUST that one look via `seedSingleLookRecapture`:
        //     the scoped set is seeded complete and only the tapped look is re-hunted, so every other look and
        //     every other set ride through untouched — the same no-data-loss outcome as a review-grid cell tap.
        .navigationDestination(isPresented: $startScopedRecapture) {
            EnrolmentView(pipeline: pipeline,
                          recapturing: person,
                          scopedTo: selectedSetVariant,
                          targetingPose: recaptureTargetPose,
                          sidecars: store.sidecars) { updated in
                try? store.upsert(updated)
                person.captures = updated.captures   // reflect the new count immediately
                reloadCrops()                        // refresh the gallery's decrypted crops
                onChange()
                // A re-captured look changed the biometric set — push the updated templates to the
                // server so the camera (server-roster-matched) and other accounts use the new look.
                resyncBiometricsToBackend()
            }
        }
        // The ADD-A-LOOK journey (item 53): the dashed "Add a look" chip starts a scoped recapture of a NEW
        // variant set, minted with a sensible default name (no blank form, house rule) the operator renames
        // inline in the enrolment app bar. `scopeRecapture` with a not-yet-present variant simply records an
        // empty new set alongside the existing ones, so the bare and other variant sets ride untouched.
        .navigationDestination(isPresented: $startAddALook) {
            EnrolmentView(pipeline: pipeline,
                          recapturing: person,
                          scopedTo: newLookName,
                          addingNewLook: true,   // item 53: surface the minted look name editable on screen one
                          sidecars: store.sidecars) { updated in
                try? store.upsert(updated)
                person.captures = updated.captures
                reloadCrops()
                onChange()
                // A new look ADDS templates to the set — push the larger set so recognition uses it.
                resyncBiometricsToBackend()
            }
        }
        // The expanded look: solo cells show the single stored crop large with its provenance stated
        // plainly; contested cells show the two-up (both seats, per-picture actions). A Re-take chosen on
        // the sheet pushes the scoped recapture AFTER the dismissal settles (pendingRecapture handoff).
        .sheet(item: $expandedCell, onDismiss: {
            if pendingRecapture {
                pendingRecapture = false
                startScopedRecapture = true
            }
        }) { cell in
            // The expanded-look UI is `ExpandedLookSheets`; it requests actions through callbacks and the
            // parent keeps the recapture routing. Re-take pre-targets the pose, defers the recapture via the
            // `pendingRecapture` handoff, and dismisses the sheet (unchanged handshake). Remove-taught routes
            // to the store call, whose loud failure surfaces through the `removeFailure` binding.
            ExpandedLookSheets(cell: cell,
                               personName: person.name,
                               removeFailure: $removeFailure,
                               onRetake: { pose in
                                   recaptureTargetPose = pose
                                   pendingRecapture = true
                                   expandedCell = nil
                               },
                               onRemoveTaught: { seat in removeTaughtCapture(seat) },
                               onClose: { expandedCell = nil })
        }
        // REMOVE THIS LOOK confirms INLINE now (X45): the row arms-then-confirms in place (see the compass
        // section's `InlineConfirmButton`, which shows `removeLookDialogMessage` while armed) — no modal.
        // A FAILED look removal fails loud (no silent fallback): the look is still on file and we say so.
        .alert("Couldn't remove this look",
               isPresented: Binding(get: { removeLookFailure != nil },
                                    set: { if !$0 { removeLookFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(removeLookFailure ?? "")
        }
        // FAIL LOUD on a failed WHOLE-PERSON purge. This was a `try?` that swallowed the throw and then
        // dismissed regardless — telling the user the person was gone when the removal had not landed,
        // the exact silent fallback the house rules forbid on a destructive path. We now say plainly that
        // it didn't work, in the SAME words the My Family list uses for the same failure. OK dismisses,
        // returning to the list — which `onChange` has already re-read, so it shows the store's truth
        // (the person still there if the local removal failed, gone if only the server purge did).
        .alert("Couldn't remove this person",
               isPresented: Binding(get: { removePersonFailure != nil },
                                    set: { if !$0 { removePersonFailure = nil } })) {
            Button("OK", role: .cancel) { dismiss() }
        } message: {
            Text(removePersonFailure ?? "")
        }
    }

    // MARK: - Remove from roster (the confirmed whole-person purge)

    /// Purge this person everywhere — the CONFIRMED half of the app's most irreversible action, reached
    /// only from the second tap on the arm-then-confirm row above.
    ///
    /// Routes through the authority so the removal ALSO purges the server (migration 0056) and refreshes
    /// the published people, not just the local store. The tombstone is recorded inside `delete` before
    /// the server call, so even a failed purge keeps the person out of the #473 heal — nothing resurrects
    /// while the retry is pending.
    ///
    /// Fail LOUD, never `try?`: a removal that didn't land surfaces the alert and does NOT dismiss on its
    /// own. `onChange()` runs on BOTH outcomes so the list behind us re-reads the store's truth rather
    /// than an optimistic row.
    private func removeFromRoster() {
        let personID = person.id
        Task {
            let failure = await RosterRemoval.purge(personID) { try await roster.delete($0) }
            onChange()
            guard failure == nil else {
                removePersonFailure = failure
                return
            }
            dismiss()
        }
    }

    // MARK: - Look-name inline rename (item 53)

    /// The inline rename field for the selected named look (item 53): the look's name under a dashed
    /// underline, committed when focus leaves (no Save button). A clash with another look fails loud.
    private var lookNameField: some View {
        // The shared inline-name editor (leading, subheadline) — its own focus + width measurement, so the
        // dash HUGS the look name (item 3) and never borrows the wider person-name field's width even when
        // both are on screen. The commit LOGIC stays here in `commitLookName` (store.renameVariant), which
        // reads the `editedLookName` buffer as before; a clash reverts + fails loud via the caption slot.
        InlineNameField(text: $editedLookName,
                        onCommit: { _ in commitLookName() },
                        placeholder: "Look name",
                        font: .subheadline,
                        alignment: .leading,
                        spacing: 4,
                        accessibilityID: "look-name-field") {
            if let lookRenameFailure {
                Text(lookRenameFailure).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Persist an edited LOOK name if it is non-empty and changed; revert the field otherwise. A store
    /// clash (the new name already names another set) is surfaced loudly and the field reverts. No
    /// exceptions drive control flow — an unknown id is a store no-op.
    private func commitLookName() {
        guard let current = selectedSetVariant else { return }   // the base set has no name to rename
        let trimmed = editedLookName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != current else {
            editedLookName = current   // revert blank / unchanged edits
            lookRenameFailure = nil
            return
        }
        do {
            try store.renameVariant(personID: person.id, from: current, to: trimmed)
            if let updated = store.all().first(where: { $0.id == person.id }) { person = updated }
            selectedSetVariant = trimmed   // follow the renamed set so the grid stays on it
            lookRenameFailure = nil
            onChange()
        } catch {
            lookRenameFailure = "That name is already used by another look."
            editedLookName = current
        }
    }

    /// Seed the inline look-name field from the current selection (called on appear and whenever the
    /// selected chip changes), so the field always shows the selected look's name ready to edit.
    private func seedLookName() {
        editedLookName = selectedSetVariant ?? ""
        lookRenameFailure = nil
    }

    // MARK: - Selected set (feeds the compass grid, the section header, and the recapture rows)

    /// The set the constellation is showing: the chip-selected one, falling back to the base entry
    /// (always present in `captureSets`) if the selection no longer names a set the person carries.
    private var selectedSet: EnrolledPerson.CaptureSet {
        person.captureSets.first { $0.variant == selectedSetVariant }
            ?? person.captureSets.first
            ?? EnrolledPerson.CaptureSet(variant: nil, count: 0, sweepCount: 0)
    }

    /// Decrypt every capture's sidecar (when one exists) into view state for the gallery. Missing
    /// sidecars are simply absent — the cell shows the dashed placeholder; a decrypt FAILURE for a
    /// sidecar that should exist is loud in the store's own logs, never silently styled as "no crop".
    private func reloadCrops() {
        guard let sidecars = store.sidecars else { return }
        var loaded: [UUID: SidecarImage] = [:]
        for capture in person.captures where sidecars.hasSidecar(forCaptureID: capture.id) {
            loaded[capture.id] = try? sidecars.loadSidecar(forCaptureID: capture.id)
        }
        crops = loaded
    }

    /// The section title for one set's gallery: "Bare looks" / "Reading glasses looks".
    private static func setTitle(for set: EnrolledPerson.CaptureSet) -> String {
        set.isBase ? "Bare looks" : "\(set.variant!) looks"
    }

    // MARK: - Remove this look (item B: prune a whole named-variant set, keep the bare set + other looks)

    /// The confirm message for "Remove this look": honest about the shred (its pictures are deleted from
    /// THIS phone) and honest about what survives (the bare set and any other looks stay on the person).
    /// Names the picture count so the user knows exactly how much is going. Founder voice — plain, warm,
    /// honest about deletion.
    private var removeLookDialogMessage: String {
        guard let variant = selectedSet.variant else {
            return "Its pictures are deleted from this phone. Bare and any other looks stay on \(person.name)."
        }
        let n = selectedSet.count
        let pictures = n == 1 ? "Its 1 picture is" : "Its \(n) pictures are"
        return "\(pictures) deleted from this phone. Bare and any other looks stay on \(person.name)."
    }

    /// Remove the SELECTED named-variant look whole — the steward-control path behind "Remove this look"
    /// (item B): `RosterStore.removeVariant` drops every capture of that variant and crypto-shreds each
    /// one's sidecar via the existing replace/remove shred path, keeping the bare set + every other look +
    /// any taught corrections elsewhere. After it lands, refresh the person from the store, reload the
    /// decrypted crops, and SELECT the bare set (the foundation, always present) so the card lands on a
    /// look that still exists. A store error is surfaced loudly (the alert above), never swallowed; the bare
    /// set is never targeted here (the row is hidden for it, and the store refuses it belt-and-braces).
    private func removeSelectedLook() {
        guard let variant = selectedSetVariant else { return }   // never the protected bare set
        do {
            try store.removeVariant(personID: person.id, variant: variant)
            if let updated = store.all().first(where: { $0.id == person.id }) {
                person = updated
            }
            // Land back on the bare base set — always present (it is non-removable), so this never selects a
            // look that no longer exists. (Falls back to the first remaining set if, defensively, no base.)
            selectedSetVariant = person.captureSets.first(where: \.isBase)?.variant
                ?? person.captureSets.first?.variant
            reloadCrops()
            seedLookName()
            onChange()
            // A removed look SHRINKS the set — re-sync so the server drops the removed templates
            // (reenroll_person clears the slots, the re-store writes only the surviving looks).
            resyncBiometricsToBackend()
        } catch {
            removeLookFailure = "Nothing was removed — the roster could not be updated. (\(String(describing: error)))"
        }
    }

    /// Remove a taught (correction) capture — the steward-control path: `RosterStore.removeCapture`
    /// drops the embedding and crypto-shreds its sidecar; the card refreshes from the store. A store
    /// error is surfaced loudly (the alert above), never swallowed.
    private func removeTaughtCapture(_ seat: ExpandedCell.Seat) {
        do {
            try store.removeCapture(personID: person.id, captureID: seat.captureID)
            if let updated = store.all().first(where: { $0.id == person.id }) {
                person = updated
            }
            reloadCrops()
            onChange()
            expandedCell = nil
            // A removed taught capture SHRINKS the set — re-sync so the server drops it too.
            resyncBiometricsToBackend()
        } catch {
            removeFailure = "Nothing was removed — the roster could not be updated. (\(String(describing: error)))"
        }
    }

    /// The recapture-row label for one of the person's sets: "Recapture face" for the base set (no eyewear
    /// qualifier needed when there's only one set), "Recapture bare looks" / "Recapture reading glasses looks"
    /// when the person has variants, so each row says exactly which set it redoes.
    private static func recaptureLabel(for set: EnrolledPerson.CaptureSet) -> String {
        if set.isBase { return "Recapture bare looks" }
        return "Recapture \(set.variant!) looks"
    }

    /// Persist the edited name if it is non-empty and doesn't clash; otherwise revert the field to the
    /// last good name. No exceptions drive control flow — rename is a no-op for an unknown id.
    private func commitName() {
        let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !nameClashes, trimmed != person.name else {
            editedName = person.name   // revert invalid / unchanged edits
            return
        }
        // Route the rename through the SHARED `RosterAuthority` (not `store.rename` directly), exactly
        // as the #504 delete fix and the ITEM 2 enrol fix routed delete/upsert through it. `roster.rename`
        // forwards to the same owned store (so recognition stays byte-identical — `model.store` IS
        // `authority.store`) and then re-reads the store to re-publish `roster.people`. Without this, an
        // inline rename mid-session never reached the Clicks opt-in picker / the live recognised list
        // (which bind `RosterAuthority.people`) until a restart re-seeded the publisher from disk.
        try? roster.rename(person.id, to: trimmed)
        person.name = trimmed
        onChange()
        // Sync the rename to the server too, so the chosen name reaches every OTHER account (an
        // admin viewing this opted-in child, the recognition roster) — not just the local roster.
        // `RosterStore` stays a pure local store; the backend sync lives here in the view layer,
        // matching where `writeEnrolledPersonToBackend` already does its backend work. Fail-soft +
        // logged inside `syncDisplayName`; a name-sync hiccup never blocks the local rename, and a
        // later rename retries it (the RPC is idempotent). The name is sealed under the person's
        // content key before it leaves the device (E2EE at rest, migration 0020) — no signed-in
        // account means no Click roster to recover the content key from, so the sync is skipped
        // (the rename is still preserved locally and retries on the next save once signed in).
        let personID = person.id
        // #813 — carry the SURNAME alongside the renamed first name so the structured pair on the FAMILY
        // record stays whole. This is the propagation seam: the edit lands on the one person row every
        // inheriting Click reads, so a school Click sees it on its next read with nothing to sync.
        let personSurname = person.surname
        guard let accountID = session.accountID else { return }
        Task {
            await enrolmentWriter.syncDisplayName(personID: personID,
                                                  displayName: trimmed,
                                                  accountID: accountID,
                                                  surname: personSurname)
        }
    }

    /// #813 — persist the edited SURNAME on the FAMILY RECORD (migration 0079), then propagate it.
    ///
    /// This is the surface the guardian-binding spec names: a verification-required school Click that finds
    /// a missing surname prompts the GUARDIAN, who fills it HERE, on the family record — the school never
    /// captures it. Because there is exactly one person row and every inheriting Click reads it through its
    /// own group wrap, committing here IS the propagation; nothing fans out and nothing can drift.
    ///
    /// Unlike `commitName` there is NO clash check and NO non-empty guard: a surname is OPTIONAL (two
    /// cousins legitimately share one, and a person may have none), so the only normalisation is trimming.
    /// A cleared field is stored locally as `nil` — but note the server-side convention: `update_person`
    /// reads a nil ciphertext as "leave unchanged", NOT "clear", so clearing a surname is not yet
    /// expressible end-to-end (the same limitation the display name and age band already carry). An
    /// unchanged value short-circuits so a blur without an edit costs no RPC.
    private func commitSurname() {
        let trimmed = editedSurname.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalised: String? = trimmed.isEmpty ? nil : trimmed
        guard normalised != person.surname else {
            editedSurname = person.surname ?? ""   // revert an unchanged / whitespace-only edit
            return
        }
        person.surname = normalised
        // Route through the SHARED `RosterAuthority` (as the rename does) so the owned store is updated AND
        // `roster.people` is re-published — otherwise a surname edited mid-session would not reach the
        // surfaces that bind the authority until a relaunch re-seeded them from disk.
        try? roster.upsert(person)
        editedSurname = normalised ?? ""
        onChange()
        // Seal + send under the person's existing content key. Fail-soft + logged inside `syncDisplayName`;
        // the local edit is already preserved and the next commit retries (the RPC is idempotent). No
        // signed-in account means no Click roster to recover the content key from, so the sync is skipped.
        let personID = person.id
        let personName = person.name
        guard let accountID = session.accountID else { return }
        Task {
            await enrolmentWriter.syncDisplayName(personID: personID,
                                                  displayName: personName,
                                                  accountID: accountID,
                                                  surname: normalised)
        }
    }

    /// Re-sync this person's CURRENT biometric set to the backend after a look changed in this screen
    /// (a look added, re-captured, or removed). `write` sealed the templates only on the first
    /// enrolment save, so a look changed afterwards stays local-only and the camera — which matches
    /// against the SERVER roster — never sees it. This pushes the updated set so the owner's camera and
    /// every other account use the new looks (the biometric counterpart of `commitName`'s name sync).
    ///
    /// Reads the LATEST `person` (the mutation closures update it before calling this). No signed-in
    /// account means there is no Click to re-sync against, so we skip — the same honest "not signed in
    /// yet" state `writeEnrolledPersonToBackend` skips on. Fail-soft + logged inside `resyncBiometrics`;
    /// a re-sync hiccup never blocks the local change, and the next look-change retries it.
    private func resyncBiometricsToBackend() {
        guard let accountID = session.accountID else { return }
        let snapshot = person
        Task {
            await enrolmentWriter.resyncBiometrics(
                person: snapshot, accountID: accountID, modelVersion: Backend.embedderModelVersion)
        }
    }
}
