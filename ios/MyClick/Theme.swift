import SwiftUI
import UIKit

extension Color {
    /// Provisional brand accent (homefit coral #FF6B35). Single source of truth; the final
    /// myClick accent is pending the brand sprint. Change here only.
    static let brandAccent = Color(red: 1.0, green: 107.0 / 255.0, blue: 53.0 / 255.0)
}

/// The same provisional brand accent for UIKit layers (the build-45 marker annotation view inside the
/// scroll view's zooming content draws its handle buttons with this). Mirrors `Color.brandAccent`
/// exactly — change the RGB in ONE place if the brand-sprint accent lands.
let brandAccentUIColor = UIColor(red: 1.0, green: 107.0 / 255.0, blue: 53.0 / 255.0, alpha: 1.0)
