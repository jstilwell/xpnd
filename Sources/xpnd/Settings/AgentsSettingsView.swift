import SwiftUI

/// What xpnd does as an agent in a tab works and stops: notifications, going to its tab, and sounds; and how a shell
/// tab offers its folder's past sessions. Saves at once.
struct AgentsSettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Toggle("Notify me when an agent in another tab needs me", isOn: $settings.agentNotifications)
                VStack(alignment: .leading) {
                    Toggle("Go to its tab when I've stopped typing", isOn: $settings.agentSwitchesTab)
                    Text("Waits until nothing has been typed in xpnd for \(TerminalSessions.typingPause.components.seconds) seconds, so it never cuts in on a command.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } footer: {
                Text("""
                    A tab running an agent (Claude Code, Codex and others, here or on a server) shows what it's doing, \
                    and the sidebar lists them all. For anything xpnd doesn't recognise, choose Watch This Tab from the tab's menu.
                    """)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Picker("Show a folder's past sessions", selection: $settings.pastSessions) {
                    Text("Open by itself").tag(PastSessionsMode.automatic)
                    Text("Show the button only").tag(PastSessionsMode.button)
                    Text("On mouse-over").tag(PastSessionsMode.hover)
                    Text("Off").tag(PastSessionsMode.off)
                }
            } header: {
                Text("Past sessions")
            } footer: {
                Text("""
                    When a terminal tab goes into a folder where you've used Claude Code, xpnd offers that folder's \
                    sessions in a panel at the right: pick one to type claude --resume in the tab, or Continue latest for \
                    claude --continue. The tab bar's button shows how many there are. On mouse-over, point at the \
                    terminal's right edge to see them. The trash moves a session to the Trash; one that's open now \
                    can't be moved.
                    """)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                SoundPicker(title: "When an agent finishes or needs me", sound: $settings.agentStoppedSound)
            } header: {
                Text("Sounds")
            } footer: {
                Text("Plays when an agent in any tab stops working: it's done, or it's asking you something. xpnd sees an agent stop when its screen goes still, which can't tell those apart, so both get this sound. With a sound here, the notification makes none of its own.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                SoundPicker(title: "When an agent starts working", sound: $settings.agentStartedSound)
            } footer: {
                Text("Plays when an agent in any tab begins to work, after you send it something or it carries on by itself.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
