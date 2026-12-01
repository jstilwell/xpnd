# Sidebar Hover Mode and Connections in the Current Shell Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Sidebar visible by default with an optional mouse-over mode, and connections typed into the idle local
shell you're in; shipped as 0.8.0.

**Architecture:** `MainWindowModel.sidebarColumnShown(hasTabs:mode:)` decides the split view's column; a hover overlay
in `MainView` shows the same sidebar over the terminal in mouse-over mode. `TerminalSessions.runInSelectedShell(_:)`
types a line into the selected local tab when its shell is idle; `MainWindowController.openTab` tries it first for a
`.terminal` request when the setting is on.

**Tech Stack:** Swift 6, SwiftUI + AppKit, libghostty, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-01-sidebar-hover-and-reuse-terminal-design.md`

## Global Constraints

- Sidebar visible by default; no collapse at launch.
- Typed text goes through the surface (`GhosttySurfaceView.sendCommitted` / `sendReturn`), never CGEvents.
- Settings stored before decode with defaults (`decodeIfPresent`, UserDefaults fallbacks).
- Branch `feature/sidebar-hover-and-reuse-terminal` (stacked on 0.7.1's `fix/sidebar-toggle-button`); release commit
  `chore: release 0.8.0` last.

## Review Focus

- A typed activation (`;web`) inside the idle local shell: the keyword is deleted first, then the ssh line runs there.
- Two connections in a row from an idle shell: the first types into it, the second (shell now busy with ssh) opens a tab.
- Mouse-over mode with no tabs: the sidebar shows as a column, as before.
- Mouse-over mode: the overlay doesn't open while selecting text from the start of a terminal line (delay, thin strip).
- Password send in a reused shell: only at a password prompt line, as in ssh tabs.

---

### Task 1: Sidebar default and mouse-over mode

**Files:**
- Modify: `Sources/xpnd/Main/MainWindowController.swift` (`MainWindowModel`, `MainView`, `collapseSidebar` removed)
- Modify: `Sources/xpnd/App/AppDelegate.swift` (launch no longer collapses), `Sources/xpnd/App/AppSettings.swift`
- Modify: `Sources/xpnd/Settings/GeneralSettingsView.swift`
- Test: `Tests/xpndTests/MainWindowLogicTests.swift`, `Tests/xpndTests/BuiltInTerminalSettingsTests.swift` (AppSettings persistence)

**Interfaces:**
- Produces: `enum SidebarMode: String { case always, hover }`; `AppSettings.sidebarMode` (key `sidebarMode`, default
  `.always`); `MainWindowModel.sidebarColumnShown(hasTabs: Bool, mode: SidebarMode) -> Bool`.

- [ ] **Step 1: Failing tests** — replace `aLaunchCollapseIsNotRemembered` / `showingTheSidebarEndsTheLaunchCollapseAndIsRemembered`
  (the launch collapse goes) with `@Test func hoverModeHidesTheColumnOnlyWithTabs()`: `sidebarColumnShown(hasTabs: true, mode: .hover) == false`,
  `(hasTabs: false, mode: .hover) == true`, `(hasTabs: true, mode: .always)` follows `setSidebarVisible`. And
  `@Test func sidebarModePersists()` on a fresh AppSettings suite.
- [ ] **Step 2: Run** `xcrun swift test --filter "hoverMode|sidebarMode"`; expected: compile errors.
- [ ] **Step 3: Implement** the mode, the column rule, a `sidebar` view property shared by the column and a leading
  overlay (thin hot strip, ~0.3 s delay, floats at ~260 pt over a material, closes on exit); the tab-bar button and
  ⌃⌘S toggle the overlay in mouse-over mode; General → "Sidebar" picker ("Always shown" / "Show on mouse-over").
- [ ] **Step 4: Run** the filter, `make test`, and a window snapshot in both modes.
- [ ] **Step 5: Commit** `feat(main): the sidebar shows by default, or on mouse-over`

### Task 2: Connections in the shell you're using

**Files:**
- Modify: `Sources/xpnd/Terminal/TerminalSession.swift` (`TerminalHost.run(_:)`, `isIdleShell`; `TerminalSessions.runInSelectedShell`)
- Modify: `Sources/xpnd/Terminal/GhosttyTerminalHost.swift` (local `run`, password send allowed for local tabs)
- Modify: `Sources/xpnd/Terminal/BuiltInTerminalSettings.swift` (`connectInCurrentTab = true`), `Sources/xpnd/Settings/TerminalSettingsView.swift`
- Modify: `Sources/xpnd/Main/MainWindowController.swift` (`openTab` tries reuse)
- Test: `Tests/xpndTests/TerminalSessionsTests.swift`, `Tests/xpndTests/BuiltInTerminalSettingsTests.swift`

**Interfaces:**
- Produces: `TerminalHost.run(_ line: String) -> Bool` (default false; a local Ghostty host types `line` + Return when
  its shell is idle); `TerminalSessions.runInSelectedShell(_ line: String) -> TerminalSession.ID?`;
  `BuiltInTerminalSettings.connectInCurrentTab: Bool`.

- [ ] **Step 1: Failing tests** — `@Test func aConnectionRunsInTheSelectedIdleShell()`: with a local tab selected whose
  FakeHost accepts `run`, `runInSelectedShell("ssh web")` returns that tab's id and the host got `"ssh web"`; a busy
  host (run returns false), an ssh tab selected, or no selection → nil and nothing typed. Decode test:
  `connectInCurrentTab` defaults to true.
- [ ] **Step 2: Run** `xcrun swift test --filter "aConnectionRunsInTheSelectedIdleShell|BuiltInTerminalSettingsTests"`; expected: compile errors.
- [ ] **Step 3: Implement**; `MainWindowController.openTab` uses `runInSelectedShell(command.shellLine)` for
  `.terminal(command)` when the setting is on, else opens a tab. Settings → Terminal toggle "Open connections in the
  terminal you're using".
- [ ] **Step 4: Run** the filter, `make test`, and an in-process check: an idle local shell runs a typed line.
- [ ] **Step 5: Commit** `feat(terminal): a connection runs in the idle shell you're using`

### Task 3: Docs and release 0.8.0

- [ ] README, CHANGELOG (`## 0.8.0 - 12-01-2026`), DEVELOPMENT.md, CLAUDE.md finding if any; `make test`, `make app`;
  `chore: release 0.8.0`; push; PR. Website: replace the 0.7 paragraph's sidebar line; checks; PR.
