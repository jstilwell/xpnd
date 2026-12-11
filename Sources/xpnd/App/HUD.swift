import AppKit

/// A small click-through panel in the corner of the screen for brief messages. Never show typed
/// keys or snippet text in it.
@MainActor
final class HUD {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let panel: NSPanel
    private var hideTask: Task<Void, Never>?

    init() {
        label.font = .systemFont(ofSize: 13)
        label.isSelectable = false
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = 420
        panel = CornerPanel.make(label, insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12), level: .statusBar,
                                 behavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle])
        panel.ignoresMouseEvents = true
    }

    func show(_ text: String) {
        hideTask?.cancel()
        label.stringValue = text
        CornerPanel.show(panel, above: 16)
    }

    /// Seconds a message stays up: 3, or longer for one that takes longer to read (about 15 characters a
    /// second), up to 12.
    nonisolated static func duration(for text: String) -> Double {
        min(max(3, Double(text.count) / 15), 12)
    }

    /// Shows `text`, then hides it after `duration(for:)` unless something newer was shown meanwhile.
    func flash(_ text: String) {
        show(text)
        // The panel takes no focus and no mouse, so VoiceOver would never come across it.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.duration(for: text)))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    /// Leaves anything shown since in place.
    func hide(ifShowing text: String) {
        if panel.isVisible, label.stringValue == text { hide() }
    }

    func hide() {
        hideTask?.cancel()
        panel.orderOut(nil)
    }
}

/// The look and place `HUD` and `PasswordPrompt` share: a borderless panel that never activates, in rounded HUD
/// material, shown in the bottom-right corner.
@MainActor enum CornerPanel {
    /// A panel holding `content`, `insets` in from its edges.
    static func make(_ content: NSView, insets: NSEdgeInsets, level: NSWindow.Level, behavior: NSWindow.CollectionBehavior) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = level
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = behavior

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true

        content.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: insets.left),
            content.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -insets.right),
            content.topAnchor.constraint(equalTo: background.topAnchor, constant: insets.top),
            content.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -insets.bottom),
        ])
        panel.contentView = background
        return panel
    }

    /// Sizes `panel` to its content and shows it at the bottom right of whichever screen the cursor is on, clear of
    /// the Dock, `bottom` points up. False when there's no screen to show it on.
    @discardableResult
    static func show(_ panel: NSPanel, above bottom: CGFloat) -> Bool {
        guard let background = panel.contentView else { return false }
        background.layoutSubtreeIfNeeded()
        let size = background.fittingSize
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        else { return false }
        let visible = screen.visibleFrame
        let origin = NSPoint(x: visible.maxX - size.width - 16, y: visible.minY + bottom)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        return true
    }
}
