import SwiftUI

/// The Click-rename commit, lifted out of `ClickDetailView` so it can be tested.
///
/// **Why this is a model and not a `private func` on the view.** The rename shipped broken and nothing
/// caught it: the only commit path that ever fired was the keyboard's return key, so every other way of
/// leaving the screen silently discarded the edit. That defect was unreachable from `MyClickTests`
/// because the logic lived in a `private func` on a `View` struct. The rules here — when a commit is a
/// no-op, when it is a duplicate, what happens to the field after a failure — are now plain async
/// functions on a plain object, so a test can assert them without a simulator.
///
/// **Why the focus path is not used.** The name field lives in `ToolbarItem(.principal)`, and
/// `InlineNameAutoFocus` records a device-confirmed finding (build 1116, `focusedAfterRaise:false`
/// across all 15 retries) that `@FocusState` is silently dropped for a `TextField` hosted there — the
/// toolbar's backing `UITextField` mounts inside a `UINavigationBar` hosting controller the SwiftUI
/// focus system does not reliably reach. So a `true → false` transition may never be observed, and a
/// fix that worked by driving focus would be a no-op that fires no event at all. Every trigger in
/// `ClickDetailView` therefore calls `commit(surfacing:)` DIRECTLY and none of them consult focus.
///
/// **Why the failure has two destinations.** A rename started as the screen is being torn down still
/// completes — the write runs on an unstructured `Task` that is not bound to view lifetime — but its
/// error message has nowhere to land, because the alert it drives is bound to state on a view that no
/// longer exists. That is a silent failure, which the house forbids. `Surface` names the destination
/// explicitly at each call site rather than guessing: a commit from a live screen shows its own alert,
/// a commit from an exit path hands the message to a surviving ancestor. Both are never used at once,
/// so the user never sees the same failure twice.
@MainActor
final class ClickRenameModel: ObservableObject {

    /// Where a failure from THIS commit should be shown. Chosen by the caller, because only the caller
    /// knows whether the screen it is running on is about to exist.
    enum Surface {
        /// The screen is alive and stays alive — its own alert can show the message.
        case inView
        /// The screen is going away (Done, back, a push, backgrounding). The message is handed to a
        /// surviving ancestor instead; the view's own alert would be bound to state nobody renders.
        case onAncestor((String) -> Void)
    }

    /// The live text in the rename field. Bound directly to the `TextField`.
    @Published var editedName: String

    /// The last value successfully persisted — the one a blank, unchanged or failed edit reverts to,
    /// and the name every other section of the screen reads.
    @Published private(set) var committedName: String

    /// A failure from a `.inView` commit. Drives the screen's own alert; always `nil` after a success.
    @Published var failure: String?

    private let clickID: UUID
    private let seal: (String, UUID) async throws -> Data
    private let write: (UUID, String) async throws -> Void
    private let onCommitted: (String) -> Void

    /// The name currently being written, if any. This is the duplicate-write guard and it is NOT
    /// decoration: `committedName` only advances after the round-trip returns, so two triggers firing
    /// close together — tapping away and then immediately tapping Done — would both see the edit as
    /// "changed" and send the same rename twice. Guarding on the in-flight value collapses that to one
    /// write without blocking a genuine second rename to a different name.
    private var inFlightName: String?

    init(clickID: UUID,
         name: String,
         seal: @escaping (String, UUID) async throws -> Data = { name, id in
             try await Backend.crypto.sealClickName(name, forClick: id)
         },
         // Sends the SEALED half only, and deliberately says nothing about a Click's server-visible
         // name (migration 0134). Under ADR-0063 §3.6's precedence rule a published readable name IS
         // the Click's name, so a rename here re-seals the sealed half and leaves a published name
         // standing — which means renaming a PUBLISHED Click from the phone would not change what the
         // list shows. That state is unreachable today: no Click has a server-visible name (the field
         // is forward-only and never backfilled) and no phone surface publishes one. Whether a phone
         // rename should also re-publish, or should refuse and point at the console, is one of the
         // open portal questions (ADR-0063 Decisions 2-6) and belongs to the feature that first makes
         // a published Click reachable — not to a guess made here.
         write: @escaping (UUID, String) async throws -> Void = { id, ciphertext in
             try await Backend.api.updateClick(clickID: id, nameCiphertextBase64: ciphertext)
         },
         onCommitted: @escaping (String) -> Void = { _ in }) {
        self.clickID = clickID
        self.editedName = name
        self.committedName = name
        self.seal = seal
        self.write = write
        self.onCommitted = onCommitted
    }

