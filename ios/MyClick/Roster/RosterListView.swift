import SwiftUI
import UIKit
import RecognitionKit

struct RosterListView: View {
    let store: RosterStore
    let pipeline: RecognitionPipeline
    let onChange: () -> Void
    /// A change-stamp from the owner (`ViewfinderModel.localRosterGeneration`) that bumps whenever the
    /// shared local roster FILE is re-pointed under this view — the DEBUG multi-account switcher
    /// swapping the active account (BUG 2). The list re-reads `store.all()` on every change so a switch
    /// shows the NEW account's people at once, never the previous account's for several seconds. In a
    /// production / single-account build this never changes (default 0), so the list behaves exactly as
    /// before — it reloads only on `.onAppear`.
    let rosterGeneration: Int
    /// When true, the screen ARMS enrolment on first appear — exactly as if the user had tapped "Enroll a
    /// Person", responsibility gate and all. This is how the Clicks "Enrol someone new" link lands the user
    /// here READY TO ENROL (the Clicks screens can't enrol themselves; enrolment needs this view's
    /// `RecognitionPipeline`). Default `false` — every existing call site is unchanged, so a plain push to
    /// My Family still just shows the roster. Consumed once (a `@State` latch) so a back-navigation doesn't
    /// re-trigger it.
    let autoStartEnrolment: Bool
    @State private var didAutoStartEnrolment = false
    @State private var people: [EnrolledPerson] = []
    /// #473 — the DISPLAY pivot. The subset of server-sourced `people` whose CAPTURES could NOT be
    /// rebuilt from the server (no family Click, a decrypt failure, or a fail-closed roster miss), so the
    /// row shows the honest "synced · recognised here" line instead of a count. A server person WHOSE
    /// captures WERE rebuilt (`OwnerFamilyRoster`) is NOT in this set — it renders the normal capture-count
    /// row. Strictly a subset of `serverSourcedIDs`.
    @State private var cloudOnlyIDs: Set<UUID> = []
    /// #473 — the SWIPE-DELETE pivot. EVERY server-sourced row absent from the local roster (whether its
    /// captures were rebuilt or not). These have no LOCAL record to swipe-delete, so the swipe handler
    /// skips them — `cloudOnlyIDs` alone is no longer the right guard now that a rebuilt-captures row
    /// renders as a normal row yet still has nothing on this device to delete.
    @State private var serverSourcedIDs: Set<UUID> = []

    /// The per-(person, Click) exposure rows that drive each person card's Click pills (Clicks UX
    /// pass item 4). Loaded on appear; fail-soft (a blip leaves the pills absent, never blanks the
    /// roster). Injectable for the previews / rigs.
    @StateObject private var exposure: PeopleExposureModel

    @MainActor
    init(store: RosterStore,
         pipeline: RecognitionPipeline,
         enrolmentWriter: EnrolmentBackendWriter = Backend.enrolmentWriter,
         exposure: PeopleExposureModel? = nil,
         rosterGeneration: Int = 0,
         autoStartEnrolment: Bool = false,
         onChange: @escaping () -> Void) {
        self.store = store
        self.pipeline = pipeline
        self.enrolmentWriter = enrolmentWriter
        _exposure = StateObject(wrappedValue: exposure ?? PeopleExposureModel())
        self.rosterGeneration = rosterGeneration
        self.autoStartEnrolment = autoStartEnrolment
        self.onChange = onChange
    }

    // Settings carry the persisted `acknowledgedResponsibilityVersion`. Injected as an EnvironmentObject by
    // the app root over the whole navigation stack, so this pushed destination can read and update it.
    @EnvironmentObject private var settings: AppSettings

    // The signed-in auth session, injected at the app root over the whole nav stack. Read for the
    // account id the Slice-2 dual-write opts the enrolled person in under (the family-Click admin).
    @EnvironmentObject private var session: AuthSessionModel

    // The single roster publisher (Phase 1 RosterAuthority), injected at the app root over the whole nav
    // stack. A swipe-delete now routes through THIS (not `store.delete` directly) so the delete (1) purges
    // the SERVER too (migration 0056) — without it the #473 heal resurrected the person on next launch —
    // and (2) refreshes the published `people` immediately (#504). The `store` handed in is the authority's
    // OWN store, so the local removal is byte-identical; the authority just adds the server purge + tombstone.
    @EnvironmentObject private var roster: RosterAuthority

    // The Slice-2 backend dual-write: when a person is enrolled, ALSO write their embeddings to the
    // backend as E2EE ciphertext and opt them into the active Click. Additive to the local-roster
    // write below (the camera keeps reading the local roster this slice). Defaults to the shared
    // `Backend.enrolmentWriter`; injectable for previews/tests.
    let enrolmentWriter: EnrolmentBackendWriter

    // "Saved securely to your Click" confirmation, shown briefly after a successful backend write.
    @State private var savedToClickConfirmation = false
    // A FAILED backend dual-write, surfaced LOUDLY (never swallowed): a curated, public-facing
    // message via AuthDiagnostics; the full technical error is logged privately. nil = no failure.
    @State private var backendWriteFailure: String?
    // A FAILED roster DELETE (the local store's disk write or sidecar shred threw), surfaced LOUDLY
    // (never swallowed by a `try?`): leaving it silent would let the in-memory and on-disk roster
    // diverge — the row looks gone but the person is still on disk (or vice-versa). nil = no failure.
    // On a failure we also `reload()` so the list re-reads the store's truth and the row never stays
    // visually removed when the person was not actually persisted as deleted.
    @State private var deleteFailure: String?

    // NOTE (item 7): the Slice-4 one-time "Add to my Click" import was DECOMMISSIONED. Enrolment already
    // auto-opts each enrolled person into the family Click (the enrolment dual-write), and a sign-in
    // back-fill (`AuthSessionModel.refreshAndProvision` → `backfillLocalRosterIntoFamilyClick`) idempotently
    // catches any people enrolled while signed out — so the manual import button, its confirm dialog, its
    // result alert, and the `showImportAffordance` gate are gone. The cross-Click "Your people" opt-in
    // (OptInChildView) is untouched.

    // The biometric-responsibility acknowledgment sheet (forced at the first enrol attempt and again on any
    // material wording change). Presented only when the gate fires; on "I understand" we record the version
    // and proceed into enrolment.
    @State private var showResponsibilitySheet = false
    // Drives the programmatic push into enrolment so the gate can sit in front of it: tapping "Enroll a
    // Person" either presents the sheet (gate fires) or sets this true (gate already satisfied).
    @State private var startEnrolment = false
    // Footer disclosure: whether the full wording (option C) is expanded under the one-liner.
    @State private var footerExpanded = false

