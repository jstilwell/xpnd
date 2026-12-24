import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private(set) var statusItem: NSStatusItem!
    private(set) var menu = NSMenu()

    private static let snippetsErrorMessage =
        "xpnd couldn't read snippets.yaml, so snippets are paused (connection strings still work). Fix the file and it reloads automatically."
    private static let connectionsErrorMessage =
        "xpnd couldn't read connections.yaml, so connection strings are paused. Fix the file and it reloads automatically."

    // Not private where AppDelegate+Connections uses them.
    let settings = AppSettings.shared
    let store = SnippetStore(fileURL: SnippetStore.defaultURL)
    let connections = ConnectionStore(fileURL: ConnectionStore.defaultURL)
    private let permissions = PermissionWatcher()
    let hud = HUD()
    var engine: ExpansionEngine!
    var service: ConnectionService!
    /// The credential provider for connecting, the main window and Settings. It keeps no state, so
    /// building it from the current op path at each use means no holder keeps a stale path.
    var provider: CredentialRouter { CredentialRouter(onePassword: OnePasswordProvider(opPath: settings.onePasswordPath)) }
    let quickMenu = QuickMenuPanel()
    var mainWindow: MainWindowController?
    /// The cross-file duplicates the HUD last flagged, so it says so once per change.
    var flaggedDuplicates: Set<String> = []
    /// The HUD said Secure Keyboard Entry is hiding typing; cleared on each app switch, so once per visit.
    private var warnedSecureInput = false
    private var tap: KeyEventTap!
    private var sender: CGEventKeystrokeSender!
    private var picker: PickerPanel!
    private let pickerHotKey = GlobalShortcut()
    private var launcher: ConnectionLauncherPanel!
    private let launcherHotKey = GlobalShortcut()
    private var welcome: WelcomeWindowController?
    private var settingsWindow: SettingsWindowController?
    /// The picker shortcut last registered, so a settings change re-registers only when it differs.
    private var registeredPickerShortcut: Shortcut?
    private var registeredLauncherShortcut: Shortcut?
    /// Whether the tap has run since launch: losing access after that isn't a first launch.
    private var hasStarted = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = MenuBarIcon.image()
        statusItem.menu = menu
        installMainMenu()

        store.load()
        store.seedIfFirstLaunch(defaults: .standard)
        store.startWatching()
        connections.load()
        connections.seedIfFirstLaunch(defaults: .standard)
        connections.startWatching()
        let policy = AppSettings.shared.remoteDesktop.dropFolderCleanup
        Task { await RDPDropFolder.applyLaunchCleanupInTurn(policy: policy, now: Date()) }
        Task.detached(priority: .utility) {
            EditFolder.cleanUp(root: EditFolder.root(), now: Date())
            PastedImage.cleanUp(now: Date())
        }
        let store = store, hud = hud
        let sender = CGEventKeystrokeSender(focusedSessionKind: { [weak self] in self?.mainWindow?.focusedSessionKind })
        self.sender = sender
        service = makeConnectionService(sender: sender)
        engine = ExpansionEngine(
            store: store, connections: connections, player: Player(sender: sender, actions: ActionRunner()),
            makeContext: { trigger in
                LiveEvaluationContext(library: store.library, trigger: trigger, copySelection: { await sender.copySelection() })
            },
            notify: { hud.flash($0) },
            frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            onActivate: { [weak self] in await self?.activate($0, typedInto: $1) }
        )
        engine.isEnabled = settings.expansionEnabled
        engine.defaultMatching = settings.defaultMatching
        engine.onExpanded = { [weak self] in self?.playExpansionSound() }
        picker = PickerPanel(store: store, engine: engine, openApp: { [weak self] in self?.showMainWindow(selecting: nil) })
        pickerHotKey.action = { [weak self] in self?.picker.toggle() }
        registerPickerShortcut()
        launcher = ConnectionLauncherPanel()
        launcherHotKey.action = { [weak self] in
            guard let self else { return }
            let preferBuiltIn = mainWindow?.terminalHasFocus == true
            launcher.toggle(
                library: connections.library, recents: settings.recentConnections, onOpenApp: { [weak self] in self?.showMainWindow(selecting: nil) },
                connect: { [weak self] id, pid, sudo in
                    await self?.connectExclusively(id, from: pid, sudo: sudo, preferBuiltIn: preferBuiltIn)
                }
            )
        }
        registerLauncherShortcut()
        followSettings()
        tap = KeyEventTap(
            onKey: { [weak self] key, keyTargetsProcess in
                guard let self else { return }
                let focused = mainWindow?.terminalHasFocus ?? false
                // An excluded app is treated like xpnd's own windows: its keys only reset the buffer.
                let excluded = settings.excludedApps.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
                engine.handle(key, targetsXpnd: excluded
                              || ExpansionTargeting.targetsXpnd(keyTargetsProcess: keyTargetsProcess, terminalFocused: focused))
            },
            onMouseDown: { [weak self] onXpnd in self?.engine.mouseDown(onXpnd: onXpnd) },
            onSecureInput: { [weak self] in self?.warnSecureInput() }
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated {
                self?.engine.resetBuffer()
                self?.warnedSecureInput = false
                // xpnd itself comes forward for a snippet's form; any other app ends the expansion.
                if pid != ProcessInfo.processInfo.processIdentifier { self?.engine.cancelEvaluation() }
                self?.store.retryIfBroken()
                self?.connections.retryIfBroken()
            }
        }

        // Updates don't depend on Accessibility, so a release that needs fixing can still be replaced.
        Updates.shared.start()
        followUpdates()
        permissions.onChange = { [weak self] in self?.permissionsChanged() }
        permissions.start()
        permissionsChanged()

        flashLoadErrors(wereBroken: (false, false))
        followLoadErrors()
        followCrossFileDuplicates()
        rebuildMenu()
        // A login-item launch stays in the menu bar; any other opens the window (and the Dock icon).
        if !Self.launchedAsLoginItem() {
            showMainWindow(selecting: nil)
            if settings.builtInTerminal.openAtLaunch { mainWindow?.openLocalTab() }
        }
        log.info("xpnd launched")
    }

    /// A synchronous modal (no window passed), so the answer is known before returning.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let window = mainWindow else { return .terminateNow }
        let sessions = window.sessions, servers = window.unsentServers()
        guard sessions.confirmCount > 0 || !servers.isEmpty else { return .terminateNow }
        var confirmed = false
        if servers.isEmpty {
            confirmTerminate(count: sessions.confirmCount, in: nil) { confirmed = true }
        } else {
            confirmUnsentEdits(on: servers, in: nil) { confirmed = true }
        }
        guard confirmed else { return .terminateCancel }
        sessions.terminateAll()
        service.cancelPasswordPhase()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        tap.stop()
        sender.restoreClipboard() // mid-paste; before the next line, since what comes back may be a copied password
        SecretClipboard.clearIfOwned()
    }

    /// Opening the app again (Dock, Finder, Spotlight, or `open`) shows the main window, and the
    /// welcome window while it waits for access.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !permissions.isGranted { showWelcome() }
        showMainWindow(selecting: nil)
        return false
    }

    /// Only readable while launching: the open-application event says whether login started xpnd.
    private static func launchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// Only in terminals: a password field elsewhere turns secure input on too, and that's expected.
    private func warnSecureInput() {
        guard !warnedSecureInput, let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              settings.terminal.terminalBundleIDs.contains(id) else { return }
        warnedSecureInput = true
        hud.flash("Secure input is on in this terminal, so xpnd can't see keywords here. Turn off Secure Keyboard Entry in its menu to use them.")
    }

    /// The tap runs only while both permissions are on.
    private func permissionsChanged() {
        guard permissions.isGranted else {
            tap.stop()
            engine.resetBuffer()
            showWelcome()
            return
        }
        if tap.start() {
            hasStarted = true
            permissions.listenFailed = false
            log.info("listening for keywords")
        } else {
            log.error("event tap could not be created")
            permissions.listenFailed = true
            showWelcome() // it says to reopen xpnd, rather than that it's ready
        }
    }

    private func showWelcome() {
        if welcome == nil {
            let controller = WelcomeWindowController(access: permissions, isReturning: hasStarted)
            controller.onClose = { [weak self] in
                guard let self else { return }
                welcome = nil
                // Closed before access was ever on: there's nothing to run.
                if !hasStarted { NSApp.terminate(nil) }
            }
            welcome = controller
        }
        welcome?.show()
    }

    private var broken: (snippets: Bool, connections: Bool) { (store.loadError != nil, connections.loadError != nil) }

    /// Flashes once for each file that has just broken, not again while it stays broken.
    private func flashLoadErrors(wereBroken before: (snippets: Bool, connections: Bool)) {
        if broken.snippets, !before.snippets { hud.flash(Self.snippetsErrorMessage) }
        if broken.connections, !before.connections { hud.flash(Self.connectionsErrorMessage) }
    }

    /// Flashes a message when either file breaks, and keeps the menu's error items current.
    private func followLoadErrors() {
        let before = broken
        withObservationTracking { _ = (store.loadError, connections.loadError) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.flashLoadErrors(wereBroken: before)
                self.rebuildMenu()
                self.followLoadErrors()
            }
        }
    }

    /// Shown while the main window is open; otherwise it still gives xpnd's windows their editing
    /// and closing shortcuts.
    /// Adapted from HoverEnhance's.
    private func installMainMenu() {
        func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
                  target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            return item
        }
        let appMenu = NSMenu()
        appMenu.items = [
            item("About xpnd", #selector(showAbout), target: self),
            // Titled and hidden by validateMenuItem: the updater starts after this menu is made.
            item("Check for Updates…", #selector(checkForUpdates), target: self), .separator(),
            item("Settings…", #selector(showSettings), ",", target: self), .separator(),
            item("Hide xpnd", #selector(hideApp), "h", target: self),
            item("Hide Others", #selector(hideOthers), "h", [.command, .option], target: self),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
            item("Quit xpnd", #selector(NSApplication.terminate(_:)), "q"),
        ]
        // ⌘⇧N is the notch's in a desktop tab, so New Connection has no shortcut.
        let fileMenu = NSMenu(title: "File")
        fileMenu.items = [
            item("New Terminal Tab", #selector(newTerminalTab), "t", target: self), .separator(),
            item("New Snippet", #selector(newSnippet), "n", target: self),
            item("New Snippet Group", #selector(newSnippetGroup), target: self),
            item("New Connection", #selector(newConnection), target: self), .separator(),
            item("Import…", #selector(showImportExport), target: self),
            item("Export…", #selector(showImportExport), target: self),
        ]
        let editMenu = NSMenu(title: "Edit")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.items = [
            NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"), redo, .separator(),
            NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"), .separator(),
            item("Find", #selector(findInMainWindow), "f", target: self),
        ]
        let viewMenu = NSMenu(title: "View")
        // Titled by validateMenuItem, which knows whether the sidebar is shown.
        viewMenu.items = [
            item("Hide Sidebar", #selector(toggleSidebar), "s", [.command, .control], target: self),
            item("Show Files", #selector(toggleFiles), "f", [.command, .option], target: self),
            item("Show Shell Below", #selector(toggleShellBelow), "j", target: self),
        ]
        let windowMenu = NSMenu(title: "Window")
        windowMenu.items = [
            item("Minimize", #selector(minimizeWindow), "m", target: self),
            NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
        ]
        NSApp.windowsMenu = windowMenu
        let main = NSMenu()
        for submenu in [appMenu, fileMenu, editMenu, viewMenu, windowMenu] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }
        NSApp.mainMenu = main
    }

    private func registerPickerShortcut() {
        registeredPickerShortcut = settings.pickerShortcut
        if !pickerHotKey.register(settings.pickerShortcut) { hud.flash("Picker shortcut is in use by another app") }
    }

    private func registerLauncherShortcut() {
        registeredLauncherShortcut = settings.connectionLauncherShortcut
        if !launcherHotKey.register(settings.connectionLauncherShortcut) {
            hud.flash("Connection launcher shortcut is in use by another app")
        }
    }

    /// Loaded once per setting, and held so it plays to the end; a new expansion restarts it.
    private var expansionSound: (setting: ExpansionSound, sound: NSSound?)?

    private func playExpansionSound() {
        let setting = settings.expansionSound
        if expansionSound?.setting != setting { expansionSound = (setting, setting.sound) }
        expansionSound?.sound?.stop()
        expansionSound?.sound?.play()
    }

    /// Applies changes made in Settings (or the menu) at once.
    private func followSettings() {
        withObservationTracking {
            _ = (settings.expansionEnabled, settings.defaultMatching, settings.pickerShortcut, settings.connectionLauncherShortcut)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.engine.isEnabled = self.settings.expansionEnabled
                self.engine.defaultMatching = self.settings.defaultMatching
                self.engine.resetBuffer()
                if self.settings.pickerShortcut != self.registeredPickerShortcut { self.registerPickerShortcut() }
                if self.settings.connectionLauncherShortcut != self.registeredLauncherShortcut { self.registerLauncherShortcut() }
                self.rebuildMenu()
                self.followSettings()
            }
        }
    }

    private func followUpdates() {
        withObservationTracking { _ = (Updates.shared.isAvailable, Updates.shared.waitingVersion) } onChange: { [weak self] in
            Task { @MainActor in
                self?.rebuildMenu()
                self?.followUpdates()
            }
        }
    }

    /// Later tasks add their items here, above Quit.
    func rebuildMenu() {
        menu.removeAllItems()
        let main = NSMenuItem(title: "Open xpnd…", action: #selector(openMainWindow), keyEquivalent: "")
        main.target = self
        menu.addItem(main)
        // A snippets file error pauses expansion (the error item says why), so the toggle greys out
        // instead of offering a click that would really turn expansion off.
        let toggle = NSMenuItem(
            title: "Expansion On", action: store.loadError == nil ? #selector(toggleExpansion) : nil,
            keyEquivalent: "")
        toggle.target = self
        toggle.state = settings.expansionEnabled ? .on : .off
        menu.addItem(toggle)
        // Shown with their global shortcuts; the menu only displays them, the hotkeys do the work.
        for (title, action, shortcut) in [("Open Picker", #selector(openPicker), settings.pickerShortcut),
                                          ("Open Connection Launcher", #selector(openLauncher), settings.connectionLauncherShortcut)] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: shortcut?.menuKeyEquivalent ?? "")
            item.keyEquivalentModifierMask = shortcut?.modifierFlags ?? []
            item.target = self
            menu.addItem(item)
        }
        let fromClipboard = NSMenuItem(title: "New Snippet from Clipboard", action: #selector(newSnippetFromClipboard), keyEquivalent: "")
        fromClipboard.target = self
        menu.addItem(fromClipboard)
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        let updates = Updates.shared
        if updates.isAvailable {
            let item = NSMenuItem(
                title: updates.waitingVersion.map { "Update to \($0)…" } ?? "Check for Updates…",
                action: #selector(checkForUpdates), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        if store.loadError != nil {
            // No action, so the menu shows it disabled.
            menu.addItem(NSMenuItem(title: "Snippets file has an error", action: nil, keyEquivalent: ""))
        }
        if connections.loadError != nil {
            menu.addItem(NSMenuItem(title: "Connections file has an error", action: nil, keyEquivalent: ""))
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit xpnd", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func openPicker() {
        picker.toggle()
    }

    /// Items whose keys a desktop tab keeps: disabled there, so the key falls through to Windows as before.
    private static let desktopKeys: Set<Selector> = [
        #selector(newTerminalTab), #selector(newSnippet), #selector(newSnippetGroup), #selector(newConnection),
        #selector(findInMainWindow),
        #selector(hideApp), #selector(hideOthers), #selector(minimizeWindow),
    ]

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(checkForUpdates) {
            let updates = Updates.shared
            item.title = updates.waitingVersion.map { "Update to \($0)…" } ?? "Check for Updates…"
            item.isHidden = !updates.isAvailable
            return updates.isAvailable
        }
        if item.action == #selector(toggleSidebar) {
            item.title = mainWindow?.sidebarShown == false ? "Show Sidebar" : "Hide Sidebar"
            return mainWindow?.window?.isVisible == true
        }
        if item.action == #selector(toggleFiles) {
            let tab = mainWindow?.filesTab
            item.title = tab?.filesShown == true ? "Hide Files" : "Show Files"
            return tab != nil
        }
        if item.action == #selector(toggleShellBelow) {
            let tab = mainWindow?.shellBelowTab
            item.title = tab?.belowShown == true ? "Hide Shell Below" : "Show Shell Below"
            return tab != nil
        }
        guard let action = item.action, Self.desktopKeys.contains(action) else { return true }
        return MainWindowController.menuTakesKeys(focusedSessionKind: mainWindow?.focusedSessionKind)
    }

    @objc private func hideApp() { NSApp.hide(nil) }
    @objc private func hideOthers() { NSApp.hideOtherApplications(nil) }
    @objc private func minimizeWindow() { NSApp.keyWindow?.performMiniaturize(nil) }

    @objc private func openLauncher() {
        launcherHotKey.action?()
    }

    @objc private func newTerminalTab() {
        showMainWindow(selecting: nil)
        mainWindow?.openLocalTab()
    }

    @objc private func toggleSidebar() {
        mainWindow?.toggleSidebar()
    }

    @objc private func toggleShellBelow() {
        mainWindow?.sessions.toggleShellBelowSelected()
    }

    @objc private func toggleFiles() {
        mainWindow?.filesTab?.filesShown.toggle()
    }

    @objc private func newSnippet() {
        showMainWindow(selecting: nil)
        mainWindow?.newSnippet()
    }

    @objc private func newSnippetFromClipboard() {
        let pasteboard = NSPasteboard.general
        let types = pasteboard.types?.map(\.rawValue) ?? []
        // The concealed check comes first, so a password is never read into memory here.
        let string = EditorRules.isConcealed(types) ? nil : pasteboard.string(forType: .string)
        switch EditorRules.clipboardSnippetText(types: types, string: string) {
        case .success(let text):
            showMainWindow(selecting: nil)
            mainWindow?.newSnippet(text: text)
        case .failure(let refusal):
            hud.show(refusal.message)
        }
    }

    @objc private func newSnippetGroup() {
        showMainWindow(selecting: nil)
        mainWindow?.newSnippetGroup()
    }

    @objc private func newConnection() {
        showMainWindow(selecting: nil)
        mainWindow?.newConnection()
    }

    @objc private func findInMainWindow() {
        showMainWindow(selecting: nil)
        mainWindow?.find()
    }

    @objc private func showImportExport() {
        showSettings()
        settingsWindow?.show(.importExport)
    }

    @objc private func checkForUpdates() {
        Updates.shared.checkForUpdates()
    }

    /// The standard panel, with the website and support address under the version.
    @objc func showAbout() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let credits = NSMutableAttributedString()
        for (text, link) in [("www.xpnd.dev", "https://www.xpnd.dev"), ("contact@xpnd.dev", "mailto:contact@xpnd.dev")] {
            if credits.length > 0 { credits.append(NSAttributedString(string: "\n")) }
            credits.append(NSAttributedString(string: text, attributes: [.link: URL(string: link)!, .font: font]))
        }
        credits.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: credits.length))
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(
                settings: settings, store: store,
                connections: ConnectionEditing(
                    store: connections, snippets: store, provider: { [unowned self] in self.provider },
                    preferredAccount: { AppSettings.shared.credentialAccount }, keysDirectory: keysDirectory,
                    connect: { _, _ in }))
        }
        settingsWindow?.show()
    }

    /// `followSettings` applies it.
    @objc private func toggleExpansion() {
        settings.expansionEnabled.toggle()
    }
}
