import AppKit

/// Files from the Mac into a session: over an SSH tab's own login (`SSHUpload`), or into a desktop's xpnd drive the
/// way a notch drop goes.
extension TerminalSessions {
    /// An SSH tab whose login is up, or a connected desktop.
    func canUpload(_ id: TerminalSession.ID) -> Bool {
        guard let session = sessions.first(where: { $0.id == id }), session.isLive else { return false }
        return session.kind == .remoteDesktop ? session.host.isEstablished : session.host.uploadSocket != nil
    }

    /// Upload File…: picks files and folders in a sheet, then uploads them.
    func chooseFilesToUpload(to id: TerminalSession.ID) {
        guard let session = sessions.first(where: { $0.id == id }), let window = session.host.view.window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Upload"
        panel.message = "Upload to \(session.name)"
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.upload(panel.urls, to: id) } else { self?.focusSelected() }
        }
    }

    /// An SSH tab asks which folder on the server, starting from the tab's last one: libghostty ignores a remote
    /// shell's OSC 7 (it must name this Mac), so the folder the shell is in can't be known.
    func upload(_ urls: [URL], to id: TerminalSession.ID) {
        guard !urls.isEmpty, let session = sessions.first(where: { $0.id == id }), session.isLive else { return }
        if let desktop = session.host as? RDPHost {
            desktop.notch.dropOnNotch(urls)
            return
        }
        guard session.uploadTask == nil, let window = session.host.view.window else { return }
        let alert = NSAlert()
        alert.messageText = urls.count == 1
            ? "Upload “\(urls[0].lastPathComponent)” to \(session.name)"
            : "Upload \(EditorRules.count(urls.count, "item")) to \(session.name)"
        alert.informativeText = "Into this folder on the server. ~ is your home folder."
        let field = NSTextField(string: session.lastUploadFolder)
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Upload")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.focusSelected()
            guard response == .alertFirstButtonReturn else { return }
            self?.start(urls, to: field.stringValue, in: session)
        }
    }

    private func start(_ urls: [URL], to folder: String, in session: TerminalSession) {
        guard let socket = session.host.uploadSocket else {
            session.uploadNotice = .failed("The connection is no longer up.")
            return
        }
        let arguments: [String]
        do {
            arguments = try SSHUpload.arguments(urls, to: folder, socket: socket)
        } catch {
            session.uploadNotice = .failed(error == .controlCharacter ? "The folder has a control character." : "Only files can be uploaded.")
            return
        }
        let shown = folder.trimmingCharacters(in: .whitespaces).isEmpty ? "~" : folder
        session.lastUploadFolder = shown
        let what = urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : EditorRules.count(urls.count, "item")
        session.uploadNotice = .running("Uploading \(what) to \(shown)…")
        session.uploadTask = Task { [weak session] in
            let notice: TerminalSession.UploadNotice
            do {
                let output = try await ProcessRunner.run(URL(filePath: "/usr/bin/scp"), arguments: arguments, timeoutMs: 0)
                notice = output.status == 0 ? .done("Uploaded \(what) to \(shown)") : .failed(Self.reason(output.stderr))
            } catch ProcessRunError.cancelled {
                notice = .failed("Upload cancelled.")
            } catch {
                notice = .failed("scp couldn't run.")
            }
            guard let session else { return }
            session.uploadTask = nil
            session.uploadNotice = notice
        }
    }

    /// An image pasted into `host` (the tab's terminal or its shell below), saved at `url` on this Mac. A shell on this
    /// Mac gets that path; one on a server gets the path of a copy scp puts in the server's /tmp over the tab's login.
    // shortcut: an ssh typed into a local shell by hand has no shared login, so it gets the Mac's path; upgrade if that's asked for
    func pasteImage(_ url: URL, into host: any TerminalHost, onServer: Bool, socket: String?, of session: TerminalSession) {
        guard onServer else {
            session.pastedImages.append(PastedImage(url: url))
            host.paste(ShellQuote.quote(url.path))
            return
        }
        guard session.uploadTask == nil else {
            session.uploadNotice = .failed("Paste the image again once the upload has finished.")
            return
        }
        guard let socket, let arguments = try? SSHUpload.arguments([url], to: "/tmp", socket: socket) else {
            session.uploadNotice = .failed("The image can't be copied to the server until the login is up.")
            return
        }
        session.uploadNotice = .running("Copying the image to the server…")
        session.uploadTask = Task { [weak session, weak host] in
            let notice: TerminalSession.UploadNotice?
            do {
                let output = try await ProcessRunner.run(URL(filePath: "/usr/bin/scp"), arguments: arguments, timeoutMs: 0)
                notice = output.status == 0 ? nil : .failed(Self.reason(output.stderr))
            } catch ProcessRunError.cancelled {
                notice = .failed("Image paste cancelled.")
            } catch {
                notice = .failed("scp couldn't run.")
            }
            guard let session else { return }
            session.uploadTask = nil
            session.uploadNotice = notice
            guard notice == nil else { return }
            session.pastedImages.append(PastedImage(url: url))
            host?.paste("/tmp/" + url.lastPathComponent)
        }
    }

    /// scp's last line of complaint, which names the file or folder it stopped at.
    nonisolated static func reason(_ stderr: String) -> String {
        let line = stderr.split(whereSeparator: \.isNewline).last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty ? "The upload failed." : "Upload failed: \(line.prefix(200))"
    }
}
