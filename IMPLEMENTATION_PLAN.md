# Audit follow-up

From the code audit of 0.22.1 (12-24-2026). Stages 1 and 2 are one branch and one PR (`fix/audit-2026-12-24`), one commit
per fix. Stages 3 to 5 are a branch and a PR each, and their open design choices are the user's.

## Stage 1: Passwords and data
**Goal**: Nothing sends a password, text, or a file to the wrong place, and no login or library is lost without a word.
- Import preview says when a new connection signs in with a password already on this Mac, and shows its sudo setting
- Import never changes how existing connections log in
- Secure keyboard entry at a password prompt in a built-in tab
- A snippet stops when another app comes to the front during its delay
- A remote save goes to the login the file was opened over
- Files drawer rows are told apart by their bytes, not by how their names look
- Snippets and connections recover when an unreadable file comes back unchanged

**Success Criteria**: Each case from the audit has a test that failed before its fix.
**Tests**: `ConnectionImportTests`, `PlayerTests`, `ExpansionEngineTests`, `RemoteEditingTests`, `FilesDrawerModelTests`, `SnippetStoreTests`
**Status**: In Progress

## Stage 2: The other fixes
**Goal**: The remaining findings, and the smaller ones the report left out.
- Remote desktop: empty clipboard lists after FreeRDP 3.34.1, A-B-A text, drop folders cleared while in use
- SSH config import: several keys, `Port 22`, `ProxyJump none`, a jump host covered by its own rule
- Terminal: Mac line-editing keys, Edit menu and right-click menu, light or dark reported right, hidden tabs stop drawing
- Settings and messages: Restore Defaults, Save as Root's reason, a missing Keychain item
- Files drawer: upload speed, names of skipped files, folders ending in a space
- YAML keeps accents readable, the release script's last step, pasted images deleted, dead and duplicate code, stale notes

**Success Criteria**: `make test` and `make app` pass; `CHANGELOG.md`, `README.md`, and `CLAUDE.md` match.
**Tests**: One per fix that a test can catch; the PR lists what to try by hand.
**Status**: Not Started

## Stage 3: Everyday terminal features
**Goal**: Search in a tab's output, a mark on a tab that rang or notified, renaming tabs, ⌃Tab, and tabs restored after a relaunch.
**Success Criteria**: Each works from the keyboard and the menu.
**Tests**: Session and settings logic; live keys by hand.
**Status**: Not Started

## Stage 4: Layout and connections
**Goal**: Split panes, more than one window, opening from Finder and `ssh://` links, a port-forwarding form, and a startup command.
**Success Criteria**: A link or an imported file never runs anything without the user's yes.
**Tests**: Layout rules, link parsing, and ssh arguments.
**Status**: Not Started

## Stage 5: Power features
**Goal**: Shell integration (jump between prompts, command finished), a drop-down terminal, custom shortcuts, and VoiceOver.
**Success Criteria**: Works with zsh, bash, and fish; off leaves the shell untouched.
**Tests**: Shortcut conflicts and prompt marks; VoiceOver by hand.
**Status**: Not Started
