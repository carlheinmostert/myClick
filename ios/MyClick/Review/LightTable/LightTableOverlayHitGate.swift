import SwiftUI
import UIKit

/// When any sheet / confirmationDialog / alert / parent modal sits over the Light Table, the filmstrip's
/// `.highPriorityGesture` + plate `.onTapGesture` (face "Who is this?") must NOT receive those taps.
///
/// Device Fail (X23 / X29 / build 1595): Import Photos dialog/sheet taps passed through to face markers behind.
/// SwiftUI presentations do not always silence descendant `highPriorityGesture` owners; gating
/// `.allowsHitTesting` on the strip (and sibling interactive chrome) is the structural fix — same pattern
/// already used while the loupe is open (`inspecting == nil`).
///
/// A full-glass UIKit hit sink (not `Color.clear`) is the belt-and-suspenders layer: SwiftUI
/// `Color.clear` + `contentShape` is flaky as a hit target under simultaneous gesture graphs.
enum LightTableOverlayHitGate {
    /// True when underlying Light Table content (strip, publish rack, plate taps) must ignore hits.
    static func blocksUnderlyingHits(
        showingImportSource: Bool,
        importPickerPresented: Bool,
        identityMenuPresented: Bool,
        blockingAlertPresented: Bool,
        externalModalPresented: Bool,
        windowModalPresented: Bool = false
    ) -> Bool {
        showingImportSource
            || importPickerPresented
            || identityMenuPresented
            || blockingAlertPresented
            || externalModalPresented
            || windowModalPresented
    }

    /// Window-level gate for UIKit observers (e.g. `LoupeTapCatcher`) that are not silenced by SwiftUI
    /// `.allowsHitTesting` — any presented view controller means a sheet/alert owns the glass.
    static func windowHasPresentedModal(_ window: UIWindow?) -> Bool {
        guard let root = window?.rootViewController else { return false }
        return topPresented(from: root) != root
    }

    static func topPresented(from root: UIViewController) -> UIViewController {
        var current = root
        while let next = current.presentedViewController {
            current = next
        }
        return current
    }
}

// MARK: - Absolute hit sink (UIKit)

/// Full-bounds view that ALWAYS claims hit-testing for its rect. Used as a SwiftUI overlay while any
/// LT-owned or host-owned modal is up, so strip `highPriorityGesture` / plate taps cannot win under a
/// confirmationDialog or partially-transparent sheet. System presentations still sit above this in the
/// window (UIKit), so dialog/sheet controls keep receiving hits.
struct LightTableOverlayHitSink: UIViewRepresentable {
    func makeUIView(context: Context) -> AbsoluteHitSinkView {
        AbsoluteHitSinkView()
    }

    func updateUIView(_ uiView: AbsoluteHitSinkView, context: Context) {}
}

final class AbsoluteHitSinkView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true
        backgroundColor = .clear
        accessibilityIdentifier = "lighttable.overlay.hitSink"
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Claim every point inside bounds — never return nil / never pass through to views behind.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01, bounds.contains(point) else { return nil }
        return self
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.contains(point)
    }
}

// MARK: - Window presentation presence

/// Observes the key window's presented-VC chain and mirrors it into SwiftUI, so
/// `confirmationDialog` / `.sheet` / Hub sheets silence LT gestures even if a SwiftUI
/// `@State` flag briefly desyncs during dismiss→next-sheet transitions.
struct LightTablePresentedModalReader: UIViewRepresentable {
    @Binding var hasPresentedModal: Bool

    func makeUIView(context: Context) -> PresentationPresenceView {
        let view = PresentationPresenceView()
        view.onChange = Self.deferredBindingWriter($hasPresentedModal)
        return view
    }

    func updateUIView(_ uiView: PresentationPresenceView, context: Context) {
        // X38 — never write the Binding (or sample→write via refresh) inside updateUIView.
        // That runs during SwiftUI's view-update phase and is the classic
        // "Publishing changes from within view updates" fault. DisplayLink + didMoveToWindow
        // own sampling; only rebind the sink here.
        uiView.onChange = Self.deferredBindingWriter($hasPresentedModal)
    }

