import Foundation
import SailAPI
import SailKitTestSupport
import SailPhoneShell
import Testing
@testable import SailPhoneSession

/// The recorded push payloads of the server (`wire-next/push-payload-*.json`), as the system hands them over in `userInfo`.
enum PushGoldens {
    static let names = ["approval", "ask-choices", "ask", "mention", "waits", "agent-paused", "terminal-attention", "withdraw"]

    static func payload(_ name: String) throws -> [String: Any] {
        let golden = try Goldens.object("wire-next/push-payload-\(name).json")
        return try #require(golden["payload"] as? [String: Any])
    }

    static func decoded(_ name: String) throws -> PushPayload {
        try #require(PushPayload(userInfo: try payload(name)))
    }

    /// The id the notification is delivered under: the `apns-collapse-id` it was sent with.
    static func collapseID(_ name: String) throws -> String {
        let golden = try Goldens.object("wire-next/push-payload-\(name).json")
        return try #require((golden["headers"] as? [String: String])?["apns-collapse-id"])
    }

    static func notice(_ name: String) throws -> DeliveredNotice {
        DeliveredNotice(identifier: try collapseID(name), payload: try decoded(name))
    }
}

/// The JSON object a request sent.
func sentObject(_ asked: StreamDesk.Asked) throws -> [String: Any] {
    let body = try #require(asked.request.body)
    return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
}

/// The device's notification center, played by a test.
@MainActor
final class FakeNoticeCenter: NoticeCenter {
    var permissionNow = NoticePermission.notDetermined
    var grants = true
    private(set) var asked = 0
    private(set) var remoteAsked = 0
    private(set) var remoteTakenBack = 0
    private(set) var badges: [Int] = []
    private(set) var categories: [PushCategory] = []
    var held: [DeliveredNotice] = []
    private(set) var removed: [String] = []
    private(set) var posted: [LocalNotice] = []

    func setBadge(_ count: Int) async { badges.append(count) }
    func permission() async -> NoticePermission { permissionNow }

    func requestPermission() async -> Bool {
        asked += 1
        permissionNow = grants ? .allowed : .denied
        return grants
    }

    func registerForRemoteNotifications() { remoteAsked += 1 }
    func unregisterForRemoteNotifications() { remoteTakenBack += 1 }
    func setCategories(_ categories: [PushCategory]) { self.categories = categories }
    func delivered() async -> [DeliveredNotice] { held }
    func removeDelivered(_ identifiers: [String]) { removed += identifiers }
    func post(_ notice: LocalNotice) async { posted.append(notice) }
}
