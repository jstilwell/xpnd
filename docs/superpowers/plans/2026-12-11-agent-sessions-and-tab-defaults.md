# New-tab connections, close-prompt opt-out, and past agent sessions: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Connections open in a new tab by default; the close-tab prompt can be told not to ask again; a local shell tab
offers its folder's past Claude Code sessions in a panel over the terminal's right edge.

**Architecture:** Two settings in `BuiltInTerminalSettings` for the first two. A pure reader (`ClaudeSessions`) lists
a folder's sessions from `~/.claude`; `TerminalSessions.follow` (the once-a-second poll) notices folder changes, loads
the list off the main thread, and decides when the panel shows; a SwiftUI overlay draws it.

**Tech Stack:** Swift 6, SwiftUI + AppKit, Swift Testing (`make test`).

**Spec:** `docs/superpowers/specs/2026-12-11-agent-sessions-panel-design.md`

## Global Constraints

- Nothing read from `~/.claude` is logged, stored, or put in a fixture taken from a real file; test fixtures are made up.
- Only `claude --continue` or `claude --resume <uuid>` is ever typed; the id comes from a parsed `UUID`, lowercased.
- Only `<uuid>.jsonl` and `<uuid>/` directly inside the folder's projects folder are trashed, with `FileManager.trashItem`.
- Mode **Off** reads nothing from `~/.claude`.
- Every user-visible change gets a CHANGELOG bullet under the unreleased version; README follows.
- `.swift` files are written with the Write/Edit tools, not heredocs. `make test` passes after every task.

## Review Focus

1. A session file being written while read (Claude running): reading the tail must not crash on a partial last line;
   it shows the newest complete title. → Task 3 `titleSkipsPartialLastLine`.
2. A folder with no projects folder, or `~/.claude` missing: an empty list, no error. → Task 3 `missingFolderIsEmpty`.
3. A `.jsonl` whose name isn't a UUID, or a symlink named like one pointing elsewhere: never listed, never trashed.
   → Task 3 `ignoresNonUUIDNames`, `trashRefusesNonUUID`.
4. A stale `~/.claude/sessions/<pid>.json` (pid dead) must not mark a session Open forever. → Task 3 `deadPidIsNotOpen`.
5. A folder path with non-ASCII characters: encoded per UTF-16 unit as Claude Code does. → Task 3 `encodesNonASCII`.

---

### Task 1: Connections open in a new tab by default

**Files:**
- Modify: `Sources/xpnd/Terminal/BuiltInTerminalSettings.swift` (replace `connectInCurrentTab` with `connectsInNewTab = true`)
- Modify: `Sources/xpnd/Main/MainWindowController.swift:292` (`!AppSettings.shared.builtInTerminal.connectsInNewTab`)
- Modify: `Sources/xpnd/Settings/TerminalSettingsView.swift:56` (toggle "Open connections in a new tab"; footnote:
  "Off, a connection picked while the selected tab is a shell at its prompt runs in that shell.")
- Test: `Tests/xpndTests/BuiltInTerminalSettingsTests.swift`

**Interfaces:** Produces `BuiltInTerminalSettings.connectsInNewTab: Bool` (decoded with `decodeIfPresent … ?? true`;
the old `connectInCurrentTab` key is not read).

- [ ] **Step 1: Tests.** In `olderStoredSettingsDecodeWithNewDefaults`, replace `s.connectInCurrentTab` with
  `s.connectsInNewTab`. Add `oldConnectInCurrentTabIsIgnored`: decoding `{"fontSize":13,…,"connectInCurrentTab":true}`
  gives `connectsInNewTab == true`; and a round trip with `connectsInNewTab = false` stays false.
- [ ] **Step 2:** `make test` → fails to compile (no `connectsInNewTab`).
- [ ] **Step 3:** Make the change in the three files above. Update the doc comment on `MainWindowController.openTab`.
- [ ] **Step 4:** `make test` → passes.
- [ ] **Step 5:** CHANGELOG bullet (Changed): "Connections open in a new tab by default. Settings → Terminal → Open
  connections in a new tab, turned off, runs one in the shell you're using, as before." README: update the sentence
  about connections running in the current shell (`rg -n "current shell|terminal you're using" README.md`).
- [ ] **Step 6:** Commit `feat(terminal): open connections in a new tab by default`.

### Task 2: "Don't ask again" on closing a running tab

**Files:**
- Modify: `Sources/xpnd/Terminal/BuiltInTerminalSettings.swift` (add `confirmsClose = true`, decoded `?? true`)
- Modify: `Sources/xpnd/Terminal/TerminalWorkspace.swift:606-628` (`confirmClose`, `confirmTerminate`)
- Modify: `Sources/xpnd/Settings/TerminalSettingsView.swift` (toggle "Ask before closing a running tab", in the section
  with "Open a terminal tab when xpnd starts")
