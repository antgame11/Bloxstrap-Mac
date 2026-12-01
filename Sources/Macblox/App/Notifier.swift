import AppKit
import MacbloxCore
import UserNotifications

/// Posts system notifications, through Notification Center or (as a fallback) AppleScript.
final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let settings: SettingsStore

    init(settings: SettingsStore) {
        self.settings = settings
        super.init()
        if Self.isBundled { UNUserNotificationCenter.current().delegate = self }
    }

    /// Notification Center is only available to a real app bundle.
    private static var isBundled: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    func post(_ notice: UserNotice) {
        Log.info("\(notice.title): \(notice.body)", "Notice")
        let sound = settings[Settings.notificationSounds]
        if settings[Settings.alternativeNotifications] || !Self.isBundled {
            Self.appleScript(notice, sound: sound)
        } else {
            Task { await Self.deliver(notice, sound: sound) }
        }
    }

    static func postOnce(_ notice: UserNotice) async {
        if isBundled { await deliver(notice, sound: false) }
    }

    private static func deliver(_ notice: UserNotice, sound: Bool) async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        if sound { content.sound = .default }
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private static func appleScript(_ notice: UserNotice, sound: Bool) {
        // Text is passed as arguments, never spliced into the script.
        let display = "display notification (item 1 of argv) with title (item 2 of argv)" + (sound ? " sound name \"Funk\"" : "")
        DispatchQueue.global().async {
            _ = try? Shell.run("/usr/bin/osascript",
                               ["-e", "on run argv", "-e", display, "-e", "end run", "--", notice.body, notice.title])
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
