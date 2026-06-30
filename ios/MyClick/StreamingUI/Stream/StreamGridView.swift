import SwiftUI
import UIKit

// MARK: - StreamGridView — the UICollectionView-backed FEED grid (Stream grid rebuild, Slice 0)
//
// The first slice of the Stream grid rebuild: a `UIViewRepresentable` hosting a `UICollectionView` that
// REPLACES ONLY the FEED-LEVEL render of the Stream, behind a DEV flag (`StreamViewModel.useCollectionViewGrid`,
// default OFF). With the flag off the Stream behaves exactly as the wave ships today; with it on, `StreamView`
// mounts THIS in place of the eager `LazyVStack` of `BigPhotoRow`s — the ZOOMED path stays the old eager grid
// for now (Slice 1 adds it).
//
// GOAL of Slice 0 — prove three things, nothing more:
//   1. Cell RECYCLING works (the `UICollectionView` reuses cells as you scroll).
//   2. Our E2EE image supply feeds RECYCLED cells (each cell hosts the SAME SwiftUI body the eager row used —
//      `model.decryptedImage(id)` else the `EncryptedScenePlaceholder` — observing `model`, so the
//      placeholder → image swap stays REACTIVE inside a recycled cell).
//   3. The swap is FLICKER-FREE on reuse.
// We do NOT wire zoom / peek / select / paint / spine here — those are later slices. The `onPeek` / `onFocus`
// closures are plumbed but simple (the cell body's own taps are inert for now beyond raising them); they exist
// so Slice 1+ can drive Focus/Peek without re-threading the representable.
//
// DATA FLOW — a `UICollectionViewDiffableDataSource<Section, Item>` where for Slice 0 there is a SINGLE feed
// section and `Item == BlobID` (`StreamEntry.id`, already `Hashable`). `updateUIView` rebuilds the snapshot from
// `model.visible` and re-applies it with `animatingDifferences`, so diffable handles insert / remove / MOVE (the
// anchor-preserving arrivals the spec calls out) for free — no manual index bookkeeping.
//
// PRIVACY — a pure on-device render surface. It reads the SAME in-memory decrypt supply the eager grid reads
// (`StreamViewModel`); it never touches the protocol, an RPC, Supabase, or any persistence schema. Raw frames of
// unconsented faces still never persist — this view only ever shows what the model already decrypted for display.
struct StreamGridView: UIViewRepresentable {
    /// The Stream's single, hoisted model (the SAME one the eager grid observes). `@ObservedObject` so a change
    /// to `model.visible` re-runs `updateUIView`, which re-applies the snapshot.
    @ObservedObject var model: StreamViewModel

    /// SINGLE-TAP with select mode OFF — PEEK this photo. Plumbed for parity with the eager row; the cell body
    /// raises it. Slice 0 leaves it a no-op at the call site (`StreamView` passes the real peek in a later slice).
    var onPeek: (BlobID) -> Void = { _ in }
    /// DOUBLE-TAP — fall into Focus Mode on this photo. Same plumbing posture as `onPeek` for Slice 0.
    var onFocus: (BlobID) -> Void = { _ in }

    // MARK: Diffable section / item

    /// The single feed section (Slice 0). A later slice may add day-divider sections; one is enough to prove
    /// recycling.
    enum Section: Hashable { case feed }

    /// The diffable item is the blob id itself (`BlobID == UUID`, already `Hashable`) — the stable identity a
    /// `StreamEntry` carries. Mapping IndexPath ⇄ BlobID is the snapshot's job, so the cell only needs the id to
    /// look its entry + image up on the model.
    typealias Item = BlobID

