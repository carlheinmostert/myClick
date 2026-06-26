import SwiftUI

// MARK: - PublishContext — the §13 Publish wiring the host hands the Light Table
//
// The Light Table itself stays UI-only; this struct carries the streaming relay seam, the on-device
// Click-name resolver, and the first-publish blast-radius counts in from the host (`ViewfinderView`). It is
// optional on `LightTableView` so existing call sites (the repro harness, tests, previews) compile unchanged;
// when absent the band rack runs against an in-memory mock relay so it still renders structurally.

@MainActor
struct PublishContext {
    /// The swappable streaming relay (the live Supabase client on the real host, the mock in dev rigs).
    let relay: StreamRelayApiClient
    /// Resolves an opaque Click id → its on-device display name (the relay never sees the name).
    let clickName: (UUID) -> String
    /// First-publish blast-radius copy: Click id → subscriber count, for the one-time confirm. Empty until
    /// the real subscriber count lands; absent ids fall back to a generic note.
    let blastRadius: [UUID: Int]

    init(relay: StreamRelayApiClient,
         clickName: @escaping (UUID) -> String,
         blastRadius: [UUID: Int] = [:]) {
        self.relay = relay
        self.clickName = clickName
        self.blastRadius = blastRadius
    }
}

// MARK: - PublishModelHolder — the lazy @StateObject seat for the publish model
//
// `LightTableView` uses the synthesized memberwise initializer (no explicit `init`), so a `@StateObject`
// `LightTablePublishModel` cannot be seeded from `publishContext` at init time. This stable holder is the
// `@StateObject`; the view calls `configure(...)` once on first appear to populate `model` from the context
// (or the mock fallback). Until then `model` is nil and the rack renders empty.

@MainActor
final class PublishModelHolder: ObservableObject {
    @Published private(set) var model: LightTablePublishModel?

    /// Build the publish model once, from the host context (or the mock fallback). Idempotent: a second call
    /// is a no-op so re-appears don't discard in-flight flowing-river / arming state.
    func configure(context: PublishContext?, saveToMyPhotos: @escaping (UUID) async -> Bool) {
        guard model == nil else { return }
        if let context {
            model = LightTablePublishModel(relay: context.relay,
                                           clickName: context.clickName,
                                           saveToMyPhotos: saveToMyPhotos,
                                           blastRadius: context.blastRadius)
        } else {
            // No host context (repro harness / tests / previews): a mock relay so the rack still renders.
            let mock = MockStreamRelayApiClient()
            model = LightTablePublishModel(relay: mock,
                                           clickName: { mock.clickName($0) },
                                           saveToMyPhotos: saveToMyPhotos,
                                           blastRadius: [:])
        }
    }
}
