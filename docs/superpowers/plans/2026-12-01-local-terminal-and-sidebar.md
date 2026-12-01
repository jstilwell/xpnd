# Local Terminal at Launch and Collapsible Sidebar Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** xpnd opens into a local shell tab (home or a chosen folder) with the sidebar collapsed, ⌘T opens more, and
the sidebar toggles with ⌃⌘S; shipped as 0.7.0.

**Architecture:** A tab no longer needs a connection: `TabRequest.local(directory:)` makes a `GhosttyTerminalHost`
whose surface leaves libghostty's command unset (libghostty then runs the user's login shell) and sets the working
directory. `TerminalSession.connectionID` becomes optional. The main window's `NavigationSplitView` binds its column
visibility to `MainWindowModel.sidebarShown`, kept in UserDefaults.

**Tech Stack:** Swift 6, SwiftUI + AppKit, libghostty (GhosttyKit), Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-01-local-terminal-and-sidebar-design.md`

## Global Constraints

- A login-item launch stays in the menu bar (`AppDelegate.launchedAsLoginItem()`).
- xpnd passes libghostty no command string for a local tab; the folder is the surface's `working_directory`.
- A local tab closes when its shell exits (status 0); password offers stay SSH-only.
- `BuiltInTerminalSettings` keeps decoding older stored JSON (`decodeIfPresent` with defaults).
- ⌘T follows the ⌘N rule: not taken while a remote desktop tab has focus (`MainWindowController.menuTakesKeys`).
- Conventional Commits; branch `feature/local-terminal-and-sidebar`; release commit `chore: release 0.7.0` last.

## Review Focus

- The chosen start folder was deleted or is a file: the tab opens in the home folder.
- A local tab next to SSH tabs of the same window: the sidebar's live dots, Reconnect and `session(for:)` ignore it.
- Duplicate on a local tab: another shell in the start folder, never a crash on a nil connection.
- ⌘T while a Windows desktop tab has focus: goes to Windows, as ⌘N does.
- Launch with "Open a terminal tab when xpnd starts" off: the window opens as before, sidebar as remembered.

---

### Task 1: Local terminal tabs

**Files:**
- Modify: `Sources/xpnd/Terminal/TerminalSession.swift` (`TabRequest`, `TerminalSession`, `TerminalSessions`)
- Modify: `Sources/xpnd/Terminal/GhosttySurfaceView.swift` (init)
- Modify: `Sources/xpnd/Terminal/GhosttyTerminalHost.swift`
- Modify: `Sources/xpnd/Terminal/TerminalWorkspace.swift` (uses of `connectionID`)
- Modify: `Sources/xpnd/Main/MainWindowController.swift` (`makeHost` switch, `openLocalTab`)
- Test: `Tests/xpndTests/TerminalSessionsTests.swift`, `Tests/xpndTests/GhosttyTerminalHostTests.swift`

**Interfaces:**
- Produces: `TabRequest.local(directory: URL)`; `TerminalSession.connectionID: Connection.ID?`;
  `TerminalSessions.openLocal(_ directory: URL) -> TerminalSession.ID` (name: folder name, `"~"` for home; kind
  `.terminal`; no color); `GhosttyTerminalHost(directory: URL)`;
  `GhosttyTerminalHost.startDirectory(_ path: String?, home: URL, fileManager: FileManager = .default) -> URL`;
  `MainWindowController.openLocalTab()`.

- [ ] **Step 1: Write the failing tests**

```swift
// GhosttyTerminalHostTests
@Test func startDirectoryFallsBackToHome() throws {
    let home = URL(filePath: "/Users/someone")
    let dir = FileManager.default.temporaryDirectory
    #expect(GhosttyTerminalHost.startDirectory(nil, home: home) == home)
    #expect(GhosttyTerminalHost.startDirectory(dir.path, home: home).standardizedFileURL == dir.standardizedFileURL)
    #expect(GhosttyTerminalHost.startDirectory("/no/such/folder", home: home) == home)
    let file = dir.appending(path: "xpnd-start-\(UUID())")
    try Data().write(to: file); defer { try? FileManager.default.removeItem(at: file) }
    #expect(GhosttyTerminalHost.startDirectory(file.path, home: home) == home)
}

