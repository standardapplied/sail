import SailPhoneSession
import UIKit
import UserNotifications

/// What the system hands the app that SwiftUI has no scene for: the push token, a silent push that wakes the app, and the person's
/// answer to a notification. Each is read at once into what ``PhoneNotices`` takes (a `PushPayload`, which crosses actors) and handed
/// on; the delegate decides nothing. The token is never logged.
public final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Who the events go to, set when the app is made: a launch by a push or a notification reaches the delegate after that.
    @MainActor public static weak var notices: PhoneNotices?

    @MainActor
    public func application(_: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    @MainActor
    public func application(_: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Self.notices?.tokenArrived(deviceToken)
    }

    // A build whose profile has no Push capability, or a phone offline, gets no token: nothing is shown and nothing asked again, so
    // `didFailToRegisterForRemoteNotificationsWithError` is not implemented.

    @MainActor
    public func application(_: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let payload = PushPayload(userInfo: userInfo), payload.kind == .withdraw else { return .noData }
        await Self.notices?.received(payload)
        return .newData
    }

    public nonisolated func userNotificationCenter(_: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let payload = PushPayload(userInfo: notification.request.content.userInfo)
        let shows = await MainActor.run { payload.map { Self.notices?.shows($0) ?? true } ?? true }
        return shows ? [.banner, .list, .sound] : []
    }

    public nonisolated func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let payload = PushPayload(userInfo: response.notification.request.content.userInfo) else { return }
        let kind: PushTap.Kind
        switch response.actionIdentifier {
        case UNNotificationDefaultActionIdentifier: kind = .open
        case UNNotificationDismissActionIdentifier: return
        default: kind = .button(response.actionIdentifier)
        }
        await Self.notices?.tapped(PushTap(kind, payload: payload))
    }
}
