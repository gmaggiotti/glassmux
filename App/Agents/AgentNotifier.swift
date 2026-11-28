import AppKit
import GlassmuxCore
@preconcurrency import UserNotifications

/// macOS notifications for agents that need you (or finished). Clicking
/// one brings the app forward on that workspace.
@MainActor
final class AgentNotifier: NSObject {
    nonisolated static let workspaceKey = "workspace"

    /// Called with the agent (or workspace) name when the user clicks a notification.
    var onOpen: ((String) -> Void)?
    private var askedForPermission = false

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    /// Ask once, the first time an agent starts (not at launch: a plain
    /// terminal user never needs notifications).
    func requestPermissionIfNeeded() {
        guard !askedForPermission else { return }
        askedForPermission = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error { NSLog("glassmux: notification permission error: %@", error.localizedDescription) }
            NSLog("glassmux: notifications %@", granted ? "allowed" : "not allowed")
        }
    }

    func notify(_ transition: StatusTransition) {
        let content = UNMutableNotificationContent()
        switch transition.to {
        case .waiting:
            content.title = "\(transition.name) needs you"
            content.sound = .default
        case .idle:
            content.title = "\(transition.name) finished"
        case .exited:
            content.title = "\(transition.name) exited"
        default:
            return
        }
        content.body = transition.detail
        content.threadIdentifier = transition.name
        content.userInfo = [Self.workspaceKey: transition.name]
        // One notification per workspace: a newer one replaces the older.
        let request = UNNotificationRequest(identifier: "glassmux.\(transition.name)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { NSLog("glassmux: notification failed: %@", error.localizedDescription) }
        }
    }

    /// The user is looking at it now; the notification is stale.
    func clear(agent name: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["glassmux.\(name)"])
    }
}

extension AgentNotifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let name = response.notification.request.content.userInfo[Self.workspaceKey] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                NSApp.activate()
                if let name { self.onOpen?(name) }
            }
        }
        completionHandler()
    }

    /// Show banners even while the app is frontmost: the agent that needs
    /// you may be in a workspace you aren't looking at.
    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }
}
