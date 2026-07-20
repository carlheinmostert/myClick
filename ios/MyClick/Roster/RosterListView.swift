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
    // stack. A CONFIRMED removal routes through THIS (not `store.delete` directly) so the delete (1) purges
    // the SERVER too (migration 0056) — without it the #473 heal resurrected the person on next launch —
    // and (2) refreshes the published `people` immediately (#504). The `store` handed in is the authority's
    // OWN store, so the local removal is byte-identical; the authority just adds the server purge + tombstone.
    // The swipe itself never reaches this — it only arms the inline confirm banner (X45).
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
    // A FAILED LOCAL roster write after enrolment, surfaced LOUDLY. Distinct from
    // `backendWriteFailure` because the state it describes is the exact opposite: the person IS in
    // the Click (the server write already succeeded) but did NOT land on this phone, so the camera
    // will not recognise them here. Previously a `try? roster.upsert(person)` — a swallowed throw
    // that told the user their enrolment had saved when the store had refused the write (a
    // present-but-undecryptable roster, a locked Keychain, a full disk). nil = no failure.
    @State private var localWriteFailure: String?
    // A FAILED roster DELETE (the local store's disk write or sidecar shred threw), surfaced LOUDLY
    // (never swallowed by a `try?`): leaving it silent would let the in-memory and on-disk roster
    // diverge — the row looks gone but the person is still on disk (or vice-versa). nil = no failure.
    // On a failure we also `reload()` so the list re-reads the store's truth and the row never stays
    // visually removed when the person was not actually persisted as deleted.
    @State private var deleteFailure: String?

    // X45 — a swipe-ARMED removal awaiting its deliberate second confirm. The swipe no longer purges
    // anything; it only sets this, which reveals the inline confirm banner at the top of the list.
    // Cleared by the confirm, by Cancel, and by the banner's window expiring. nil = nothing armed.
    @State private var pendingRemoval: RosterRemoval.Pending?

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
            // Two things sit above the people list, and the order between them is deliberate: the removal
            // banner is TRANSIENT (it exists only while a swipe is armed and answers a gesture the user
            // just made), so it takes the topmost slot where the consequence is unmissable. The co-guardian
            // queue is AMBIENT — it keeps the top of the persistent content, which is what the inline-queue
            // doctrine asks for, and simply shifts down for the few seconds an arm is live.

            // X45 — REMOVING A PERSON confirms INLINE (no modal popup): the swipe on a row is the ARM,
            // this in-place banner is the deliberate second confirm. Same shape as the last-place delete
            // in PlacesSubpageView — one arm gesture, one banner, honest consequence copy, a countdown
            // that auto-cancels. Nothing is purged until the confirm here is tapped.
            if let pending = pendingRemoval {
                Section {
                    InlineConfirmBanner(
                        message: RosterRemoval.confirmMessage,
                        confirmTitle: RosterRemoval.confirmTitle(for: pending),
                        confirmSystemImage: "trash",
                        cancelTitle: RosterRemoval.cancelTitle,
                        accessibilityID: "remove-person",
                        onConfirm: {
                            pendingRemoval = nil
                            // Route through the authority so the delete ALSO purges the server
                            // (migration 0056) and refreshes the published people — not just the local
                            // store. Fail loud, never `try?`: `purge` hands back the user-facing line for
                            // a delete that didn't land (a disk-write or sidecar-shred error in the store,
                            // OR a failed server purge) and nil when it did, so the alert below shows only
                            // on a real failure. `reload()` re-reads the store's truth on BOTH outcomes,
                            // so the row disappears exactly when the person actually did.
                            Task {
                                deleteFailure = await RosterRemoval.purge(pending.id) {
                                    try await roster.delete($0)
                                }
                                reload()
                            }
                        },
                        onCancel: { pendingRemoval = nil })
                        // Key the banner on WHO is armed. The banner owns its countdown in a `.task`,
                        // which restarts only when the view's identity changes — so without this, swiping
                        // a second person while the first is still armed would re-label the banner but let
                        // it keep the FIRST arm's remaining window (and expire on the first one's clock).
                        // Fail-safe either way (expiry disarms, it never fires), but each arm deserves its
                        // own full window.
                        .id(pending.id)
                }
                .cardSurface()
            }

            // CO-GUARDIAN REQUESTS (#339) — the canonical guardian's accept inbox, inline at the TOP of
            // My Family (the inline-queue doctrine in `PendingQueuesSection`: an approval queue renders
            // above the list holding the records it decides about, and the count badges the call-site row
            // — here the hub's My Family row, via `ActionableCountsModel.coGuardianRequests`). The records
            // are the caller's own children, which is exactly what this list is. Renders only when a
            // second guardian has actually asked (zero requests adds no noise). Accepting shares the one
            // existing record rather than letting a duplicate be made.
            //
            // This is the ONLY mount. It previously hung off `ClicksListView` — the standalone
            // manage-Clicks screen `MyClicksHubView` retired — so a request could be SENT with no way to
            // accept it, breaking the two-sided consent flow end to end. `CoGuardianInboxPlacementTests`
            // fails if it is ever orphaned again.
            //
            // `childName` resolves the child from THIS view's own people list: the caller guards them, so
            // the row can name who the request is about instead of showing a bare id stub. Fail-closed to
            // the stub inside the section when a person isn't placeable. `onChanged` runs the same
            // `reload()` an enrolment does, which also fires `onChange()` — that is what refreshes the
            // hub's owed counts (and so the family-row badge) after an accept or decline.
            GuardianshipRequestsSection(
                childName: { personID in people.first { $0.id == personID }?.name },
                onChanged: { reload() })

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
                    // X45 — THE SWIPE ARMS, IT DOES NOT DELETE. Removing a person purges them everywhere
                    // (local record + sidecar shred + the server's wraps, embeddings, opt-ins,
                    // guardianships and stream-blob subjects, migration 0056) and it is forward-only —
                    // far too irreversible to fire off one swipe with no warning, which is exactly what
                    // this lane used to do. It now only SNAPSHOTS who was swiped into `pendingRemoval`,
                    // revealing the inline confirm banner at the top of the list; the purge itself lives
                    // there, behind the deliberate second tap. The swipe affordance STAYS alongside the
                    // explicit "Remove from roster" button on the person screen — both gated, neither
                    // replaced (house rule: keep swipe as a secondary).
                    //
                    // A per-row `.swipeActions` lane, matching the Places list — NOT the old `.onDelete`.
                    // That matters now that the swipe only arms: `.onDelete` animates the row OUT and
                    // leaves the data source to remove it, so a row that is merely ARMED would visibly
                    // vanish and read as "deleted" — the precise lie this gate exists to prevent. A
                    // `.swipeActions` button closes the lane and leaves the row in place, which is the
                    // honest rendering of "armed, not gone". A SERVER-SOURCED row (#473) has no local
                    // record to delete, so `requestRemoval` arms nothing (nil) — the correct no-op.
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            pendingRemoval = RosterRemoval.requestRemoval(
                                person, serverSourcedIDs: serverSourcedIDs)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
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
            //
            // DELIBERATELY UNPLATED, and it stays that way by OVERRIDE, not by omission: the Section below
            // does call `.cardSurface()`, but a `.listRowBackground` set on the row WINS over the one the
            // Section propagates down. The `cardSurface()` call is therefore load-bearing-looking and inert
            // — it is the `Color.clear` here that decides. Anything that moves plating off
            // `.listRowBackground` re-plates this note silently, with a diff that looks clean; if you change
            // the plating model, come back and check this note is still floating.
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
        // Fail-loud for a LOCAL roster write that didn't persist — the mirror of the alert above, and
        // the opposite state: the person is safely in your Click, but this phone didn't keep its own
        // copy, so the camera here won't recognise them. Was a swallowed `try?`; saying nothing let the
        // user believe the enrolment had landed when it had not.
        .alert("Saved to your Click, but not to this phone",
               isPresented: Binding(get: { localWriteFailure != nil },
                                    set: { if !$0 { localWriteFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text((localWriteFailure ?? "") + "\n\nYour camera on this phone won't recognise them until this is fixed. Enrol them again once it is.")
        }
        // Fail-loud for a roster DELETE that didn't persist (same alert machinery as the save path):
        // we say plainly the person was NOT removed, so the user never believes a delete landed when
        // it didn't. `reload()` (run right after the confirm banner's purge, on both outcomes) has
        // already re-synced the list to the store's truth, so the row reflects reality behind this alert.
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
                // #813 — carry the SURNAME too, so a surname typed/edited on the review screen after the
                // fire-once enrol write reaches the family record (and, from there, every inheriting Click).
                await enrolmentWriter.syncDisplayName(personID: result.serverPersonID,
                                                      displayName: person.name,
                                                      accountID: accountID,
                                                      surname: person.surname)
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
        do {
            try roster.upsert(person)
        } catch {
            // FAIL LOUD (never a `try?`): `upsert` refuses to write for real reasons — a
            // present-but-undecryptable roster it must not clobber, an unreachable Keychain, a failed
            // disk write — and swallowing that reported a successful enrolment while the person was
            // never persisted. They vanish on the next launch, and the camera does not recognise them
            // in the meantime. Say so plainly; the full technical error is logged privately by
            // AuthDiagnostics, and the curated line is what the user sees.
            localWriteFailure = AuthDiagnostics.userFacingMessage(for: error, context: .provisioning)
        }
        // Reload either way, so the list shows the store's TRUTH rather than an optimistic row for a
        // person the store just refused.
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
