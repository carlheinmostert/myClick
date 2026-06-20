# Clicks iOS Browse — Implementation Plan (Plan 2 of 4)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the "coming soon" Clicks chip into a real, browsable feature — a Clicks list, a create-a-Click flow (family/school/peer, minted-with-a-default-name), and a Click detail screen (inline rename, type, member count) — built on Plan 1's `list_my_clicks` read.

**Architecture:** A new `ios/MyClick/Clicks/` feature folder (a `@MainActor ObservableObject` model + three SwiftUI `List`-based screens), reading through a narrow `ClicksReadApi` protocol seam (so the model is unit-testable with a fake). The Backend layer (`ApiClient`/`ApiTypes`) gains the Swift wrappers + Codable row/param types for Plan 1's new RPCs. All sim-renderable — no Enclave or camera needed to browse/create Clicks.

**Tech stack:** Swift + SwiftUI, the existing `ApiClient` (Supabase RPC wrappers), XcodeGen + `xcodebuild` (iPhone 17 Pro simulator), XCTest. Depends on Plan 1's migration `0016` being applied to the staging Supabase branch (it is).

**Source spec:** [2026-06-19-clicks-see-create-invite-design.md](../specs/2026-06-19-clicks-see-create-invite-design.md) (§5 Screens). **Grounding:** the iOS UI cheat-sheet captured for this plan (nav chips, inline-rename, mint-with-default, ApiClient seams, the active-Click-stamp rule).

---

## Scope (this plan)

