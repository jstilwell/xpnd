import AppKit

/// Offers the sudo password in the corner of the screen. The panel never becomes key, so the
/// terminal keeps the keyboard and stays the front app while the user clicks.
@MainActor final class PasswordPrompt: NSObject, PasswordPrompting {
    private static let timeout: Duration = .seconds(60)
    /// Tuning value: clears the HUD, which shows "Password copied" in the same corner at the same time.
    private static let bottomInset: CGFloat = 80

    private let label = NSTextField(wrappingLabelWithString: "")
    private let panel: NSPanel
    private var pending: CheckedContinuation<Bool, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var offer = 0

    override init() {
        let stack = NSStackView()
        panel = CornerPanel.make(stack, insets: NSEdgeInsetsZero, level: .floating,
                                 behavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle])
        super.init()
        label.font = .systemFont(ofSize: 13)
        label.isSelectable = false
        label.preferredMaxLayoutWidth = 320

        let copy = PanelButton(title: "Copy sudo password", target: self, action: #selector(copyPressed))
        let dismiss = PanelButton(title: "Dismiss", target: self, action: #selector(dismissPressed))
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(NSStackView(views: [copy, dismiss]))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    }

    func offerSudo(for name: String) async -> Bool {
        finish(false) // a newer connection replaces an offer still showing
        label.stringValue = "Sudo password for “\(name)”"
        guard CornerPanel.show(panel, above: Self.bottomInset) else { return false }

        offer += 1
        let current = offer
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending = continuation
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(for: Self.timeout)
                    guard !Task.isCancelled else { return }
                    self?.finish(false)
                }
            }
        } onCancel: {
            // Hops to the main actor, by when a newer offer may be showing: leave that one up.
            Task { @MainActor [weak self] in
                if self?.offer == current { self?.finish(false) }
            }
        }
    }

    @objc private func copyPressed() { finish(true) }
    @objc private func dismissPressed() { finish(false) }

    private func finish(_ answer: Bool) {
        timeoutTask?.cancel()
        panel.orderOut(nil)
        pending?.resume(returning: answer)
        pending = nil
    }
}

/// The panel is never key and xpnd is rarely active, so the first click has to count.
private final class PanelButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
