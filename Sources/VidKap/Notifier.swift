import AppKit
import UserNotifications
import VidKapCore

/// Tells the user a download is done while they are looking at something else.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((UUID) -> Void)?
    private var hasAsked = false

    /// There is no notification centre for a program outside an app bundle.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    func start() {
        center?.delegate = self
    }

    /// Asked with the first download, when it is clear what the notifications are for.
    func askForPermission() {
        guard !hasAsked else { return }
        hasAsked = true
        center?.requestAuthorization(options: [.alert, .sound]) { @Sendable _, _ in }
    }

    func announce(_ item: DownloadItem) {
        guard !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.body = item.title
        content.userInfo = ["download": item.id.uuidString]
        if case .failed(let error) = item.state {
            content.title = "İndirilemedi"
            content.subtitle = error.message
        } else {
            content.title = "İndirildi · \(item.quality.label)"
        }
        center?.add(UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let id = (response.notification.request.content.userInfo["download"] as? String).flatMap(UUID.init(uuidString:))
        if let id { await MainActor.run { onOpen?(id) } }
    }
}