**In:** `MembershipState` Swift enum; `MyClickRow`/`PeekInviteRow` + param Codable types; `ApiClient` wrappers (`listMyClicks`, `peekInvite`, `revokeInvite`, `updateClick`) + a `callTableNoParams` helper + a `ClicksReadApi` protocol seam; `ClicksListModel`; `ClicksListView` (wired into the viewfinder's Clicks chip, replacing the placeholder); a create-a-Click flow (category pick → mint-with-default → push detail); `ClickDetailView` (inline rename, type badge, member count, leave/archive danger zone). Unit tests (Codable round-trips + model logic). Sim build + test green.

**Out (later plans):**
- **Member list *with names*** — blocked on the account-identity gap (no account display-name). Plan 2 shows a member **count** (from `list_my_clicks.member_count`); the named roster + the identity decision is deferred. **This is the one open design choice in this plan — flag it for Carl.**
- The **Invite** button/flow on Click detail (generate + share + join) — **Plan 3**.
- Opt-in / approval surface + the cross-Click crypto wrap — **Plan 4**.
- Multi-Click recognition / a recognition-context switcher — a later slice. Plan 2 must NOT change the active-Click stamp.

---

## File structure

- **Create:**
  - `ios/MyClick/Clicks/ClicksListModel.swift` — `@MainActor final class ClicksListModel: ObservableObject` (loads via `ClicksReadApi`).
  - `ios/MyClick/Clicks/ClicksListView.swift` — the list + empty state + create entry.
  - `ios/MyClick/Clicks/CreateClickView.swift` — category pick → mint → push detail (or fold into the list as a sheet/inline minter).
  - `ios/MyClick/Clicks/ClickDetailView.swift` — inline rename + type + member count + leave/archive.
  - `ios/MyClickTests/Clicks/ClicksListModelTests.swift` — model logic with a fake api.
  - `ios/MyClickTests/Clicks/ClicksApiTypesTests.swift` — Codable round-trips for the new row/param types.
- **Modify:**
  - `ios/MyClick/Backend/ApiTypes.swift` — add `MembershipState`, `MyClickRow`, `PeekInviteRow`, `PeekInviteParams`, `RevokeInviteParams`, `UpdateClickParams`.
  - `ios/MyClick/Backend/ApiClient.swift` — add `callTableNoParams`, the four wrappers, and the `ClicksReadApi` protocol + `extension ApiClient: ClicksReadApi {}`.
  - `ios/MyClick/Viewfinder/ViewfinderView.swift` — replace the Clicks placeholder `Button`/alert with a `NavigationLink → ClicksListView`; remove `showClicksComingSoon`.

Work on a feature branch off `staging`: `feat/clicks-ios-browse` (stacked on `feat/clicks-backend-foundation` if Plan 1 hasn't merged to staging yet — see Task 0).

**Match these exact patterns (from the cheat-sheet):** `navChip(_:)` + the navChips overlay order (chips render below the floating pill; gated by `!model.showReview`); `RosterListView` for List+empty-state+rows; the `editedName`/`@FocusState nameFocused`/`TextField`+`DashedUnderline`+`.onChange(of: nameFocused){ commit }` inline-rename block (RosterListView.swift:518-540) with a fail-loud clash/error message; `defaultNewLookName` (RosterListView.swift:789) + `firstClickName = "My family"` for mint-with-default; row CodingKeys map to **bare** column names; house style monochrome white/`.secondary` (no colour), founder-voice copy. `DashedUnderline` is in `ios/MyClick/Enrolment/EnrolmentView.swift`.

---

## Task 0: Branch

- [ ] **Step 1: Create the feature branch** (stacked on Plan 1's branch so the new RPC wrappers compile against a tree that knows the migration is applied; the migration file itself is irrelevant to the Swift build).

```bash
cd /Users/chm/dev/myClick
git fetch origin
git worktree add -b feat/clicks-ios-browse .claude/worktrees/clicks-ios origin/feat/clicks-backend-foundation
```

- [ ] **Step 2: Generate the project + baseline build green**

```bash
cd /Users/chm/dev/myClick/.claude/worktrees/clicks-ios/ios && xcodegen generate
xcodebuild build -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```
Expected: BUILD SUCCEEDED (the known FigCaptureSourceSimulator flake, if it appears, is unrelated).

---

## Task 1: Backend Swift layer — types, wrappers, protocol seam

**Files:** Modify `ios/MyClick/Backend/ApiTypes.swift`, `ios/MyClick/Backend/ApiClient.swift`. Test `ios/MyClickTests/Clicks/ClicksApiTypesTests.swift`.

- [ ] **Step 1: Write the failing Codable round-trip test**

`ios/MyClickTests/Clicks/ClicksApiTypesTests.swift`:

```swift
import XCTest
@testable import MyClick

final class ClicksApiTypesTests: XCTestCase {
    func test_myClickRow_decodesBareColumns() throws {
        let json = """
        {"click_id":"11111111-1111-1111-1111-111111111111","name":"Greenfield 3B",
         "category":"school","can_capture":false,"is_admin":true,"state":"active","member_count":12}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(MyClickRow.self, from: json)
        XCTAssertEqual(row.name, "Greenfield 3B")
        XCTAssertEqual(row.category, .school)
        XCTAssertEqual(row.isAdmin, true)
        XCTAssertEqual(row.state, .active)
        XCTAssertEqual(row.memberCount, 12)
    }

    func test_peekInviteRow_decodesBareColumns() throws {
        let json = """
        {"click_id":"22222222-2222-2222-2222-222222222222","click_name":"Greenfield 3B",
         "click_category":"school","member_count":12}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(PeekInviteRow.self, from: json)
        XCTAssertEqual(row.clickName, "Greenfield 3B")
        XCTAssertEqual(row.clickCategory, .school)
        XCTAssertEqual(row.memberCount, 12)
    }

    func test_membershipState_roundTrips() throws {
        for s in [MembershipState.pending, .active, .left, .removed] {
            let data = try JSONEncoder().encode(s)
            XCTAssertEqual(try JSONDecoder().decode(MembershipState.self, from: data), s)
        }
    }
}
```

- [ ] **Step 2: Run it — expect FAIL** (types undefined).

```
cd ios && xcodegen generate
xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ClicksApiTypesTests
```
Expected: compile failure / FAIL ("cannot find 'MyClickRow' in scope").

- [ ] **Step 3: Add the enum + types** to `ApiTypes.swift` (the `MembershipState` next to the enum-mirrors block ~line 16; the rows in a new `// MARK: - Family 3 row types (table-returning click RPCs)` block; reuse the existing `ClickCategory`).

```swift
/// public.membership_state — the lifecycle of an account's membership in a Click.
enum MembershipState: String, Codable, Sendable {
    case pending, active, left, removed
}

// MARK: - Family 3 row types (table-returning click RPCs)

/// Row of `list_my_clicks()`. CodingKeys map to BARE column names (no p_ prefix).
struct MyClickRow: Decodable, Sendable, Identifiable {
    let clickID: UUID
    let name: String
    let category: ClickCategory
    let canCapture: Bool
    let isAdmin: Bool
    let state: MembershipState
    let memberCount: Int
    var id: UUID { clickID }
    enum CodingKeys: String, CodingKey {
        case clickID = "click_id"
        case name, category
        case canCapture = "can_capture"
        case isAdmin = "is_admin"
        case state
        case memberCount = "member_count"
    }
}

/// Row of `peek_invite(token)`.
struct PeekInviteRow: Decodable, Sendable {
    let clickID: UUID
    let clickName: String
    let clickCategory: ClickCategory
    let memberCount: Int
    enum CodingKeys: String, CodingKey {
        case clickID = "click_id"
        case clickName = "click_name"
        case clickCategory = "click_category"
        case memberCount = "member_count"
    }
}

struct PeekInviteParams: Encodable, Sendable {
    var token: String
    enum CodingKeys: String, CodingKey { case token = "p_invite_token" }
}
struct RevokeInviteParams: Encodable, Sendable {
    var token: String
    enum CodingKeys: String, CodingKey { case token = "p_invite_token" }
}
struct UpdateClickParams: Encodable, Sendable {
    var clickID: UUID
    var name: String?
    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case name = "p_name"
    }
}
```

- [ ] **Step 4: Add the helper + wrappers + protocol** to `ApiClient.swift` (the `callTableNoParams` beside `callVoidNoParams` ~line 486; the wrappers in the Family 3 section ~line 76/227; the protocol near the file's other protocol seams).

```swift
private func callTableNoParams<R: Decodable & Sendable>(_ name: String) async throws -> [R] {
    try await client.rpc(name).execute().value
}

// MARK: - Family 3: Click reads + invite lifecycle (Plan 1 — migration 0016)

func listMyClicks() async throws -> [MyClickRow] {
    try await callTableNoParams("list_my_clicks")
}

func peekInvite(token: String) async throws -> PeekInviteRow? {
    let rows: [PeekInviteRow] = try await callTable("peek_invite", params: PeekInviteParams(token: token))
    return rows.first   // empty result = invalid/expired/revoked invite
}

func revokeInvite(token: String) async throws {
    try await callVoid("revoke_invite", params: RevokeInviteParams(token: token))
}

func updateClick(clickID: UUID, name: String) async throws {
    try await callVoid("update_click", params: UpdateClickParams(clickID: clickID, name: name))
}

/// Narrow seam so ClicksListModel is unit-testable with a fake (mirrors ClickProvisioningApi).
protocol ClicksReadApi: Sendable {
    func listMyClicks() async throws -> [MyClickRow]
}
extension ApiClient: ClicksReadApi {}
```

- [ ] **Step 5: Run the test — expect PASS** (same command as Step 2). Then commit:

```bash
git add ios/MyClick/Backend/ApiTypes.swift ios/MyClick/Backend/ApiClient.swift ios/MyClickTests/Clicks/ClicksApiTypesTests.swift
git commit -m "feat(clicks): Swift wrappers + Codable types for list_my_clicks/peek_invite/revoke_invite

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 2: `ClicksListModel` (@MainActor ObservableObject) + tests

**Files:** Create `ios/MyClick/Clicks/ClicksListModel.swift`, `ios/MyClickTests/Clicks/ClicksListModelTests.swift`.

- [ ] **Step 1: Write the failing model tests** (mirror the `AuthSessionModel`/fake-api test pattern).

`ios/MyClickTests/Clicks/ClicksListModelTests.swift`:

```swift
import XCTest
@testable import MyClick

private final class FakeClicksApi: ClicksReadApi, @unchecked Sendable {
    var result: Result<[MyClickRow], Error> = .success([])
    func listMyClicks() async throws -> [MyClickRow] { try result.get() }
}

@MainActor
final class ClicksListModelTests: XCTestCase {
    private func row(_ name: String, admin: Bool = false, count: Int = 1) -> MyClickRow {
        MyClickRow(clickID: UUID(), name: name, category: .peer, canCapture: false,
                   isAdmin: admin, state: .active, memberCount: count)
    }

    func test_load_populatesClicks() async {
        let api = FakeClicksApi(); api.result = .success([row("Greenfield 3B")])
        let m = ClicksListModel(api: api)
        await m.load()
        XCTAssertEqual(m.clicks.map(\.name), ["Greenfield 3B"])
        XCTAssertNil(m.errorMessage)
        XCTAssertFalse(m.isLoading)
    }

    func test_load_failure_setsFriendlyError_keepsOldData() async {
        let api = FakeClicksApi(); api.result = .success([row("Family")])
        let m = ClicksListModel(api: api); await m.load()
        api.result = .failure(URLError(.notConnected)); await m.load()
        XCTAssertEqual(m.clicks.map(\.name), ["Family"]) // last-good retained, not blanked
        XCTAssertNotNil(m.errorMessage)
    }

    func test_isEmpty_trueOnlyWhenLoadedAndEmpty() async {
        let api = FakeClicksApi(); let m = ClicksListModel(api: api)
        XCTAssertFalse(m.isEmpty)        // before first load — not "empty", just unloaded
        await m.load()
        XCTAssertTrue(m.isEmpty)         // loaded + zero
    }
}
```

- [ ] **Step 2: Run — expect FAIL** (`ClicksListModel` undefined).

- [ ] **Step 3: Implement the model**

`ios/MyClick/Clicks/ClicksListModel.swift`:

```swift
import Foundation

@MainActor
final class ClicksListModel: ObservableObject {
    @Published private(set) var clicks: [MyClickRow] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var hasLoaded = false

    private let api: ClicksReadApi

    init(api: ClicksReadApi = Backend.api) {
        self.api = api
    }

    /// True only after a load that returned zero Clicks (not while still unloaded).
    var isEmpty: Bool { hasLoaded && clicks.isEmpty }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            clicks = try await api.listMyClicks()
            errorMessage = nil
        } catch {
            // Fail loud, but keep the last-good list so the UI does not blank on a blip.
            errorMessage = "Couldn't refresh your Clicks. Pull to try again."
        }
        hasLoaded = true
    }
}
```

(Confirm `Backend.api` is the shared `ApiClient` — it is, per `ios/MyClick/Backend/Backend.swift`. If the default-arg type is `ClicksReadApi`, `Backend.api` must satisfy it — it does via the `extension ApiClient: ClicksReadApi`.)

- [ ] **Step 4: Run — expect PASS.** Commit:

```bash
git add ios/MyClick/Clicks/ClicksListModel.swift ios/MyClickTests/Clicks/ClicksListModelTests.swift
git commit -m "feat(clicks): ClicksListModel (load via list_my_clicks, fail-loud, retain last-good)

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 3: `ClicksListView` + wire the Clicks chip

**Files:** Create `ios/MyClick/Clicks/ClicksListView.swift`. Modify `ios/MyClick/Viewfinder/ViewfinderView.swift`.

- [ ] **Step 1: Build `ClicksListView`** — a `List` mirroring `RosterListView` exactly in structure + house style (monochrome). Requirements:
  - `@StateObject var model: ClicksListModel` (created with the default `Backend.api`); `.task { await model.load() }` + `.refreshable { await model.load() }`.
  - `.navigationTitle("Clicks")`.
  - One `Section`. If `model.isEmpty`: a founder-voice empty state — e.g. `Text("No Clicks yet. Your family is your first one; create a class or school Click to share who the camera recognises.")` `.foregroundStyle(.secondary)`. (Honest: do NOT promise camera behaviour this slice does not deliver.)
  - A `ForEach(model.clicks)` of `NavigationLink { ClickDetailView(click: row) } label: { row UI }`. The row shows: the Click `name`; a secondary caption with the category + `^[\(row.memberCount) member](inflect: true)` (reuse the inflect idiom); a small "Admin" marker when `row.isAdmin` (text/weight, NOT colour). The account's own family Click reads naturally (its name is "My family").
  - A create entry: a `Section` (or toolbar `+`) with a "New Click" affordance styled like the dashed-capsule `addALookChip` (RosterListView.swift:759) → presents `CreateClickView` (Task 4) as a sheet or pushes it.
  - If `model.errorMessage != nil`, show it as a non-blocking secondary footer line.

- [ ] **Step 2: Replace the placeholder chip** in `ViewfinderView.swift`. Swap the `Button { showClicksComingSoon = true } label: { navChip("person.line.dotted.person") }` (lines 328-334) for:

```swift
NavigationLink {
    ClicksListView()
} label: {
    navChip("person.line.dotted.person")
}
.accessibilityLabel("Clicks")
```

Then delete `@State private var showClicksComingSoon = false` (line 69) and the `.alert("Clicks", isPresented: $showClicksComingSoon)` block (lines 773-777). **Preserve** the `if !model.showReview` gate and the navChips-overlay-before-pill order — do not reorder overlays.

- [ ] **Step 3: Verify it renders on the sim** (this replaces a per-line test for a SwiftUI view). Build + launch on the iPhone 17 Pro simulator, tap the Clicks chip, confirm the list pushes and shows the signed-in account's Clicks (at least "My family"). Capture a screenshot. (Behavioral data comes from the staging branch via the signed-in account.)

- [ ] **Step 4: Commit.**

```bash
git add ios/MyClick/Clicks/ClicksListView.swift ios/MyClick/Viewfinder/ViewfinderView.swift
git commit -m "feat(clicks): Clicks list screen, wired into the nav chip (retires the #71 placeholder)

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 4: Create-a-Click (category pick → mint-with-default → push detail)

**Files:** Create `ios/MyClick/Clicks/CreateClickView.swift`. (Reuses `ApiClient.createClick` + the group-key distribution already invoked inside the create path.)

- [ ] **Step 1: Build the category picker** — three options (`family` / `school` / `peer`), each a tappable card with a one-line founder-voice description of what the preset means (e.g. school = "admin and chosen staff capture; everyone else just shares their child"). Monochrome; selection by shape/weight, not colour. No blank name field on this screen.

- [ ] **Step 2: On pick, mint-with-default then push detail.** On selecting a category: `Haptics.tap()`, compute a default name (`"New Click"`, or category-flavoured: school → "New school Click", peer → "New circle"), call `try await Backend.api.createClick(name: defaultName, category: picked)`, then navigate to `ClickDetailView(clickID:, name: defaultName, category: picked, isAdmin: true)` so the user lands on the new Click and renames inline. **Do NOT call `AppSettings.storeActiveClickID`** — a new non-family Click must not change the recognition context (cheat-sheet §6). Fail loud on the create error (a visible message; never silently swallow).

- [ ] **Step 3: Verify on the sim** — pick "Peer cohort", confirm a Click is minted and you land on its detail with an editable default name; confirm via `list_my_clicks` (re-open the list) that the new Click appears and the family Click's recognition stamp is unchanged (the camera still recognises the family roster). Screenshot.

- [ ] **Step 4: Commit.**

---

## Task 5: `ClickDetailView` (inline rename + type + member count + leave/archive)

**Files:** Create `ios/MyClick/Clicks/ClickDetailView.swift`. (Uses `ApiClient.updateClick`, `leaveClick`, `archiveClick`.)

- [ ] **Step 1: Build the detail screen.**
  - Header: the Click name as the **inline-rename** field — copy the `editedName` + `@FocusState nameFocused` + `TextField`+`DashedUnderline`+`.onChange(of: nameFocused){ commitName() }` block from `RosterListView.swift:518-540` verbatim in shape. `commitName()` trims, reverts blank/unchanged, calls `try await Backend.api.updateClick(clickID:, name:)`, and on failure sets a visible message + reverts the field (fail loud, never throw into the UI) — mirror `commitLookName()` (RosterListView.swift:821).
  - A read-only type badge (family/school/peer) — text, not colour.
  - The member count line (`^[\(memberCount) member](inflect: true)`). Note: this is the count from `list_my_clicks`; a *named* roster is deferred (account-identity gap) — do not attempt to list members by name.
  - A "danger zone" `Section`: **Leave** (for a non-admin or non-family member; `confirmationDialog` → `Backend.api.leaveClick(clickID:)`) and, for an admin, **Archive** (`confirmationDialog` → `archiveClick`). Founder-voice copy, honest about consequences. After either, pop back and trigger the parent list to reload.
  - The **Invite** section is intentionally absent (Plan 3 adds it) — leave a clear `// Plan 3: Invite section here` marker.

- [ ] **Step 2: Verify on the sim** — open a Click, rename it inline (tap the dashed name, type, focus out), re-open the list and confirm the new name persisted (round-trips through `update_click` against the staging branch). Screenshot the rename.

- [ ] **Step 3: Commit.**

---

## Task 6: Full build + sim test green + screenshots

- [ ] **Step 1:** `cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`. Expected: all tests pass (the `ClicksApiTypesTests` + `ClicksListModelTests` included); the only acceptable failure is the known FigCaptureSourceSimulator camera flake.

- [ ] **Step 2:** Capture sim screenshots of: the Clicks list, the create-category pick, a Click detail with the inline rename. These are the proof for Carl.

- [ ] **Step 3:** Push the branch. (The staging-line merge is handled at execution time per the standard flow.)

---

## Self-review (spec coverage)

- **Spec §5 Clicks list** → Task 3. **Create-a-Click (3 categories, mint-with-default, no blank form)** → Task 4. **Click detail (name inline-edit, type, leave/archive)** → Task 5. **Member list** → deferred to a member **count** (Task 5) + recorded below (account-identity gap).
- **`list_my_clicks` read foundation consumed** → Tasks 1–2. **Recognition unchanged / stamp untouched** → enforced in Task 4 (no `storeActiveClickID`).
- **House rules** — monochrome (no colour-coding), founder voice, inline rename (no blank form / no Save), both-orientation (List screens inherit it), fail-loud (model + commit paths) — specified in each task.
- **No placeholders / type consistency:** complete code for the backend layer + model; the views reference the exact named patterns (`editedName`/`nameFocused`/`DashedUnderline`/`commitName`, `defaultNewLookName`, `navChip`). `MyClickRow`/`PeekInviteRow`/`MembershipState`/`ClicksReadApi` are defined in Task 1 and consumed consistently thereafter.

## Hand-off to Plan 3 / open items

- **Account-identity gap (Carl's call):** Plan 2 ships member **count**, not a named roster. Before the member-list-with-names UI, decide how members are identified — by their self-enrolled person name (many parents won't have one) / an added account display-name / email. Recorded for Carl's review.
- **Plan 3 (invite & join):** adds the Invite section to `ClickDetailView` (`createInvite` → two-link share via `myclick://join?code=<token>`), the `onOpenURL` join handler, and the join/consent screen (`peekInvite` → `joinClick`). The wrappers (`createInvite`, `joinClick` already exist; `peekInvite`, `revokeInvite` added here) are ready.
- **Plan 4 (opt-in/approve/crypto):** the cross-Click opt-in + the guardian-wraps-at-opt-in handshake + the approval surface.
