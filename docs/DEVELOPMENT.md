# Development

## Build and run

Requires Xcode (the Makefile uses `xcrun swift`) with its Metal toolchain (`xcodebuild -downloadComponent
MetalToolchain`, for Ghostty's shaders), CMake (Homebrew's is fine), and Apple silicon.

`make freerdp` runs `bin/build-freerdp.sh`: it downloads FreeRDP 3.34.1 and OpenSSL 3.5.10, checks their
SHA-256s, and builds both static for arm64 and x86_64 into `vendor/FreeRDP.xcframework` (about 5 minutes
on an M3 Ultra; `vendor/` is untracked). `make build`, `make test` and `make app` run it when the
xcframework is missing or the script changed. The script is the only place with the pins; to bump one,
edit its version, URL and SHA-256 (`--print` lists them) and run `make freerdp`. It clears the
environment and fences Homebrew and MacPorts out of FreeRDP's configure, pins every optional feature
off (JSON, AAD, Kerberos, smart card, Opus and others, so a stray `certificates.json` or a host library
can't change the build), and aborts if the configured cache differs. `make app` copies the FreeRDP and
OpenSSL licences from `vendor/licenses/` into the bundle.

`make ghostty` runs `bin/build-ghostty.sh`: it downloads Ghostty 1.4.0 and Zig 0.17.1 (the Apple silicon build),
checks their SHA-256s, and builds libghostty universal into `vendor/GhosttyKit.xcframework` (about 3.5 minutes),
with Ghostty's colour themes in `vendor/ghostty-resources/themes` and every licence libghostty links in
`vendor/licenses/`. Zig checks each dependency Ghostty fetches against its `build.zig.zon` hashes. Sentry is built
out. `make app` copies the themes to `Contents/Resources/ghostty/themes`. libghostty's embedding API changes between
releases: a Ghostty bump means re-reading `include/ghostty.h` against `Sources/xpnd/Terminal/Ghostty*.swift`.

```sh
./bin/run.sh # build it (Apple silicon only) and launch it; --log also streams what it does
./bin/run.sh --test-snippets     # install Tests/Manual/test-snippets.yaml and test-connections.yaml first (backs up yours)
./bin/run.sh --reset-permissions # clear xpnd's Accessibility and Input Monitoring grants first
make run     # build, bundle, sign, and launch build/xpnd.app
make log     # stream the unified log (subsystem com.jessestilwell.xpnd)
make stop
make test    # unit tests
make release-app # the signed, not yet notarized release app in build/release
make release # a notarized DMG and a signed appcast (bin/build-release.sh)
```

The log never holds typed keys or snippet text.

Nothing runs without Input Monitoring and Accessibility access. On first launch a welcome window
guides the user through both and detects when they're on. The bundle is signed with your first Apple
Development / Developer ID identity so the grants survive rebuilds; ad-hoc signing means granting
again after every build.

The app icon is built from `assets/icon` by `./bin/build-icon.sh` (it needs Xcode and Chrome); commit the result.
`AppIcon.icon`, an Icon Composer file, compiles to `Resources/Assets.car`, which macOS 26 and later use: without it they
shrink the icon onto a gray plate. `Resources/AppIcon.icns` is for macOS 14 and 15, and `app-icon-small.svg` is its
heavier, glow-free version for 16 and 32 pt. The menu bar symbol is drawn in `MenuBarIcon`.

## How it works

- `PermissionWatcher` follows Input Monitoring and Accessibility (`InputMonitoringPermission`,
  `AccessibilityPermission`); `WelcomeWindowController` shows the guide until both are on, and
  `AppDelegate` runs the tap only while they are.
- `KeyEventTap` listens (without changing anything) to key presses and clicks and hands them to
  `ExpansionEngine` as `KeyInput`. `TypingBuffer` is the rolling buffer, cleared by non-printing keys,
  clicks, and app switches; `Matcher.instant` picks the longest loose keyword the buffer ends with, and `Matcher.strict` the strict keyword a space or punctuation just ended (checked before that key joins the buffer). Keys typed while an expansion runs are kept and handed to `Player` as its tail.
- `ExpansionEngine` runs one expansion at a time in two phases. `Template` parses the snippet's text
  into `TemplateToken`s, and `Variable.parse` reads each `#{…}` into a typed `Variable` or a `VariableProblem`; it is
  the one reader, shared by `Evaluator`, the editor's `TemplateCheck`, the preview and `VariableForm`. `Evaluator`
  computes every value first (through an `EvaluationContext`: `LiveEvaluationContext` for the clipboard, the
  selection (`SelectionCopy`, only when `ExpansionTrigger` is `.picker`), dates, environment, `#{combo:}` against a
  library snapshot, `ScriptRunner` and `ProcessRunner` for scripts, and the input form's `InputField`s), so a failure
  throws an `ExpansionError` before anything on screen changes. It yields `PlayStep`s.
- The snippet editor's preview runs the same `Evaluator` with `PreviewContext`, which has no clipboard, environment or
  script runner to reach (placeholders instead), and `PreviewText.render` turns keys and actions into labels.
- `Player` plays the steps: it deletes the keyword, pastes text with `PasteboardSnapshot` saving every
  pasteboard type once per expansion (`CGEventKeystrokeSender.setAside`) and putting it back at the end or before a
  delay, Open App or Run Shortcut. Each paste is a promised string; xpnd waits until the app reads it (150 ms to 1 s).
  `SecretClipboard` waits for a set-aside clipboard to come back before clearing a password. It sends keys through `KeystrokeSender` (`SyntheticEvent`). In
  remote-desktop and VM apps (`CGEventKeystrokeSender.remoteDesktopApps`), or everywhere with the
  Text Expansion setting, text is typed instead: `KeyMap` finds each character's key on the current layout
  and the modifier keys are pressed around it (CLAUDE.md explains why); it prefers main keys to the keypad,
  and follows a dead key with Space.
  `ActionRunner` opens apps and runs Shortcuts (`ShortcutsList` lists them), and `Player` has it `check` that every
  app and Shortcut exists before the keyword is deleted. `ProcessRunner` stops a script past 8 MB of output.
  `HUD` flashes failures.
- `SnippetStore` owns the library, loads and atomically saves `snippets.yaml` through `SnippetYAML`,
  watches the file for edits, and keeps an unreadable file untouched (`loadError`; a symlink to a missing file
  counts as unreadable). `YAMLErrorText` words decoding errors. `KeywordValidation` keeps keywords unique.
  `LibraryImport` leaves out keywords the connections file uses, merges groups, applies skip/replace
  (`ConflictChoice`), lists `RiskyAction`s for the import preview (which every import shows), and words the outcome.
- `PickerPanel` is the search panel opened by the `GlobalShortcut` hotkey (Carbon); `PickerFilter`
  filters it. `AppSettings` keeps preferences in UserDefaults.
- Settings (`SettingsWindowController`, a `SettingsRootView` sidebar over `SettingsSection`s): `GeneralSettingsView`,
  `TextExpansionSettingsView` (the default matching mode and excluded apps), `TerminalSettingsView`, `AgentsSettingsView` (notifications, tab switching and the sounds `MainWindowController.followAgents`
  plays on an `AgentWatch.change`), `TerminalAppearanceSettingsView` (preview and theme browser), `RemoteDesktopSettingsView`
  (with `RDPFields`), `PasswordManagerSettingsView`, `FilesSettingsView`, and `ImportExportView`. `ShortcutRecorder` records the picker and
  launcher hotkeys.
- The main window (`MainWindowController`): `Sidebar` (with a search that filters snippets through
  `PickerFilter` and connections through `ConnectionFilter`) and `DetailsPane`. Snippets are edited
  through `SnippetEditing`, `SnippetGroupDetails`, and `SnippetDetails` (in
  `Settings/SnippetsSettingsView.swift`) with `SnippetEditorView` and `TemplateTextView`; connections
  through `ConnectionEditing` with `ConnectionEditorView` and `FolderEditorView`. Their text fields are
  `CommittingTextField`s, which save once typing pauses (like `TemplateTextView`), not per key; keyword and
  activation fields, which check as you type, use `commitsOnPause`.
  Undo is in memory only and puts back just what an action changed: deletes and moves record where the item sat
  (`ConnectionLibrary.placement`/`restore`/`moveBack`, `SnippetLibrary.placement`/`restoreSnippet`) and register
  on the window's `UndoManager`; an import's undo (`ConnectionImport.undo`, `LibraryImport.undo`) diffs the
  library before and after it against the current one, leaving anything edited since. `AppDelegate.installMainMenu`
  routes File and Find to `MainWindowController`.
- Connections: `ConnectionStore` owns the library and atomically saves `connections.yaml` through
  `ConnectionYAML` (an unreadable file is left untouched, like snippets). `KeywordNamespace` makes
  snippet keywords and connection and folder activation strings one namespace (`hidingNote` warns when one
  starts another); `ExpansionEngine`
  matches both and hands a hit to `AppDelegate.activate` as an `ActivationTarget`. A connection goes to
  `ConnectionService`, a folder to `QuickMenuPanel`; `ConnectionLauncherPanel` (its own hotkey) and
  `MainWindowController` call `connectExclusively`, so one action runs at a time.
- `ConnectionService.connect` has `SSHCommandBuilder` build the argument list (jump hosts, key file,
  options, `sudo -i`; `ShellQuote` quotes it), has `LaunchPlanner` choose a `LaunchPlan` (type into a
  front terminal, AppleScript, `open`, a custom template checked by `templateProblem`, or a `vnc://`
  URL), and `LiveLaunchExecutor` runs it. Only then does the `CredentialProvider` fetch passwords, which go
  to `SecretClipboard` (concealed and transient markers, cleared after 30 s or on quit). That runs after `connect`
  returns, outside the engine's claim: `passwordPhase` (the clipboard's) is cancelled by the next connect, while
  `tabPhase` (offers into a built-in tab, and an RDP fetch then its tab) belongs to its tab and isn't. A connect
  that launched records the id for the launcher's Recent list (`ConnectionFilter.recording`, `AppSettings`);
  `ConnectionFilter.shortlist` puts favorites and recents over the tree. With Settings → Terminal's toggle on,
  `SSHCommandBuilder.connectDefaults` follow the connection's own options. `SSHConfigImport` reads
  `~/.ssh/config` as text (no `ssh -G`) into the usual import preview. The provider is
  `OnePasswordProvider`, or `KeychainProvider` (the login keychain's generic passwords, through Security; no SSH
  keys) when Settings → Password Manager says so.
  `OnePasswordProvider` shells out to `op` through `ProcessRunner` (`item list`, `item get`, `account
  list`, `vault list` as an access probe) and keeps nothing. Public keys are written to `keys/` by `ConnectionEditing` (when an
  SSH key item is picked or refreshed) and by `ConnectionService` (when one is missing at connect),
  both through `SSHCommandBuilder.savePublicKey`. `SSHCommandBuilder` refuses jump-host chains longer
  than `maxJumpHops` (5), because the quoting grows about fourfold per hop.
- The built-in terminal (`Sources/xpnd/Terminal/`, the only app code that imports GhosttyKit):
  `TerminalSessions` owns the `TerminalSession`s, each backed by a `TerminalHost`. `GhosttyRuntime` is the one
  libghostty app: its config comes from `BuiltInTerminalSettings.ghosttyConfig` (fixed lines last, among them
  `clipboard-read = deny`, which refuses OSC 52 and Kitty reads inside libghostty, and a cleared keymap with only
  copy, paste, select all, font size, clear and scrolling), and it answers libghostty's callbacks (paste, copy,
  child exited, cursor shape, scrollbar, web links only, and a password prompt, for which `SecureInput` hides typing
  from other apps while that tab has the keyboard). `GhosttySurfaceView` is a surface's NSView (keys, input
  methods, mouse; trimmed from Ghostty's own), inside a `GhosttyScrollView`: the host's `view`, with an `NSScroller`
  beside the surface (libghostty owns the surface's layer) that sends `scroll_to_row:N`, and the "Copied 42 characters"
  label (`GhosttySurfaceView.onCopy`, after every clipboard write: ⌘C, a selection, OSC 52); `TerminalHost.focusView` is
  the surface. `GhosttyTerminalHost` starts a surface whose command is the fixed
  `SSHExec.command`: libghostty runs every command through `login(1)` and `bash -c`, and login reports 0 whatever
  happened, so the command starts xpnd itself with `--ssh-exec` (`main.swift`), which reads ssh's argv from the
  environment as JSON, clears login's banner, runs `/usr/bin/ssh` as its child, and writes its exit status to a
  temporary file the host reads when libghostty says the child exited. A local tab (`TabRequest.local`,
  `TerminalSessions.openLocal`, no connection) passes libghostty no command, so it runs the user's login shell, and
  sets the surface's working directory (`GhosttyTerminalHost.startDirectory`: Settings' folder, else home); it closes
  when the shell exits. `AppDelegate` opens one at a non-login launch, and File → New Terminal Tab (⌘T) another.
  `MainWindowModel.sidebarColumnShown(hasTabs:mode:)` drives the main window's column (View → Hide Sidebar, ⌃⌘S, the
  tab bar's button); in `SidebarMode.hover` the column hides with tabs open and `HoverEdge` (leading) floats a `Sidebar(floating:)`
  over the terminal below the tab bar (its own search field: a `.sidebar` search needs a split view column).
  `MainWindowController.openTab` runs an ssh connection in the selected local shell when it's at its prompt
  (`TerminalSessions.runInSelectedShell`, `GhosttyTerminalHost.run`: `SSHCommand.shellLine` typed through the surface,
  installing the socket `sharing` staged) and `BuiltInTerminalSettings.connectsInNewTab` is off; that tab then gets the password offers. A password goes in only on the cursor's
  row (from libghostty's IME point, so the padding isn't balanced), once per screen. `GhosttyTheme` reads a
  theme file for Settings' previews. `MainWindowController` owns `TerminalSessions` and shows `TerminalWorkspace`
  (tab bar, ended bar, shortcuts, `confirmTerminate`) when any exist, with the editor as an overlay card. With none and
  nothing selected it still shows, its + over `StartPage` (New Terminal, `ConnectionFilter.shortlist`).
  A shell tab's label is `TerminalSession.title`: the foreground program (`TerminalHost.runningProgram`), else the
  folder it's in. A new local tab starts in the selected shell tab's `TerminalHost.workingDirectory` (the foreground
  process's folder, from `proc_pidinfo`).
  Agents: `MainWindowController` calls `TerminalSessions.follow` each second, which reads every terminal tab's
  program, folder and title, and for a tab with an agent (`AgentWatch.agent`: a process name, or Claude Code's title,
  which crosses SSH) or one marked Watch This Tab, runs its `AgentWatch`: a state machine over `ScreenSnapshot`s (the
  screen's size and a hash of its text), where changes on consecutive checks mean working and `quiet` seconds of
  stillness after that mean it needs the user. Typing, a resize and a single redraw aren't work. `AgentIcon` (the agent's
  own Mac app's icon, read from the installed app) and `AgentGlyph` (the state) draw it on the tab and in the
  sidebar's Agents list; `AgentNotifier` posts and withdraws the notification, and
  `tabToSwitchTo` is the optional switch (never within `typingPause` of a key, from the controller's key-down clock).
  Past sessions (`PastSessions.swift`): after `follow`, `TerminalSessions.followPastSessions` gives each local shell at
  its prompt its folder's Claude Code and Antigravity CLI sessions, read off the main thread by `ClaudeSessions`
  (`~/.claude`) and `AntigravitySessions` (`~/.gemini/antigravity-cli`: see CLAUDE.md) when the folder changes;
  `PastSessionsRule` decides when the selected tab's panel opens by itself and when a key or click
  (`TerminalHost.lastClick`) hides it, per `AppSettings.pastSessions`. `PastSessionsPanel` floats over the terminal's
  right edge (`edgePanel`, or `HoverEdge` trailing in mouse-over mode) and switches between agents when a folder has
  more than one; a row types `PastSessionAgent.command` through `run` without installing a socket, and the trash goes
  through `FileManager.trashItem`.
  The sidebar's sections (`SidebarSection`: Terminals, Agents, Connections, Snippets) show in
  `AppSettings.sidebarSections`' order, changed by dropping one heading on another (a heading drags as its own type, never as text: see `SidebarSection`). A heading is its section's first
  row, not the `Section`'s header, which gets the system's show/hide toggle on mouse-over. With
  `AppSettings.tabsInSidebar`, Terminals lists the open tabs without an agent and Agents' rows act as tabs (`TabRow`;
  `TabIcon` and `TabMenu` are shared with the tab bar's chips) and the tab bar shows only the selected tab's name and its buttons.
  The shell below (`TerminalSession.below`, `toggleShellBelow`) is a second host under the tab's terminal: a local
  shell in the tab's folder, or `TabRequest.serverShell`, ssh over the tab's own socket (`SSHUpload.shellArguments`).
  Uploads (`TerminalUpload.swift`): every Ghostty host has a socket in the temporary folder (`SSHUpload.socketPath`),
  and its ssh, or the one a shell tab runs for a pick (`TerminalHost.sharing`), is that socket's master (`-M -S`).
  A Finder drop on `GhosttyScrollView` (only while the socket is up) or Upload File… (tab and sidebar menus) asks
  for a folder on the server and runs `/usr/bin/scp` over the socket alone (`SSHUpload.arguments`). On a desktop
  tab the same calls go to `RDPNotchModel.dropOnNotch`. In a local shell not running ssh, a drop pastes the files'
  quoted paths instead (`ghostty_surface_text`), and a ⌘V with an image and no text (`GhosttyRuntime.readClipboard`
  asks `GhosttySurfaceView.onPasteImage`) saves it with `PastedImage.save` (0600, `$TMPDIR`) and pastes its path.
  Images among them reach `TerminalHost.onImage`, which fills `TerminalSession.pastedImages` for the previews.
  `LaunchPlanner.plan(... preferBuiltIn:)` yields `LaunchPlan.builtInTab` (also the
  `NoTerminalAction.builtIn` choice), which `ConnectionService` hands to its `openTab` closure.
  `ExpansionTargeting` lets snippets expand inside a focused tab, and typed activations there open a new tab.
- Remote desktops (RDP): `Sources/xpndRDP/` is Objective-C on FreeRDP's Mac client, the only code that
  includes FreeRDP headers. `XPRDPSession` owns the FreeRDP context and its client thread, and calls back
  through a delegate on main (certificates, passwords, disconnects); `XPRDPView` subclasses `MRDPView`
  (input mapping, ⌘ as Ctrl or Windows, clipboard polling, drawing); `XPRDPClipboard` is the clipboard
  channel in place of the Mac client's (`XPPreConnect` unsubscribes MRDPView's channel handlers and passes
  them every other channel): text both ways, and Finder files to Windows through FreeRDP's file context
  (`client_cliprdr_file`); `XPRDPClipboardFilter` keeps concealed and secret items from the remote and sets a snippet's paste (a transient
  pasteboard) aside, and `XPRDPClipboard` doesn't announce the same offer twice, so the restore after a paste leaves
  the Windows clipboard alone;
  `XPRDPResizeCoalescer` debounces Display Control resizes; `XPRDPCommandKey` holds the ⌘ state machine, the
  edit-shortcut check and the wheel step maths as pure functions, so tests drive them without a connection.
  In `Sources/xpnd/RemoteDesktop/`: `RDPOptions`/`RDPSettings` (per connection and defaults) resolve to an
  `RDPSessionConfig`, `RDPSettingMapping` turns that into FreeRDP setting names (NLA alone when it is on, TLS alone
  when it is off, never legacy RDP security; 200% only on a 2× screen), `RDPHost` is the tab's
  `TerminalHost` (`TerminalSession.kind` is `.remoteDesktop`), `RDPErrorText` words `ERRCONNECT_*`/`ERRINFO_*`,
  `RDPReconnectPolicy` decides auto-reconnect, and `RDPPrompts` and `RDPOptionLabels` serve the sheets
  and Settings → Remote Desktop. `ConnectionService` fetches the password before the `.rdpTab` plan opens
  the tab (in `tabPhase`, with a HUD while it waits); it goes into the session's memory, never the clipboard or a
  log. A missing item or password leaves it unset, so FreeRDP asks. On close xpnd's copies are
  zeroed; FreeRDP frees its own.
  Snippets type as keystrokes in an RDP tab (`focusedSessionKind`).
  The notch: `RDPNotchModel` (main actor, observable) holds the toolbar's state and notices and calls
  `RDPNotchActions`, which `RDPHost` implements (key sends, display, audio and clipboard changes, file
  paste, drop folder, reconnect, disconnect); the model holds it weakly. Live display and clipboard changes
  are written back to `RDPHost.config` so a retry keeps them. `RDPNotch` is the SwiftUI overlay
  `TerminalWorkspace` draws over the desktop (handle, row, Display/Files/Info popovers; hover timing,
  pin, and a hidden ⌘⇧N button present only on a desktop tab). `RDPKeySequence` builds the key
  steps (Ctrl+Alt+Delete, Win+R, Ctrl+V, typing `\\tsclient\xpnd` into Run) that `XPRDPSession` plays on the main
  thread, waiting out pauses without blocking it (`XPRDPKeyPlayer`, FreeRDP scancodes); the session also has
  `setClipboardSyncEnabled:`, `offerFilesForPaste:completion:` (file URLs only),
  `sendLeftClickAtViewPoint:`, `reconnectWithSettings:`, `noteCommandUsed`, a `connectionInfo` snapshot and
  `dropHandler`, which `XPRDPView` calls with the drop point (never one on a letterbox bar).
  `RDPFileDropTarget` is an `NSViewRepresentable` registering only `.fileURL` for the handle, row and Files
  popover, because SwiftUI's `.dropDestination` registers other types and loses a Finder drag to the
  desktop view beneath. A drop on the desktop becomes `pasteFiles`: offer the files, wait for
  the server's Format List Response, and only then click there, pause 100 ms and send Ctrl+V, because the
  list queues on the channel while input goes straight to the transport. `XPRDPClipboard` counts the lists in
  flight, so the offer's response is the one that leaves none; a newer list on either side, the session ending
  or 2 seconds refuse the offer, and nothing is clicked or typed. One on the notch becomes
  `copyIntoDropFolder`, which runs on `RDPDropFolder`'s serial queue, one drop at a time for the whole app; the
  policy's clears (`clearInTurn`, and at launch `applyLaunchCleanupInTurn`) run on it too.
  ⌘ held on a desktop is decided by the next key, so `TerminalSessions.shortcut` (every hidden shortcut) and
  `RDPHost.restoreFocus` (every notch action) call `noteCommandUsed`, or its release would tap the Windows key.
  `RDPDropFolder` owns `<Application Support>/xpnd/drop/<connection id>` (mode 0700): `copyIn` (sanitised
  names, no directories, no sources inside the tree), `copyInTurn`, `count` (hidden files skipped), `clear`,
  `clearAll`, and the launch, disconnect and 7-day cleanup. `XPAddDrive` adds the drive as `freerdp_device_new` plus
  `freerdp_device_collection_add` (not `freerdp_client_add_drive`, which skips a missing folder), named
  `xpnd`, only when `RDPSessionConfig.driveDevice()` is non-nil. Its scope is that one folder, read-write:
  the server can write, rename or delete inside it, and fill the disk, but not reach anything else.
- `xpnd.entitlements` has `com.apple.security.automation.apple-events` and `Info.plist` has
  `NSAppleEventsUsageDescription`: the hardened release build needs both to send AppleScript to Terminal
  and iTerm2. The 1Password CLI needs "Integrate with 1Password CLI" (Settings → Developer) to answer.
- Tests never run `op` against an account: they inject a fake runner into `OnePasswordProvider` or a fake `CredentialProvider`.
  Keep it that way, because a real call prompts for Touch ID and reads a real vault.
- The app is a Dock app (`LSUIElement` false) with `MainWindowController`; Settings has General,
  Text Expansion, Terminal, Agents, Files, Appearance, Remote Desktop, Passwords, and Import & Export.
- `./bin/run.sh --test-snippets` copies `Tests/Manual/test-snippets.yaml` (with `__MANUAL__` filled in)
  and `Tests/Manual/test-connections.yaml` into Application Support, first backing up any existing
  `snippets.yaml` and `connections.yaml` under a dated name. `manualTestSnippetsDecode` and
  `manualTestConnectionsDecode` keep both files valid.
- `Updates` wraps Sparkle. It stays off (no menu item, no toggle) unless Info.plist has both
  `SUFeedURL` and `SUPublicEDKey`. Debug builds check only when asked.
- Files drawer (`Sources/xpnd/Files/`): `SFTPPacket` encodes SFTP v3 and frames server bytes (`SFTPFramer`, every
  length bounded); `SFTPClient` is the request/reply client over an `SFTPProcess`; reads,
  writes, and symlink STATs go out in windows (`replies(to:)`), one round trip each. `SFTPLaunch` builds the argv of
  `/usr/bin/ssh` over a tab's own socket (`base`) and holds the two fixed remote commands (`rootCommand`, the sudo
  `sftp-server`; `shellFolderCommand`, the shell's folder); `SudoHandshake` sends the sudo password to stdin only after
  sudo's own prompt, and `SFTPConnector` starts either. `FileSessions` keeps one session per tab socket and mode.
  `RemoteEditing` owns the opened copies: it uploads each save in place over the file's own connection
  (`filesConnectionID`, each ssh run in a shell tab having its own socket and `runConnectionID`), and over the login it was opened on while
  that's up (`EditedFile.socket`, since two tabs of one connection can reach different machines), checks the server's
  size and time first, and never deletes an unsent edit. A connection's copies go once no open tab has it, or has run
  it (`TerminalSession.connections`). `EditFolder` makes the 0700 copy folders and quarantines
  copies. `FilesDrawerModel` is a tab's rows and actions, `FilesDrawer` the SwiftUI view, `FilesSettings` the stored
  choices (apps by bundle id). `TerminalSessions.openFilesOnLogin`, polled each second by `TerminalWorkspace`, shows a
  tab's drawer once per login (`filesOpenedFor` holds the socket) when `openOnConnect` is on.

## Releases and updates

Updates go through [Sparkle](https://sparkle-project.org). The app reads
`https://updates.xpnd.dev/appcast.xml`, served from the `xpnd-updates` R2 bucket, and installs an update
only if it's signed with the key whose public half is `SUPublicEDKey`. The DMG sits beside the appcast
and on the GitHub release, which is what xpnd.dev links to.

### One-time setup

1. The update signing key lives in the login keychain, under account `xpnd`. Back it up with
   `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account xpnd -x <file>`, somewhere safe outside
   this repository; without it no update can be signed for installed copies.
2. Have a Developer ID Application certificate for team `G65RD22S57` (the Makefile and script refuse any
   other team), notary credentials saved with `xcrun notarytool store-credentials notarytool-profile`,
   the GitHub CLI signed in, a public repository, Wrangler signed in, and `CLOUDFLARE_ACCOUNT_ID` set to
   the account holding the `xpnd-updates` bucket, in the environment or as a line in the gitignored `.env`
   (`CLOUDFLARE_ACCOUNT_ID=<id>`; the script reads that line, never runs the file).

### Each release

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist` and date the
   entry in `CHANGELOG.md` (its bullets become the release notes).
2. Commit, push and merge the PR, pull `main`, then run `./bin/build-release.sh --upload` there: it refuses a
   commit that isn't on GitHub's `main`.

The script runs the tests first and stops if any fails. It then builds a universal app signed with Developer ID and the hardened runtime, puts it in a
signed DMG, notarizes and staples it, and signs the update and the appcast. It then uploads the DMG to
R2, publishes the GitHub release (a draft first), and uploads the appcast last, since that is what offers
the update. Without `--upload` it stops before publishing.
