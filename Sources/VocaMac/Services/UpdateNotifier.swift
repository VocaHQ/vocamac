// UpdateNotifier.swift
// VocaMac
//
// Tells the user about a new version with a macOS notification. Without it,
// an update only showed inside the menu, which people who dictate with the
// shortcut rarely open.

import Foundation
import UserNotifications

@MainActor
protocol UpdateNotifying: AnyObject {
    /// Shows that `info` is available. Returns whether macOS accepted it.
    func notify(_ info: UpdateInfo) async -> Bool
    /// Takes back a notification about a version that is no longer news.
    func clear()
}

@MainActor
final class UpdateNotifier: NSObject, UpdateNotifying {
    static let shared = UpdateNotifier()

    /// One identifier, so a newer version replaces the older notification.
    nonisolated static let requestIdentifier = "com.vocamac.update-available"

    /// The notification center traps in a process that isn't an app bundle
    /// (`swift run`, tests), so those have none.
    private let isSupported = AppDistribution.hasSelfUpdate
        && Bundle.main.bundleIdentifier != nil
        && Bundle.main.bundleURL.pathExtension == "app"

    /// Must run before the app finishes launching: a click on a notification
    /// can be what starts VocaMac, and macOS delivers it right after.
    func install() {
        guard isSupported else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func notify(_ info: UpdateInfo) async -> Bool {
        guard isSupported else { return false }
        do {
            guard try await Self.post(title: Self.title(for: info), body: Self.body) else {
                VocaLogger.info(.updateChecker, "Notifications are off for VocaMac: the update shows in the menu only")
                return false
            }
            return true
        } catch {
            VocaLogger.warning(.updateChecker, "Could not show the update notification: \(error.localizedDescription)")
            return false
        }
    }

    /// Off the main actor throughout, so the notification center, which isn't
    /// Sendable, never crosses to another one. False when the user has
    /// notifications off for VocaMac.
    nonisolated private static func post(title: String, body: String) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        // Asked here, the first time there is something to say, not at
        // launch. macOS shows its question once and remembers the answer.
        guard try await center.requestAuthorization(options: [.alert]) else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        try await center.add(UNNotificationRequest(identifier: requestIdentifier, content: content, trigger: nil))
        return true
    }

    func clear() {
        guard isSupported else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.requestIdentifier])
    }

    nonisolated static func title(for info: UpdateInfo) -> String { "VocaMac \(info.version) is available" }
    nonisolated static let body = "Click to see what's new and update."
}

extension UpdateNotifier: UNUserNotificationCenterDelegate {
    /// Show it even while a VocaMac window is in front.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.notification.request.identifier == Self.requestIdentifier,
           response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .vocaShowUpdate, object: nil)
            }
        }
        completionHandler()
    }
}