    func makeCoordinator() -> Coordinator { Coordinator(model: model, onPeek: onPeek, onFocus: onFocus) }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = Self.makeLayout()
        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .always
        // The on-appear decrypt + the look-ahead prefetch both run through the coordinator (the cell's
        // `willDisplay` decrypts; the prefetch source warms the look-ahead) — exactly the eager grid's two hooks
        // (`ensureDecryptedForDisplay` on appear + `prefetchAround` on the row).
        collectionView.delegate = context.coordinator
        collectionView.prefetchDataSource = context.coordinator
        collectionView.isPrefetchingEnabled = true
        context.coordinator.makeDataSource(for: collectionView)
        // First snapshot from the current visible set, non-animated (nothing to diff against on the first mount).
        context.coordinator.apply(model.visible, animatingDifferences: false)
        return collectionView
    }

    func updateUIView(_ uiView: UICollectionView, context: Context) {
        // Keep the coordinator's closures + model reference current (a SwiftUI re-init can hand fresh closures),
        // then re-apply the snapshot from the live visible set. Diffable computes the insert / remove / move set,
        // so a new arrival animates in WITHOUT the viewport jumping (the anchor-preserving behaviour the spec
        // wants comes for free from the diff).
        context.coordinator.update(model: model, onPeek: onPeek, onFocus: onFocus)
        context.coordinator.apply(model.visible, animatingDifferences: true)
    }

    // MARK: Layout — a single full-width column of big 4:3 photos (Feed level)
    //
    // The Feed level is 1-up: one full-width photo per row at the same 4:3 frame the eager `BigPhotoRow` uses.
    // An estimated item height lets the compositional layout self-size each cell to its hosted SwiftUI body
    // (the image's intrinsic 4:3 height for the column width), so a portrait/landscape width change just re-flows.
    private static func makeLayout() -> UICollectionViewCompositionalLayout {
        let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(280)))
        let group = NSCollectionLayoutGroup.vertical(
            layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0),
                                               heightDimension: .estimated(280)),
            subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 12
        section.contentInsets = NSDirectionalEdgeInsets(
            top: 10, leading: StreamView.contentHPadding, bottom: 80, trailing: StreamView.contentHPadding)
        return UICollectionViewCompositionalLayout(section: section)
    }

    // MARK: - Coordinator — owns the diffable data source + the delegate / prefetch hooks

    final class Coordinator: NSObject, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
        private(set) var model: StreamViewModel
        private var onPeek: (BlobID) -> Void
        private var onFocus: (BlobID) -> Void
        private var dataSource: UICollectionViewDiffableDataSource<Section, Item>?

        /// The feed item order from the LAST `apply` — the Coordinator's own copy of the snapshot ordering.
        /// `apply(_:animatingDifferences:)` commits to the data source asynchronously (the diff is computed off a
        /// layout pass), so reading `dataSource.snapshot().itemIdentifiers(inSection:)` right after an apply can
        /// still return the PREVIOUS committed snapshot. The `willDisplay` / prefetch hooks map an IndexPath to an
        /// id against the order the data source is rendering, which is the order we last applied — so we keep that
        /// here and map against it, immediate and apply-synchronous. Mirrors the snapshot 1:1 (single feed section).
        private var appliedItems: [BlobID] = []

        init(model: StreamViewModel, onPeek: @escaping (BlobID) -> Void, onFocus: @escaping (BlobID) -> Void) {
            self.model = model
            self.onPeek = onPeek
            self.onFocus = onFocus
        }

        /// Refresh the model reference + the closures from the latest `updateUIView` so a SwiftUI re-init that
        /// handed new values doesn't strand the cells on stale ones. Cheap; called every update tick.
        func update(model: StreamViewModel, onPeek: @escaping (BlobID) -> Void, onFocus: @escaping (BlobID) -> Void) {
            self.model = model
            self.onPeek = onPeek
            self.onFocus = onFocus
        }

        // MARK: Data source

        func makeDataSource(for collectionView: UICollectionView) {
            // One cell registration hosting the ported SwiftUI body via `UIHostingConfiguration`. The body
            // observes `model` (an `ObservableObject`), so the placeholder → image swap re-renders REACTIVELY
            // inside a recycled cell — identical to the eager row, now in a reused `UICollectionViewCell`.
            let registration = UICollectionView.CellRegistration<UICollectionViewCell, Item> {
                [weak self] cell, _, id in
                guard let self, let entry = self.entry(for: id) else {
                    cell.contentConfiguration = nil
                    return
                }
                cell.backgroundColor = .clear
                cell.contentConfiguration = UIHostingConfiguration {
                    StreamGridCellBody(entry: entry, model: self.model, isFeed: true)
                }
                // The hosted body draws its own rounded photo + chrome to the cell edges; strip the default
                // hosting-configuration margins so the cell is edge-to-edge (the section insets do the gutters).
                .margins(.all, 0)
            }
            let source = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
                collectionView, indexPath, id in
                collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
            }
            dataSource = source
        }

        /// Build a single-feed-section snapshot from `model.visible` and apply it. Diffable diffs against the
        /// current snapshot, so an insert / remove / move animates the minimum change (the anchor-preserving
        /// arrivals come for free). `animatingDifferences` is false on the first mount (nothing to diff).
        func apply(_ entries: [StreamEntry], animatingDifferences: Bool) {
            guard let dataSource else { return }
            let ids = entries.map { $0.id }
            appliedItems = ids   // the Coordinator's own copy — see `appliedItems` (apply commits async).
            var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
            snapshot.appendSections([.feed])
            snapshot.appendItems(ids, toSection: .feed)
            dataSource.apply(snapshot, animatingDifferences: animatingDifferences)
        }

        /// The feed items in order, as last applied — the SAME source of truth the IndexPath ⇄ BlobID mapping
        /// (and its tests) read from, not a re-derived `model.visible` that could have moved on between an apply
        /// and a scroll callback, and not the data source's possibly-not-yet-committed snapshot.
        func currentItems() -> [BlobID] { appliedItems }

        /// The `StreamEntry` for a blob id, resolved off the live visible set. nil if the id has left the feed
        /// (a retract / expiry between an apply and a cell build) — the cell then renders empty rather than crash.
        private func entry(for id: BlobID) -> StreamEntry? {
            model.visible.first { $0.id == id }
        }

        /// Map an `IndexPath` to its blob id via the applied snapshot (Slice 0 — the single feed section). The
        /// pure inverse of `apply`'s ordering; used by `willDisplay` + prefetch. nil for an out-of-range path
        /// (a stale callback after a shrink).
        func blobID(at indexPath: IndexPath) -> BlobID? {
            let items = currentItems()
            guard items.indices.contains(indexPath.item) else { return nil }
            return items[indexPath.item]
        }

        // MARK: Delegate — on-appear decrypt

        /// The on-appear decrypt hook — the `UICollectionView` analogue of the eager row's `.onAppear`. As a cell
        /// is about to be shown we ask the model to decrypt that blob for DISPLAY (cache-fronted + de-duped +
        /// limiter-bounded inside the model). The hosted body then swaps the placeholder for the image reactively.
        func collectionView(_ collectionView: UICollectionView,
                            willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
            guard let id = blobID(at: indexPath) else { return }
            model.ensureDecryptedForDisplay(id)
        }

        // MARK: Prefetch — warm the look-ahead window

        /// Warm the look-ahead the moment the collection view predicts these rows are coming, at `.utility` so it
        /// never contends with the visible rows' `.userInitiated` decrypts. We map each prefetch IndexPath to its
        /// blob id and warm it directly; the model's own `prefetchAround` (index-keyed look-ahead) is also nudged
        /// from the first path so the window matches the eager grid's behaviour.
        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            for indexPath in indexPaths {
                guard let id = blobID(at: indexPath) else { continue }
                model.ensureDecryptedForDisplay(id, priority: .utility)
            }
            if let first = indexPaths.map(\.item).min() {
                model.prefetchAround(index: first)
            }
        }

        /// No-op on cancel: the model's `DecryptLimiter` cancels a suspended acquire when the row leaves, so there
        /// is nothing extra to tear down here.
        func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            // Intentionally empty — see the DecryptLimiter note above.
        }
    }
}

