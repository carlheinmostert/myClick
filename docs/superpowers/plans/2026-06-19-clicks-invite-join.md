# Clicks Invite & Join — Implementation Plan (Plan 3 of 4)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let an admin generate and share a Click invite (the two-link `myclick://join?code=<token>` + an install link), and let an invitee open the link, see what they're joining, and join — becoming a member.

**Architecture:** A pure `InviteLinks` helper (URL build/parse + share message — unit-testable, no SwiftUI), a `JoinView` + `JoinViewModel` (a small peek→preview→join state machine behind an `InvitesApi` seam, with a signed-in gate), the deep-link branch in `MyClickApp.onOpenURL`, and the Invite `Section` on `ClickDetailView` (`createInvite` → `ShareLink` → `revokeInvite`). Membership only — opting a child in (the consent read-back + the cross-Click crypto wrap) is Plan 4.

**Tech stack:** Swift + SwiftUI (`ShareLink`, `sheet(item:)`, `URLComponents`), the existing `ApiClient` invite wrappers (durable invite from Plan 1; `peekInvite`/`revokeInvite` from Plan 2), XcodeGen + `xcodebuild` (iPhone 17 Pro sim), XCTest.

**Source spec:** [2026-06-19-clicks-see-create-invite-design.md](../specs/2026-06-19-clicks-see-create-invite-design.md) (D2 two-link invite, §3 flow steps 2–3, §7 invite mechanism). **Grounding:** the Plan 3 cheat-sheet (onOpenURL, URL scheme, the invite seam, ShareLink, the signed-in gate).

---

## Scope (this plan)

**In:** `InviteLinks` (build `myclick://join?code=<token>`, parse the token back, compose the two-link share message, hold the placeholder install URL); the **Invite section** on `ClickDetailView` (admin-gated: generate an invite via `createInvite`, share both links via `ShareLink`, revoke via `revokeInvite`); the **deep-link branch** in `onOpenURL` (route `myclick://join?...` to a join sheet without disturbing the magic-link auth path); **`JoinView` + `JoinViewModel`** (peek the invite → preview the Click → join → confirm; signed-in-gated). Unit tests (`InviteLinks` parse/build + `JoinViewModel` states with a fake api) + sim build green + a `-JoinRig` screenshot.

**Out (Plan 4):** the per-child opt-in toggles + the 5-second consent read-back + the guardian crypto-wrap + the admin approval surface. **Out (later):** the real App Store install URL (placeholder until published); the `https` Universal Link; multi-Click recognition.

**Live-verification constraint (same as Plan 2):** `createInvite`/`joinClick`/`peekInvite`/`revokeInvite` depend on migration `0016`, which is **staging-branch-only** — production still has the old stateless invite, and the app points at production. So peek/join cannot be exercised against the live backend; verification is **unit + rig only** (a fake `InvitesApi`, `InviteLinks` pure tests, a `-JoinRig` screenshot).

---

## File structure

- **Create:** `ios/MyClick/Clicks/InviteLinks.swift`, `ios/MyClick/Clicks/JoinViewModel.swift`, `ios/MyClick/Clicks/JoinView.swift`, `ios/MyClick/Clicks/JoinRig.swift` (DEBUG). Tests: `ios/MyClickTests/Clicks/InviteLinksTests.swift`, `ios/MyClickTests/Clicks/JoinViewModelTests.swift`.
- **Modify:** `ios/MyClick/Clicks/ClickDetailView.swift` (the line-105 `// Plan 3: Invite section here` marker → the Invite Section); `ios/MyClick/MyClickApp.swift` (the `onOpenURL` join branch + `@State pendingJoin` + `.sheet(item:)`; add the `-JoinRig` DEBUG branch).

Branch off Plan 2: `feat/clicks-invite-join` from `origin/feat/clicks-ios-browse`.