    /// Write `@State` only after the current SwiftUI update cycle finishes.
    private static func deferredBindingWriter(_ binding: Binding<Bool>) -> (Bool) -> Void {
        { value in
            DispatchQueue.main.async {
                if binding.wrappedValue != value {
                    binding.wrappedValue = value
                }
            }
        }
    }
}

final class PresentationPresenceView: UIView {
    var onChange: ((Bool) -> Void)?
    private var displayLink: CADisplayLink?
    private let tickProxy = DisplayLinkProxy()
    /// AF99b — watches the Settings > Developer > Ticks "Light Table modal watcher" switch so a flip disarms
    /// this link MID-SESSION. That liveness is the point: the switch is judged by feel against a live drag,
    /// which a next-launch preference could not answer.
    ///
    /// AF99c — the watched name is `AppSettings.diagnosticSwitchDidChange`, posted only when a switch is
    /// actually flipped. It was `UserDefaults.didChangeNotification`, which fires on EVERY defaults write in the
    /// app and delivers on MAIN — so this observer was itself doing main-thread work during the drags it exists
    /// to measure. Nobody posts the new name during a drag, and `NotificationCenter` only works on `post`, so
    /// this registration is now genuinely free while idle.
    private var tickSettingObserver: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        tickProxy.owner = self
        tickSettingObserver = NotificationCenter.default.addObserver(
            forName: AppSettings.diagnosticSwitchDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyTickSetting() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            start()
            refresh()
        } else {
            stop()
            onChange?(false)
        }
    }

    func refresh() {
        let presented = LightTableOverlayHitGate.windowHasPresentedModal(window)
        onChange?(presented)
    }

    /// AF99b — re-read the tick disabler and match it, live. Idempotent both ways, so a flip of a NEIGHBOURING
    /// diagnostic switch (they share one channel) settles to a compare. Off-window views own no link in either
    /// state, so they short-circuit; `didMoveToWindow` re-consults the switch when one is added back.
    ///
    /// THE HONEST LIMIT, since this link is not purely observational: with it disarmed, `hasPresentedModal`
    /// stops being resampled, so the underlying-hit gate can hold a STALE modal reading until the next
    /// window change. That is acceptable for a developer A/B lever that defaults ON and is flipped for the
    /// length of a drag; it is stated here (and in the Settings caption) rather than discovered.
    private func applyTickSetting() {
        guard window != nil else { return }
        if AppSettings.storedTickLightTableModalLink() {
            // Already armed -> a pure compare, and deliberately so. Re-sampling `refresh()` here would ADD
            // main-thread work in the name of a diagnostic that is supposed to only ever remove it. AF99c
            // narrowed the channel so this handler no longer runs on every defaults write, but the rule stands
            // on its own: an arm handler must not do the armed thing's work.
            guard displayLink == nil else { return }
            start()
            refresh()
        } else {
            stop()
        }
    }

    private func start() {
        guard displayLink == nil else { return }
        // AF99b — consulted where the link is CREATED, not inside `tick()`: a tick body that early-returns has
        // already paid for the frame callback that called it, and this link runs in `.common` mode, i.e. it
        // fires DURING TRACKING. Off = no link, no per-frame main-thread callback while a finger is down.
        guard AppSettings.storedTickLightTableModalLink() else { return }
        let link = CADisplayLink(target: tickProxy, selector: #selector(DisplayLinkProxy.tick))
        // Modal present/dismiss is infrequent — 4 Hz is enough and cheap.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 2, maximum: 8, preferred: 4)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    deinit {
        if let tickSettingObserver { NotificationCenter.default.removeObserver(tickSettingObserver) }
        stop()
    }
}

/// Breaks CADisplayLink's strong retain on its target so the presence view can deallocate.
private final class DisplayLinkProxy: NSObject {
    weak var owner: PresentationPresenceView?
    @objc func tick() { owner?.refresh() }
}
