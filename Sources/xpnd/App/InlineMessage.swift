import SwiftUI

/// A problem or note shown under a field or in a banner. The icon carries the colour: red or orange text
/// fails contrast on a light form. A problem is announced too, since VoiceOver would never come across it.
struct InlineMessage: View {
    enum Kind { case problem, note }

    let text: String
    let kind: Kind

    init(_ text: String, _ kind: Kind = .problem) {
        self.text = text
        self.kind = kind
    }

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: kind == .problem ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(kind == .problem ? Color.red : Color.orange)
        }
        .font(.callout)
        .task(id: text) {
            if kind == .problem { AccessibilityNotification.Announcement(text).post() }
        }
    }
}