**Match these patterns:** `ShareLink(item:)` (SettingsView.swift:224); `sheet(item:)` (RosterListView.swift:687); the `InvitesApi`/`FakeInvitesApi` seam mirrors `ClicksReadApi`/`FakeClicksApi` (ClicksListModelTests.swift:7); the async-action fail-loud shape (`ClickDetailView.commitName`/`runArchive`); the `-ClicksBrowseRig` pattern (ClicksBrowseRig.swift) for `JoinRig`; founder-voice, monochrome, no-blank-form, fail-loud.

---

## Task 0: Branch + baseline build

- [ ] **Step 1:**
```bash
cd /Users/chm/dev/myClick && git fetch origin
git worktree add -b feat/clicks-invite-join .claude/worktrees/clicks-invite origin/feat/clicks-ios-browse
cd .claude/worktrees/clicks-invite/ios && xcodegen generate
xcodebuild build -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```
Expected: BUILD SUCCEEDED.

---

## Task 1: `InviteLinks` (pure URL helper) + tests

**Files:** Create `ios/MyClick/Clicks/InviteLinks.swift`, `ios/MyClickTests/Clicks/InviteLinksTests.swift`.

- [ ] **Step 1: Write the failing tests**

`ios/MyClickTests/Clicks/InviteLinksTests.swift`:

```swift
import XCTest
@testable import MyClick

final class InviteLinksTests: XCTestCase {
    func test_joinURL_roundTripsTheToken() {
        let token = "11111111-1111-1111-1111-111111111111"
        let url = InviteLinks.joinURL(token: token)
        XCTAssertEqual(url.scheme, "myclick")
        XCTAssertEqual(url.host, "join")
        XCTAssertEqual(InviteLinks.token(from: url), token)
    }

    func test_token_rejectsWrongHostAndScheme() {
        XCTAssertNil(InviteLinks.token(from: URL(string: "myclick://login-callback?code=abc")!))
        XCTAssertNil(InviteLinks.token(from: URL(string: "https://join?code=abc")!))
        XCTAssertNil(InviteLinks.token(from: URL(string: "myclick://join")!)) // no code
    }

    func test_shareMessage_containsBothLinks() {
        let token = "22222222-2222-2222-2222-222222222222"
        let msg = InviteLinks.shareMessage(token: token, clickName: "Greenfield 3B")
        XCTAssertTrue(msg.contains("Greenfield 3B"))
        XCTAssertTrue(msg.contains("myclick://join?code=\(token)"))
        XCTAssertTrue(msg.contains(InviteLinks.installURL.absoluteString))
    }
}
```

- [ ] **Step 2: Run — expect FAIL** (`InviteLinks` undefined).

```
cd ios && xcodegen generate
xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/InviteLinksTests
```

- [ ] **Step 3: Implement**

`ios/MyClick/Clicks/InviteLinks.swift`:

```swift
import Foundation

/// Build + parse the Click invite deep-link, and compose the two-link share message.
/// Pure (no SwiftUI) so it is unit-testable.
enum InviteLinks {
    /// PLACEHOLDER — the real App Store URL is unknown until the app is published.
    /// myclick.camera is the registered domain (see brand notes).
    static let installURL = URL(string: "https://myclick.camera")!

    /// The app-link an invitee taps once installed: myclick://join?code=<token>.
    static func joinURL(token: String) -> URL {
        var c = URLComponents()
        c.scheme = "myclick"
        c.host = "join"
        c.queryItems = [URLQueryItem(name: "code", value: token)]
        return c.url!
    }

    /// Extract the invite token from an incoming URL, or nil if it isn't a join link.
    static func token(from url: URL) -> String? {
        guard url.scheme == "myclick", url.host == "join" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value
    }

    /// The message the admin shares — both links + plain context. Founder voice.
    static func shareMessage(token: String, clickName: String) -> String {
        """
        You're invited to join \(clickName) on myClick.

        Don't have the app yet? Install it: \(installURL.absoluteString)
        Already have it? Open this to join: \(joinURL(token: token).absoluteString)
        """
    }
}
```

- [ ] **Step 4: Run — expect PASS.** Commit (`feat(clicks): InviteLinks — join deep-link build/parse + share message`).

---

## Task 2: `InvitesApi` seam + `JoinViewModel` + tests

