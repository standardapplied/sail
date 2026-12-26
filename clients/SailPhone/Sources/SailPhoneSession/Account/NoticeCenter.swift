import UIKit
import UserNotifications

/// Whether the person has let the app notify them.
public enum NoticePermission: Equatable, Sendable {
    case notDetermined, allowed, denied
}

/// A notification the app makes itself, where something it was asked to do for the person failed.
public struct LocalNotice: Equatable, Sendable {
    public let title: String
    public let body: String
    /// The thread it opens, as a push's would.
    public let threadID: String?

    public init(title: String, body: String, threadID: String?) {
        self.title = title
        self.body = body
        self.threadID = threadID
    }
}

/// What the app asks of the device's notifications: the count on its icon, the permission, the buttons of its categories, the
/// notifications it has delivered, and the push token. The real one is the system's; a test or the demo has its own, so nothing
/// touches the device.
@MainActor
public protocol NoticeCenter: AnyObject {
    /// The icon says `count`, nothing for 0. Silent where the person has not let the app badge its icon.
    func setBadge(_ count: Int) async
    func permission() async -> NoticePermission
    /// Asks the person to let the app notify them with alerts, sounds and a badge: whether they did.
    func requestPermission() async -> Bool
    /// Asks the system for a push token, which comes to the app's delegate; a build without the push entitlement gets none.
    func registerForRemoteNotifications()
    /// The app takes no more pushes until it asks for a token again.
    func unregisterForRemoteNotifications()
    /// The categories whose buttons notifications may carry, in place of any set before.
    func setCategories(_ categories: [PushCategory])
    func delivered() async -> [DeliveredNotice]
    func removeDelivered(_ identifiers: [String])
    func post(_ notice: LocalNotice) async
}

/// The device's own notification center.
@MainActor
public final class UserNoticeCenter: NoticeCenter {
    private var center: UNUserNotificationCenter { .current() }

    public init() {}

    public func setBadge(_ count: Int) async {
        try? await center.setBadgeCount(count)
    }

    public func permission() async -> NoticePermission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .authorized, .provisional, .ephemeral: .allowed
        default: .denied
        }
    }

    public func requestPermission() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    public func registerForRemoteNotifications() {
        UIApplication.shared.registerForRemoteNotifications()
    }

    public func unregisterForRemoteNotifications() {
        UIApplication.shared.unregisterForRemoteNotifications()
    }

    public func setCategories(_ categories: [PushCategory]) {
        center.setNotificationCategories(Set(categories.map { category in
            UNNotificationCategory(
                identifier: category.id,
                actions: category.actions.map { action in
                    var options: UNNotificationActionOptions = []
                    if action.needsUnlock { options.insert(.authenticationRequired) }
                    if action.isDestructive { options.insert(.destructive) }
                    return UNNotificationAction(identifier: action.id, title: action.title, options: options)
                },
                intentIdentifiers: []
            )
        }))
    }

    public func delivered() async -> [DeliveredNotice] {
        await center.deliveredNotifications().map { DeliveredNotice(identifier: $0.request.identifier, payload: PushPayload(userInfo: $0.request.content.userInfo)) }
    }

    public func removeDelivered(_ identifiers: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    public func post(_ notice: LocalNotice) async {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        if let thread = notice.threadID { content.userInfo = ["sail": ["kind": "local", "thread_id": thread]] }
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

/// No notification center: the demo's, which says nothing to the device and notifies no one. It says the person's leave is
/// `permission` (refused, by default), and asking them changes nothing: the demo's person never answers.
@MainActor
public final class NoNoticeCenter: NoticeCenter {
    private let allowed: NoticePermission

    public init(permission: NoticePermission = .denied) {
        allowed = permission
    }

    public func setBadge(_: Int) async {}
    public func permission() async -> NoticePermission { allowed }
    public func requestPermission() async -> Bool { allowed == .allowed }
    public func registerForRemoteNotifications() {}
    public func unregisterForRemoteNotifications() {}
    public func setCategories(_: [PushCategory]) {}
    public func delivered() async -> [DeliveredNotice] { [] }
    public func removeDelivered(_: [String]) {}
    public func post(_: LocalNotice) async {}
}
