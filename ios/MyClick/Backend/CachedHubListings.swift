import Foundation
import os

/// Membership + premises reads with snapshot fallback when transport fails (handover §6.4 / slice 5).
/// On success the live rows pass through unchanged; on failure a persisted snapshot backs the hub and
/// capture scope instead of fail-closing to an empty roster.
struct CachedMembershipListing: MembershipListing {
    private let live: MembershipListing
    private let snapshotStore: ClicksHubSnapshotStore
    private let accountIDs: AccountIDProviding

    init(live: MembershipListing,
         snapshotStore: ClicksHubSnapshotStore = .shared,
         accountIDs: AccountIDProviding = AuthServiceAccountIDProvider()) {
        self.live = live
        self.snapshotStore = snapshotStore
        self.accountIDs = accountIDs
    }

    func listMyClicks() async throws -> [MyClickRow] {
        do {
            return try await live.listMyClicks()
        } catch {
            guard let accountID = await accountIDs.currentAccountID(),
                  let snapshot = snapshotStore.load(accountID: accountID),
                  snapshot.hasHubList else { throw error }
            Self.log.notice(
                "listMyClicks failed — serving cached hub list (\(snapshot.clicks.count, privacy: .public) Clicks)")
            return snapshot.clicks
        }
    }

    private static let log = Logger(subsystem: "camera.myclick", category: "CachedHubListing")
}

struct CachedPremisesListing: PremisesListing {
    private let live: PremisesListing
    private let snapshotStore: ClicksHubSnapshotStore
    private let accountIDs: AccountIDProviding

    init(live: PremisesListing,
         snapshotStore: ClicksHubSnapshotStore = .shared,
         accountIDs: AccountIDProviding = AuthServiceAccountIDProvider()) {
        self.live = live
        self.snapshotStore = snapshotStore
        self.accountIDs = accountIDs
    }

    func listMyPremises() async throws -> [PremisesRow] {
        do {
            return try await live.listMyPremises()
        } catch {
            guard let accountID = await accountIDs.currentAccountID(),
                  let snapshot = snapshotStore.load(accountID: accountID),
                  snapshot.hasHubList else { throw error }
            Self.log.notice(
                "listMyPremises failed — serving cached premises (\(snapshot.premises.count, privacy: .public) rows)")
            return snapshot.premises
        }
    }

    private static let log = Logger(subsystem: "camera.myclick", category: "CachedHubListing")
}
