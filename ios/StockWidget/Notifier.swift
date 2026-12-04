import BackgroundTasks
import UserNotifications

/// Local notifications for price alerts, and the background refresh that checks them.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    static let refreshTask = "io.github.sebytzr16.stockwidget.refresh"

    func start() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asks once; returns whether alerts can be shown.
    func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    func post(_ hit: AlertRule.Hit) {
        let content = UNMutableNotificationContent()
        content.title = hit.title ?? "\(hit.symbol) \(hit.rising ? "rose above" : "fell below") \(Format.level(hit.level))"
        content.body = "Now \(Format.price(hit.price))"
        content.sound = .default
        content.threadIdentifier = hit.symbol
        content.userInfo = ["symbol": hit.symbol]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// iOS decides when this actually runs; it is a best effort while the app is closed.
    func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        request.earliestBeginDate = .now.addingTimeInterval(5 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// A push from the alert server says when it was a one-shot alert, which is now used up.
    private func noteSpent(_ notification: UNNotification) async {
        let info = notification.request.content.userInfo
        guard info["spent"] as? Bool == true, let id = (info["ruleId"] as? String).flatMap(UUID.init(uuidString:)) else { return }
        await MainActor.run { AppStore.shared.markSpent(id) }
    }

    // Show alerts as banners even while the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await noteSpent(notification)
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await noteSpent(response.notification)
        guard let symbol = response.notification.request.content.userInfo["symbol"] as? String else { return }
        await MainActor.run { AppStore.shared.selection = symbol }
    }
}