**Files:** Modify `ios/MyClick/Backend/ApiClient.swift` (add the `InvitesApi` protocol + conformance). Create `ios/MyClick/Clicks/JoinViewModel.swift`, `ios/MyClickTests/Clicks/JoinViewModelTests.swift`.

- [ ] **Step 1: Add the seam** to `ApiClient.swift` (beside `ClicksReadApi`):

```swift
/// Narrow seam so JoinViewModel is unit-testable with a fake.
protocol InvitesApi: Sendable {
    func peekInvite(token: String) async throws -> PeekInviteRow?
    func joinClick(inviteToken: String) async throws -> UUID
}
extension ApiClient: InvitesApi {}
```

- [ ] **Step 2: Write the failing model tests**

`ios/MyClickTests/Clicks/JoinViewModelTests.swift`:

```swift
import XCTest
@testable import MyClick

private final class FakeInvitesApi: InvitesApi, @unchecked Sendable {
    var peek: Result<PeekInviteRow?, Error> = .success(nil)
    var join: Result<UUID, Error> = .success(UUID())
    private(set) var joinCalled = false
    func peekInvite(token: String) async throws -> PeekInviteRow? { try peek.get() }
    func joinClick(inviteToken: String) async throws -> UUID { joinCalled = true; return try join.get() }
}

@MainActor
final class JoinViewModelTests: XCTestCase {
    private func preview() -> PeekInviteRow {
        PeekInviteRow(clickID: UUID(), clickName: "Greenfield 3B", clickCategory: .school, memberCount: 12)
    }

    func test_load_signedOut_asksForSignIn_doesNotPeek() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { false })
        await m.load()
        guard case .needsSignIn = m.state else { return XCTFail("expected needsSignIn, got \(m.state)") }
    }

    func test_load_signedIn_validInvite_showsPreview() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { true })
        await m.load()
        guard case .preview(let row) = m.state else { return XCTFail("expected preview") }
        XCTAssertEqual(row.clickName, "Greenfield 3B")
    }

    func test_load_invalidInvite_showsInvalid() async {
        let api = FakeInvitesApi(); api.peek = .success(nil) // peek returns nil = invalid
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { true })
        await m.load()
        guard case .invalid = m.state else { return XCTFail("expected invalid") }
    }

    func test_join_success_confirms() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { true })
        await m.load()
        await m.join()
        XCTAssertTrue(api.joinCalled)
        guard case .joined(let name) = m.state else { return XCTFail("expected joined") }
        XCTAssertEqual(name, "Greenfield 3B")
    }

    func test_join_failure_failsLoud() async {
        let api = FakeInvitesApi(); api.peek = .success(preview())
        api.join = .failure(URLError(.notConnectedToInternet))
        let m = JoinViewModel(token: "t", api: api, isSignedIn: { true })
        await m.load(); await m.join()
        guard case .error = m.state else { return XCTFail("expected error") }
    }
}
```

- [ ] **Step 3: Implement `JoinViewModel`**

`ios/MyClick/Clicks/JoinViewModel.swift`:

```swift
import Foundation

@MainActor
final class JoinViewModel: ObservableObject {
    enum State {
        case loading
        case needsSignIn
        case preview(PeekInviteRow)
        case invalid
        case joining
        case joined(String)   // Click name
        case error(String)
    }

    @Published private(set) var state: State = .loading

    private let token: String
    private let api: InvitesApi
    private let isSignedIn: () -> Bool

    init(token: String, api: InvitesApi = Backend.api, isSignedIn: @escaping () -> Bool) {
        self.token = token
        self.api = api
        self.isSignedIn = isSignedIn
    }

    /// Peek the invite (auth required). Call again after sign-in completes.
    func load() async {
        guard isSignedIn() else { state = .needsSignIn; return }
        state = .loading
        do {
            if let row = try await api.peekInvite(token: token) {
                state = .preview(row)
            } else {
                state = .invalid   // nil = expired/revoked/used-up/not-found
            }
        } catch {
            state = .error("Couldn't open this invite. Check your connection and try again.")
        }
    }

    func join() async {
        guard case .preview(let row) = state else { return }
        state = .joining
        do {
            _ = try await api.joinClick(inviteToken: token)
            state = .joined(row.clickName)
        } catch {
            state = .error("Couldn't join \(row.clickName). Please try again.")
        }
    }
}
```

