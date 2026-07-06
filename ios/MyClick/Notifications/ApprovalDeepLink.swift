import Foundation

/// The only approval destinations an APNs notification may route to. Decisions still happen inside
/// the authenticated app UI; notification actions are deliberately not registered.
struct ApprovalDeepLink: Identifiable, Equatable {
    enum Kind: String, Equatable {
        case captureRequest = "capture-request"
        case memberRequest = "member-request"
        case captureRequestApproved = "capture-request-approved"
        case captureRequestRejected = "capture-request-rejected"
        case memberRequestApproved = "member-request-approved"
        case memberRequestRejected = "member-request-rejected"
    }

    /// Admin-side approval queue notifications route to the approval surface; request-outcome
    /// notifications route to the requester's Click/status view.
    var isRequesterOutcome: Bool {
        switch kind {
        case .captureRequestApproved, .captureRequestRejected,
             .memberRequestApproved, .memberRequestRejected:
            return true
        case .captureRequest, .memberRequest:
            return false
        }
    }

    let kind: Kind
    let clickID: UUID
    let requestID: UUID?

    var id: String {
        "\(kind.rawValue)-\(clickID.uuidString)-\(requestID?.uuidString ?? "none")"
    }

    static func parse(_ url: URL) -> ApprovalDeepLink? {
        guard url.scheme == "myclick" else { return nil }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let pathParts = url.path.split(separator: "/").map(String.init)
        let host = url.host

        let kindRaw: String?
        if host == "approvals" {
            kindRaw = pathParts.first
        } else if host == "approval" {
            kindRaw = components?.queryItems?.first(named: "kind")?.value
        } else {
            kindRaw = nil
        }

        guard let kindRaw,
              let kind = Kind(rawValue: kindRaw),
              let clickIDString = components?.queryItems?.first(named: "click_id")?.value,
              let clickID = UUID(uuidString: clickIDString) else {
            return nil
        }

        let requestID = components?.queryItems?.first(named: "request_id")?.value.flatMap(UUID.init(uuidString:))
        return ApprovalDeepLink(kind: kind, clickID: clickID, requestID: requestID)
    }

    static func parse(userInfo: [AnyHashable: Any]) -> ApprovalDeepLink? {
        if let deepLink = userInfo["deep_link"] as? String,
           let url = URL(string: deepLink),
           let route = parse(url) {
            return route
        }

        guard let rawKind = userInfo["kind"] as? String,
              let kind = Kind(rawValue: rawKind),
              let rawClickID = userInfo["click_id"] as? String,
              let clickID = UUID(uuidString: rawClickID) else {
            return nil
        }

        let requestID = (userInfo["request_id"] as? String).flatMap(UUID.init(uuidString:))
        return ApprovalDeepLink(kind: kind, clickID: clickID, requestID: requestID)
    }
}

extension Notification.Name {
    static let approvalDeepLinkReceived = Notification.Name("ApprovalDeepLinkReceived")
}

private extension Array where Element == URLQueryItem {
    func first(named name: String) -> URLQueryItem? {
        first { $0.name == name }
    }
}