- Test: `Tests/xpndTests/BuiltInTerminalSettingsTests.swift`

**Interfaces:** `confirmTerminate(count:in:suppressible:then:)`, `suppressible: Bool = false`. With `true`,
`alert.showsSuppressionButton = true` (title "Don't ask again"); on Terminate with the box ticked,
`AppSettings.shared.builtInTerminal.confirmsClose = false`. Cancel changes nothing.

- [ ] **Step 1: Test.** In `olderStoredSettingsDecodeWithNewDefaults` add `s.confirmsClose`; round trip with false.
- [ ] **Step 2:** `make test` → compile failure.
- [ ] **Step 3:** `confirmClose`: after the unsent-edits check, `guard session.isLive, AppSettings.shared.builtInTerminal.confirmsClose
  else { return sessions.close(session.id) }`, then `confirmTerminate(count: 1, in: window, suppressible: true)`. Quit
  and window-close callers stay unchanged (not suppressible, always ask). Both the sheet and `runModal` paths read
  `alert.suppressionButton?.state == .on`.
- [ ] **Step 4:** `make test` → passes.
- [ ] **Step 5:** CHANGELOG (Added): "Closing a running tab's prompt has a Don't ask again box; Settings → Terminal →
  Ask before closing a running tab turns the prompt back on. Quitting still asks." README if it mentions the prompt.
- [ ] **Step 6:** Commit `feat(terminal): let the close-tab prompt not ask again`.

### Task 3: `ClaudeSessions`, the reader

**Files:**
- Create: `Sources/xpnd/Terminal/ClaudeSessions.swift`
- Test: `Tests/xpndTests/ClaudeSessionsTests.swift` (fixtures written into a temp folder per test)

**Interfaces (Produces):**
```swift
struct PastSession: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String?      // nil → "Untitled session"
    let modified: Date
    let isOpen: Bool        // running now: no resume, no trash
}

enum ClaudeSessions {
    static var root: URL                                    // ~/.claude
    static func projectFolder(for folder: String, root: URL) -> URL
    static func list(folder: String, root: URL, isAlive: (pid_t) -> Bool) -> [PastSession]   // newest first
    static func title(inTail data: Data) -> String?
    static func hasUserMessage(head data: Data) -> Bool
    static func openIDs(root: URL, isAlive: (pid_t) -> Bool) -> Set<UUID>
    static func trash(_ id: UUID, folder: String, root: URL, using trash: (URL) throws -> Void) throws
    static func trashAll(folder: String, root: URL, isAlive: (pid_t) -> Bool, using trash: (URL) throws -> Void) throws -> Int
    static func command(resuming id: UUID?) -> String       // nil → "claude --continue"
    static func isAlive(_ pid: pid_t) -> Bool               // kill(pid, 0) == 0 || errno == EPERM
}
```

Format facts (Claude Code 2.1.345, checked on this Mac): `projects/<encoded>/<uuid>.jsonl`, encoded = the absolute
path with every UTF-16 unit that isn't ASCII `[A-Za-z0-9]` turned into `-`. Titles are lines
`{"type":"ai-title","aiTitle":"…","sessionId":"…"}`; the newest is last. `sessions/<pid>.json` holds `pid`, `sessionId`,
`cwd`. `list` reads the first 64 KB (for `"type":"user"`) and the last 256 KB (titles) of each file.

- [ ] **Step 1: Tests.**
  - `encodesPath`: `/Users/a/code/x.y` → `-Users-a-code-x-y`. `encodesNonASCII`: `/tmp/é` → `-tmp--` (é is one unit, so
    one `-` after `tmp-`); `/tmp/😀` → `-tmp---`.
  - `listsNewestFirstWithTitles`: two files with user records and titles "Old"/"New" and set mtimes → `["New","Old"]`.
  - `titleIsNewest`: two ai-title lines → the second. `titleSkipsPartialLastLine`: a complete title then a truncated
    `{"type":"ai-title","aiTi` → the complete one. `untitledWhenNone` → nil.
  - `skipsSessionsWithoutUserMessage`; `ignoresNonUUIDNames` (`notes.jsonl`, a `<uuid>.txt`); `missingFolderIsEmpty`.
  - `openSessionIsMarked`: `sessions/123.json` `{"pid":123,"sessionId":"<id>","cwd":"/x"}` with `isAlive: { $0 == 123 }`
    → `isOpen`. `deadPidIsNotOpen` with `isAlive: { _ in false }`. A malformed sessions file marks nothing.
  - `trashMovesFileAndFolder`: records the URLs passed to `using:` → the `.jsonl` and the `<uuid>/` folder (folder only
    if present). `trashAllSparesOpen`: three sessions, one open → two trashed, returns 2. `trashRefusesNonUUID` is
    covered by the `UUID` type; add `trashOfMissingFileDoesNothing`.
  - `commands`: `command(resuming: nil) == "claude --continue"`, with an id → `"claude --resume " + id.uuidString.lowercased()`.
