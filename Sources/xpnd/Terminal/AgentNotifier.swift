import Foundation
import UserNotifications

/// The notification for an agent that began to need the user in a tab they aren't looking at. A click on it goes
/// to the tab. The notification centre is first touched by `post`, so nothing asks for permission (or needs an app
/// bundle, as tests don't have) before there is something to say.
@MainActor final class AgentNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// Goes to a tab: a notification was clicked.
    var showTab: ((TerminalSession.ID) -> Void)?
    /// The tabs with a notification up, each under its tab's id.
    private var posted: Set<TerminalSession.ID> = []

    /// "claude in xpnd needs you", with what the agent says it's working on underneath.
    static func text(agent: String?, tab: String, topic: String?) -> (title: String, body: String) {
        ((agent.map { "\($0) in \(tab)" } ?? tab) + " needs you", topic ?? "")
    }

    /// `sound`: false when xpnd plays the agent's own sound (Settings → Agents), so it isn't heard twice.
    func post(for tab: TerminalSession.ID, agent: String?, title: String, topic: String?, sound: Bool = true) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let text = Self.text(agent: agent, tab: title, topic: topic)
        posted.insert(tab)
        Task {
            // The first one asks; after a refusal nothing is posted.
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true,
                  posted.contains(tab) else { return } // withdrawn while this waited
            let content = UNMutableNotificationContent()
            content.title = text.title
            content.body = text.body
            content.sound = sound ? .default : nil
            try? await center.add(UNNotificationRequest(identifier: tab.uuidString, content: content, trigger: nil))
        }
    }

    /// Takes down the notifications of tabs that no longer wait: seen, working again, or closed.
    func withdraw(keeping waiting: Set<TerminalSession.ID>) {
        let gone = posted.subtracting(waiting)
        guard !gone.isEmpty else { return }
        posted.formIntersection(waiting)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: gone.map(\.uuidString))
    }

    /// With xpnd in front the banner still shows (the agent is in another tab), without the sound.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = UUID(uuidString: response.notification.request.identifier)
        completionHandler()
        guard let id else { return }
        Task { @MainActor in self.showTab?(id) }
    }
}
