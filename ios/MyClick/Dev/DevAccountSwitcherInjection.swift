// MyClick/Dev/DevAccountSwitcherInjection.swift
//
// The environment-injection seam for the DEBUG multi-account switcher, kept in its own
// always-compiled file so `MyClickApp` can call `injectDevAccountSwitcher(_:)` from a single
// (un-gated) call site while the actual `.environmentObject` only happens in a developer build.
//
// In a Release build `DevAccountSwitcherRef` carries nothing and the modifier is a no-op, so the App
// Store binary references no switcher state at all. The gate is the DEBUG-only `MYCLICK_ACCOUNT_SWITCHER`
// condition (ADR-0047), never `MYCLICK_DEVELOPER` — the switcher changes auth + deep-link behaviour, so
// it must be genuinely compiled out of Release even though the rest of the Developer section ships.
import SwiftUI

#if MYCLICK_ACCOUNT_SWITCHER
/// A thin box around the shared `DevAccountSwitcher` so `MyClickApp` can hold an optional reference
/// (the option is what lets the single call site compile in both build flavours).
struct DevAccountSwitcherRef {
    let switcher: DevAccountSwitcher
    init(_ switcher: DevAccountSwitcher) { self.switcher = switcher }
}
#else
/// In the public build there is no switcher; the box is empty and only exists so the call site
/// in `MyClickApp` type-checks. It is never constructed (the producer returns `nil`).
struct DevAccountSwitcherRef {}
#endif

extension View {
    /// Inject the DEBUG account switcher into the environment when present; a no-op otherwise.
    /// Gated so the `.environmentObject` (which needs a concrete `DevAccountSwitcher`) only compiles
    /// and runs in a developer build.
    @ViewBuilder
    func injectDevAccountSwitcher(_ ref: DevAccountSwitcherRef?) -> some View {
        #if MYCLICK_ACCOUNT_SWITCHER
        if let ref {
            self.environmentObject(ref.switcher)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