- [ ] **Step 2:** `make test` → compile failure.
- [ ] **Step 3:** Implement. Parse each tail line with `JSONSerialization` only when it contains `"ai-title"`; drop the
  first tail line when the read didn't start at 0 (it may be cut). Add
  `// shortcut: paths Claude Code shortens (over ~200 characters) aren't matched, so show no sessions; upgrade if users hit it`.
- [ ] **Step 4:** `make test` → passes.
- [ ] **Step 5:** Commit `feat(agents): read a folder's past Claude Code sessions`.

### Task 4: Typing a command without installing a connection socket, and the time of the last click

**Files:**
- Modify: `Sources/xpnd/Terminal/TerminalSession.swift` (protocol `TerminalHost`: `run(_:installsSocket:)`,
  `lastClick`; defaults in the extension; `runInSelectedShell` passes `installsSocket: true`)
- Modify: `Sources/xpnd/Terminal/GhosttyTerminalHost.swift:158` (commit only when `installsSocket`), `lastClick`
- Modify: `Sources/xpnd/Terminal/GhosttySurfaceView.swift:400` (`private(set) var lastMouseDown` set in `mouseDown`)
- Test: `Tests/xpndTests/GhosttyTerminalHostTests.swift` (if it can reach `Sockets`; else a test on `Sockets` alone)

**Interfaces:** `func run(_ line: String, installsSocket: Bool) -> Bool`; `var lastClick: ContinuousClock.Instant? { get }`.

- [ ] **Step 1: Test** `runWithoutSocketLeavesStagedSocket`: stage a socket, run with `installsSocket: false`, current
  unchanged. If `run` needs a live surface, test the `Sockets` value instead and keep `run`'s branch one line.
- [ ] **Step 2–4:** fail, implement, pass (`make test`).
- [ ] **Step 5:** Commit `refactor(terminal): type a line without installing a connection's socket`.

### Task 5: When a tab offers its sessions

**Files:**
- Modify: `Sources/xpnd/App/AppSettings.swift` (`enum PastSessionsMode: String, CaseIterable, Sendable { case automatic, button, hover, off }`;
  `var pastSessions: PastSessionsMode`, key `pastSessions`, default `.automatic`)
- Modify: `Sources/xpnd/Terminal/TerminalSession.swift` (on `TerminalSession`: `pastSessions: [PastSession] = []`,
  `pastSessionsFolder: String?`, `pastSessionsShown = false`, `pastSessionsShownAt: ContinuousClock.Instant?`;
  on `TerminalSessions`: `followPastSessions(mode:)`, `resume(_ id: UUID?, in:)`, `trashPastSession(_:in:)`)
- Modify: `Sources/xpnd/Main/MainWindowController.swift:183` (`followAgents` calls `sessions.followPastSessions(mode: settings.pastSessions)`)
- Test: `Tests/xpndTests/TerminalSessionsTests.swift`, `Tests/xpndTests/AppSettingsTests.swift`

**Interfaces:**
```swift
enum PastSessionsRule {
    /// Read again: the folder changed, or a program just ended (Claude may have made a session).
    static func reloads(oldFolder: String?, newFolder: String?, programEnded: Bool) -> Bool
    /// Slide in by itself: automatic mode, a change from a known folder to another, sessions there.
    static func opens(mode: PastSessionsMode, oldFolder: String?, newFolder: String?, count: Int) -> Bool
    /// Slide away: automatic mode, shown, and a key or click came after it showed.
    static func hides(mode: PastSessionsMode, shownAt: ContinuousClock.Instant?, lastKey: ContinuousClock.Instant?,
                      lastClick: ContinuousClock.Instant?) -> Bool
}
```
`followPastSessions` applies only to a live local shell (`kind == .terminal`, `connectionID == nil`) at its prompt
(`program == nil`); others get an empty list and the panel hidden. Mode `.off` clears everything and reads nothing.
Loading runs `ClaudeSessions.list` in `Task.detached`, then sets `pastSessions` on main if the folder is still the same,
then applies `opens` (so the decision uses the real count). `resume` calls `host.run(ClaudeSessions.command(resuming:), installsSocket: false)`
and hides the panel. `trashPastSession` calls `ClaudeSessions.trash(… using: FileManager.default.trashItem)` and reloads.

