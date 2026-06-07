import SwiftUI
import UIKit

extension Color {
    /// Provisional brand accent (homefit coral #FF6B35). Single source of truth; the final
    /// myClick accent is pending the brand sprint. Change here only.
    static let brandAccent = Color(red: 1.0, green: 107.0 / 255.0, blue: 53.0 / 255.0)
}

/// UIKit alias for `Color.brandAccent` — for UIKit layers that cannot use SwiftUI Color directly.
/// Derived from `Color.brandAccent` so the two are always in sync; no separate RGB literals needed.
let brandAccentUIColor = UIColor(Color.brandAccent)