- [ ] **Step 4: Run — expect PASS.** Commit.

---

## Task 3: `JoinView` + the `onOpenURL` deep-link branch

**Files:** Create `ios/MyClick/Clicks/JoinView.swift`. Modify `ios/MyClick/MyClickApp.swift`.

- [ ] **Step 1: Build `JoinView`** — a sheet driven by the token, observing `session` for the signed-in gate. Requirements (monochrome, founder voice):
  - `@StateObject var model: JoinViewModel`; `@EnvironmentObject var session: AuthSessionModel`; `@Environment(\.dismiss)`.
  - `.task { await model.load() }`, and `.onChange(of: session.accountID) { _, id in if id != nil { Task { await model.load() } } }` so that completing sign-in re-loads (the gate clears).
  - Render per `model.state`:
    - `.loading` → a ProgressView ("Opening invite…").
    - `.needsSignIn` → "You've been invited to a myClick circle. Sign in to see it and join." + a **Sign in** button that routes to the existing `SignInView` (push or present). Hold the token; on return, the `onChange` re-loads.
    - `.preview(row)` → "You've been invited to join **\(row.clickName)**" + a secondary line (`Self.categoryLabel` + `^[\(row.memberCount) member](inflect: true)`) + a **Join** button → `await model.join()`. Honest: this slice joins you as a member; it does NOT yet bring your children in (Plan 4) — keep copy truthful, do not imply child sharing.
    - `.joining` → ProgressView.
    - `.joined(name)` → "You've joined **\(name)**." + a Done button → `dismiss()`. (After dismiss, the Clicks list reloads on next appear.)
    - `.invalid` → "This invite is no longer valid." + Close.
    - `.error(msg)` → the message + a Try again button (`await model.load()` or `model.join()` as appropriate) + Close. Fail loud.

- [ ] **Step 2: Wire the `onOpenURL` join branch** in `MyClickApp.swift`. Add `@State private var pendingJoin: JoinToken?` (a small `struct JoinToken: Identifiable { let id = UUID(); let value: String }`). At the TOP of the existing `.onOpenURL` closure, branch before the auth path:

```swift
.onOpenURL { url in
    if let token = InviteLinks.token(from: url) {
        pendingJoin = JoinToken(value: token)
        return
    }
    Task { /* …existing magic-link auth handling, unchanged… */ }
}
```

Then attach the sheet to the root scene:

```swift
.sheet(item: $pendingJoin) { join in
    NavigationStack {
        JoinView(model: JoinViewModel(token: join.value,
                                      isSignedIn: { session.accountID != nil }))
            .environmentObject(session)
    }
}
```