- [ ] **Step 1: Tests.** `reloads`: nil→"/a" true, "/a"→"/a" false, "/a"→"/a" with programEnded true.
  `opens`: (.automatic, nil, "/a", 3) false (a tab's first folder); (.automatic, "/a", "/b", 3) true; (…, 0) false;
  (.button/.hover/.off, "/a", "/b", 3) false. `hides`: shown at t, key at t+1 → true; key at t−1 → false; click at t+1
  → true; mode `.hover` → false. AppSettings: default `.automatic`, stored `"off"` reads back `.off`.
- [ ] **Step 2–4:** fail, implement, pass (`make test`).
- [ ] **Step 5:** Commit `feat(agents): offer a folder's past sessions when a tab goes there`.

### Task 6: The panel, its button, and the Agents setting

**Files:**
- Create: `Sources/xpnd/Terminal/PastSessionsPanel.swift` (`struct PastSessionsPanel: View`: header with the Claude icon
  (`AgentIcon(agent: "claude")` or whatever name `AgentWatch` uses for Claude Code) and "Claude Code"; **Continue latest**; rows
  of title (or "Untitled session") and relative time (`Text(date, style: .relative)` or `RelativeDateTimeFormatter`),
  each a button, with a trash button; an Open row shows "Open" and has neither; **Clear All…** at the bottom with a
  confirmation "Move N sessions to the Trash?" naming the folder.)
- Create: `Sources/xpnd/Main/HoverEdge.swift`: move `HoverSidebar` out of `MainWindowController.swift` as
  `HoverEdge<Content>` with `edge: HorizontalEdge`, so the sidebar (leading) and the panel (trailing) share it.
- Modify: `Sources/xpnd/Terminal/TerminalWorkspace.swift` (an `.overlay(alignment: .trailing)` on the terminal's VStack,
  next to `edgeOverlay`: `.automatic`/`.button` show the panel while `pastSessionsShown`; `.hover` wraps it in
  `HoverEdge(edge: .trailing)`; and the tab-bar button in the `TimelineView` HStack: shown when mode isn't `.off` and
  `pastSessions` isn't empty, label the count ("3", with `help` "Past Claude Code sessions in this folder"), toggles
  `pastSessionsShown` and sets `pastSessionsShownAt`)
- Modify: `Sources/xpnd/Settings/AgentsSettingsView.swift` (Section "Past sessions": `Picker` with "Open by itself",
  "Show the button only", "On mouse-over", "Off"; footer: "When a terminal tab goes into a folder where Claude Code was
  used, xpnd offers that folder's sessions. Picking one types claude --resume in the tab. The trash moves a session
  to the Trash.")
- Modify: `Sources/xpnd/Main/MainWindowController.swift` (use `HoverEdge(edge: .leading)`)

The panel must not take first responder: rows are plain buttons with `.focusable(false)`, so typing still reaches the
shell. Width 280, material and shadow as `HoverSidebar`'s, `.transition(.move(edge: .trailing))`, reduce-motion honoured.

- [ ] **Step 1:** Build: `make app` succeeds; `make test` passes.
- [ ] **Step 2: By hand** (`./bin/run.sh`): `cd` into this repo in a local tab → panel slides in with sessions; type
  → it hides; button reopens; click a row → `claude --resume <id>` runs; trash a row → it's in the Trash; an Open
  session has no trash; each mode in Settings → Agents behaves; Off shows no button; an SSH tab shows nothing.
- [ ] **Step 3:** Commit `feat(agents): a panel for a folder's past Claude Code sessions`.

### Task 7: Docs

**Files:** `CHANGELOG.md`, `README.md`, `docs/DEVELOPMENT.md`, `CLAUDE.md`

- [ ] **Step 1:** CHANGELOG (Added): the panel, its modes, trash. README: the agents section gains past sessions.
  DEVELOPMENT.md: `ClaudeSessions`, `PastSessionsRule`, `PastSessionsPanel`, `HoverEdge` roles. CLAUDE.md platform
  finding: Claude Code's session store layout (encoding, `ai-title`, `sessions/<pid>.json`, no delete command), and a
  rule line: only the two fixed commands with a parsed UUID are typed; only trash, never delete.
- [ ] **Step 2:** `make test` and `make app` pass.
- [ ] **Step 3:** Commit `docs: past agent sessions, new-tab connections, close prompt`.
- [ ] **Step 4:** Push the branch and open the PR, listing the hand checks from Task 6 plus Task 1 (a pick at an idle
  prompt opens a new tab; with the setting off it runs there) and Task 2 (tick, terminate, next close doesn't ask;
  toggle in Settings brings it back; quit still asks). Release commit and website PR only if the user asks to ship.
