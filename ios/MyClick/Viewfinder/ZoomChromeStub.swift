import Combine
import CoreGraphics
import Foundation

/// Chrome-facing zoom read surface (variant G).
///
/// `ZoomController` publishes these four fields. Capsule / shutter hosts observe a concrete
/// `ObservableObject` that conforms here so factor ticks stay off `ViewfinderModel` (AF99c).
protocol ZoomChromeSource: AnyObject {
    var factor: CGFloat { get }
    var isDigital: Bool { get }
    var isOnOpticalStop: Bool { get }
    var isGestureActive: Bool { get }
}

extension ZoomController: ZoomChromeSource {}

/// Thin placeholder for previews / tests when a live `ZoomController` is not mounted.
final class ZoomChromeStub: ObservableObject, ZoomChromeSource {
    @Published var factor: CGFloat = 1.0
    @Published var isDigital: Bool = false
    @Published var isOnOpticalStop: Bool = true
    @Published var isGestureActive: Bool = false
}
