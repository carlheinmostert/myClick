import Foundation
import os

/// Storage Port decorator: on transport failure, serve group-key wraps and roster ciphertext from the
/// persisted Clicks Hub snapshot (handover §6.2 / slice 4). All other port methods delegate unchanged.
struct CachingStoragePort: StoragePort {
    private let live: StoragePort
    private let snapshotStore: ClicksHubSnapshotStore
    private let accountIDs: AccountIDProviding

    init(live: StoragePort,
         snapshotStore: ClicksHubSnapshotStore = .shared,
         accountIDs: AccountIDProviding = AuthServiceAccountIDProvider()) {
        self.live = live
        self.snapshotStore = snapshotStore
        self.accountIDs = accountIDs
    }

    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapEntry] {
        do {
            return try await live.fetchMyGroupKeyWraps(clickID: clickID)
        } catch {
            if let cached = await cachedCapture(for: clickID) {
                Self.log.notice("fetchMyGroupKeyWraps failed — serving cached wraps for Click")
                return cached.groupKeyWrapEntries()
            }
            throw error
        }
    }

    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextEntry] {
        do {
            return try await live.fetchRosterCiphertext(clickID: clickID)
        } catch {
            if let cached = await cachedCapture(for: clickID) {
                Self.log.notice("fetchRosterCiphertext failed — serving cached roster for Click")
                return cached.rosterCiphertextEntries()
            }
            throw error
        }
    }

    private func cachedCapture(for clickID: UUID) async -> ClickCaptureCache? {
        guard let accountID = await accountIDs.currentAccountID(),
              let snapshot = snapshotStore.load(accountID: accountID),
              snapshot.hasHubList else { return nil }
        return snapshot.captureCache(for: clickID)
    }

    private static let log = Logger(subsystem: "camera.myclick", category: "CachingStoragePort")

    // MARK: - Passthrough

    func storeOwnedTemplate(personID: UUID, templateIndex: Int, embeddingCiphertext: Data,
                            wrappedContentKey: Data, modelVersion: String) async throws {
        try await live.storeOwnedTemplate(personID: personID, templateIndex: templateIndex,
                                          embeddingCiphertext: embeddingCiphertext,
                                          wrappedContentKey: wrappedContentKey,
                                          modelVersion: modelVersion)
    }

    func storeOwnedTemplateSet(personID: UUID, templateCiphertexts: [Data], wrappedContentKey: Data,
                               modelVersion: String) async throws {
        try await live.storeOwnedTemplateSet(personID: personID, templateCiphertexts: templateCiphertexts,
                                             wrappedContentKey: wrappedContentKey, modelVersion: modelVersion)
    }

    func restoreOwnedTemplateCiphertexts(personID: UUID, templateCiphertexts: [Data],
                                         modelVersion: String) async throws {
        try await live.restoreOwnedTemplateCiphertexts(personID: personID,
                                                       templateCiphertexts: templateCiphertexts,
                                                       modelVersion: modelVersion)
    }

    func fetchAccountPublicKey(accountID: UUID) async throws -> Data? {
        try await live.fetchAccountPublicKey(accountID: accountID)
    }

    func storeGroupContentKeyWrap(personID: UUID, groupKeyVersionID: UUID,
                                  wrappedContentKey: Data) async throws {
        try await live.storeGroupContentKeyWrap(personID: personID, groupKeyVersionID: groupKeyVersionID,
                                                wrappedContentKey: wrappedContentKey)
    }

    func storeContentKeyWraps(personID: UUID, wraps: [ContentKeyWrapEntry]) async throws {
        try await live.storeContentKeyWraps(personID: personID, wraps: wraps)
    }

    @discardableResult
    func distributeGroupKey(clickID: UUID, version: Int,
                            memberWraps: [GroupKeyMemberWrap]) async throws -> UUID {
        try await live.distributeGroupKey(clickID: clickID, version: version, memberWraps: memberWraps)
    }

    @discardableResult
    func rotateGroupKey(clickID: UUID, expectedVersion: Int, newVersion: Int,
                        memberWraps: [GroupKeyMemberWrap],
                        rewrappedContentKeys: [GroupRewrappedContentKey],
                        nameReseals: GroupNameReSeals,
                        removedAccountID: UUID?) async throws -> UUID {
        try await live.rotateGroupKey(clickID: clickID, expectedVersion: expectedVersion,
                                      newVersion: newVersion, memberWraps: memberWraps,
                                      rewrappedContentKeys: rewrappedContentKeys,
                                      nameReseals: nameReseals, removedAccountID: removedAccountID)
    }

    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputEntry] {
        try await live.fetchRotationReSealInputs(clickID: clickID)
    }

    func putGroupKeyVaultWrap(groupKeyVersionID: UUID, wrappedGroupKey: Data) async throws {
        try await live.putGroupKeyVaultWrap(groupKeyVersionID: groupKeyVersionID, wrappedGroupKey: wrappedGroupKey)
    }

    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapEntry] {
        try await live.fetchMyGroupKeyVaultWraps(clickID: clickID)
    }

    func fetchMyPersonVaultWrap(personID: UUID) async throws -> Data? {
        try await live.fetchMyPersonVaultWrap(personID: personID)
    }

    func listMyPeopleClickExposure(personID: UUID) async throws -> [PersonClickExposureID] {
        try await live.listMyPeopleClickExposure(personID: personID)
    }
}
