import SwiftUI
import UIKit
import RecognitionKit

/// One Click's detail screen, expressed through ONE reusable **List-Item Pattern**. The Click NAME is
/// the editable app-bar title (dashed-underline inline edit, auto-commit on focus-out, no Save button —
/// the house rule); a trimmed read-only About (the type badge only); and then every sub-collection as a
/// uniform call-site row that drills into its own subscreen:
///
///   * **Photography** (`ClickDetailPhotographySection`) — the viewer's OWN photographer role for this
///     Click, as a three-state toggle (on / awaiting an admin / off). Not a drill-in: it is one switch
///     about you, and it used to be a button two taps down inside the Members subscreen.
///   * **Your people** and **Shared with you** (`ClickRecognisedPeopleRows`) — the recognised roster, as
///     TWO rows off one shared model: the people the viewer switched on here (each drilling into a
///     two-switch sub-page — switch 1 = recognise / opt-in, immediate; switch 2 = appear in the streamed
///     photos), and the people OTHER guardians switched on, view-only (an admin's rows carry the remove
///     lever). They were one "Recognised people" row that re-split itself on the far side of the tap.
///   * **Members** (`ClickMembersRow`) — Add = "Create an Invite" (the old standalone Invite folded in).
///     For an admin, accounts WAITING to be let in appear at the top of its subscreen (Approve / Reject),
///     and the waiting count is the row's attention badge — the old "Pending members" queue folded in.
///   * **Places** (`PlacesCollectionRow`) — admin-only; Add = "Add a place".
///
/// The two separate "Pending members" / "Pending approvals" drill-in queues are GONE: approvals now live
/// inline in the Members and Recognised-people subscreens where those records belong, and the pending
/// count shows as each call-site row's attention badge. The "Your people" section is gone too (its
/// "Bring someone in" is now the Recognised-people Add). A danger
/// zone (Leave / Archive) closes the screen. Monochrome throughout — state reads via words and weight,
/// never colour; the ONE sanctioned colour is the count/attention badge (white-on-red). The data wiring,
/// crypto, and RPCs behind every collection are unchanged — this is a presentation refactor.
struct ClickDetailView: View {
    let clickID: UUID
    let category: ClickCategory
    let isAdmin: Bool
    let memberCount: Int
    /// Whether this is the account's own family Click. A family Click can't be "left" in a way
    /// that makes sense yet (it is the recognition home), so Leave is hidden for it; Archive
    /// stays admin-only as everywhere.
    let isFamily: Bool
    /// Whether the account is an ACTIVE member of this Click (membership state == active). Gates the
    /// "Bring someone in" entry: a pending / left / removed membership holds no group key, so it can't
    /// run a cross-Click opt-in. A just-created Click (the creator) is active by construction.
    let isActiveMember: Bool

    /// Called after a successful rename / leave / archive so the parent list reloads its data.
    var onChange: () -> Void = {}

    // The Click's streaming state, threaded from `MyClickRow` (migration 0052). These seed the Streaming
    // section's controls; both default to the non-streaming / 30-day base so a scalar-init Click (just
    // created, or a pre-migration row) renders coherently. The section is shown only for a non-family
    // Click (a family never streams); the controls are edit-gated on `isAdmin`.

    /// An EXPLICIT enrolled-children override threaded from `ClicksListView` (which resolves it to the
    /// injected `RosterAuthority.people`, the live reinstall-HEALED list — the bug fix), or `nil` to read
    /// the injected authority directly. A DEBUG rig / test passes a seeded closure. The pick list for
    /// "Bring someone in"; a non-family Click the member belongs to is where this matters.
    private let enrolledChildrenOverride: (() -> [EnrolledPerson])?

    /// #5 — AUTO-FOCUS ON CREATE. True only when this detail screen was reached via the CREATE transition
    /// (`CreateClickView` minted the Click and pushed straight here to rename inline). When true, the name
    /// field auto-focuses + selects-all its default name + pops the keyboard ONCE on first appear, so the
    /// user types a real name straight over "New Click". False for re-opening an existing Click — focusing
    /// and selecting an existing name would be jarring and risk an accidental rename.
    private let focusNameOnCreate: Bool

    /// F6-H1: the pop-to-root action installed on this view by the hub (or CreateClickView). Threaded to
    /// nested `.navigationDestination` pushes (Places editor) because custom `@Environment` values do not
    /// propagate through `.navigationDestination` on iOS 17+.
    @Environment(\.popToFlowRoot) private var popToFlowRoot

    @EnvironmentObject private var session: AuthSessionModel
    /// The injected single roster publisher (Phase 1 RosterAuthority) — the SOURCE the opt-in picker reads
    /// when no explicit override was threaded. `roster.people` is the live, reinstall-healed list (#473), so
    /// the picker no longer shows an EMPTY roster right after a reinstall. This replaces the old
    /// `RosterStore.production().all()` default (a fresh, NOT reinstall-healed store — the bug).
    @EnvironmentObject private var roster: RosterAuthority

    /// The resolved pick list for "Bring someone in": the explicit override when one was threaded (the
    /// `ClicksListView` path passes `RosterAuthority.people`; a rig passes a seeded closure), else the
    /// injected authority's published people. An instance member, not a parameter default — which is exactly
    /// why the old `RosterStore.production().all()` default (evaluated with no reinstall heal) was the bug.
    private var enrolledChildren: () -> [EnrolledPerson] {
        if let enrolledChildrenOverride { return enrolledChildrenOverride }
        return { roster.people }
    }

    /// Convenience init from a browse-list row. `enrolledChildren` is threaded so the opt-in picker
    /// reads the ACTIVE account's roster (the viewfinder hands in the shared `RosterStore`); it
    /// defaults to the live local roster, matching the property default for the single-account case.
    ///
    /// `decryptedName` is the Click name the list model already decrypted on-device (the Click name is
    /// E2EE at rest, migration 0023 — `MyClickRow.name` is gone; the wire carries ciphertext). The
    /// rename field shows this real name, never a placeholder. `nil` (a name that failed to decrypt)
    /// falls back to an empty field rather than a leaked stub.
    init(click: MyClickRow, decryptedName: String?, onChange: @escaping () -> Void = {},
         enrolledChildren: (() -> [EnrolledPerson])? = nil) {
        self.clickID = click.clickID
        self.category = click.category
        self.isAdmin = click.isAdmin
        self.memberCount = click.memberCount
        self.isFamily = click.category == .family
        self.isActiveMember = click.state == .active
        self.onChange = onChange
        self.enrolledChildrenOverride = enrolledChildren
        self.focusNameOnCreate = false   // reached from the browse list = an EXISTING Click; never auto-focus
        let name = decryptedName ?? ""
        _rename = StateObject(wrappedValue: Self.makeRenameModel(
            clickID: click.clickID, name: name, onChange: onChange))
        _streamingEnabled = State(initialValue: click.streamingEnabled)
        _committedStreamingEnabled = State(initialValue: click.streamingEnabled)
        _streamTtlDays = State(initialValue: click.streamTtlDays)
        _committedStreamTtlDays = State(initialValue: click.streamTtlDays)
    }

    /// Convenience init for the just-created Click (we know the scalars, not a row yet). The
    /// creator is always the admin and the only member at mint time. `focusNameOnCreate` defaults TRUE
    /// here — this init is the create transition (#5), so the name field auto-focuses + selects-all on
    /// first appear so the user renames straight over the default. A non-create caller can pass false.
    init(clickID: UUID, name: String, category: ClickCategory,
         isAdmin: Bool = true, memberCount: Int = 1, focusNameOnCreate: Bool = true,
         onChange: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.category = category
        self.isAdmin = isAdmin
        self.memberCount = memberCount
        self.isFamily = category == .family
        self.isActiveMember = true   // the creator is an active member by construction
        self.onChange = onChange
        self.focusNameOnCreate = focusNameOnCreate
        // No explicit override → the opt-in picker reads the injected RosterAuthority's live, reinstall-
        // healed people (the bug fix). A just-created Click is reached via the create flow, inside the same
        // nav stack the authority is injected over.
        self.enrolledChildrenOverride = nil
        _rename = StateObject(wrappedValue: Self.makeRenameModel(
            clickID: clickID, name: name, onChange: onChange))
        // A freshly-created Click streams off by default; retention seeds to the 30-day base.
        _streamingEnabled = State(initialValue: false)
        _committedStreamingEnabled = State(initialValue: false)
        _streamTtlDays = State(initialValue: 30)
        _committedStreamTtlDays = State(initialValue: 30)
    }