// TerminalSessionsTests (FakeHost as the existing tests build it)
@Test func aLocalTabHasNoConnectionAndClosesWhenItsShellExits() {
    // openLocal(home) → name "~", connectionID nil, kind .terminal, selected;
    // liveConnectionIDs and establishedConnectionIDs stay empty;
    // host.onExit?(0) → the tab is gone.
}
```

- [ ] **Step 2: Run them and see them fail** — `xcrun swift test --filter "startDirectoryFallsBackToHome|aLocalTab"`; expected: compile errors (no `startDirectory`, no `openLocal`).

- [ ] **Step 3: Implement**
  - `GhosttySurfaceView.init?(runtime:command:workingDirectory:environment:)` with `command: String?`: nil leaves
    `config.command` unset; a non-nil `workingDirectory` goes in `config.working_directory` (strdup'd like the rest).
  - `GhosttyTerminalHost(directory:)`: no `SSHExec` environment or status file; on child exit it finishes with `0`.
    `sendPassword` returns false for a local host.
  - `startDirectory`: an existing directory (`fileExists(atPath:isDirectory:)`) or `home`.
  - `TerminalSessions.openLocal` makes the session (a `TerminalSession` init taking `name:` without a connection);
    `replaceOnNextOpen`, `session(for:)`, `liveConnectionIDs`, `establishedConnectionIDs` skip nil ids.
  - `TerminalWorkspace`: `duplicate` becomes `(Connection.ID?) -> Void`; RDP's `saveDisplay` only with an id.
  - `MainWindowController.openLocalTab()`: hides the editor, shows the window, opens a local tab in
    `startDirectory(AppSettings.shared.builtInTerminal.startDirectory, home: FileManager.default.homeDirectoryForCurrentUser)`.

- [ ] **Step 4: Run the tests** — same filter, then `make test`; expected: all pass.

- [ ] **Step 5: Commit** — `feat(terminal): local shell tabs, in the home folder or a chosen one`

### Task 2: Settings for the start folder and launch tab

**Files:**
- Modify: `Sources/xpnd/Terminal/BuiltInTerminalSettings.swift`
- Modify: `Sources/xpnd/Settings/TerminalSettingsView.swift` ("Built-in terminal" section, first rows)
- Test: `Tests/xpndTests/BuiltInTerminalSettingsTests.swift`

**Interfaces:**
- Produces: `BuiltInTerminalSettings.startDirectory: String?` (nil = home) and `.openAtLaunch: Bool` (default `true`).

- [ ] **Step 1: Failing test** — extend `olderStoredSettingsDecodeWithNewDefaults`:
  `#expect(s.openAtLaunch && s.startDirectory == nil)`; round-trip a value with `startDirectory = "/tmp"`, `openAtLaunch = false`.
- [ ] **Step 2: Run** `xcrun swift test --filter BuiltInTerminalSettingsTests`; expected: compile error.
- [ ] **Step 3: Implement** the two fields with `decodeIfPresent`. Settings rows: Toggle "Open a terminal tab when
  xpnd starts"; LabeledContent "Start new terminals in" showing "Home" or the folder's path (abbreviated with `~`),
  with "Choose…" (`NSOpenPanel`, folders only) and "Use Home" (shown only when a folder is set).
- [ ] **Step 4: Run** the filter, then `make test`; expected: pass.
- [ ] **Step 5: Commit** — `feat(settings): choose where new terminals start, and whether one opens at launch`

### Task 3: Launch, ⌘T and the sidebar toggle