    /// True when the field holds an edit that has not been persisted. Used by the exit paths to skip
    /// the work entirely rather than spinning up a task that will immediately no-op.
    var hasPendingEdit: Bool {
        let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != committedName
    }

    /// Persist the edited name. Safe to call from any exit route, repeatedly, and while another commit
    /// is in flight — every no-op case returns without touching the network.
    ///
    /// The Click name is E2EE at rest (migration 0023): the new name is re-sealed under the Click's
    /// group key and CIPHERTEXT is sent. FAIL-LOUD — a seal failure (not a member, no held key) throws
    /// and the rename aborts; a plaintext Click name is never written.
    func commit(surfacing surface: Surface = .inView) async {
        let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)

        // Blank or unchanged: revert the field and say nothing. Not a failure — there was nothing to do.
        guard !trimmed.isEmpty, trimmed != committedName else {
            editedName = committedName
            failure = nil
            return
        }

        // Already writing exactly this name — the second trigger is a duplicate, not a new intent.
        guard trimmed != inFlightName else { return }

        inFlightName = trimmed
        defer { inFlightName = nil }

        do {
            let ciphertext = try await seal(trimmed, clickID)
            try await write(clickID, ciphertext.base64EncodedString())
            committedName = trimmed
            editedName = trimmed
            failure = nil
            onCommitted(trimmed)
        } catch {
            let message = "Couldn't save that name. Check your connection and try again."
            editedName = committedName
            switch surface {
            case .inView:
                failure = message
            case .onAncestor(let escalate):
                // Deliberately NOT also setting `failure`: this view is gone, so that alert would never
                // present, and setting it would leave a stale value armed if the screen were re-entered.
                escalate(message)
            }
        }
    }
}

// MARK: - The surviving-ancestor failure sink

/// Where a rename failure goes when the screen that started it is gone.
///
/// Shaped exactly like `PopToFlowRootAction` (see `FlowRootNavigation.swift`) — a value carrying an
/// optional handler, with `isAvailable` so a caller can tell "no host installed one" from "installed and
/// did nothing". That distinction is what stops this becoming a silent fallback: a screen with no
/// ancestor sink keeps its OWN alert armed instead of handing the message into a void.
///
/// The flow host — `MyClicksHubView`, which owns the `NavigationStack(path:)` and stays mounted for the
/// whole drill-through — installs this. `ClickDetailView` reads it and uses it for every commit that
/// runs as the screen is leaving.
///
/// **Known uncovered host.** `RequestOutcomeNotificationDestinationView` mounts `ClickDetailView` as the
/// root of its own sheet and then dismisses itself, so it has no surviving ancestor to install a sink on.
/// A rename that fails on that path falls back to the in-view alert, which will not present once the
/// sheet is gone. Named here rather than hidden: the alternative is an app-lifetime error bus, which
/// this codebase does not have and which is a bigger change than the bug warrants.
struct RenameFailureSink {
    fileprivate let handler: ((String) -> Void)?

    /// True when a host installed a real sink. False (the default) means the caller should keep the
    /// failure on its own surface rather than discarding it.
    var isAvailable: Bool { handler != nil }

    func callAsFunction(_ message: String) { handler?(message) }
}

private struct RenameFailureSinkKey: EnvironmentKey {
    static let defaultValue = RenameFailureSink(handler: nil)
}

extension EnvironmentValues {
    /// The "show this rename failure on a screen that still exists" sink (see `RenameFailureSink`).
    var renameFailureSink: RenameFailureSink {
        get { self[RenameFailureSinkKey.self] }
        set { self[RenameFailureSinkKey.self] = newValue }
    }
}

extension View {
    /// Install the surviving-ancestor rename-failure sink for everything below. The flow host wires this
    /// to its own alert state. A `nil` handler clears it (the inert default).
    func renameFailureSink(_ handler: ((String) -> Void)?) -> some View {
        environment(\.renameFailureSink, RenameFailureSink(handler: handler))
    }
}