    #if DEBUG
    /// DEBUG seam: full control over the membership/admin flags + a seeded child list, so a rig can
    /// render the "Bring someone in" entry (and its sheet) camera-less without a live roster.
    init(clickID: UUID, name: String, category: ClickCategory, isAdmin: Bool,
         memberCount: Int, isActiveMember: Bool,
         enrolledChildren: @escaping () -> [EnrolledPerson], onChange: @escaping () -> Void = {},
         streamingEnabled: Bool = false, streamTtlDays: Int = 30) {
        self.clickID = clickID
        self.category = category
        self.isAdmin = isAdmin
        self.memberCount = memberCount
        self.isFamily = category == .family
        self.isActiveMember = isActiveMember
        self.enrolledChildrenOverride = enrolledChildren
        self.onChange = onChange
        self.focusNameOnCreate = false   // a rig renders an existing Click; never auto-focus + select-all
        _rename = StateObject(wrappedValue: Self.makeRenameModel(
            clickID: clickID, name: name, onChange: onChange))
        _streamingEnabled = State(initialValue: streamingEnabled)
        _committedStreamingEnabled = State(initialValue: streamingEnabled)
        _streamTtlDays = State(initialValue: streamTtlDays)
        _committedStreamTtlDays = State(initialValue: streamTtlDays)
    }
    #endif

    @Environment(\.dismiss) private var dismiss

    /// The rename field's live text, the last value we persisted, and the commit itself — all in
    /// `ClickRenameModel` so the rules are unit-testable (they were unreachable while they lived in a
    /// `private func` on this struct, which is why the rename shipped saving on the return key only).
    @StateObject private var rename: ClickRenameModel

    /// The one place the three inits agree on how the model is wired: the caller's `onChange` runs on a
    /// successful rename, and the shared name cache reloads so the Light Table stream chip and the
    /// RingNav host pick the new name up without a relaunch (F9b). Idempotent and cheap.
    private static func makeRenameModel(clickID: UUID, name: String,
                                        onChange: @escaping () -> Void) -> ClickRenameModel {
        ClickRenameModel(clickID: clickID, name: name, onCommitted: { _ in
            onChange()
            Task { await ClickNameCache.shared.load() }
        })
    }

    /// Retained ONLY for the create-transition auto-focus + select-all (`autoFocusSelectAllOnCreate`),
    /// which drives focus INTO the field. It is deliberately not used to detect leaving it: see
    /// `ClickRenameModel`'s note on the device-confirmed `@FocusState` drop for a toolbar-hosted field.
    @FocusState private var nameFocused: Bool
    /// #5 — one-shot latch so the create-transition auto-focus + select-all fires EXACTLY once (never on a
    /// re-render or a re-appear). Paired with `focusNameOnCreate`.
    @State private var didAutoFocusName = false

    /// The surviving-ancestor sink for a rename that fails while this screen is being torn down. The
    /// flow host installs it; when none is installed the failure stays on this screen's own alert
    /// rather than being dropped (see `RenameFailureSink`).
    @Environment(\.renameFailureSink) private var renameFailureSink
    @Environment(\.scenePhase) private var scenePhase
    /// The measured rendered width of the editable Click-name text, so the dashed underline HUGS the name
    /// (item 3) instead of spanning a fixed width that overshoots a short name. Seeded to a small non-zero
    /// width so the dash never collapses before the first measurement lands; tracks the live text after.
    @State private var nameUnderlineWidth: CGFloat = 80

    // X45 — Leave / Archive arm-then-confirm inline in the danger-zone rows (no modal dialog), so the old
    // `confirmLeave` / `confirmArchive` dialog flags are gone. A failed action still fails loud below.
    @State private var dangerFailure: String?

    // STREAMING (migration 0052). The toggle + retention are local @State seeded from the Click row.
    // `committed*` hold the last value the server accepted; a write that fails reverts the live @State to
    // its `committed*` value and surfaces `streamingFailure` (fail-loud, no silent fallback). On success
    // the `committed*` value advances. `confirmEnableStreaming` arms the one-time "turn it on?" dialog.
    @State private var streamingEnabled: Bool
    @State private var committedStreamingEnabled: Bool
    @State private var streamTtlDays: Int
    @State private var committedStreamTtlDays: Int
    @State private var confirmEnableStreaming = false
    @State private var streamingFailure: String?