**Files:**
- Modify: `Sources/xpnd/Main/MainWindowController.swift` (`MainView`'s `NavigationSplitView(columnVisibility:)`)
- Modify: `MainWindowModel` (in `Sources/xpnd/Main/MainWindowController.swift`) — `sidebarShown`
- Modify: `Sources/xpnd/App/AppDelegate.swift` (launch, File and View menus, menu validation)
- Test: `Tests/xpndTests/MainWindowLogicTests.swift`

**Interfaces:**
- Consumes: `MainWindowController.openLocalTab()`, `BuiltInTerminalSettings.openAtLaunch`.
- Produces: `MainWindowModel.sidebarShown: Bool` (UserDefaults key `sidebarShown`, default `true`);
  `MainWindowController.toggleSidebar()`; `MainWindowController.collapseSidebar()`.

- [ ] **Step 1: Failing test** — `@Test func sidebarShownIsRemembered()`: a model on a fresh `UserDefaults` suite
  starts `true`; set `false`; a new model on the same suite reads `false`.
- [ ] **Step 2: Run** `xcrun swift test --filter sidebarShownIsRemembered`; expected: compile error.
- [ ] **Step 3: Implement**
  - `MainWindowModel` takes `defaults: UserDefaults = .standard`; `sidebarShown` saves on `didSet`.
  - `MainView`: `NavigationSplitView(columnVisibility: Binding(get: { model.sidebarShown ? .all : .detailOnly },
    set: { model.sidebarShown = $0 != .detailOnly }))`, so the toolbar's own sidebar button and the menu agree.
  - AppDelegate launch: where it calls `showMainWindow(selecting: nil)` for a non-login launch, then, when
    `openAtLaunch`, `mainWindow?.collapseSidebar()` and `mainWindow?.openLocalTab()`.
  - File → "New Terminal Tab" ⌘T → `openLocalTab()` (opening the window if needed); View menu (new, between Edit
    and Window) → "Hide Sidebar"/"Show Sidebar" ⌃⌘S → `toggleSidebar()`, titled by `sidebarShown` in menu validation.
    ⌘T gets the same `menuTakesKeys` treatment as ⌘N.
  - Duplicate with a nil id → `openLocalTab()`.
- [ ] **Step 4: Run** the filter, `make test`, then `make app` and try by hand: launch opens a shell in `~` with the
  sidebar hidden; ⌘T adds a tab; `exit` closes one; ⌃⌘S and the toolbar button toggle the sidebar; quit and relaunch
  keeps the toggle; Settings → Terminal folder and launch toggle take effect on the next launch / ⌘T.
- [ ] **Step 5: Commit** — `feat(main): open into a terminal, ⌘T for another, and a collapsible sidebar`

### Task 4: Docs and release 0.7.0

**Files:**
- Modify: `README.md` (Built-in terminal bullet), `CHANGELOG.md` (`## 0.7.0 - 12-01-2026`), `docs/DEVELOPMENT.md`
  (local tabs, sidebar), `CLAUDE.md` (local, git-ignored: any libghostty finding from Task 1), `Resources/Info.plist`
  (both version keys `0.7.0`)
- Website (separate repo, separate PR): `~/code/websites/xpnd.dev/src/routes/+page.svelte` terminal showcase line.

- [ ] **Step 1:** Docs and CHANGELOG bullets (Added: opens into a terminal; ⌘T; start folder and launch settings;
  sidebar toggle ⌃⌘S). Commit `docs: local terminal tabs and the sidebar toggle`.
- [ ] **Step 2:** `make test` and `make app` pass; release commit `chore: release 0.7.0`; push; `gh pr create`.
- [ ] **Step 3:** Website branch `feat/local-terminal-copy`: one sentence in the terminal showcase; `svelte-autofixer`,
  `npm run check`, `lint`, `build`, `test`; push; `gh pr create`. The user merges both and runs the release and deploy.
