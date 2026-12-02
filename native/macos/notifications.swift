// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit
import UserNotifications

@MainActor
final class CommandNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = CommandNotifications()
    weak var manager: WorkspaceManager?
    private var lastSent = Date.distantPast

    func notify(_ entry: HistoryEntry, threshold: Double) {
        let seconds = Double(entry.donets - entry.startts) / 1000
        guard threshold > 0, seconds >= threshold, entry.exitcode != 130,
              Date().timeIntervalSince(lastSent) >= 3,
              Bundle.main.bundleIdentifier == "dev.ry3ng.genieterm.native",
              ProcessInfo.processInfo.environment["GENIETERM_TEST_SECRETS"] != "1" else { return }
        lastSent = Date()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let content = UNMutableNotificationContent()
        content.title = String(entry.command.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(60))
        let status = entry.exitcode.map { $0 == 0 ? "Finished" : "Exit \($0)" } ?? "Finished"
        content.body = "\(status) after \(Int(seconds))s · " + (entry.connection.isEmpty ? entry.cwd : entry.connection)
        content.userInfo = ["block": entry.blockid]
        content.sound = .default
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else {
                NSApp.requestUserAttention(.informationalRequest)
                return
            }
            try? await center.add(UNNotificationRequest(identifier: entry.id, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = response.notification.request.content.userInfo["block"] as? String else { return }
        await MainActor.run {
            if let manager {
                manager.enqueue { _ = try await manager.focusBlock(id) }
            }
        }
    }
}
