import Foundation

/// Tap target for Stream publish APNs pokes — opens the Stream surface for the named Click.
struct StreamDeepLink: Identifiable, Equatable {
    let clickID: UUID

    var id: String { clickID.uuidString }

    static func parse(_ url: URL) -> StreamDeepLink? {
        guard url.scheme == "myclick", url.host == "stream" else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard let clickIDString = components?.queryItems?.first(named: "click_id")?.value,
              let clickID = UUID(uuidString: clickIDString) else {
            return nil
        }
        return StreamDeepLink(clickID: clickID)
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
        return StreamDeepLink(clickID: clickID)
    }
}

extension Notification.Name {
    static let streamDeepLinkReceived = Notification.Name("StreamDeepLinkReceived")
}

private extension Array where Element == URLQueryItem {
    func first(named name: String) -> URLQueryItem? {
        first { $0.name == name }
    }
}