    var body: some View {
        List {
            // ABOUT — the genuine descriptive content only. The members-count line and the "you're an
            // admin" line were removed (both are obvious from the Members collection below). The Click
            // NAME moved up to the app-bar title (the inline-edit field in the toolbar's principal slot),
            // so there's no separate "Name" section any more.
            Section {
                // Type badge — text + weight, never colour (house rule).
                LabeledContent("Type") {
                    Text(Self.categoryLabel(category))
                        .font(.subheadline.weight(.medium))
                }
            } header: {
                Text("About")
                    .onFrostedBackdrop(.header)
            }
            .cardSurface()

            // The family Click is implicit plumbing (Clicks UX pass item 2): it's just the account's
            // crypto recognition home, not a shared Click to govern. So a family Click shows ONLY its
            // name + the read-only About — NONE of the management collections below. Those are meaningless
            // or harmful for the family Click and the list already filters it out; this guard is the
            // belt-and-braces for any path that still lands here (e.g. a deep link).
            if !isFamily {
                // PHOTOGRAPHY + STREAMING — both read the viewer's OWN membership row, so they share ONE
                // model (see `ClickDetailMemberPrefsSections`). Photography sits above Streaming: whether
                // you take photos here at all is the larger question, and streaming is a posture on it.
                memberPrefsSections

                // WHO — recognised people (the opted-in PERSONS) and members (the ACCOUNTS) read as two
                // distinct collections so the nouns are never conflated (#4 + #6). Shown to any active
                // member; "Bring someone in" / "Create an Invite" gate on role inside each subscreen.
                // Approvals live INSIDE these two collections now: a waiting opt-in / member shows at the
                // top of the relevant subscreen (Approve / Reject), and the waiting count is the row's
                // attention badge — so the admin still sees, at a glance, that something needs them.
                if isActiveMember {
                    ClickRecognisedPeopleRows(
                        clickID: clickID, clickName: rename.committedName, category: category,
                        accountID: session.accountID,
                        enrolledChildren: enrolledChildren, isActiveMember: isActiveMember, isAdmin: isAdmin,
                        onChanged: onChange)
                    ClickMembersRow(
                        clickID: clickID, category: category,
                        viewerAccountID: session.accountID, viewerIsAdmin: isAdmin,
                        clickName: rename.committedName, inviterDisplayName: myDisplayName,
                        sealInviterName: { await sealInviterNameBase64() }, onChanged: onChange)
                }

                // WHERE — the Click's PLACES (premises that scope WHERE it recognises, Slice 5). Admin-
                // gated CRUD; a family Click has no premises concept (the !isFamily guard above).
                if isAdmin {
                    PlacesCollectionRow(clickID: clickID, isAdmin: isAdmin, clickName: rename.committedName,
                                          popToFlowRoot: popToFlowRoot.isAvailable ? { popToFlowRoot() } : nil)
                }

                dangerZone
            }
        }
        .translucentCardList()
        // TAP ANYWHERE ELSE TO END THE EDIT. `.simultaneousGesture` rather than `.onTapGesture`: the
        // rows, switches and steppers below must still act on their FIRST tap, and a plain tap gesture
        // on the container competes with them. This is the same arbitration tool `StreamView` uses.
        .simultaneousGesture(TapGesture().onEnded { endEditingAndCommit() })
        .navigationBarTitleDisplayMode(.inline)
        // White chrome on the frosted card backdrop — the same treatment every `CollectionSubscreen` carries
        // (see `CollectionListItem`). `.translucentCardList()` pins `.toolbarColorScheme(.light)` (dark
        // foreground) UNDER its own `.toolbarBackground(.black.opacity(0.45))`, so bar content is darkened
        // against a deliberately darkened bar. This screen never got the override, and the thing worst lit by
        // it was the principal title — the screen's OWN NAME.
        .toolbarColorScheme(.dark, for: .navigationBar)
        // INLINE-EDIT NAME IN THE APP-BAR TITLE (item 1): the Click name is the editable title, with the
        // app's standard inline-edit affordance (a dashed underline, as used for enrolment names). No Save
        // button — it auto-persists when focus leaves (house rule). Replaces the old "Name" section.
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 2) {
                    // No explicit `.foregroundStyle`: the field inherits the bar's `.dark` scheme and renders
                    // white, exactly like the identical field in `PremisesEditorView`. It used to pin
                    // `CardSurfacePalette.panel` — a patch over the `.light` scheme above, which would
                    // otherwise have drawn the text BLACK on the darkened bar. With the scheme corrected the
                    // grey is the only thing left dulling the title, so it goes.
                    TextField(navTitle, text: $rename.editedName)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .fixedSize()
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .onSubmit { commitInView() }
                        .measuresInlineNameWidth()
                        .disabled(isFamily)   // the family Click's name is fixed plumbing, not user-renamed
                    if !isFamily {
                        DashedUnderline().frame(width: nameUnderlineWidth)
                    }
                }
                .onPreferenceChange(InlineNameWidthKey.self) { nameUnderlineWidth = max($0, 24) }
                // NO `.onChange(of: nameFocused)` COMMIT HERE, deliberately. It was the shipped fix and it
                // never fired once: `@FocusState` is device-confirmed unreliable for a `TextField` hosted
                // in `ToolbarItem(.principal)` (build 1116, `focusedAfterRaise:false` on all 15 retries —
                // see `InlineNameAutoFocus`), so the `true → false` transition it waited for is not
                // observable here. Leaving it in place would read as a working safety net. The commit is
                // driven explicitly instead, from every exit route, below.
                // #5 — on the create transition only, focus + select-all the default name + pop the keyboard
                // once, so the user types straight over "New Click". Never for an existing Click (the family
                // name is fixed, and `focusNameOnCreate` is false for the browse-list / rig inits).
                .autoFocusSelectAllOnCreate(focusNameOnCreate && !isFamily,
                                            focus: $nameFocused, didRun: $didAutoFocusName)
            }
        }
        // DONE-TO-ROOT (#4): the express exit back to the flow root (the My Clicks hub), distinct from the
        // back chevron's one hop. Self-hides where no flow host installed the action. Coexists with the
        // principal inline-edit title above and the FloatingToolPill hub.
        .doneToFlowRoot()
        // COMMIT THE NAME ON THE WAY OUT (#the rename bug). `.onDisappear` is the one hook every exit
        // route funnels through — the system back chevron, the left-edge back-swipe, `Done`-to-root, a
        // push into a subscreen, and the hub sheet being dismissed out from under us. None of those can
        // run code of their own: the chevron and the swipe are the system's, and `.doneToFlowRoot()` is
        // shared with `RosterListView` / `PremisesEditorView`, so it must not grow a pre-pop hook just
        // for this screen. Copied from `EnrolmentView`'s "auto-save trigger #2 (leave)", which is the
        // same fix for the same class of bug.
        .onDisappear { commitOnExit() }
        // ...and on the way to the background. iOS can terminate a backgrounded app without ever
        // running `.onDisappear`, so this is the only trigger that covers "typed a name, swiped up,
        // never came back". Same `scenePhase` idiom as `MyClicksHubView`.
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { commitOnExit() }
        }
        // A failed rename fails loud (no silent fallback): the name reverts and we say so. A failure
        // raised while this screen is being torn down goes to the surviving ancestor instead — see
        // `commitOnExit`.
        .alert("Couldn't save that name",
               isPresented: Binding(get: { rename.failure != nil },
                                    set: { if !$0 { rename.failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(rename.failure ?? "")
        }
        // LEAVE / ARCHIVE confirm INLINE now (X45) — the danger-zone rows arm-then-confirm in place (see
        // `dangerZone`), so there is no longer a modal confirmation dialog here.
        // A failed leave / archive fails loud (no silent fallback): the Click is unchanged and we say so.
        .alert("Couldn't do that",
               isPresented: Binding(get: { dangerFailure != nil },
                                    set: { if !$0 { dangerFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(dangerFailure ?? "")
        }
        // TURN ON STREAMING confirm — a one-time guard the first time an admin flips streaming on (off→on
        // only; turning it back off needs no confirm). On confirm the write runs; on cancel the toggle
        // reverts to off (it was optimistically flipped on to arm the dialog).
        .confirmationDialog("Turn on streaming for this Click?",
                            isPresented: $confirmEnableStreaming, titleVisibility: .visible) {
            Button("Turn on streaming") { runSetStreaming(true) }
            Button("Cancel", role: .cancel) { streamingEnabled = committedStreamingEnabled }
        } message: {
            Text("Developed photos this Click takes will be delivered to its members for the retention window. It's end-to-end encrypted — the relay never sees a face. You can turn it off any time.")
        }
        // A failed streaming write fails loud (no silent fallback): the local control reverts and we say so.
        .alert("Couldn't update streaming",
               isPresented: Binding(get: { streamingFailure != nil },
                                    set: { if !$0 { streamingFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(streamingFailure ?? "")
        }
        // Personal receive-scope / push failures are surfaced by `ClickDetailStreamingSection` (same
        // fail-loud discipline as the Members subscreen used to host).
        // The invite create/share/revoke flow and the cross-Click opt-in sheet now live INSIDE their
        // collections' subscreens (Members and Recognised people respectively), where their Add actions
        // are — so they're no longer hosted here.
        .onAppear {
            // #region agent log
            // F6-H3 + F6-H5: log the auto-focus gate state on appear. H3: is focusNameOnCreate true
            // on the create transition (so the autoFocus modifier runs)? H5: is this a freshly
            // created Click (lastCreatedClickID matches) — the path that should show the Done
            // button? Cross-correlates with doneToFlowRoot.render + autoFocus.onAppear.
            F6LT3DebugLog.event("clickDetail.onAppear", hypothesisId: "F6-H3/F6-H5",
                                clickID: clickID,
                                payload: ["focusNameOnCreate": focusNameOnCreate,
                                          "isFamily": isFamily,
                                          "isAdmin": isAdmin,
                                          "isActiveMember": isActiveMember,
                                          "isJustCreated": F6LT3DebugLog.lastCreatedClickID == clickID])
            // #endregion
        }
    }

    /// The navigation title: the Click's DECRYPTED name. `committedName` is the on-device-decrypted
    /// name handed in by the list model (it used the held group key — the same one that decrypts the
    /// member names on this screen — via `openClickName`), and it stays live as the user renames inline.
    /// Fallback is graceful and NEVER shows ciphertext: an empty name (a legacy Click with a null name
    /// ciphertext, or one that couldn't be decrypted, where `decryptedName` arrived nil → "") resolves to
    /// the fixed family string for the family Click, else the neutral "Click" placeholder. Mirrors the
    /// list's fail-closed behaviour — a name we can't read is never leaked or shown as bytes.
    private var navTitle: String {
        let trimmed = rename.committedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return isFamily ? ClicksListModel.familyClickDisplayName : "Click"
    }

    /// The Leave / Archive block. Leave is offered for a non-family Click; Archive is admin-only.
    /// An admin-only family Click with neither action shows nothing (no empty Section).
    @ViewBuilder private var dangerZone: some View {
        let showsLeave = !isFamily
        let showsArchive = isAdmin
        if showsLeave || showsArchive {
            Section {
                // X45 — arm-then-confirm INLINE (no modal popup): first tap arms the row (it morphs to
                // "Tap again to leave/archive" with the honest consequence copy beneath), a second tap fires.
                if showsLeave {
                    InlineConfirmButton(
                        title: "Leave this Click",
                        confirmVerb: "leave",
                        message: "You'll stop sharing and seeing this Click's roster. Photos already taken stay where they are — leaving can't reach into anyone's library.",
                        accessibilityID: "leave-click",
                        action: { runLeave() })
                }
                if showsArchive {
                    InlineConfirmButton(
                        title: "Archive this Click",
                        confirmVerb: "archive",
                        // A77 — "captures under it" is the internal idiom for the `can_capture` grant. In user
                        // copy the act is taking a photo and the role is photographer; "capture" is neither.
                        message: "Archiving hides the Click and stops new photos being taken under it. It's reversible — nothing is deleted.",
                        accessibilityID: "archive-click",
                        action: { runArchive() })
                }
            } header: {
                Text("Danger zone")
                    .onFrostedBackdrop(.header)
            } footer: {
                Text("Revocation is forward-only — we can't reach into photos that are already in someone's library.")
                    .onFrostedBackdrop()
            }
            .cardSurface()
        }
    }

    /// The two sections that read the viewer's OWN membership row — **Photography** then **Streaming**
    /// (migrations 0052 / 0065 / 0083). Both are hosted by one child view that owns the single
    /// `ClickMembersModel` they share, because the model needs `session.accountID` at construction and an
    /// `@EnvironmentObject` is not readable from `ClickDetailView.init`. That child is the ONE
    /// construction site; both sections observe the same instance, so there is one load and one truth.
    /// Section order: About → Photography → Streaming → Recognised → Members → Places.
    @ViewBuilder private var memberPrefsSections: some View {
        ClickDetailMemberPrefsSections(
            clickID: clickID,
            category: category,
            isAdmin: isAdmin,
            isActiveMember: isActiveMember,
            viewerAccountID: session.accountID,
            streamingEnabled: $streamingEnabled,
            committedStreamingEnabled: committedStreamingEnabled,
            streamTtlDays: $streamTtlDays,
            committedStreamTtlDays: committedStreamTtlDays,
            confirmEnableStreaming: $confirmEnableStreaming,
            onSetStreaming: runSetStreaming,
            onSetTtlDays: runSetTtlDays)
    }

    // MARK: - Actions

    /// Commit from a trigger on a screen that is STAYING — the keyboard's return key, and a tap
    /// somewhere else on this list. A failure shows on this screen's own alert.
    private func commitInView() {
        Task { await rename.commit(surfacing: .inView) }
    }

    /// Commit from a trigger that means this screen is LEAVING — `.onDisappear` (back chevron,
    /// back-swipe, Done-to-root, a push, the hub sheet dismissing) or the app backgrounding.
    ///
    /// The write itself survives the teardown: `commit` runs on an unstructured `Task`, which is not
    /// bound to view lifetime, so the seal and the RPC complete even after this view is gone. What does
    /// NOT survive is the alert — it is bound to state on a view nobody renders any more — so a failure
    /// here is routed to the surviving ancestor's sink instead (the My Clicks hub installs it). Where no
    /// host installed one, the failure stays on this screen's own alert rather than being dropped: for a
    /// push, that is exactly right, because the screen comes back.
    private func commitOnExit() {
        guard rename.hasPendingEdit else { return }   // nothing typed → no task, no RPC
        let sink = renameFailureSink
        let surface: ClickRenameModel.Surface =
            sink.isAvailable ? .onAncestor { sink($0) } : .inView
        Task { await rename.commit(surfacing: surface) }
    }

    /// End editing when the user taps anywhere else on the screen, and commit what they typed.
    ///
    /// This is the route that made the bug so easy to hit: tapping a row or a switch in a SwiftUI
    /// `List` does not resign first responder, so the keyboard stayed up, the field kept the edit, and
    /// nothing ever committed. `sendAction(resignFirstResponder:)` reaches the toolbar field's REAL
    /// first responder — the same mechanism `InlineNameAutoFocus` needs for the raise, because a
    /// `TextField` in `ToolbarItem(.principal)` is not reliably reachable through `@FocusState`.
    ///
    /// Attached with `.simultaneousGesture` so it never competes with the controls underneath: the
    /// switches, steppers and rows on this list must keep working on the first tap, which is the
    /// regression to watch for.
    private func endEditingAndCommit() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
        guard rename.hasPendingEdit else { return }
        commitInView()
    }

    private func runLeave() {
        Task {
            do {
                try await Backend.api.leaveClick(clickID: clickID)
                onChange()
                dismiss()
            } catch {
                dangerFailure = "Couldn't leave this Click right now. Try again in a moment."
            }
        }
    }

    private func runArchive() {
        Task {
            do {
                try await Backend.api.archiveClick(clickID: clickID)
                onChange()
                dismiss()
            } catch {
                dangerFailure = "Couldn't archive this Click right now. Try again in a moment."
            }
        }
    }

    /// Persist the streaming on/off flag (admin-gated RPC). Fail-loud: a rejected write reverts the
    /// toggle to the last server-accepted value (`committedStreamingEnabled`) and surfaces a message —
    /// never a silent fallback. On success the committed value advances and the parent list reloads.
    private func runSetStreaming(_ enabled: Bool) {
        Task {
            do {
                try await Backend.api.setStreamingEnabled(clickID: clickID, enabled: enabled)
                committedStreamingEnabled = enabled
                streamingEnabled = enabled
                Haptics.tap()
                onChange()
            } catch {
                // Revert the local toggle to the last value the server accepted and say so plainly.
                streamingEnabled = committedStreamingEnabled
                streamingFailure = enabled
                    ? "Couldn't turn streaming on right now. Try again in a moment."
                    : "Couldn't turn streaming off right now. Try again in a moment."
            }
        }
    }

    /// Persist the retention window (admin-gated RPC; server enforces 7…90). Fail-loud: a rejected write
    /// reverts the day count to the last server-accepted value (`committedStreamTtlDays`) and surfaces a
    /// message. A no-op (the value didn't actually change) skips the call.
    private func runSetTtlDays(_ days: Int) {
        guard days != committedStreamTtlDays else { return }
        Task {
            do {
                try await Backend.api.setStreamTtlDays(clickID: clickID, days: days)
                committedStreamTtlDays = days
                streamTtlDays = days
                Haptics.tap()
                onChange()
            } catch {
                streamTtlDays = committedStreamTtlDays
                streamingFailure = "Couldn't change the retention window right now. Try again in a moment."
            }
        }
    }

    /// The admin's own display name, in cleartext, for the share link's `&i=` param (server-blind —
    /// it travels in the link, never to our server). Resolves the same way as the sealed-name path:
    /// the account's stored "Your name", or the "You" default — never a blank. `nil` only when there's
    /// no signed-in account, in which case the link simply omits the inviter name (fail-soft).
    private var myDisplayName: String? {
        guard let accountID = session.accountID else { return nil }
        return AppSettings.storedDisplayName(forAccount: accountID) ?? AccountProvisioner.defaultDisplayName
    }

    /// Seal the inviter's own display name under this Click's group key, returned as base64 for the
    /// invite. Returns `nil` (fail-soft) if the name can't be sealed (e.g. the group key isn't held);
    /// the invite is still created, just without an inviter name.
    private func sealInviterNameBase64() async -> String? {
        guard let accountID = session.accountID else { return nil }
        let myName = AppSettings.storedDisplayName(forAccount: accountID) ?? AccountProvisioner.defaultDisplayName
        guard let sealed = try? await Backend.crypto.sealInviterName(myName, forClick: clickID) else { return nil }
        return sealed.base64EncodedString()
    }

    // MARK: - Copy

    static func categoryLabel(_ category: ClickCategory) -> String {
        switch category {
        case .family: return "Family"
        case .school: return "Organization"
        case .peer:   return "Peer cohort"
        }
    }
}

// MARK: - Photography + Streaming (the two sections that read the viewer's own membership)

/// Host for the two Click-detail sections that read the **viewer's own membership row** — Photography
/// and Streaming. It exists for one reason: to own the **single** `ClickMembersModel` both need.
///
/// Before this, `ClickDetailStreamingSection` owned that model privately, which made it unreachable from
/// any sibling. Photography is a sibling and reads the same two fields (`canCapture`,
/// `captureRequestState`) the model already loads, so a second model would mean a second fetch of the
/// same rows and two states that can disagree. The model is constructed **here**, once, and handed to
/// both sections as an `@ObservedObject`.
///
/// It lives here rather than on `ClickDetailView` because the model needs `session.accountID` at
/// construction time and `@EnvironmentObject` is not readable from that view's `init`; this child takes
/// the account id as a plain parameter instead.
///
/// No extra fetch: `prefsModel.viewerMember` already yields everything Photography renders.
private struct ClickDetailMemberPrefsSections: View {
    let clickID: UUID
    let category: ClickCategory
    let isAdmin: Bool
    let isActiveMember: Bool
    let viewerAccountID: UUID?
    @Binding var streamingEnabled: Bool
    let committedStreamingEnabled: Bool
    @Binding var streamTtlDays: Int
    let committedStreamTtlDays: Int
    @Binding var confirmEnableStreaming: Bool
    let onSetStreaming: (Bool) -> Void
    let onSetTtlDays: (Int) -> Void

    /// THE one construction site (see the type doc).
    @StateObject private var prefsModel: ClickMembersModel

    init(clickID: UUID,
         category: ClickCategory,
         isAdmin: Bool,
         isActiveMember: Bool,
         viewerAccountID: UUID?,
         streamingEnabled: Binding<Bool>,
         committedStreamingEnabled: Bool,
         streamTtlDays: Binding<Int>,
         committedStreamTtlDays: Int,
         confirmEnableStreaming: Binding<Bool>,
         onSetStreaming: @escaping (Bool) -> Void,
         onSetTtlDays: @escaping (Int) -> Void) {
        self.clickID = clickID
        self.category = category
        self.isAdmin = isAdmin
        self.isActiveMember = isActiveMember
        self.viewerAccountID = viewerAccountID
        _streamingEnabled = streamingEnabled
        self.committedStreamingEnabled = committedStreamingEnabled
        _streamTtlDays = streamTtlDays
        self.committedStreamTtlDays = committedStreamTtlDays
        _confirmEnableStreaming = confirmEnableStreaming
        self.onSetStreaming = onSetStreaming
        self.onSetTtlDays = onSetTtlDays
        _prefsModel = StateObject(wrappedValue: ClickMembersModel(
            clickID: clickID, selfAccountID: viewerAccountID, viewerIsAdmin: isAdmin))
    }

    var body: some View {
        // PHOTOGRAPHY first — whether you take photos under this Click at all is the larger question;
        // streaming is a posture on the photos that result. Gated on an ACTIVE member with a session:
        // the role is written under the viewer's own identity, so it is meaningless without one, and a
        // pending / removed membership has no role to hold.
        // The `Group` is load-bearing, not cosmetic: it gives BOTH sections one place to hang the shared
        // model's single `load()`. Attached to the last section instead, the task would belong to that
        // section alone.
        Group {
            if isActiveMember, viewerAccountID != nil {
                ClickDetailPhotographySection(model: prefsModel)
            }
            ClickDetailStreamingSection(
                clickID: clickID,
                category: category,
                isAdmin: isAdmin,
                isActiveMember: isActiveMember,
                viewerAccountID: viewerAccountID,
                prefsModel: prefsModel,
                streamingEnabled: $streamingEnabled,
                committedStreamingEnabled: committedStreamingEnabled,
                streamTtlDays: $streamTtlDays,
                committedStreamTtlDays: committedStreamTtlDays,
                confirmEnableStreaming: $confirmEnableStreaming,
                onSetStreaming: onSetStreaming,
                onSetTtlDays: onSetTtlDays)
        }
        // ONE load for the shared model, owned by the view that owns the model. Both sections read
        // `viewerMember` off the same instance, so a second `.task` would be a second fetch of the same
        // rows and a chance for the two to disagree mid-flight.
        .task { if isActiveMember, viewerAccountID != nil { await prefsModel.load() } }
    }
}

// MARK: - Photography section (the viewer's own photographer role)

/// **Photography** — the viewer's own photographer role for this Click, as a three-state toggle
/// (ADR-0025 / migration 0083). It replaces the "Request to be a photographer" button that used to sit
/// inside the Members subscreen, two taps down: being a photographer is a fact about *you*, not about the
/// member list, so it belongs on the Click root beside your other personal dials.
///
/// **The three states, and the total derivation.**
///
/// | State | Toggle | Enabled | Extra row | Line underneath |
/// |---|---|---|---|---|
/// | on | on | yes | — | the permanent email disclosure |
/// | awaiting | **off** | **no** | **"Cancel request"** | "Waiting for an admin" |
/// | off, declined | off | yes | — | "An admin declined — you can ask again" |
/// | off, otherwise | off | yes | — | — |
///
/// `awaiting` is the one state whose toggle is disabled, so it is the one state that needs an affordance
/// of its own: **"Cancel request"** (ADR-0025 §6.5), between the toggle and the caption. Without it a
/// member who changed their mind while waiting had no way out at all — only to wait for a grant they had
/// already decided against and then relinquish it. It takes no confirmation dialog: cancelling your own
/// unanswered request is non-destructive and reversible in one tap.
///
/// Awaiting renders **off**, not on. Rendering it on would claim a grant that does not exist, and this
/// surface must read fail-closed: the toggle shows what you *may do*, never what you have *asked* to do.
///
/// The derivation is deliberately **total** — `off` is `!canCapture && state != .requested`, NOT an
/// enumeration of `{none, declined}`. `!canCapture && state == .approved` WAS reachable in real data:
/// until migration 0099, `leave_click` and `remove_member` cleared `can_capture` without resetting
/// `capture_request_state`, so a left-or-removed-then-rejoined member carried `approved` with no grant.
/// 0099 fixed both exit RPCs and backfilled the rows already written, so that pair is no longer
/// mintable. The derivation stays total anyway: `.declined` at `!canCapture` is an ordinary live shape,
/// and any future value must land somewhere. Enumerating would leave such a member unmapped and render
/// nothing at all — someone who silently cannot find the control. See `ClickMembersModel`
/// `photographyState` for the full argument.
///
/// **Rendering it was never the whole answer, and the toggle stays ENABLED for those shapes on purpose.**
/// `off` leaves the control live, and the write it routes to (`request_capture`) is a state-stamped
/// conditional UPDATE that can refuse SILENTLY — so the member tapped, the call landed, and this section
/// then showed "Waiting for an admin", disabled the toggle and offered Cancel request, all of it fiction.
/// Disabling the toggle for those shapes would HIDE the control instead of answering, which is precisely
/// the failure mode the total derivation exists to prevent: the member must be able to tap and be TOLD.
/// The telling lives in `ClickMembersModel.requestCapture()`, which re-reads after the write and picks
/// its copy from the settled state — including a `requestNotice` when the screen was simply stale and the
/// role was already held.
///
/// **What each edge does.** Off → on shows the mandatory email disclosure first (never a silent opt-in),
/// then: an **admin** self-grants in one atomic call and is a photographer immediately (no waiting state
/// — the two-party rule protects a member from an admin, and here they are one principal); anyone else
/// files a request an admin must approve. On → off relinquishes, self-scoped — no admin approves it and
/// none can block it, because a consent its subject cannot withdraw is not a consent. If the viewer is
/// the Click's **only** photographer they are warned first, always, that nobody will be able to take
/// photos under it — a warning, never a block.
///
/// Not `private` so `PhotographyRig` can mount the REAL section over five seeded memberships and show
/// every state in one camera-less shot — four states across five seeds, because the stale-granted-stamp
/// seed renders identically to the never-asked one on purpose (see `PhotographyRig`).
struct ClickDetailPhotographySection: View {
    @ObservedObject var model: ClickMembersModel

    /// Arms the mandatory email-stamping disclosure on the off → on edge. Confirming performs the write;
    /// cancelling does nothing (the toggle never moved — the setter defers the flip to the confirm).
    @State private var confirmBecomePhotographer = false
    /// Arms the last-photographer warning on the on → off edge. Only raised when `viewerIsOnlyPhotographer`.
    @State private var confirmLastPhotographer = false

    var body: some View {
        Section {
            if let member = model.viewerMember {
                photographerRow(member)
            } else {
                switch model.state {
                case .loading:
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Loading…").font(.caption).foregroundStyle(.secondary)
                    }
                case .failed:
                    // FAIL LOUD (house rule — no silent fallbacks). There is no honest "off" to show
                    // here: rendering an off toggle after a failed load would state, in the one place
                    // that answers it, that the viewer is not a photographer — when we do not know. That
                    // misreports a biometric permission, so we say what happened and offer a retry.
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Couldn't load whether you're a photographer here. Nothing has changed — this is only what we can show you.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        // Content-width: an INLINE recovery inside one section of a multi-section screen,
                        // not the screen's main action — a full-width capsule here would shout. The
                        // prominent style is what makes it legible at all; see the note on the
                        // "Cancel request" button below for the tint mechanism it sidesteps. (No `.font`
                        // here — the style sets the label font itself, so one would be a silent no-op.)
                        Button("Try again") { Task { await model.load() } }
                            .buttonStyle(StableProminentButtonStyle(expandsToFullWidth: false))
                    }
                    .accessibilityIdentifier("photography-load-failed")
                case .loaded:
                    // Loaded, but the viewer isn't in the list — no membership row, so no role to show.
                    EmptyView()
                }
            }
        } header: {
            Text("Photography")
                .onFrostedBackdrop(.header)
        } footer: {
            Text(footer)
                .onFrostedBackdrop()
        }
        .cardSurface()
        // THE MANDATORY EMAIL DISCLOSURE, on the way IN (ADR-0025). Shown before any write, so the opt-in
        // is never silent: the viewer is told plainly that their account email is written into every photo
        // they take. It is a non-destructive consent gate, so it stays a dialog.
        .confirmationDialog("Your email goes on your photos",
                            isPresented: $confirmBecomePhotographer, titleVisibility: .visible) {
            Button(model.viewerIsAdmin ? "Take photos here" : "Ask to be a photographer") {
                Task {
                    // An admin has no one to ask — one atomic self-grant, no waiting state.
                    if model.viewerIsAdmin { await model.selfGrantCapture() }
                    else { await model.requestCapture() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("When you're a photographer here, your account email is written into every photo you take — a quiet record of who took it. The people in your photos are never named; only you are. You can stop being a photographer whenever you like.")
        }
        // THE LAST-PHOTOGRAPHER WARNING (ADR-0025 §6.4), on the way OUT. Raised only when the viewer is
        // the Click's only photographer. A WARNING, never a block: blocking would make the exit
        // conditional on someone else's presence, which is exactly what the withdrawal rule forbids.
        .confirmationDialog("You're the only photographer here",
                            isPresented: $confirmLastPhotographer, titleVisibility: .visible) {
            Button("Stop being a photographer", role: .destructive) {
                Task { await model.relinquish() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("If you stop, no one will be able to take photos under this Click until an admin makes someone a photographer. Photos already taken stay where they are.")
        }
        // ONE alert surface for both outcomes of a photographer-role write — the failure (the model
        // has already reverted the optimistic flip) and the NOT-a-failure notice (the tap found a
        // truth instead: they already hold the role, or an admin decided mid-tap). The two keep their
        // distinct titles, because "Couldn't do that" over "you already have it" would be one more
        // untruth on this surface.
        //
        // WHY ONE MODIFIER AND NOT TWO. This was two stacked `.alert(isPresented:)` on the same view.
        // SwiftUI presents at most one of those, and it never touches the loser's binding — so the
        // loser stayed `true` with no dismissal path anywhere on screen, and every later alert from
        // this section was swallowed by a flag the viewer could not clear. `ClickMembersModel.roleAlert`
        // collapses the two into one value and `dismissRoleAlert()` is the single clearing path, so
        // the double-present is unrepresentable rather than merely unlikely.
        // Shape copied verbatim from the house's existing one-alert-many-outcomes pattern
        // (`ReviewView`, `LightTableView`, `LightTableInspectEditor` all use it): a derived title, a
        // derived `isPresented`, and one clearing path in the setter.
        .alert(model.roleAlert?.title ?? "",
               isPresented: Binding(get: { model.roleAlert != nil },
                                    set: { if !$0 { model.dismissRoleAlert() } })) {
            Button("OK", role: .cancel) { model.dismissRoleAlert() }
        } message: {
            Text(model.roleAlert?.message ?? "")
        }
    }

    /// The viewer's own photographer control. **Two shapes, chosen by whether the viewer is an admin.**
    ///
    /// An ADMIN keeps the `Toggle`, unchanged. `self_grant_capture` is atomic — an admin has nobody to
    /// ask — so for them the control really is a binary setting that takes effect on tap, which is what
    /// a switch means. (An admin CAN still be `awaiting`: a member asks, an admin then promotes them,
    /// leaving a `.requested` stamp with no grant. That shape keeps today's behaviour exactly — a
    /// disabled switch plus a Cancel request line — because it is a real state and the admin path is
    /// deliberately untouched.)
    ///
    /// A MEMBER gets an ACTION ROW instead: the state on the left, and exactly one button on the right
    /// whose label changes with the state. The switch was dishonest for them and it was also unusable.
    /// Dishonest, because a member's path is request → wait → granted, which is a workflow and not a
    /// setting: the switch sprang back on tap and opened a dialog, and the one state it could not
    /// express at all (waiting) it conveyed by going DEAD, plus a second button on its own line.
    /// Unusable, because a control that advertises itself as a switch and never changes value resists
    /// assistive activation as surely as it resisted the rig — two synthesised taps dead-centre on its
    /// own accessibility frame produced no dialog, no state change and no write, while a real finger
    /// worked first time.
    ///
    /// **Nothing here is ever disabled for a STATE reason.** Waiting is said in words, in the row
    /// itself, rather than by grey. The only disable left is the in-flight one, which is a different
    /// claim ("this is happening now") and has to stay: every write method opens with a
    /// `guard changingPhotographerRole == false`, so without the visible disable a second tap would be
    /// a SILENT no-op — the exact failure this section exists to prevent.
    ///
    /// No bespoke `ToggleStyle` was added: there is none anywhere in this app and this must not be the
    /// first.
    @ViewBuilder private func photographerRow(_ member: ClickMembersModel.Member) -> some View {
        if model.viewerIsAdmin {
            adminPhotographerToggle(member)
        } else {
            memberPhotographerRow(member)
        }
    }

    /// The MEMBER's action row: the state, and the one thing you can do about it.
    ///
    /// The button label wraps INSIDE the pill rather than truncating or pushing a second control below.
    /// That is load-bearing arithmetic, not a preference: `StableProminentButtonStyle` owns its label
    /// font (17pt semibold — a `.font` at the call site is a silent no-op) and adds 16pt of padding
    /// each side, so "Relinquish photographer access" alone is ~282pt against a row content width of
    /// ~300pt at 375pt. Beside a state label it cannot fit on ANY iPhone, including the largest. So the
    /// pill grows taller instead of the row growing a second line, and the state label yields first.
    @ViewBuilder private func memberPhotographerRow(_ member: ClickMembersModel.Member) -> some View {
        let copy = Self.memberPhotographyCopy(canCapture: member.canCapture,
                                              requestState: member.captureRequestState)
        // THE LAYOUT, and both halves of it were established by shots on a 375pt device rather than by
        // arithmetic — the arithmetic got this wrong twice.
        //
        // The button hugs its label and wraps it when there is not room for one line, which is what lets
        // "Relinquish photographer access" (~282pt on one line, against ~300pt of row) share a row with
        // its state at all. But wrapping ALONE is not enough: with nothing holding the left side open,
        // the button takes its natural width first and crushes the state into a hyphen-broken column
        // ("Pho-/togra-/pher"), which is truncation wearing a different hat.
        //
        // So the state label carries a minimum width. It may wrap to two lines — "Waiting for / an
        // admin" does — but it can never be compressed below something a word fits in, and whatever is
        // left over is what the button wraps itself into. A `ViewThatFits` fallback was tried here and
        // is deliberately NOT used: it re-flowed EVERY state onto two stacked lines, including the ones
        // that fitted side by side perfectly well, because it measures a candidate at its ideal width
        // and the ideal width of this row is always slightly too wide.
        memberRowSideBySide(copy)
        if let caption = copy.caption {
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// State on the left, one button on the right.
    @ViewBuilder private func memberRowSideBySide(_ copy: MemberPhotographyCopy) -> some View {
        HStack(alignment: .center, spacing: 12) {
            memberStateLabel(copy)
            Spacer(minLength: 0)
            memberActionButton(copy)
        }
    }

    /// The state label. `minWidth` is the whole trick: it is the floor that stops the button starving
    /// the label, and it is set to roughly the width of the longest single word here ("Photographer"),
    /// so a label may wrap onto a second line but never break mid-word.
    @ViewBuilder private func memberStateLabel(_ copy: MemberPhotographyCopy) -> some View {
        Text(copy.state)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: 96, alignment: .leading)
            .accessibilityIdentifier("photography-state-label")
    }

    @ViewBuilder private func memberActionButton(_ copy: MemberPhotographyCopy,
                                                 fullWidth: Bool = false) -> some View {
        Group {
            Button {
                switch copy.action {
                case .ask:
                    // The mandatory email disclosure comes FIRST, always — never a silent opt-in.
                    confirmBecomePhotographer = true
                case .cancel:
                    // No dialog: withdrawing your own unanswered request is non-destructive and
                    // reversible in one tap, and friction on the exit from a consent is forbidden.
                    Task { await model.cancelCaptureRequest() }
                case .relinquish:
                    if model.viewerIsOnlyPhotographer { confirmLastPhotographer = true }
                    else { Task { await model.relinquish() } }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(copy.button)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    // The spinner lives INSIDE the label now. It used to sit in the caption row, which
                    // only renders when there IS a caption — so in the never-asked state an in-flight
                    // request showed a dimmed button and nothing else. `StableProminentButtonStyle`
                    // pins `.tint(.white)` precisely so an inline spinner reads on the blue fill.
                    if model.changingPhotographerRole { ProgressView() }
                }
            }
            .buttonStyle(StableProminentButtonStyle(expandsToFullWidth: fullWidth))
            .disabled(model.changingPhotographerRole)
            .accessibilityIdentifier(copy.action.accessibilityIdentifier)
            // A Toggle announced state and control as ONE element ("I take photos here, switch, off").
            // Split apart, a VoiceOver user landing on the button alone would hear "Cancel request,
            // button" with no idea why — so the state travels with it as a hint.
            .accessibilityHint(copy.state)
        }
    }

    /// The ADMIN's toggle — today's control, unchanged, including the awaiting shape.
    @ViewBuilder private func adminPhotographerToggle(_ member: ClickMembersModel.Member) -> some View {
        let photographyState = ClickMembersModel.photographyState(
            canCapture: member.canCapture, requestState: member.captureRequestState)
        let isAwaiting = photographyState == .awaiting
        let binding = Binding<Bool>(
            get: { photographyState == .on },
            set: { newValue in
                // Awaiting is not an edge the viewer can drive — the control is disabled, and this guard
                // is the belt to that brace.
                guard !isAwaiting else { return }
                guard newValue != (photographyState == .on) else { return }
                if newValue {
                    // Off → on: disclose first, write on confirm. The toggle does NOT move here; it
                    // follows the model once the write lands, so a cancelled dialog leaves it honest.
                    confirmBecomePhotographer = true
                } else if model.viewerIsOnlyPhotographer {
                    // On → off, and nobody else can shoot: warn first, write on confirm.
                    confirmLastPhotographer = true
                } else {
                    Task { await model.relinquish() }
                }
            }
        )
        LabeledContent {
            Toggle("I take photos here", isOn: binding)
                .labelsHidden()
                .disabled(isAwaiting || model.changingPhotographerRole)
                // The switch never had an identifier, so nothing could drive it. It has one now.
                .accessibilityIdentifier("photography-role-toggle")
        } label: {
            Text("I take photos here")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        // THE WAY BACK OUT OF A WAITING REQUEST (ADR-0025 §6.5). `awaiting` is the one state whose toggle
        // is disabled, so without this the member who changed their mind had no affordance at all — their
        // only route out was to wait for a grant they had already decided against and then relinquish it.
        // NO confirmation dialog: cancelling your own unanswered request is non-destructive and reversible
        // in one tap, and friction on the exit from a consent is exactly what §6.1 forbids.
        if isAwaiting {
            Button("Cancel request") {
                Task { await model.cancelCaptureRequest() }
            }
            // LEGIBILITY ON A CARD PLATE — the house convention. `translucentCardList()` pins the whole
            // List's tint to `CardSurfacePalette.panel` (white 0.16) so the NAV BAR's chrome reads
            // panel-grey. `.tint` is an environment value, so it reaches every descendant: a button in the
            // list BODY whose style FOLLOWS the tint (`.automatic`, `.borderless`) renders near-black on a
            // near-black card, effectively invisible.
            //
            // This previously used `.borderless` + `.tint(Color.accentColor)`. That is hue-correct but
            // CONTRAST-FRAGILE — a translucent label over the live camera backdrop measured 1.63:1 on a
            // bright scene and 1.94:1 with no camera frame, barely better than the bug it replaced.
            // `StableProminentButtonStyle` is the settled answer instead: an OPAQUE blue fill with a
            // hard-coded white label never consults the tint at all, so contrast is a constant 4.02:1 no
            // matter what the camera is pointed at.
            //
            // `expandsToFullWidth: false` because this is an INLINE row action sitting beside the toggle it
            // undoes — full width is reserved for a screen's main action.
            .buttonStyle(StableProminentButtonStyle(expandsToFullWidth: false))
            .disabled(model.changingPhotographerRole)
            .accessibilityIdentifier("photography-cancel-request")
        }
        if let caption = caption(for: member) {
            HStack(spacing: 6) {
                if model.changingPhotographerRole { ProgressView() }
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The MEMBER row's copy and action, as a pure mapping — so the four states can be asserted in a
    /// test rather than only ever eyeballed on a simulator. There were no tests on this view at all.
    ///
    /// Four states from three, deliberately. `photographyState` stays a THREE-state derivation and does
    /// NOT grow a `.declined` case (see `ClickMembersModel.photographyState` for why that argument was
    /// settled); declined is `.off` plus the stamp, exactly as `caption(for:)` already reads it. Note
    /// that never-asked and declined resolve to the SAME button — asking again is asking — and differ
    /// only in whether a caption explains that someone already said no.
    static func memberPhotographyCopy(canCapture: Bool,
                                      requestState: CaptureRequestState) -> MemberPhotographyCopy {
        switch ClickMembersModel.photographyState(canCapture: canCapture, requestState: requestState) {
        case .on:
            return MemberPhotographyCopy(
                state: "Photographer",
                button: "Relinquish photographer access",
                action: .relinquish,
                // The disclosure stays up for as long as the role is held, not just at the moment of
                // consent — one you can read only once is one you cannot check later.
                caption: "Your account email is written into every photo you take here.")
        case .awaiting:
            return MemberPhotographyCopy(
                state: "Waiting for an admin",
                button: "Cancel request",
                action: .cancel,
                // No caption: the state label already says it, and saying it twice is noise.
                caption: nil)
        case .off:
            return MemberPhotographyCopy(
                state: "Not a photographer",
                button: "Ask to be a photographer",
                action: .ask,
                // A decline is surfaced. It used to render identically to never-asked, so a member
                // could not tell "nobody has looked at this" from "someone looked, and said no". The
                // "you can ask again" half now lives in the button, so the caption is just the fact.
                caption: requestState == .declined ? "An admin declined." : nil)
        }
    }

    /// The member row's resolved copy — state on the left, one button on the right, an optional line
    /// beneath.
    struct MemberPhotographyCopy: Equatable {
        let state: String
        let button: String
        let action: MemberPhotographyAction
        let caption: String?
    }

    /// What the member row's single button does. Also carries its accessibility identifier, so the id
    /// and the action can never drift apart: an id whose meaning changes under a driver is a footgun,
    /// which is why these are state-suffixed rather than one stable "photography-action" slot.
    enum MemberPhotographyAction: Equatable {
        case ask
        case cancel
        case relinquish

        var accessibilityIdentifier: String {
            switch self {
            case .ask:        return "photography-ask"
            case .cancel:     return "photography-cancel-request"
            case .relinquish: return "photography-relinquish"
            }
        }
    }

    /// The line underneath the toggle, driven by the model's TOTAL derivation (see
    /// `ClickMembersModel.photographyState`) so an `approved`-with-no-grant row (a removed-then-rejoined
    /// member) and a `self_granted` row both land somewhere real rather than rendering nothing.
    private func caption(for member: ClickMembersModel.Member) -> String? {
        switch ClickMembersModel.photographyState(canCapture: member.canCapture,
                                                  requestState: member.captureRequestState) {
        case .on:
            // The disclosure, permanently, for as long as the role is held — not only at the moment of
            // consent. A disclosure you can read only once is one you cannot check later.
            return "Your account email is written into every photo you take here."
        case .awaiting:
            return "Waiting for an admin."
        case .off:
            // A decline is SURFACED at last. It previously rendered identically to "never asked", so a
            // member could not tell "no one has looked at this" from "someone looked, and said no".
            return member.captureRequestState == .declined
                ? "An admin declined — you can ask again."
                : nil
        }
    }

    private var footer: String {
        guard let member = model.viewerMember else {
            return "Photographers take photos under this Click — their camera recognises this Click's people and obscures everyone else."
        }
        switch ClickMembersModel.photographyState(canCapture: member.canCapture,
                                                  requestState: member.captureRequestState) {
        case .on:
            return "Your camera recognises this Click's people and obscures everyone else. You can stop being a photographer whenever you like — it takes effect straight away, and photos already taken stay where they are."
        case .awaiting:
            return "An admin decides who takes photos under this Click. Yours is waiting for one of them."
        case .off:
            // An admin has no one to ask, so the copy must not promise them a queue that never runs.
            // The MEMBER's line no longer names a switch — there isn't one on their row any more, and
            // copy that points at a control the reader cannot see is its own small lie. It opens on
            // what the button actually does instead. The ADMIN's line is unchanged: they still have a
            // switch, and they still need nobody's approval.
            return model.viewerIsAdmin
                ? "Switch this on to take photos under this Click — your camera will recognise this Click's people and obscure everyone else. As an admin here, you don't need anyone's approval."
                : "Ask to be a photographer here and your camera will recognise this Click's people and obscure everyone else. An admin approves who can."
        }
    }
}

// MARK: - Streaming section (Click posture + personal prefs)

/// The Streaming card on Click detail — **ONE card**, not three. The Click-wide posture an admin sets
/// (stream on/off + retention) reads at the top; the viewer's OWN dials on that posture — **Receive** and
/// **Notify me** — sit underneath it as QUIET rows (subdued labels, the control trailing).
///
/// The previous round shipped these as three sibling cards, each with its own header. Three peer cards say
/// three peer decisions, and they aren't: the Click's streaming posture is the loud one, and receive /
/// notify are personal preferences ON it. Folding them in says that with layout instead of copy.
///
/// The fold into one `Section` is only HALF of what makes it one card — the other half is the plating model
/// in `Theme.swift`. `cardSurface()` plates a section's rows edge-to-edge so they join into a single slab;
/// while it instead rounded and inset each row into its own pill, this "one card" rendered as five stacked
/// pills and the copy above was simply untrue on screen (Carl, on device: "one thing with sub sections").
/// If a row here ever needs to sit apart, that is a plating question, not a reason to split the Section.
///
/// Two things the fold has to get right:
///
///   * **The notify disable is row-scoped, never card-scoped.** "Notify me" is meaningless while Receive is
///     off, so it greys out — but a Section-level `.disabled` would now also reach the stream toggle and the
///     retention stepper above it, which Receive has no business gating. The notify rows carry their own
///     `Group { }.disabled(...)`.
///   * **A failed prefs load fails loud.** `ClickMembersModel.viewerMember` is `nil` until `.loaded`, so a
///     `.failed` read would otherwise silently drop both rows and the card would look like the viewer
///     simply has no settings. `viewerPrefsRows` shows an honest retry row instead (no silent fallbacks).
///
/// The membership model is **handed in**, not owned here: it is shared with the Photography section above
/// (which reads the same viewer row) and constructed once by `ClickDetailMemberPrefsSections`. This
/// section also owns the single `load()` for it — see `.task` below.
private struct ClickDetailStreamingSection: View {
    let clickID: UUID
    let category: ClickCategory
    let isAdmin: Bool
    let isActiveMember: Bool
    let viewerAccountID: UUID?
    /// The viewer's membership, shared with the Photography section (one instance, one load, one truth).
    @ObservedObject var prefsModel: ClickMembersModel
    @Binding var streamingEnabled: Bool
    let committedStreamingEnabled: Bool
    @Binding var streamTtlDays: Int
    let committedStreamTtlDays: Int
    @Binding var confirmEnableStreaming: Bool
    let onSetStreaming: (Bool) -> Void
    let onSetTtlDays: (Int) -> Void

    var body: some View {
        let streamingBinding = Binding<Bool>(
            get: { streamingEnabled },
            set: { newValue in
                guard newValue != streamingEnabled else { return }
                if newValue {
                    streamingEnabled = true
                    confirmEnableStreaming = true
                } else {
                    streamingEnabled = false
                    onSetStreaming(false)
                }
            }
        )

        Group {
            // THE ONE STREAMING CARD. Click-wide posture first (the stream toggle stays paired with
            // retention — turning streaming off/on is exactly the posture retention governs), then the
            // viewer's own Receive / Notify me as quiet rows in the same card.
            Section {
                Toggle("Stream this Click", isOn: streamingBinding)
                    .disabled(!isAdmin)

                if isAdmin {
                    Stepper(value: $streamTtlDays, in: 7...90, step: 1,
                            onEditingChanged: { editing in
                                if !editing { onSetTtlDays(streamTtlDays) }
                            }) {
                        LabeledContent("Retention") {
                            Text(Self.retentionLabel(days: streamTtlDays))
                                .font(.subheadline.weight(.medium))
                                .monospacedDigit()
                        }
                    }
                } else {
                    LabeledContent("Retention") {
                        Text(Self.retentionLabel(days: streamTtlDays))
                            .font(.subheadline.weight(.medium))
                            .monospacedDigit()
                    }
                }

                // The viewer's own dials on that posture. Gated on an ACTIVE member with a session — both
                // write under the viewer's identity, so neither is meaningful without one.
                if isActiveMember, viewerAccountID != nil {
                    viewerPrefsRows
                }
            } header: {
                Text("Streaming")
                    .onFrostedBackdrop(.header)
            } footer: {
                Text(streamingFooter)
                    .onFrostedBackdrop()
            }
            .cardSurface()
        }
        // The model's single `load()` lives on the owning parent (`ClickDetailMemberPrefsSections`), not
        // here — it is shared with the Photography section above, and two `.task`s on one model would be
        // two fetches of the same rows.
        .alert("Couldn't change that",
               isPresented: Binding(get: { prefsModel.scopeFailure != nil },
                                    set: { if !$0 { prefsModel.scopeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(prefsModel.scopeFailure ?? "")
        }
        .alert("Couldn't change that",
               isPresented: Binding(get: { prefsModel.notificationsFailure != nil },
                                    set: { if !$0 { prefsModel.notificationsFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(prefsModel.notificationsFailure ?? "")
        }
    }

    /// The viewer's OWN prefs inside the Streaming card: **Receive**, then **Notify me**. Receive reads
    /// first because it gates the other (K11 #1 — you can't be notified about a Click you aren't
    /// receiving), and the notify rows carry their own `Group { }.disabled(...)` so that gate stops at
    /// them instead of reaching the posture controls above.
    ///
    /// When there's no `viewerMember` yet the row says WHY, per state: still loading, or a load that
    /// FAILED (fail-loud with a retry — a silently missing control would misread as "you have no
    /// settings"). A `.loaded` read that simply doesn't contain the viewer shows nothing; there is no
    /// personal membership row to render.
    @ViewBuilder private var viewerPrefsRows: some View {
        if let member = prefsModel.viewerMember {
            receiveRow(member)
            // ROW-scoped, not Section-scoped: the stream toggle and retention stepper share this card now
            // and must stay live when Receive is off.
            Group {
                notificationsRow(member)
            }
            .disabled(member.receiveScope == .off)
        } else {
            switch prefsModel.state {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading your settings…").font(.caption).foregroundStyle(.secondary)
                }
            case .failed:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Couldn't load your receive settings. The Click's own streaming is unaffected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    // Content-width inline recovery — same reasoning as the Photography retry above.
                    Button("Try again") { Task { await prefsModel.load() } }
                        .buttonStyle(StableProminentButtonStyle(expandsToFullWidth: false))
                }
                .accessibilityIdentifier("viewer-prefs-failed")
            case .loaded:
                EmptyView()
            }
        }
    }

    /// RECEIVE — the viewer's delivery scope, as a quiet row: a subdued label with the segmented control
    /// TRAILING. `.labelsHidden()` drops the Picker's own label (the row's label is `LabeledContent`'s) and
    /// `.fixedSize` holds the control at its intrinsic width, so it sits at the trailing edge instead of
    /// stretching the full row — a full-width control would read as a headline decision, which this isn't.
    @ViewBuilder private func receiveRow(_ member: ClickMembersModel.Member) -> some View {
        let allowsEverything = (category != .school) || isAdmin || member.canCapture
        let showsEverything = allowsEverything || member.receiveScope == .all
        let scopeBinding = Binding<ReceiveScope>(
            get: { member.receiveScope },
            set: { newScope in Task { await prefsModel.setReceiveScope(newScope) } }
        )
        LabeledContent {
            Picker("Receive", selection: scopeBinding) {
                Text("Off").tag(ReceiveScope.off)
                Text("My family").tag(ReceiveScope.mine)
                if showsEverything {
                    Text("Everything").tag(ReceiveScope.all)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize(horizontal: true, vertical: false)
            .disabled(prefsModel.changingScope)
        } label: {
            Text("Receive")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    /// NOTIFY ME — the viewer's push poke, as the matching quiet row. Relabelled from "Notifications": in a
    /// card the viewer's other row is "Receive", so the personal verb reads truer than the feature noun.
    /// The toggle keeps its own `pushDisabled` gate (streaming off, or receive off) on top of the
    /// row-scoped disable its caller applies.
    @ViewBuilder private func notificationsRow(_ member: ClickMembersModel.Member) -> some View {
        let pushDisabled = !streamingEnabled || member.receiveScope == .off
        let notificationsBinding = Binding<Bool>(
            get: { member.streamNotificationsEnabled && !pushDisabled },
            set: { newValue in
                guard !pushDisabled else { return }
                Task { await prefsModel.setStreamNotificationsEnabled(newValue) }
            }
        )
        // ONE List row: the toggle and the sentence explaining why it is dead. Tucked UNDER "Notify me" with
        // NO hairline above it (Carl) — it explains that row specifically and has to read as belonging to
        // it, not as a peer sub-row of the Streaming card. A separate row cannot express that: a Section
        // renders as one card with its rows separated by hairlines, and SwiftUI draws a separator as the
        // BOTTOM edge of the row above, so the caption cannot suppress the line over its own head (see
        // `Theme.swift` / `PlatingRig`). Same shape as `FeelSlider`, which carries its caption in-row.
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent {
                Toggle("Notify me", isOn: notificationsBinding)
                    .labelsHidden()
                    .disabled(prefsModel.changingNotifications || pushDisabled)
            } label: {
                Text("Notify me")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if pushDisabled, let helper = pushDisabledHelperText(receiveScope: member.receiveScope) {
                Text(helper)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// True when the viewer's own Receive / Notify me rows are ACTUALLY on screen. Gates the footer's
    /// Receive sentence — a non-member (or a viewer whose prefs are still loading, or failed) would
    /// otherwise read a footer describing controls they cannot see.
    private var showsViewerPrefs: Bool {
        isActiveMember && viewerAccountID != nil && prefsModel.viewerMember != nil
    }

    /// The one card's footer: the Click-wide streaming posture, plus — only when those rows render — a
    /// sentence for the viewer's own two dials.
    private var streamingFooter: String {
        let posture = isActiveMember
            ? "End-to-end encrypted — the relay never sees a face. Retention is 7 to 90 days."
            : "When streaming is on, developed photos reach this Click's members for the retention window. It's end-to-end encrypted — the relay never sees a face. Retention sets how long a photo stays available, 7 to 90 days."
        guard showsViewerPrefs else { return posture }
        return posture + " Receive is yours alone — it sets whose photos from this Click reach your phone, and Notify me tells you when they land."
    }

    private func pushDisabledHelperText(receiveScope: ReceiveScope) -> String? {
        if !streamingEnabled {
            return "Streaming is off."
        }
        if receiveScope == .off {
            return "Turn receive on first."
        }
        return nil
    }

    private static func retentionLabel(days: Int) -> String {
        days == 1 ? "1 day" : "\(days) days"
    }
}
