import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A sound setting's rows: None, the Mac's alert sounds or a file the user chose, with Choose File… and Play.
/// Picking one plays it.
struct SoundPicker: View {
    let title: String
    @Binding var sound: ExpansionSound
    /// Held so a preview plays to the end.
    @State private var preview: NSSound?

    var body: some View {
        Picker(title, selection: $sound) {
            Text("None").tag(ExpansionSound.none)
            Divider()
            ForEach(ExpansionSound.systemNames, id: \.self) { Text($0).tag(ExpansionSound.system($0)) }
            if case .file(let path) = sound {
                Divider()
                Text(FileManager.default.fileExists(atPath: path)
                     ? URL(fileURLWithPath: path).lastPathComponent
                     : "\(URL(fileURLWithPath: path).lastPathComponent) (missing)")
                    .tag(sound)
            }
        }
        .onChange(of: sound) { play() }
        HStack {
            Spacer()
            Button("Choose File…", action: chooseFile)
            Button("Play", action: play).disabled(sound == .none)
        }
    }

    private func play() {
        preview?.stop()
        preview = sound.sound
        preview?.play()
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // A file macOS can't play would save a silent setting.
        guard ExpansionSound.file(url.path).sound != nil else { return NSSound.beep() }
        sound = .file(url.path)
    }
}
