import SwiftUI

/// Mouse-over mode: a thin strip at one of the terminal's edges that, after a pause, slides `content` out over the
/// terminal (no column, so the shell never reflows); it goes when the pointer leaves it. The pause keeps a text
/// selection started at the edge from opening it. The sidebar uses the leading edge, past sessions the trailing.
struct HoverEdge<Content: View>: View {
    let edge: HorizontalEdge
    let width: Double
    /// Room left between the strip and the edge: the terminal's scroller, at the trailing edge, keeps its own.
    var inset = 0.0
    @Binding var shown: Bool
    @ViewBuilder let content: () -> Content
    @State private var pending: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var alignment: Alignment { edge == .leading ? .leading : .trailing }

    var body: some View {
        ZStack(alignment: alignment) {
            Color.clear
                .frame(width: 6)
                .contentShape(Rectangle())
                .onHover { inside in
                    pending?.cancel()
                    guard inside else { return }
                    pending = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        if !Task.isCancelled { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { shown = true } }
                    }
                }
                // After onHover, so the inset itself never counts as the strip.
                .padding(edge == .leading ? .leading : .trailing, inset)
            if shown {
                content()
                    .edgePanel(edge, width: width)
                    .onHover { inside in if !inside { withAnimation(reduceMotion ? nil : .easeIn(duration: 0.15)) { shown = false } } }
            }
        }
        .frame(maxHeight: .infinity, alignment: alignment)
    }
}

extension View {
    /// A panel floating over the terminal at `edge`: full height, material, a divider and a shadow toward the terminal.
    func edgePanel(_ edge: HorizontalEdge, width: Double) -> some View {
        frame(width: width)
            .frame(maxHeight: .infinity)
            .background(.regularMaterial)
            .overlay(alignment: edge == .leading ? .trailing : .leading) { Divider() }
            .shadow(color: .black.opacity(0.25), radius: 12, x: edge == .leading ? 4 : -4)
            .transition(.move(edge: edge == .leading ? .leading : .trailing))
    }
}
