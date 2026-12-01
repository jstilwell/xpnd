import AppKit

// A built-in terminal tab starts the app again as its ssh helper (SSHExec).
if CommandLine.arguments.dropFirst().first == SSHExec.flag { SSHExec.runHelper() }

let delegate = AppDelegate()
let app = NSApplication.shared
app.delegate = delegate
// Menu-bar only until the main window opens, so a login-item launch never flashes a Dock icon.
app.setActivationPolicy(.accessory)
app.run()