// MARK: - StreamGridCellBody — the per-cell SwiftUI body (PORTED near-verbatim from BigPhotoRow)
//
// The body each recycled `UICollectionViewCell` hosts via `UIHostingConfiguration`. It is the eager
// `BigPhotoRow`'s body ported near-verbatim so the cell shows the EXACT same photo + chrome: the decrypted image
// (else the `EncryptedScenePlaceholder` with its in-flight spinner), the lit-selected border, the YOURS /
// outbound pill, the multi-select checkmark, the unseen dot, the heart (the shared `HeartButton`, which consumes
// its OWN tap), and the click / live-ViewTime / timestamp labels.
//
// REACTIVITY — it holds `@ObservedObject var model`, so `model.decryptedImage(id)` flipping from nil to a real
// image (when the on-appear decrypt lands) re-renders THIS body, swapping the placeholder for the photo with no
// flicker, inside a reused cell — the whole point of Slice 0.
//
// `isFeed` is true for the Feed level (the only level this view renders in Slice 0). It is threaded now so a
// later slice can reuse the same body for zoomed-out thumbs (smaller corner radius, no big labels) without a
// second cell body.
struct StreamGridCellBody: View {
    let entry: StreamEntry
    @ObservedObject var model: StreamViewModel
    /// Feed level (1-up big photo) vs a zoomed-out thumb. Slice 0 only ever passes `true`.
    var isFeed: Bool = true

