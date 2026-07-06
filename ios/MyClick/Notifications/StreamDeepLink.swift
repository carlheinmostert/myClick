import Foundation

/// Tap target for Stream publish APNs pokes — opens the Stream surface for the named Click.
struct StreamDeepLink: Identifiable, Equatable {
    let clickID: UUID
    /// When present (Stream poke payload), the tapped photo is prioritized for display-cache decrypt.
    let blobID: UUID?
    /// Live Activity tile tap: focus the newly-arrived photos (app resolves the exact
    /// blob ids from LiveActivityRecentBlobCache) and drop into one-up on the newest.
    let focusArrivals: Bool

    var id: String {
        let base: String
        if let blobID { base = "\(clickID.uuidString)-\(blobID.uuidString)" }
        else { base = clickID.uuidString }
        return focusArrivals ? "\(base)-arrivals" : base
    }

    init(clickID: UUID, blobID: UUID? = nil, focusArrivals: Bool = false) {
        self.clickID = clickID
        self.blobID = blobID
        self.focusArrivals = focusArrivals
    }

    static func parse(_ url: URL) -> StreamDeepLink? {
        guard url.scheme == "myclick", url.host == "stream" else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard let clickIDString = components?.queryItems?.first(named: "click_id")?.value,
              let clickID = UUID(uuidString: clickIDString) else {
            return nil
        }
        let blobID = components?.queryItems?.first(named: "blob_id")?.value.flatMap(UUID.init(uuidString:))
        let arrivals = boolValue(components?.queryItems?.first(named: "arrivals")?.value)
        return StreamDeepLink(clickID: clickID, blobID: blobID, focusArrivals: arrivals)
    }

    static func parse(userInfo: [AnyHashable: Any]) -> StreamDeepLink? {
        if ApprovalDeepLink.parse(userInfo: userInfo) != nil { return nil }

        if let deepLink = userInfo["deep_link"] as? String,
           let url = URL(string: deepLink),
           let route = parse(url) {
            return route
        }

        guard userInfo["blob_id"] != nil || userInfo["gkv_id"] != nil,
              let rawClickID = userInfo["click_id"] as? String,
              let clickID = UUID(uuidString: rawClickID) else {
            return nil
        }
        let blobID = (userInfo["blob_id"] as? String).flatMap(UUID.init(uuidString:))
        let arrivals = boolValue(userInfo["arrivals"])
        return StreamDeepLink(clickID: clickID, blobID: blobID, focusArrivals: arrivals)
    }

    private static func boolValue(_ raw: Any?) -> Bool {
        switch raw {
        case let s as String: return s == "1" || s.lowercased() == "true"
        case let n as NSNumber: return n.boolValue
        case let b as Bool: return b
        default: return false
        }
    }
}

extension Notification.Name {
    static let streamDeepLinkReceived = Notification.Name("StreamDeepLinkReceived")
    /// Flavor B (ADR-0029): a Stream poke arrived while the app is foreground — the open Stream reloads.
    static let streamPokeReceived = Notification.Name("StreamPokeReceived")
}

private extension Array where Element == URLQueryItem {
    func first(named name: String) -> URLQueryItem? {
        first { $0.name == name }
    }
}
