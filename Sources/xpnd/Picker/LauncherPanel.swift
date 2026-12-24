import AppKit
import SwiftUI

/// The floating, non-activating panel the picker and the quick menu share: centered high on the screen
/// with the mouse, closes when it loses key, remembers the app that was in front.
@MainActor
class LauncherPanel {
    private let panel = KeyablePanel(
        contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
    )
    /// The app in front when the panel opened; nil when that was xpnd itself.
    var previousApp: NSRunningApplication?
    var isVisible: Bool { panel.isVisible }
    /// Sees key-downs before the panel's views; return true to swallow one. nil leaves keys to the views.
    var onKeyDown: ((NSEvent) -> Bool)? {
        get { panel.onKeyDown }
        set { panel.onKeyDown = newValue }
    }

    init() {
        panel.onResignKey = { [weak self] in self?.close() }
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    func present(_ view: some View) {
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front == .current ? nil : front
        panel.contentView = NSHostingView(rootView: view)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - visible.height / 3 - size.height / 2))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel.orderOut(nil)
    }

    /// Brings `previousApp` back to the front, waiting up to 1 s. Returns the frontmost pid afterwards.
    @discardableResult
    func refocusPrevious() async -> pid_t? {
        await previousApp?.returnToFront()
        return NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    /// A connection picked in the panel: closes it and goes back to the app that was in front, then connects.
    func choose(_ id: Connection.ID, sudo: Bool, connect: @escaping (Connection.ID, pid_t?, _ sudo: Bool) async -> Void) {
        close()
        // Guarded against the app that was in front when the panel opened, not whatever is in front after refocusing.
        let target = previousApp?.processIdentifier
        Task {
            await refocusPrevious()
            await connect(id, target, sudo)
        }
    }
}

extension NSRunningApplication {
    /// Brings the app back in front, waiting up to 1 s, before something acts in it.
    @MainActor func returnToFront() async {
        NSApp.yieldActivation(to: self)
        activate()
        let deadline = ContinuousClock.now + .seconds(1)
        while NSWorkspace.shared.frontmostApplication != self, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}

private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onResignKey: (() -> Void)?
    var onKeyDown: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }

    // Clicking into another app doesn't deactivate xpnd (the panel is non-activating), so close here.
    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}
