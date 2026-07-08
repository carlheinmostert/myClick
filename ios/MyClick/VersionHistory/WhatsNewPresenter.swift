// MyClick/VersionHistory/WhatsNewPresenter.swift
import SwiftUI

/// The on-launch announcement decision. On the first appearance after an update, it compares the latest
/// release against the last-seen marketing version and decides which surface (if any) to raise: the forced
/// "What's New" modal for a major release, the tappable toast for a minor one, nothing otherwise. Because the
/// comparison is on the MARKETING version, a build-number-only change never announces (no nagging on every
/// dev rebuild). `evaluate()` is idempotent — safe to call on every appearance.
@MainActor
final class WhatsNewPresenter: ObservableObject {

    /// Which surface is currently raised.
    enum Surface: Equatable {
        case modal(ReleaseEntry)   // major release — forced, dismiss-once
        case toast(ReleaseEntry)   // minor release — tappable, auto-dismiss
    }

    @Published private(set) var surface: Surface?

    let history: VersionHistory
    private let settings: AppSettings

    init(history: VersionHistory, settings: AppSettings) {
        self.history = history
        self.settings = settings
    }

    /// Decide what to announce. Idempotent: once a surface is raised it is not recomputed until acknowledged.
    func evaluate() {
        guard surface == nil else { return }
        switch history.announcement(lastSeen: settings.lastSeenReleaseVersion) {
        case .major(let entry): surface = .modal(entry)
        case .minor(let entry): surface = .toast(entry)
        case nil: surface = nil
        }
    }

    /// The user saw it — dismissed the modal, or tapped / let the toast auto-dismiss. Stamp the latest
    /// version as seen (so it never re-announces) and clear the surface.
    func acknowledge() {
        settings.lastSeenReleaseVersion = history.latest?.version
        surface = nil
    }
}

// MARK: - Host modifier

extension View {
    /// Mount the launch announcement at the camera root. On first appearance it evaluates the decision and
    /// raises the major modal (full-screen cover) or the minor toast (top overlay); tapping the toast opens
    /// the timeline in a sheet. A no-op when there is nothing unseen to announce.
    func whatsNewAnnouncement(settings: AppSettings) -> some View {
        modifier(WhatsNewHost(settings: settings))
    }
}

/// Wraps the camera root, owns the presenter, and drives the two surfaces.
private struct WhatsNewHost: ViewModifier {
    @StateObject private var presenter: WhatsNewPresenter
    private let history: VersionHistory
    @State private var showTimeline = false

    init(settings: AppSettings, history: VersionHistory = VersionHistory()) {
        self.history = history
        _presenter = StateObject(wrappedValue: WhatsNewPresenter(history: history, settings: settings))
    }

    func body(content: Content) -> some View {
        content
            .task { presenter.evaluate() }
            .animation(.easeInOut(duration: 0.3), value: presenter.surface)
            .fullScreenCover(item: modalItem) { entry in
                WhatsNewModal(entry: entry) { presenter.acknowledge() }
            }
            .overlay(alignment: .top) { toastOverlay }
            .sheet(isPresented: $showTimeline) {
                NavigationStack { VersionHistoryView(history: history) }
            }
    }

    /// Binding into the modal case for `.fullScreenCover(item:)`. Setting nil (a swipe/programmatic dismiss)
    /// acknowledges, matching the Continue button.
    private var modalItem: Binding<ReleaseEntry?> {
        Binding(
            get: { if case .modal(let entry) = presenter.surface { return entry } else { return nil } },
            set: { if $0 == nil { presenter.acknowledge() } }
        )
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if case .toast(let entry) = presenter.surface {
            WhatsNewToast(
                entry: entry,
                onTap: {
                    presenter.acknowledge()
                    showTimeline = true
                },
                onDismiss: { presenter.acknowledge() }
            )
            .padding(.horizontal, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
