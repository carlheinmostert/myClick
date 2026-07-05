import Foundation

/// Tap target for Stream publish APNs pokes — opens the Stream surface for the named Click.
struct StreamDeepLink: Identifiable, Equatable {
    let clickID: UUID
    /// When present (Stream poke payload), the tapped photo is prioritized for display-cache decrypt.
    let blobID: UUID?

    var id: String {
        if let blobID { return "\(clickID.uuidString)-\(blobID.uuidString)" }
        return clickID.uuidString
    }

    init(clickID: UUID, blobID: UUID? = nil) {
        self.clickID = clickID
        self.blobID = blobID
    }

    static func parse(_ url: URL) -> StreamDeepLink? {
        guard url.scheme == "myclick", url.host == "stream" else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard let clickIDString = components?.queryItems?.first(named: "click_id")?.value,
              let clickID = UUID(uuidString: clickIDString) else {
            return nil
        }
        let blobID = components?.queryItems?.first(named: "blob_id")?.value.flatMap(UUID.init(uuidString:))
        return StreamDeepLink(clickID: clickID, blobID: blobID)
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
        return StreamDeepLink(clickID: clickID, blobID: blobID)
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