    var body: some View {
        List {
            Section {
                if people.isEmpty {
                    Text("No one enrolled yet").foregroundStyle(.secondary)
                }
                ForEach(people) { person in
                    NavigationLink {
                        PersonDetailView(person: person,
                                         store: store,
                                         pipeline: pipeline,
                                         onChange: reload)
                    } label: {
                        // Option A (privacy-strict default): names only, no reference image. Enrolment
                        // frames are zeroed after the embedding is extracted, so there is no photo to show.
                        // A pose count gives a little "is this person fully enrolled" reassurance. The
                        // trailing caption is the aggregate capture score (0-100, or "--" when nothing is
                        // scored) — a small neutral quality readout, no colour scale.
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(person.name)
                                    if cloudOnlyIDs.contains(person.id) {
                                        // #473: a server-sourced person whose LOCAL captures were wiped by a
                                        // reinstall. They are STILL recognised (recognition rebuilds from the
                                        // server) — re-enrol to restore on-device capture detail. Honest copy,
                                        // never a misleading "0 captures on file".
                                        Text("Synced from your account · recognised here")
                                            .font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        // The total carries the headline reassurance; the per-set breakdown below it
                                        // makes a base + glasses person read as the full count (the flat total alone
                                        // hid that the variant pass landed — base 10 + reading glasses 10 = 20).
                                        Text("^[\(person.captures.count) capture](inflect: true) on file")
                                            .font(.caption).foregroundStyle(.secondary)
                                        if PersonCardModel.showsBreakdown(person) {
                                            Text(PersonCardModel.captureBreakdown(person))
                                                .font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                Spacer()
                                if cloudOnlyIDs.contains(person.id) {
                                    Image(systemName: "icloud")
                                        .font(.caption).foregroundStyle(.secondary)
                                        .accessibilityLabel("Synced from your account")
                                } else {
                                    Text("score \(Self.aggregateScoreLabel(person))")
                                        .font(.caption).monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            // Item 4: which REAL Clicks this person is opted into (in / pending), with an
                            // admin marker on Clicks I administer. A calm "Only in My Family" when they're in
                            // none. No pill for the hidden family Click (the exposure read excludes it).
                            clickExposurePills(forPerson: person.id)
                        }
                    }
                    .contextMenu {
                        // Debug-only: exports ALL of the person's pose templates as a JSON
                        // array-of-arrays to the clipboard, in the exact shape the test bench's
                        // embedding.json loader reads. Lets Carl populate the bench with a real embedding.
                        if person.captures.first != nil {
                            Button {
                                copyEmbeddingToClipboard(person)
                            } label: {
                                Label("Copy embedding (debug)", systemImage: "doc.on.clipboard")
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    // Fail loud, never `try?`: a swiped delete that can't be persisted (a disk-write or
                    // sidecar-shred error in the store, OR a failed server purge) must NOT be swallowed —
                    // surfacing the alert + a `reload()` (which re-reads the store's truth) keeps the list
                    // honest. The IDs are snapshotted from `offsets` against the CURRENT `people` BEFORE the
                    // async Task, so the later array mutation can never invalidate an index. On the first
                    // failure the loop stops, the alert shows, and `reload()` restores any not-yet-deleted row.
                    // A SERVER-SOURCED row (#473) has no LOCAL record to swipe-delete — skip it (removing a
                    // synced/rebuilt person is a re-enrol/manage action, not a swipe of a device row that
                    // isn't there). This covers BOTH the synced/empty rows AND the rows whose captures were
                    // rebuilt from the server (rendered as normal rows but still nothing local to delete).
                    let idsToDelete = offsets
                        .map { people[$0].id }
                        .filter { !serverSourcedIDs.contains($0) }
                    // Route through the authority so each delete ALSO purges the server (migration 0056) and
                    // refreshes the published people — not just the local store. Async, so it runs in a Task;
                    // a failure (local shred OR server purge) surfaces the existing alert and re-reads truth.
                    // The tombstone is recorded inside `delete` BEFORE the server call, so a purge failure
                    // still keeps the person out of the #473 heal (no resurrection on relaunch).
                    Task {
                        do {
                            for id in idsToDelete {
                                try await roster.delete(id)
                            }
                        } catch {
                            deleteFailure = "We couldn't remove them. Please try again."
                        }
                        reload()
                    }
                }
            } header: {
                Text("Enrolled people")
                    .onFrostedBackdrop(.header)
            }
            .cardSurface()
            Section {
                // Deliberate enrolment entry point, gated by the responsibility acknowledgment. Tapping
                // this is the enrol action: if the user hasn't acknowledged the current note wording we
                // present the sheet first and only proceed on "I understand"; otherwise we go straight into
                // enrolment. Browsing the list above is never blocked — only this action is.
                Button {
                    if ResponsibilityGate.requiresAcknowledgment(
                        acknowledgedVersion: settings.acknowledgedResponsibilityVersion) {
                        showResponsibilitySheet = true
                    } else {
                        startEnrolment = true
                    }
                } label: {
                    Label("Enroll a Person", systemImage: "person.crop.circle.badge.plus")
                        .foregroundStyle(.white)
                }
            }
            .cardSurface()

            // (item 7) The one-time "Bring your saved people into your Click" import section was removed:
            // enrolment auto-opts each person into the family Click, and a sign-in back-fill catches anyone
            // enrolled while signed out — so there is nothing for the user to do here by hand.

            // The note persists as a calm standing footer regardless of acknowledgment state. The one-liner
            // is always visible; "Why only family?" expands it inline to the full wording (option C). No
            // colour-coding, no warning styling — plain grey explainer text in the founder voice (house rule).
            // This row clears its card panel (`.listRowBackground(Color.clear)`) so it sits directly on the
            // translucent frosted backdrop — `.onFrostedBackdrop(.body)` is the app's standard legibility
            // treatment there (K5); plain `.secondary` reads too light on that backdrop (see Theme.swift).
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(ResponsibilityNote.footerLine)
                        .onFrostedBackdrop(.body)
                    if footerExpanded {
                        Text(ResponsibilityNote.fullText)
                            .onFrostedBackdrop(.body)
                    }
                    Button {
                        withAnimation { footerExpanded.toggle() }
                    } label: {
                        // A normal (solid) underline marks this as tappable — distinct from the dashed
                        // underline used elsewhere for inline-edit fields (house rule: dashed = edit,
                        // solid = link). Grey/legible via the same frosted-backdrop treatment as its
                        // sibling text, not a colour change (house rule: no colour-coding).
                        Text(footerExpanded ? "Show less" : "Why only family?")
                            .underline()
                    }
                    .buttonStyle(.plain)
                    .onFrostedBackdrop(.body)
                }
                .padding(.vertical, 2)
                .listRowBackground(Color.clear)
            }
            .cardSurface()
        }
        .translucentCardList()
        .navigationTitle("My Family")
        // DONE-TO-ROOT (#4): when My Family is reached as a drill-through inside the Clicks flow (hub →
        // Recognised people → "Enrol someone new" → here), the express "Done" pops the whole stack back to
        // the hub. Self-hides where no flow host installed the action — including the viewfinder's own
        // People push, where My Family is the shallow root and only its back chevron is wanted.
        .doneToFlowRoot()
        .onAppear {
            reload()
            // In-app "Enrol someone new" landing (from a Click's Recognised-people screen): arm enrolment
            // exactly as tapping "Enroll a Person" would — present the responsibility sheet if the gate
            // fires, else push straight into enrolment. Latched so a back-navigation here doesn't re-fire it.
            if autoStartEnrolment && !didAutoStartEnrolment {
                didAutoStartEnrolment = true
                if ResponsibilityGate.requiresAcknowledgment(
                    acknowledgedVersion: settings.acknowledgedResponsibilityVersion) {
                    showResponsibilitySheet = true
                } else {
                    startEnrolment = true
                }
            }
        }
        // BUG 2: when the DEBUG switcher re-points the shared local roster to a different account, the
        // owner bumps `localRosterGeneration`. Re-read promptly so this list reflects the now-active
        // account at once — no multi-second window showing the previous account's people. A no-op in a
        // single-account build (the value never changes), and also reloads the exposure pills.
        .onChange(of: rosterGeneration) { _, _ in
            reload()
            Task { await exposure.load() }
        }
        // Item 4: load the per-person Click-exposure map for the pills. Fail-soft inside the model —
        // a blip leaves pills absent (reads as "Only in My Family"), never blanks the roster.
        .task { await exposure.load() }
        // Programmatic push into enrolment. Driven by `startEnrolment` so the gate can sit in front of the
        // navigation — set true either directly (already acknowledged) or by the sheet's "I understand".
        .navigationDestination(isPresented: $startEnrolment) {
            EnrolmentView(pipeline: pipeline,
                          sidecars: store.sidecars,
                          isNameTaken: { name, excludingID in
                              // A clash is a DIFFERENT person with the same name. Excluding the session's own
                              // id is load-bearing: the base set auto-saves first, so a later commit of the
                              // same person (e.g. after an eyewear-variant pass) must not read its own record
                              // as a clash and refuse to persist — that left base+glasses people stuck at 10.
                              store.all().contains {
                                  $0.id != excludingID && $0.name.caseInsensitiveCompare(name) == .orderedSame
                              }
                          }) { person in
                // ATOMIC enrolment (migration 0036): LOCAL-WRITE-LAST. The local roster upsert is no
                // longer done optimistically up front — it now happens ONLY after the single
                // `enrol_person` RPC succeeds (inside `writeEnrolledPersonToBackend`). So a backend
                // failure leaves NO local entry AND no server state: the old lying half-state ("in My
                // Family" locally while the server holds a half-written, un-opted-in person) is
                // structurally impossible. The not-signed-in case (no account, no server to be atomic
                // with) still writes locally — see `writeEnrolledPersonToBackend`.
                writeEnrolledPersonToBackend(person)
            }
        }
        // The forced acknowledgment sheet. A single primary action ("I understand") records the current
        // version and proceeds into enrolment; a Cancel / swipe-dismiss does neither (no acknowledgment,
        // no enrolment).
        .sheet(isPresented: $showResponsibilitySheet) {
            ResponsibilityAcknowledgmentSheet(
                onAcknowledge: {
                    settings.acknowledgedResponsibilityVersion = ResponsibilityNote.version
                    showResponsibilitySheet = false
                    startEnrolment = true
                },
                onCancel: { showResponsibilitySheet = false }
            )
        }
        // Slice-2 confirmation: a calm, brief "Saved securely to your Click" once the backend
        // dual-write lands (embeddings sealed + opted into the Click). Plain founder-voice copy,
        // no colour-coding. An alert keeps it loud-enough-to-notice without a new banner surface.
        .alert("Saved securely to your Click",
               isPresented: $savedToClickConfirmation) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Their face stays encrypted — only your Click can recognise them, and the server can't read any of it.")
        }
        // Slice-2 fail-loud: a backend/crypto write error is surfaced (curated message), never
        // swallowed and never a silent local-only fallback. The person is still in the local roster
        // (the dual-write's local half ran), so the camera keeps working — but we say plainly that
        // the secure backend copy did NOT save.
        .alert("Couldn't save to your Click",
               isPresented: Binding(get: { backendWriteFailure != nil },
                                    set: { if !$0 { backendWriteFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(backendWriteFailure ?? "")
        }
        // Fail-loud for a roster DELETE that didn't persist (same alert machinery as the save path):
        // we say plainly the person was NOT removed, so the user never believes a delete landed when
        // it didn't. `reload()` (run in the .onDelete catch) has already re-synced the list to the
        // store's truth, so the row reflects reality behind this alert.
        .alert("Couldn't remove this person",
               isPresented: Binding(get: { deleteFailure != nil },
                                    set: { if !$0 { deleteFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteFailure ?? "")
        }
        // (item 7) The Slice-4 import's confirm dialog and result alert were removed with the affordance.
    }

    private func reload() {
        people = store.all()
        onChange()
        // #473: a reinstall wipes the LOCAL roster, so `store.all()` can come back empty even though the
        // person + their embeddings are intact on the server. Re-merge the owner's SERVER persons so a
        // wiped person REAPPEARS in "My Family" (and stays recognised). Fail-soft inside the merge.
        Task { await mergeServerPeople() }
    }

    /// The honest label for a server-sourced person whose name could not be resolved (server decrypt
    /// failed AND no local roster name to fall back to — rare post-reinstall edge). Never a blank.
    private static let cloudPersonNamePlaceholder = "Your person"

    /// #473 — ROW survival, NOW WITH CAPTURES. Merge the owner's SERVER persons (`fetch_my_persons`,
    /// guardianship-gated) into the list so a reinstall (which wipes the local roster) can't blank "My
    /// Family". A person already in the LOCAL roster keeps their full local detail (captures, score,
    /// breakdown). A person present on the server but ABSENT locally has their CAPTURES rebuilt from the
    /// server too (`OwnerFamilyRoster`): the owner holds the family Click's group key, so the embedding
    /// blobs decrypt locally and reconstruct into real `QualityCapture`s — so the row shows the NORMAL
    /// "N captures on file" count (the count is exact; the per-capture score reads "--" because the local
    /// quality detail is genuinely gone). Only a person whose captures could NOT be rebuilt (no family
    /// Click, a decrypt failure, or a fail-closed roster miss) falls back to the CLOUD-ONLY "synced ·
    /// recognised here" row with no count — `cloudOnlyIDs` holds exactly that residual set. The name comes
    /// from the durable `ServerBackedNameSource` either way. The person is still recognised on this device
    /// regardless (recognition rebuilds from the server independently of this list). FAIL-SOFT throughout:
    /// not signed in, or any transport/decrypt blip, keeps the local-only list and never blanks it; the
    /// capture rebuild returning empty simply leaves those persons in the synced/empty state.
    ///
    /// This is the My Family DISPLAY only — the camera's recognition roster is untouched (it comes from
    /// `BackendRosterProvider.currentRoster`, not from this list).
    @MainActor
    private func mergeServerPeople() async {
        guard session.accountID != nil else { return }   // not signed in → no server to source from
        let serverNames = ServerBackedNameSource()
        await serverNames.refresh()                       // one server round-trip populates rows + names
        let rows = serverNames.ownedPersons()
        guard !rows.isEmpty else { return }               // nothing on the server (or refresh failed) → keep local
        let names = serverNames.nameByID()
        // Rebuild the owner's family persons' CAPTURES from the server (fail-soft → empty map). Keyed by
        // person id so each cloud row can claim its real captures; a person absent here gets the
        // synced/empty fallback below.
        let reconstructed = await OwnerFamilyRoster.reconstructedFamilyPersons()
        let local = store.all()
        let localIDs = Set(local.map(\.id))
        var cloud: [EnrolledPerson] = []
        var synced: Set<UUID> = []
        var serverSourced: Set<UUID> = []
        // SKIP tombstoned ids (the resurrection guard): this LEGACY heal must respect the same durable
        // deletion tombstone the authority's rehydrate does — otherwise a person whose server purge failed
        // (e.g. offline) would visually reappear in My Family on the next reload. `!roster.isTombstoned`
        // is the only change to this merge; a non-tombstoned reinstall-gap person reappears exactly as before.
        for row in rows where !localIDs.contains(row.personID) && !roster.isTombstoned(row.personID) {
            let name = names[row.personID] ?? Self.cloudPersonNamePlaceholder
            serverSourced.insert(row.personID)   // no local record → swipe-delete skips it (rebuilt or not)
            if let rebuilt = reconstructed[row.personID], !rebuilt.captures.isEmpty {
                // Real captures rebuilt from the server → the NORMAL capture-count row (name + "N captures
                // on file"). Keep the durable server NAME (the reconstruction used a placeholder name).
                cloud.append(EnrolledPerson(id: row.personID, name: name, captures: rebuilt.captures))
            } else {
                // No rebuildable captures → the honest cloud-only "synced · recognised here" row, no count.
                cloud.append(EnrolledPerson(id: row.personID, name: name, captures: []))
                synced.insert(row.personID)
            }
        }
        people = local + cloud
        cloudOnlyIDs = synced
        serverSourcedIDs = serverSourced
    }

    /// ATOMIC enrolment (migration 0036) — LOCAL-WRITE-LAST. Run the single transactional
    /// `enrol_person` backend write FIRST; write the local roster ONLY after it succeeds, then
    /// surface the "Saved securely to your Click" confirmation. The phone owns the person id
    /// (migration 0013), so the local roster record and the backend records share one id — there is
    /// nothing to reconcile. Fail-loud: any backend/crypto error is shown in a curated alert (full
    /// error logged privately) and writes NOTHING locally — so a failure can never leave the lying
    /// "in My Family" half-state the old optimistic-local-write produced.
    ///
    /// NOT-SIGNED-IN case: with no session there is no Click to write to, so the backend write is
    /// skipped — and enrolment stays LOCAL-ONLY (the honest "not signed in yet" state; Slice 1
    /// provisions the Click on sign-in, the camera still works off the local roster). There is no
    /// server to be atomic with, so the local upsert is the only correct write — it happens here.
    private func writeEnrolledPersonToBackend(_ person: EnrolledPerson) {
        // Not signed in → no backend to be atomic with → write locally (local-only enrolment).
        guard let accountID = session.accountID else {
            persistEnrolledPersonLocally(person)
            return
        }
        Task {
            do {
                let result = try await enrolmentWriter.write(
                    person: person,
                    accountID: accountID,
                    modelVersion: Backend.embedderModelVersion)
                // SERVER SUCCEEDED — now (and only now) write the local roster (local-write-last).
                // The phone owns the id, so the local record and the backend records already agree
                // on person.id (== result.serverPersonID); there is nothing to reconcile.
                await MainActor.run { persistEnrolledPersonLocally(person) }
                // Sync the CURRENT display name to the server too. `enrol_person` stamps the name on
                // its fire-once write, so a name edited on the review screen after the first save
                // would otherwise never reach the backend. This is idempotent and runs on each
                // auto-save. Fail-soft + logged inside `syncDisplayName` — never blocks enrolment.
                await enrolmentWriter.syncDisplayName(personID: result.serverPersonID, displayName: person.name, accountID: accountID)
                await MainActor.run {
                    reload()
                    // Confirm ONCE per session: only the call that actually wrote shows the banner,
                    // so the repeated auto-saves (review / Next / leave) don't re-flash it.
                    if result.newlyWritten { savedToClickConfirmation = true }
                }
            } catch {
                // Fail loud — surface a curated message; never swallow, never silently fall back to
                // a local-only write without telling the user. Crucially, NOTHING is written locally
                // on failure (local-write-last), so there is no half-state. The full technical error
                // is logged privately.
                let message = AuthDiagnostics.userFacingMessage(for: error, context: .provisioning)
                await MainActor.run { backendWriteFailure = message }
            }
        }
    }

    /// Write the just-enrolled person to the LOCAL roster (the camera's recognition source this
    /// slice) and refresh the list. Idempotent: enrolment auto-saves on every trigger (leave /
    /// completion / Next) under one stable id, so repeated commits update the one record. With
    /// atomic enrolment this runs ONLY after the backend `enrol_person` succeeds (or, when not
    /// signed in, as the sole local-only write) — never optimistically before the server is known
    /// to have committed.
    ///
    /// ITEM 2: routes the write through the SHARED `RosterAuthority` (not `store.upsert` directly),
    /// exactly as the #504 delete fix routed delete through it. `roster.upsert` forwards to the same
    /// owned store (so recognition stays byte-identical — `model.store` IS `authority.store`) and then
    /// re-reads the store to re-publish `roster.people`. Without this, a person enrolled mid-session
    /// never appeared in the Clicks opt-in picker (which binds `RosterAuthority.people`) until a
    /// restart re-seeded the publisher from disk. `reload()` still refreshes THIS view's local
    /// `people` array + fires `onChange`.
    private func persistEnrolledPersonLocally(_ person: EnrolledPerson) {
        try? roster.upsert(person)
        reload()
    }

    /// Item 4: the per-person Click-exposure pills. For each REAL Click this person is opted into, a
    /// pill (in / pending). When they're in no real Click, a calm "Only in My Family" note — they're
    /// recognised at home and nowhere shared. No pill for the family Click (the exposure read excludes
    /// it). The empty note shows only once the read has resolved, so it doesn't flash before the first
    /// load.
    ///
    /// K7: `showsAdmin` is deliberately omitted here — My Family's pills show Click membership only, never
    /// an admin marker (the ExposurePill component itself is unchanged and still renders the admin badge
    /// on the Clicks-hub row-side usage, where it remains meaningful).
    @ViewBuilder private func clickExposurePills(forPerson personID: UUID) -> some View {
        let clicks = exposure.clicks(forPerson: personID)
        if clicks.isEmpty {
            if exposure.hasLoaded {
                ExposureEmptyNote(text: "Only in My Family")
            }
        } else {
            ExposurePillWrap {
                ForEach(clicks) { row in
                    // The Click name is E2EE at rest (migration 0023); the model resolves it on-device
                    // (decrypt under the held group key, else the non-PII placeholder — never a leaked
                    // real name for a Click the caller isn't a member of).
                    ExposurePill(label: exposure.clickDisplayName(forClickID: row.clickID),
                                 status: row.optinState == .approved ? .in : .pending)
                }
            }
        }
    }

    /// The row's aggregate-score label: the person's mean scored-capture quality rendered as a 0-100
    /// integer, or "--" when no capture carries a real score (all `-1` unknown/legacy sentinels, or none).
    /// Formatting only — the pure mean (with the sentinel excluded) lives on `EnrolledPerson`.
    private static func aggregateScoreLabel(_ person: EnrolledPerson) -> String {
        guard let mean = person.averageCaptureScore else { return "--" }
        return String(Int((mean * 100).rounded()))
    }

    /// Debug affordance: serialises ALL of the person's pose templates (each a 512-Float array) to a
    /// bare JSON array-of-arrays on the clipboard, matching the format `DevEmbedding` reads in the test
    /// bench. The bench matches a face against the MAX similarity over these, like the real `Matcher`.
    /// Not part of the product surface — it exists to populate the bench fixture.
    private func copyEmbeddingToClipboard(_ person: EnrolledPerson) {
        guard !person.captures.isEmpty else { return }
        let allTemplates = person.captures.map { $0.embedding.values }   // [[Float]], one per pose
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(allTemplates),
              let json = String(data: data, encoding: .utf8) else { return }
        UIPasteboard.general.string = json
    }
}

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
    // reads it is itself compiled out of release via MYCLICK_DEVELOPER, so a public build never touches it.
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
    @State private var editedName: String
    @FocusState private var nameFocused: Bool
    /// Measured rendered width of the person-name text, so its dashed underline HUGS the name (item 3)
    /// rather than spanning a fixed width that overshoots a short name. Seeded small-but-non-zero so the
    /// dash never collapses before the first measurement; tracks the live text after.
    @State private var nameUnderlineWidth: CGFloat = 80

    /// The inline-editable name of the SELECTED variant look (item 53: a named look is renamed in place,
    /// no blank form, no Save button). Empty/unused for the bare base set, which carries no name. Seeded
    /// from the selection and committed when its field loses focus, via `RosterStore.renameVariant`.
    @State private var editedLookName: String = ""
    @FocusState private var lookNameFocused: Bool
    /// Measured rendered width of the LOOK-name text — its OWN state (distinct from `nameUnderlineWidth`)
    /// so the two dashes never share a width when both fields are on screen at once (item 3).
    @State private var lookNameUnderlineWidth: CGFloat = 80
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
    /// The remove-taught confirmation (destructive, honest wording) on the expanded two-up.
    @State private var confirmRemoveTaught = false
    /// A FAILED taught-look removal, surfaced loudly (never silently): nil = no failure pending.
    @State private var removeFailure: String?
    /// The "Remove this look" confirmation (item B) — prune the SELECTED named variant set whole, keeping
    /// the bare set and every other look. Shown only for a variant set; never for the protected bare base.
    @State private var confirmRemoveLook = false
    /// A FAILED look removal, surfaced loudly (never silently): nil = no failure pending. Distinct from
    /// `removeFailure` (the taught-seat removal) so the two destructive paths never cross wires.
    @State private var removeLookFailure: String?

    /// Everything the expanded-look sheet shows for one tapped constellation cell: the look's label, the
    /// set it belongs to, and up to two SEATS (PROTOCOL §4.7) — the enrolled sweep capture and the taught
    /// correction — each with its decrypted crop (nil when no sidecar is stored) and its capture date
    /// (nil = the pre-feature "date not recorded" sentinel, told honestly).
    private struct ExpandedCell: Identifiable {
        struct Seat {
            let captureID: UUID
            let sidecar: SidecarImage?
            let capturedAt: Date?
            /// The stored composite capture score (0...1; -1 = unknown), shown as the per-seat quality badge
            /// in the two-up so a contested cell surfaces BOTH scores (item 2).
            let score: Double
        }
        let id: UUID            // the front capture's id
        let pose: EnrolmentPose // the cell's look, so the two-up's "Re-take" can redo JUST this one (item 3)
        let poseLabel: String
        let setName: String
        let sweep: Seat?        // the enrolled sweep seat (nil for a taught-only cell)
        let taught: Seat?       // the taught correction seat (nil for a sweep-only cell)
    }

    init(person: EnrolledPerson, store: RosterStore, pipeline: RecognitionPipeline,
         onChange: @escaping () -> Void,
         enrolmentWriter: EnrolmentBackendWriter = Backend.enrolmentWriter) {
        _person = State(initialValue: person)
        self.store = store
        self.pipeline = pipeline
        self.onChange = onChange
        self.enrolmentWriter = enrolmentWriter
        _editedName = State(initialValue: person.name)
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
                cardChipRow
                    .padding(.vertical, 4)

                // Inline rename of the SELECTED named look (item 53). Shown only for a variant set — the
                // bare base set has no name. Dashed-underline edit, auto-persist on focus-out, no Save
                // button (house rule); a clash with another look fails loud below the field.
                if !selectedSet.isBase {
                    lookNameField
                }

                compassGrid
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
                    Button(role: .destructive) {
                        confirmRemoveLook = true
                    } label: {
                        Label("Remove this look", systemImage: "trash")
                    }
                    .accessibilityIdentifier("remove-this-look")
                }
            } header: {
                // K9: explicit header closure (matching the "Face" section above) so this legible-header
                // treatment covers the set title too — e.g. "Bare Looks".
                Text(Self.setTitle(for: selectedSet))
                    .onFrostedBackdrop(.header)
            }
            .cardSurface()

            Section {
                Button(role: .destructive) {
                    // Route through the authority so the removal ALSO purges the server (migration 0056) and
                    // refreshes the published people — not just the local store. The tombstone is recorded
                    // inside `delete` before the server call, so a purge failure still keeps the person out
                    // of the #473 heal. Fail-soft on the UI: dismiss regardless (the person IS gone locally
                    // + tombstoned); the loud server-error log + tombstone-backed retry cover a purge blip.
                    let personID = person.id
                    Task {
                        try? await roster.delete(personID)
                        onChange()
                        dismiss()
                    }
                } label: {
                    Label("Remove from roster", systemImage: "trash")
                }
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
                VStack(spacing: 2) {
                    TextField("Name", text: $editedName)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .fixedSize()
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .onSubmit { commitName() }
                        .measuresInlineNameWidth()
                    DashedUnderline().frame(width: nameUnderlineWidth)
                    if nameClashes {
                        Text("Another person already uses that name")
                            .font(.caption2).foregroundStyle(.red)
                    }
                }
                .onPreferenceChange(InlineNameWidthKey.self) { nameUnderlineWidth = max($0, 24) }
                .onChange(of: nameFocused) { _, focused in
                    if !focused { commitName() }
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
            expandedCellSheet(cell)
        }
        // REMOVE THIS LOOK confirm (item B): honest, founder-voice wording that names the shred and what
        // survives. The destructive button reads "Remove look"; Cancel is the safe default. The title/message
        // name the selected variant, its picture count, and that the bare set + other looks stay on the person.
        .confirmationDialog(removeLookDialogTitle,
                            isPresented: $confirmRemoveLook, titleVisibility: .visible) {
            Button("Remove look", role: .destructive) { removeSelectedLook() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(removeLookDialogMessage)
        }
        // A FAILED look removal fails loud (no silent fallback): the look is still on file and we say so.
        .alert("Couldn't remove this look",
               isPresented: Binding(get: { removeLookFailure != nil },
                                    set: { if !$0 { removeLookFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(removeLookFailure ?? "")
        }
    }

    // MARK: - Look-switcher chips (item 53)

    /// The look-switcher row: one chip per recorded set (the SHARED `SetChipRow`, fill/weight selection, no
    /// colour) followed by the dashed "Add a look" chip. ALWAYS shown — even for a single bare look, because
    /// the row carries the Add-a-look entry point and (the device root-cause) the old `count > 1` guard hid
    /// every chip for a one-look person, so the card showed no labels at all. The selected variant chip is
    /// itself inline-renamable (a named look minted with a default is renamed in place; the bare base set has
    /// no name to rename).
    private var cardChipRow: some View {
        // ONE compact, content-hugging, LEFT-aligned row directly under the "Bare looks" header. A
        // horizontal ScrollView so a person with many looks scrolls sideways instead of wrapping or
        // stretching; `.fixedSize(vertical:)` pins the row to the chips' intrinsic ~31pt height so the
        // Section can never gift it dead vertical space (the device "tall white block": the old
        // maxWidth:.infinity SetChipRow + an unconstrained dashed Capsule on the add chip stretched the
        // row to ~171pt and shoved the face array far down). No colour anywhere (house rule).
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                SetChipRow(variants: person.captureSets.map(\.variant),
                           selected: selectedSetVariant) { variant in
                    selectedSetVariant = variant
                }
                addALookChip
            }
            .padding(.vertical, 1)   // a hair of breathing room so the stroked chips aren't clipped
            // A little trailing content padding so the last chip ("+ Look") has breathing room from the
            // card's right inset instead of butting it; when the chips overflow this is the slack the
            // scroll rests against (Carl: the add chip ran off the right screen edge with two sets present).
            .padding(.trailing, 4)
        }
        // CLIP to the row's own bounds so the dashed add chip — and any future overflow — can never bleed
        // past the card's content width to the screen edge: when the chips exceed the width the ScrollView
        // scrolls sideways (the whole point) instead of spilling. `.scrollClipDisabled(false)` makes the
        // clip explicit even where an ancestor List would otherwise let cell content extend to the edge.
        .scrollClipDisabled(false)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("look-switcher")
    }

    /// The dashed "Add a look" chip — the NEW entry point to enrol an additional look/variant for this
    /// person (Carl: "I don't have any way to register different looks at this point"). Tapping it mints a
    /// sensible default look name (never a blank form, house rule), selects it, and pushes straight into the
    /// scoped enrolment sweep for that new variant. The bare set and any existing variants ride untouched;
    /// once captured the new look appears as its own chip, renamable inline.
    private var addALookChip: some View {
        Button {
            Haptics.tap()
            newLookName = Self.defaultNewLookName(existing: person.eyewearVariants)
            startAddALook = true
        } label: {
            // Compact: a "+" plus the single word "Look" (Carl: the longer "Add a look" ran the chip off
            // the right screen edge with two sets present), monochrome (the system-accent blue the plain
            // SF Symbol rendered with is a colour-coding violation — state/affordance reads via the dashed
            // stroke alone). The accessibility label below stays the descriptive "Add a look". `.fixedSize()`
            // pins the chip to its intrinsic size so its dashed Capsule can never be stretched to the Section
            // row height (the tall-block cause).
            Label("Look", systemImage: "plus")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize()
                .padding(.vertical, 6).padding(.horizontal, 12)
                .overlay(
                    Capsule().stroke(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        .foregroundStyle(.secondary)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("add-a-look")
        .accessibilityLabel("Add a look")
    }

    /// A sensible default name for a freshly-added look, never colliding with a variant the person already
    /// carries (so the mint never fails the store's clash guard). "New look", then "New look 2", "New look
    /// 3", ... — the user renames it inline on the chip afterward.
    private static func defaultNewLookName(existing: [String]) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        let base = "New look"
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while taken.contains("\(base.lowercased()) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// The inline rename field for the selected named look (item 53): the look's name under a dashed
    /// underline, committed when focus leaves (no Save button). A clash with another look fails loud.
    private var lookNameField: some View {
        VStack(alignment: .leading, spacing: 4) {
            // `.fixedSize()` + `.measuresInlineNameWidth()` make the dash HUG the look name (item 3)
            // instead of a fixed 160pt that overshot a short name. Its OWN width state so it never
            // borrows the wider person-name field's measurement (both can be on screen at once).
            TextField("Look name", text: $editedLookName)
                .font(.subheadline)
                .fixedSize()
                .focused($lookNameFocused)
                .submitLabel(.done)
                .onSubmit { commitLookName() }
                .accessibilityIdentifier("look-name-field")
                .measuresInlineNameWidth()
            DashedUnderline().frame(width: lookNameUnderlineWidth)
            if let lookRenameFailure {
                Text(lookRenameFailure).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: lookNameFocused) { _, focused in
            if !focused { commitLookName() }
        }
        // Track the rendered look-name width so the dash hugs it; floor it so the dash never vanishes.
        .onPreferenceChange(InlineNameWidthKey.self) { lookNameUnderlineWidth = max($0, 24) }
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

    // MARK: - The compass pose-grid (item 53; CompassGrid law shared with the review grid)

    /// The fixed 3x3 compass for the SELECTED set: Front dead-centre, every other look in its geometric cell
    /// (`CompassGrid`), well-sized crops, NEVER re-flowing. An uncaptured or irrelevant look renders greyed
    /// in its own slot. Laid out row-major (the law's reading order) over a three-column grid so the slots
    /// land exactly where the law places them.
    private var compassGrid: some View {
        // STORED-CROP placement (#287): iterate the L/R-mirrored ordering so each true-orientation crop lands
        // in the cell matching its real gaze (an up-right look sits top-LEFT). The crop, its embedding, and its
        // stored pose label are unchanged — only the on-screen cell position is flipped, and only here on the
        // stored-crop surfaces. Each cell still binds to the SAME pose whose crop it shows, so a tap to re-take
        // targets exactly the look displayed (the flip moves the crop and its retake-target together).
        VStack(spacing: Self.compassSpacing) {
            LazyVGrid(columns: Self.compassColumns, spacing: Self.compassSpacing) {
                ForEach(CompassGrid.orderedCellPosesMirrored) { pose in
                    compassCell(pose: pose, set: selectedSet)
                }
            }
            // The frontal smile's DEDICATED tile, row 4 centre — directly below the 3x3 (its own tile per
            // CompassGrid, never co-resident with the centre). Centre-column, so the #287 L/R mirror is a no-op
            // on it; it sits centre here exactly as it does on the live + review grids. Same per-tile recapture
            // tap as every other cell.
            HStack {
                Spacer()
                compassCell(pose: CompassGrid.smilePose, set: selectedSet)
                    .frame(width: Self.compassCellSide)
                Spacer()
            }
        }
    }

    /// One compass cell, well-sized, state carried by shape/fill alone — no colour (house rule):
    ///   - CONTESTED (both §4.7 seats held): the enrolled sweep crop in front, the taught crop peeking
    ///     behind it (the #219 stacked peek, kept INSIDE the grid). Tap -> the two-up.
    ///   - CAPTURED (one seat): the stored crop. The frontal `smile` is no longer peeked behind the centre —
    ///     it owns its own dedicated row-4-centre tile (`CompassGrid.smilePose`), drawn beneath the 3x3. Tap
    ///     -> per-tile recapture.
    ///   - GREYED (uncaptured / irrelevant): a dimmed dashed placeholder in its correct slot, so the grid
    ///     never re-flows. A tap re-records the set so the look can be filled.
    @ViewBuilder
    private func compassCell(pose: EnrolmentPose, set: EnrolledPerson.CaptureSet) -> some View {
        let sweep = PersonCardModel.seatCapture(in: person.captures, pose: pose.name,
                                                variant: set.variant, isCorrection: false)
        let taught = PersonCardModel.seatCapture(in: person.captures, pose: pose.name,
                                                 variant: set.variant, isCorrection: true)
        Group {
            if let sweep, let taught {
                // CONTESTED CELL: the sweep is the face of the cell, the taught look's card edge behind it
                // is the depth cue (#219 stacked peek, inside the grid). Tap -> the two-up.
                Button {
                    expandedCell = ExpandedCell(id: sweep.id,
                                                pose: pose,
                                                poseLabel: pose.label,
                                                setName: set.isBase ? "bare" : set.variant!,
                                                sweep: seat(for: sweep),
                                                taught: seat(for: taught))
                } label: {
                    ZStack {
                        seatCard(for: taught, pose: pose, side: Self.compassCellSide).offset(x: 5, y: 5)
                        seatCard(for: sweep, pose: pose, side: Self.compassCellSide)
                    }
                    // The collapsed contested tile shows the SEATED (front) sweep capture, so its badge is the
                    // sweep's score (item 2); the two-up shows BOTH seats' scores. Sized to the front card.
                    .overlay(alignment: .bottomTrailing) {
                        scoreBadge(sweep.score).frame(width: Self.compassCellSide, alignment: .bottomTrailing)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(pose.label): enrolled look with a taught look behind it. Tap to see both.")
            } else if let solo = sweep ?? taught, let sidecar = crops[solo.id] {
                // CAPTURED CELL: one tap re-takes just this look (per-tile recapture, item 53). The frontal
                // smile has its own row-4-centre tile now, so the centre no longer peeks it behind Front.
                Button {
                    recaptureTile(pose)
                } label: {
                    ZStack {
                        cropCard(sidecar, side: Self.compassCellSide)
                    }
                    // This look's stored quality score (item 2), the SAME neutral badge the in-session review's
                    // ReviewThumb shows — small black capsule, white monospaced 0-100, no colour scale.
                    .overlay(alignment: .bottomTrailing) {
                        scoreBadge(solo.score).frame(width: Self.compassCellSide, alignment: .bottomTrailing)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(pose.label) look. Tap to re-record this look's set.")
            } else {
                // GREYED CELL: the look isn't on file for this set. A dimmed dashed placeholder in its own
                // slot (no re-flow); a tap re-records the set so the look can be captured.
                Button {
                    recaptureTile(pose)
                } label: {
                    dashedCell(pose: pose, side: Self.compassCellSide)
                        .opacity(Self.greyedCellOpacity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(pose.label): not captured yet. Tap to re-record this look's set.")
            }
        }
        .accessibilityIdentifier(Self.tileIdentifier(pose: pose))
    }

    /// Per-tile recapture (item 53, the data-loss fix): target the tapped look and push the recapture for the
    /// selected set. The non-nil `recaptureTargetPose` routes the destination's `EnrolmentView` into
    /// `seedSingleLookRecapture`, which seeds the set complete and re-records ONLY this look — every other
    /// look in the set and every other set survive untouched (no whole-set overwrite, no data loss). DISTINCT
    /// from the whole-set "Recapture <set> looks" row, which clears the target to nil to redo them all.
    private func recaptureTile(_ pose: EnrolmentPose) {
        Haptics.tap()
        recaptureTargetPose = pose
        startScopedRecapture = true
    }

    /// The stable accessibility identifier for a compass tile, naming its pose and the slot it is ACTUALLY
    /// drawn in so a rig can frame-grab the compass and real-tap a specific cell (e.g. "compass-tile-left-r1c2").
    /// Uses the L/R-mirrored slot (#287) because this stored-crop grid places each true-orientation crop in its
    /// mirrored cell — the identifier names where the tile really sits, not the un-flipped geometric slot.
    private static func tileIdentifier(pose: EnrolmentPose) -> String {
        let slot = CompassGrid.mirroredSlot(for: pose)
        return "compass-tile-\(pose.name)-r\(slot.row)c\(slot.col)"
    }

    /// The compass layout knobs (named constants, no magic numbers): three flexible columns, a well-sized
    /// cell (the rejected ring used 52pt icons; the compass cells are larger and square), and the dim a
    /// greyed (uncaptured) slot reads at so it stays visible in place without colour.
    private static let compassColumns = Array(repeating: GridItem(.flexible(), spacing: compassSpacing),
                                              count: 3)
    private static let compassSpacing: CGFloat = 12
    private static let compassCellSide: CGFloat = 92
    private static let greyedCellOpacity: Double = 0.4

    /// The capture holding one SEAT of the cell, as the expanded sheet carries it: its id, its decrypted
    /// sidecar when one is stored, and its capture date (nil = the honest "date not recorded" sentinel).
    private func seat(for capture: QualityCapture?) -> ExpandedCell.Seat? {
        guard let capture else { return nil }
        return ExpandedCell.Seat(captureID: capture.id,
                                 sidecar: crops[capture.id],
                                 capturedAt: capture.hasKnownCaptureDate ? capture.capturedAt : nil,
                                 score: capture.score)
    }

    /// One card of a stacked (contested) cell: the seat's stored crop, or — when no crop is stored — an
    /// OPAQUE dashed card (opaque so the front card still occludes the one peeking behind it).
    @ViewBuilder
    private func seatCard(for capture: QualityCapture, pose: EnrolmentPose, side: CGFloat) -> some View {
        if let sidecar = crops[capture.id] {
            cropCard(sidecar, side: side)
        } else {
            dashedCell(pose: pose, side: side)
                .background(Color(.systemBackground),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    /// The standard crop card: the stored sidecar image clipped to the cell shape, neutral stroke. A
    /// wide masked sidecar (b2) carries a matcher rect, drawn as the shared dashed marker so even the
    /// small cell shows what recognition actually learned from; a legacy tight crop (nil rect) renders
    /// full-bleed with no marker, exactly as before.
    private func cropCard(_ sidecar: SidecarImage, side: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: sidecar.image, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
                .frame(width: side, height: side)
                .clipped()
            if let rect = sidecar.matcherRect {
                MatcherCropMarker(rect: rect,
                                  imageSize: CGSize(width: sidecar.image.width,
                                                    height: sidecar.image.height),
                                  displaySize: CGSize(width: side, height: side),
                                  fill: true)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.25), lineWidth: 1)
        )
    }

    /// The per-look QUALITY-SCORE badge (item 2), mirroring the in-session review's `ReviewThumb` badge
    /// EXACTLY so the same number reads the same on both surfaces: a small neutral capsule — white
    /// monospaced 0-100, black at ~55% opacity — with NO colour scale (house rule: state via weight/shape,
    /// never colour). The score is the stored `QualityCapture.score` (0...1) of the seated capture for this
    /// cell; an en dash stands in for the `-1` unknown/legacy sentinel. Display-only — the score was
    /// already persisted at capture time; nothing here computes or stores anything.
    private func scoreBadge(_ score: Double) -> some View {
        Text(Self.score100(score))
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(.black.opacity(0.55), in: Capsule())
            .padding(5)
    }

    /// A 0...1 score rendered as a 0-100 integer; "--" for the `-1` unknown/legacy sentinel
    /// (a capture migrated from the old unlabelled bag, or one Vision could not score). Mirrors
    /// `ReviewThumb.score100` so the two surfaces format the identical value identically.
    private static func score100(_ s: Double) -> String {
        guard s >= 0 else { return "--" }   // two ASCII hyphens for unknown (-1), matching ReviewThumb
        return String(Int((s * 100).rounded()))
    }

    /// An expanded sidecar picture, scaled to fit a `maxSide` square: the stored image with the shared
    /// dashed matcher-crop marker over it when a matcher rect is on file (a wide masked b2 sidecar). A
    /// legacy tight crop (nil rect) renders full-bleed with no marker, exactly as before. The frame is
    /// computed explicitly (not `scaledToFit` in a flexible frame) so the marker's display mapping is
    /// exact.
    private func sidecarPicture(_ sidecar: SidecarImage, maxSide: CGFloat,
                                cornerRadius: CGFloat) -> some View {
        let imageSize = CGSize(width: sidecar.image.width, height: sidecar.image.height)
        let scale = maxSide / max(imageSize.width, imageSize.height, 1)
        let display = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return ZStack(alignment: .topLeading) {
            Image(decorative: sidecar.image, scale: 1, orientation: .up)
                .resizable()
                .interpolation(.medium)
                .frame(width: display.width, height: display.height)
            if let rect = sidecar.matcherRect {
                MatcherCropMarker(rect: rect, imageSize: imageSize, displaySize: display, fill: false)
            }
        }
        .frame(width: display.width, height: display.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// The expanded look's honest stored-picture line. A wide masked sidecar names the dashed box as
    /// the learned crop and says plainly that everything around it is blurred; a legacy tight crop (or
    /// no stored picture) keeps the established exact-crop wording. Founder voice — plain, warm, honest.
    private func storedPictureCopy(for sidecar: SidecarImage?) -> String {
        if sidecar?.matcherRect != nil {
            return "The dashed box is what \(person.name)'s recognition learned from. The rest of the picture is blurred and kept only for context. It is stored encrypted on this phone only."
        }
        return "This is the exact crop \(person.name)'s recognition was learned from. It is stored encrypted on this phone only."
    }

    /// The dashed no-stored-crop affordance (pre-sidecar enrolment, or a never-filled cell).
    private func dashedCell(pose: EnrolmentPose, side: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                .foregroundStyle(.secondary)
            VStack(spacing: 2) {
                Image(systemName: pose.iconName).font(.footnote)
                Text(pose.label).font(.system(size: 8))
            }
            .foregroundStyle(.secondary)
        }
        .frame(width: side, height: side)
    }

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

    // MARK: - Expanded looks (solo + contested two-up; item 8)

    /// The expanded look for a tapped cell: the two-up when the cell is contested (both seats), the
    /// single large crop otherwise.
    @ViewBuilder
    private func expandedCellSheet(_ cell: ExpandedCell) -> some View {
        if let sweep = cell.sweep, let taught = cell.taught {
            contestedTwoUpSheet(cell, sweep: sweep, taught: taught)
        } else if let solo = cell.sweep ?? cell.taught {
            soloLookSheet(cell, seat: solo, isTaught: cell.sweep == nil)
        }
    }

    /// A date stated plainly in the established style ("11 June 2026"), or honestly absent.
    private static func plainDate(_ date: Date?) -> String? {
        date?.formatted(.dateTime.day().month(.wide).year())
    }

    /// The expanded SOLO look: the stored crop large, the look + set named, and the provenance stated
    /// plainly — "Captured 11 June 2026" for an enrolled sweep capture, "Taught from a photo · 11 June
    /// 2026" for a correction that filled an empty cell (its taught provenance shows here, on expand) —
    /// or honestly "date not recorded" for a pre-feature capture. The set's recapture affordance lives
    /// directly under the constellation on the list.
    private func soloLookSheet(_ cell: ExpandedCell, seat: ExpandedCell.Seat, isTaught: Bool) -> some View {
        VStack(spacing: 16) {
            Text("\(cell.setName.capitalized) — \(cell.poseLabel.lowercased())")
                .font(.headline)
                .padding(.top, 20)

            if let sidecar = seat.sidecar {
                sidecarPicture(sidecar, maxSide: 280, cornerRadius: 16)
                    // The expanded look's stored quality score (item 2), same neutral badge as the tile.
                    .overlay(alignment: .bottomTrailing) { scoreBadge(seat.score) }
            }

            Text(provenanceLine(isTaught: isTaught, capturedAt: seat.capturedAt))
                .font(.footnote)
                .foregroundStyle(.secondary)

            Text(storedPictureCopy(for: seat.sidecar))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button("Close") { expandedCell = nil }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
        }
        .presentationDetents([.medium])
    }

    /// The solo look's provenance line: enrolled sweep captures keep the established "Captured ..." copy;
    /// a taught capture names its provenance ("Taught from a photo · ..."), the unknown date told honestly.
    private func provenanceLine(isTaught: Bool, capturedAt: Date?) -> String {
        if isTaught {
            return "Taught from a photo · \(Self.plainDate(capturedAt) ?? "date not recorded")"
        }
        return Self.plainDate(capturedAt).map { "Captured \($0)" } ?? "Capture date not recorded"
    }

    /// The expanded CONTESTED cell (item 8): both seats side by side — the enrolled sweep capture and the
    /// taught correction, each with its provenance and date — with per-picture actions: Re-take under the
    /// sweep (re-records that pose via the selected set's scoped recapture) and Remove under the taught
    /// picture (destructive, confirmed, crypto-shreds the crop with the capture). Honest copy throughout;
    /// a failed removal is surfaced loudly, never swallowed.
    private func contestedTwoUpSheet(_ cell: ExpandedCell,
                                     sweep: ExpandedCell.Seat,
                                     taught: ExpandedCell.Seat) -> some View {
        VStack(spacing: 16) {
            Text("\(cell.setName.capitalized) — \(cell.poseLabel.lowercased())")
                .font(.headline)
                .padding(.top, 20)

            Text("This look has two pictures on file: the one recorded at enrolment and the one you taught from a photo. Recognition uses both.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            HStack(alignment: .top, spacing: 20) {
                seatColumn(seat: sweep,
                           caption: "Enrolled · \(Self.plainDate(sweep.capturedAt) ?? "date not recorded")") {
                    // Re-take redoes JUST this one look (item 3): pre-target this cell's pose so the deferred
                    // recapture seeds the set complete and hunts only it — every other look and set survive.
                    Button {
                        recaptureTargetPose = cell.pose
                        pendingRecapture = true
                        expandedCell = nil
                    } label: {
                        Label("Re-take", systemImage: "arrow.triangle.2.circlepath.camera")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                }
                seatColumn(seat: taught,
                           caption: "Taught · \(Self.plainDate(taught.capturedAt) ?? "date not recorded")") {
                    Button(role: .destructive) {
                        confirmRemoveTaught = true
                    } label: {
                        Label("Remove", systemImage: "trash")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 24)

            Button("Close") { expandedCell = nil }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
        }
        .presentationDetents([.medium])
        .confirmationDialog("Remove this taught look? Its picture is deleted.",
                            isPresented: $confirmRemoveTaught, titleVisibility: .visible) {
            Button("Remove taught look", role: .destructive) {
                removeTaughtCapture(taught)
            }
            Button("Cancel", role: .cancel) {}
        }
        // A FAILED removal fails loud (no silent fallback): the look is still on file and we say so.
        .alert("Couldn't remove this look",
               isPresented: Binding(get: { removeFailure != nil },
                                    set: { if !$0 { removeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(removeFailure ?? "")
        }
    }

    /// One column of the two-up: the seat's picture (or an honest "no stored picture" placeholder), its
    /// provenance caption, and its per-picture action beneath.
    private func seatColumn(seat: ExpandedCell.Seat, caption: String,
                            @ViewBuilder action: () -> some View) -> some View {
        VStack(spacing: 8) {
            Group {
                if let sidecar = seat.sidecar {
                    sidecarPicture(sidecar, maxSide: 130, cornerRadius: 12)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        .foregroundStyle(.secondary)
                        .frame(width: 130, height: 130)
                        .overlay(
                            Text("No stored picture")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        )
                }
            }
            // Both seats' scores show here (item 2): the contested two-up surfaces the sweep's AND the taught
            // capture's quality, each on the same neutral badge the collapsed tile and the review grid use.
            .overlay(alignment: .bottomTrailing) { scoreBadge(seat.score) }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
            action()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Remove this look (item B: prune a whole named-variant set, keep the bare set + other looks)

    /// The confirm title for "Remove this look", naming the selected variant in the founder voice, e.g.
    /// "Remove the Glasses look?". Capitalised to read as the named look. Empty-safe (the row is only shown
    /// for a variant set, so `selectedSet.variant` is non-nil there; this falls back gracefully regardless).
    private var removeLookDialogTitle: String {
        guard let variant = selectedSet.variant else { return "Remove this look?" }
        return "Remove the \(variant.capitalized) look?"
    }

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
        guard let accountID = session.accountID else { return }
        Task { await enrolmentWriter.syncDisplayName(personID: personID, displayName: trimmed, accountID: accountID) }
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

/// The forced biometric-responsibility acknowledgment, shown before the first enrolment and again whenever
/// the note wording materially changes (versioned via `ResponsibilityNote.version`). It shows the full
/// wording (option C) and a single primary action. Plain, firm-but-warm copy in the founder voice — no
/// colour-coding, no warning iconography, no emojis (house rules). Acknowledging is the only path that
/// proceeds; Cancel or a swipe-dismiss records nothing.
struct ResponsibilityAcknowledgmentSheet: View {
    let onAcknowledge: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Before you enrol")
                        .font(.title2).fontWeight(.semibold)
                    Text(ResponsibilityNote.fullText)
                        .font(.body)
                    Spacer(minLength: 8)
                    Button(action: onAcknowledge) {
                        Text("I understand")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
    }
}
