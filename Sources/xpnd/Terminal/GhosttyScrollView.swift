import AppKit
import GhosttyKit
import SwiftUI

/// A surface with a scroller over its right edge. libghostty draws no scrollbar: it reports one
/// (`GHOSTTY_ACTION_SCROLLBAR`) and scrolls to a row when asked. The surface's layer is libghostty's, so the scroller
/// sits beside it in this view rather than inside it. Like an overlay scroller, it shows while the view is scrolled
/// back or the pointer is over its strip.
@MainActor final class GhosttyScrollView: NSView {
    let surfaceView: GhosttySurfaceView
    private let scroller = NSScroller()
    private var bar = GhosttySurfaceView.Scrollbar(total: 0, offset: 0, len: 0)
    private var hovering = false
    private var strip: NSTrackingArea?
    private var copied: NSView?
    /// Whether a Finder drag may drop here now: an SSH tab whose login an upload can share, or a local shell.
    var acceptsFiles: () -> Bool = { false }
    var onDropFiles: (([URL]) -> Void)?

    init(surfaceView: GhosttySurfaceView) {
        self.surfaceView = surfaceView
        super.init(frame: surfaceView.frame)
        surfaceView.frame = bounds
        surfaceView.autoresizingMask = [.width, .height]
        addSubview(surfaceView)
        scroller.scrollerStyle = .overlay
        let width = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
        scroller.frame = NSRect(x: bounds.maxX - width, y: 0, width: width, height: bounds.height)
        scroller.autoresizingMask = [.minXMargin, .height]
        scroller.target = self
        scroller.action = #selector(scrolled)
        scroller.isHidden = true
        addSubview(scroller)
        // The surface registers no drag types, so a drag over it is offered to this view.
        registerForDraggedTypes([.fileURL])
        surfaceView.onScrollbar = { [weak self] in
            self?.bar = $0
            self?.refresh()
        }
        surfaceView.onCopy = { [weak self] in self?.showCopied($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let strip { removeTrackingArea(strip) }
        let area = NSTrackingArea(rect: scroller.frame, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)
        addTrackingArea(area)
        strip = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        refresh()
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        acceptsFiles() && !Self.files(sender).isEmpty ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = Self.files(sender)
        guard acceptsFiles(), !files.isEmpty, let onDropFiles else { return false }
        // After the drag ends: what follows asks where to put them, in a sheet.
        DispatchQueue.main.async { onDropFiles(files) }
        return true
    }

    private static func files(_ info: any NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// "Copied 42 characters" at the bottom right for two seconds. The mouse goes through it to the terminal.
    private func showCopied(_ count: Int) {
        copied?.removeFromSuperview()
        let text = Self.copiedText(count)
        let label = ClickThroughHostingView(rootView: CopiedLabel(text: text))
        let size = label.fittingSize
        label.frame = NSRect(x: scroller.frame.minX - size.width - 6, y: 10, width: size.width, height: size.height)
        label.autoresizingMask = [.minXMargin, .maxYMargin]
        addSubview(label)
        copied = label
        // It's gone before VoiceOver would come across it.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        Task { [weak label] in
            try? await Task.sleep(for: .seconds(2))
            label?.removeFromSuperview()
        }
    }

    nonisolated static func copiedText(_ count: Int) -> String {
        "Copied \(count.formatted()) character\(count == 1 ? "" : "s")"
    }

    private func refresh() {
        let scrollable = bar.total > bar.len
        scroller.isHidden = !scrollable || !(bar.offset + bar.len < bar.total || hovering)
        guard scrollable else { return }
        scroller.knobProportion = CGFloat(bar.len) / CGFloat(bar.total)
        scroller.doubleValue = Double(bar.offset) / Double(bar.total - bar.len)
    }

    @objc private func scrolled() {
        guard let surface = surfaceView.surface, let row = Self.row(for: scroller.hitPart, value: scroller.doubleValue, bar: bar)
        else { return }
        let action = "scroll_to_row:\(row)"
        _ = ghostty_surface_binding_action(surface, action, UInt(action.utf8.count))
    }

    /// The row to put at the top for a scroller event: a page up or down, or where the knob was dragged or clicked to.
    /// Rows count from the top of the scrollback; the last top row is `total - len`.
    nonisolated static func row(for part: NSScroller.Part, value: Double, bar: GhosttySurfaceView.Scrollbar) -> UInt64? {
        guard bar.total > bar.len else { return nil }
        let last = bar.total - bar.len
        return switch part {
        case .decrementPage: bar.offset - min(bar.offset, bar.len)
        case .incrementPage: min(last, bar.offset + bar.len)
        case .knob, .knobSlot: UInt64((min(max(value, 0), 1) * Double(last)).rounded())
        default: nil
        }
    }
}

/// Looks like the tab's other banners (`TerminalWorkspace.uploadBanner`).
private struct CopiedLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.clipboard").foregroundStyle(.secondary)
            Text(text).monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 2)
        .padding(4) // room for the shadow
    }
}

private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
