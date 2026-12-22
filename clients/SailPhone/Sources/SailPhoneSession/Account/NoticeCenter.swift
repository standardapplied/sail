import UserNotifications

/// What the app asks of the system's notifications: the count on its icon, and (as the notifications are built up) what else the
/// device's notification center does. The real one is `UNUserNotificationCenter`; a test or the demo has its own, so nothing touches
/// the device's icon.
@MainActor
public protocol NoticeCenter: AnyObject {
    /// The icon says `count`, nothing for 0. Silent where the person has not let the app badge its icon.
    func setBadge(_ count: Int) async
}

/// The device's own notification center.
@MainActor
public final class UserNoticeCenter: NoticeCenter {
    public init() {}

    public func setBadge(_ count: Int) async {
        try? await UNUserNotificationCenter.current().setBadgeCount(count)
    }
}

/// No notification center: the demo's, which says nothing to the device.
@MainActor
public final class NoNoticeCenter: NoticeCenter {
    public init() {}

    public func setBadge(_: Int) async {}
}