(Place `.sheet(item:)` on `mainScene`/`rootView` so it overlays the camera without disturbing the viewfinder's own NavigationStack. The magic-link auth branch stays byte-for-byte unchanged — only the early `InviteLinks.token(from:)` guard is added.)

- [ ] **Step 3: Verify on the sim** — add a DEBUG `JoinRig` (Task 5) OR drive the link: with the app running on the iPhone 17 Pro sim, `xcrun simctl openurl booted "myclick://join?code=<uuid>"` and confirm `JoinView` presents (it will land on `.needsSignIn` or, signed-in but against production which lacks `0016`, on `.error`/`.invalid` — that's the expected backend constraint). Screenshot the presented sheet. Commit.

---

## Task 4: Click detail Invite section (`createInvite` → `ShareLink` → revoke)

**Files:** Modify `ios/MyClick/Clicks/ClickDetailView.swift` (the line-105 marker).

- [ ] **Step 1: Replace the marker with an Invite `Section`** (admin-gated). Requirements:
  - Add `@State private var inviteToken: String?` and `@State private var inviteFailure: String?`.
  - Show the section only when `isAdmin`.
  - If `inviteToken == nil`: a "Create an invite link" button → `Task { do { inviteToken = try await Backend.api.createInvite(clickID: clickID); Haptics.tap() } catch { inviteFailure = "Couldn't create an invite. Please try again." } }`.
  - If `inviteToken != nil`: a `ShareLink(item: InviteLinks.shareMessage(token: token, clickName: name))` labelled "Share invite", **and** a "Revoke this invite" button (`confirmationDialog` → `Backend.api.revokeInvite(token: token)` → set `inviteToken = nil`; fail loud). Founder-voice copy that is honest: the link lets someone join this Click; revoking it stops new joins (it does not remove anyone already in).
  - Surface `inviteFailure` via the existing `.alert` (reuse the `dangerFailure` alert pattern at ClickDetailView.swift:129, or add a sibling).

- [ ] **Step 2: Verify on the sim** (via the rig / a created Click) — the Invite section appears for an admin, "Create an invite link" yields a token, "Share invite" opens the share sheet containing both links. Screenshot. (Live `createInvite` works against production's stateless invite too, but the durable record is staging-branch-only — fine for a render check.) Commit.

---

## Task 5: `JoinRig` + full build + sim test green + screenshots

**Files:** Create `ios/MyClick/Clicks/JoinRig.swift` (DEBUG, mirror `ClicksBrowseRig`). Modify `MyClickApp.swift` (the DEBUG rig branch).

- [ ] **Step 1:** A DEBUG-gated `-JoinRig` that presents `JoinView` with a fake `InvitesApi` returning a sample `PeekInviteRow` and `isSignedIn: { true }`, so the preview + joined states render camera-less. Mirror `ClicksBrowseRig.swift` exactly (`#if DEBUG`, launch-arg gated, production paths untouched).

- [ ] **Step 2:** `cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`. Expected: all tests pass (the new `InviteLinksTests` + `JoinViewModelTests` included); only the known FigCaptureSourceSimulator flake is acceptable.

- [ ] **Step 3:** Capture screenshots via `-JoinRig`: the **invite preview** ("You've been invited to join Greenfield 3B"), the **joined** confirmation, and (via `ClicksBrowseRig` → a Click detail) the **Invite section** with a generated link + Share. These are the proof for Carl.

- [ ] **Step 4:** Push the branch.

---

## Self-review (spec coverage)

- **D2 two-link invite** → `InviteLinks` (app-link + install placeholder) + the `ShareLink` message (Task 1, 4). **§7 deep-link** → the `onOpenURL` join branch (Task 3). **§3 step 2 (admin invites)** → Task 4. **§3 step 3 (invitee joins as member)** → `JoinView`/`JoinViewModel` (Task 2, 3). **Durable/revocable invite consumed** → `createInvite`/`revokeInvite` (Plan 1).
- **Signed-in gate** (peek + join are authenticated) → `JoinViewModel.needsSignIn` + the `onChange(session.accountID)` reload (Task 2, 3).
- **House rules** — monochrome, founder voice honest (no implied child-sharing / camera effect), fail-loud (model + invite actions), no-blank-form, both-orientation (sheet/List inherit it).
- **No placeholders / type consistency:** `InviteLinks` + `JoinViewModel` + `InvitesApi` are complete code; the views reference exact patterns (`ShareLink`, `sheet(item:)`, `categoryLabel`, the fail-loud `commitName` shape). `JoinToken`/`PeekInviteRow`/`InvitesApi` are defined once and consumed consistently.

## Hand-off to Plan 4

- **Plan 4 (opt-in/approve/crypto):** extends `JoinView` (or a post-join step) with the per-child opt-in toggles + the 5-second consent read-back; the guardian's group-key wrap of the child's content key at opt-in; and the admin approval surface (`get_pending_approvals` → `approve_optin`/`reject_optin`) on `ClickDetailView`. This completes the "share a child in → approve → roster" loop. Device-truth (Enclave + the cross-device handshake).
- **Open (recorded):** the install URL placeholder (real App Store URL at publish); the `https` Universal Link upgrade; the account-identity gap (member names) still parked.
