import Foundation
import UserNotifications

/// Handles native actionable macOS notifications (`Move to Trash` / `Keep`) for post-install `.dmg` cleanups.
@MainActor
final class NotificationManager: NSObject, ObservableObject {
    static let dmgCategoryIdentifier = "AGENTTIDY_DMG_CLEANUP"
    static let moveToTrashActionIdentifier = "AGENTTIDY_MOVE_TO_TRASH"
    static let keepActionIdentifier = "AGENTTIDY_KEEP_INSTALLER"

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    var onMoveToTrashAction: ((UUID) -> Void)?
    var onKeepAction: ((UUID) -> Void)?

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    override init() {
        super.init()
    }

    func configure() {
        guard isBundledApp else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let trashAction = UNNotificationAction(
            identifier: Self.moveToTrashActionIdentifier,
            title: "Move to Trash",
            options: [.destructive]
        )
        let keepAction = UNNotificationAction(
            identifier: Self.keepActionIdentifier,
            title: "Keep",
            options: []
        )

        let category = UNNotificationCategory(
            identifier: Self.dmgCategoryIdentifier,
            actions: [trashAction, keepAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        center.setNotificationCategories([category])
        refreshAuthorizationStatus()
    }

    func requestAuthorization() {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshAuthorizationStatus()
            }
        }
    }

    func refreshAuthorizationStatus() {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                self?.authorizationStatus = settings.authorizationStatus
            }
        }
    }

    func postDMGCleanupNotification(for cleanup: PendingDMGCleanup) {
        guard isBundledApp else { return }

        let content = UNMutableNotificationContent()
        content.title = "AgentTidy — Installer Cleanup"
        content.body = cleanup.notificationBody
        content.sound = .default
        content.categoryIdentifier = Self.dmgCategoryIdentifier
        content.userInfo = [
            "cleanupID": cleanup.id.uuidString,
            "installerPath": cleanup.installerPath
        ]

        let request = UNNotificationRequest(
            identifier: "dmg-cleanup-\(cleanup.id.uuidString)",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func removeNotification(for cleanupID: UUID) {
        guard isBundledApp else { return }
        let id = "dmg-cleanup-\(cleanupID.uuidString)"
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }
}

extension NotificationManager: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        guard let idString = userInfo["cleanupID"] as? String,
              let cleanupID = UUID(uuidString: idString) else {
            return
        }

        let actionID = response.actionIdentifier
        await MainActor.run {
            switch actionID {
            case Self.moveToTrashActionIdentifier:
                self.onMoveToTrashAction?(cleanupID)
            case Self.keepActionIdentifier, UNNotificationDismissActionIdentifier:
                self.onKeepAction?(cleanupID)
            default:
                break
            }
        }
    }
}