    /// Whether this cell shows the LIT border: select mode ⇒ the multi-selection set, else the single-selection.
    /// Identical rule to `BigPhotoRow.lit`.
    private var lit: Bool {
        model.selectMode ? model.isSelected(entry.id) : (entry.id == model.selectedID)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if let img = model.decryptedImage(entry.id) {
                    // REAL decrypted photo (PROTOCOL.md §11.3) — rendered once a display-decrypt landed on device.
                    Image(uiImage: img).resizable().scaledToFill()
                } else if model.bytesEncrypted {
                    EncryptedScenePlaceholder(big: true, loading: model.displayDecrypting.contains(entry.id))
                } else {
                    ScenePlaceholder(seed: entry.renderSeed, faceCount: entry.faceCount, big: true)
                }
            }
                .frame(maxWidth: .infinity)
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(lit ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline2,
                                  lineWidth: lit ? 2 : 1))

            if entry.side == .outbound {
                Text("YOURS").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.black)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(StreamingTheme.Palette.lit)).padding(8)
            }

            // SELECTED AFFORDANCE — a filled checkmark disc while select mode is on and this photo is picked.
            // Offset below the YOURS pill so the two never collide on an outbound photo. (Inert in Slice 0 beyond
            // mirroring the model's selection — the select gestures aren't wired to this surface yet.)
            if model.selectMode && model.isSelected(entry.id) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Color.black, Color.white)
                    .padding(8)
                    .padding(.top, entry.side == .outbound ? 22 : 0)
                    .accessibilityIdentifier("stream-photo-checked-\(entry.id.uuidString.prefix(4))")
            }

            // HEART (Heart Slice A) — TOP-RIGHT, clear of the bottom labels. The SHARED `HeartButton`, which is
            // its own `Button` and so CONSUMES ITS OWN TAP — a tap toggles the heart without selecting/opening the
            // photo, exactly as in the eager row. The heart works in Slice 0 because it is self-contained.
            HeartButton(filled: model.effectiveHearted(entry.id),
                        fillFraction: model.heartFillFraction(entry.id)) {
                model.toggleFavourite(entry.id)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .topTrailing)
            .accessibilityIdentifier("stream-heart-\(entry.id.uuidString.prefix(4))")

            // The unseen dot is an INBOUND cue (you don't track "seen" on your own publishes). Keyed off the
            // per-entry side so it stays correct in the merged `.both` feed.
            if !model.readState.isSeen(entry.id) && entry.side == .inbound {
                Circle().fill(Color.white).frame(width: 8, height: 8)
                    .shadow(color: .white.opacity(0.7), radius: 4)
                    .padding(.top, 42).padding(.trailing, 13)   // BELOW the top-right heart, never overlapping
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
            }

            VStack {
                Spacer()
                HStack {
                    Text(model.clickName(entry.clickID)).font(.system(size: 10))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.black.opacity(0.4))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1)))
                    // LIVE VIEWTIME READOUT — the photo's current ViewTime in seconds (persisted + live
                    // accumulator, the same number the Spine heatmap uses). ON-DEVICE ONLY (ADR-0022 §3).
                    Text(model.viewTimeLabel(entry.id)).font(.system(size: 10))
                        .monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.black.opacity(0.4))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1)))
                        .accessibilityIdentifier("stream-viewtime-\(entry.id.uuidString.prefix(4))")
                    if model.readState.isDownloaded(entry.id) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 11))
                            .foregroundStyle(.white)
                    }
                    Spacer()
                    Text("\(StreamViewModel.fmt(entry.uploadedAt)) · \(StreamViewModel.dayLabel(entry.uploadedAt))")
                        .font(.system(size: 10))
                }
                .foregroundStyle(Color.white.opacity(0.9))
                .padding(7)
                .background(LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .bottom, endPoint: .top))
            }
        }
        .contentShape(Rectangle())
        .accessibilityIdentifier("stream-photo-\(entry.id.uuidString.prefix(4))")
    }
}
