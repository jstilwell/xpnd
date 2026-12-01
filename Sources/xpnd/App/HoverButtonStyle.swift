import SwiftUI

/// A borderless button that highlights under the pointer and darkens while pressed, as a toolbar button does;
/// `.plain` gives no feedback at all.
struct HoverButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverButton(configuration: configuration)
    }

    private struct HoverButton: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .opacity(isEnabled ? 1 : 0.4)
                .background(
                    .primary.opacity(!isEnabled ? 0 : configuration.isPressed ? 0.16 : hovering ? 0.08 : 0),
                    in: RoundedRectangle(cornerRadius: 5))
                .onHover { hovering = $0 }
        }
    }
}
