# New tabs for connections, "don't ask again" on closing a tab, and past agent sessions

## Intent

Three requests from the user, in one branch:

1. A connection should open in a new tab by default, as a setting that's on unless turned off.
2. The prompt when closing a running tab should have a "don't ask again" checkbox.
3. Going into a folder where Claude Code was used before, xpnd should offer that folder's past sessions in a panel that
   slides in from the right: continue the latest, or pick another, with a trash can to clear sessions out. Settings for
   it live in Settings → Agents. The user's why: `claude --continue` picks up where they left off, and they want that
   one click away without remembering it, or the session ids.

## What exists

- Settings → Terminal → "Open connections in the terminal you're using" (`BuiltInTerminalSettings.connectInCurrentTab`,
  default true): a pick while the selected tab is a local shell at its prompt types the ssh line there
  (`MainWindowController.openTab`, `TerminalSessions.runInSelectedShell`). Typed activations and Duplicate already
  always get a new tab (`ConnectionService.connect`'s `mayReuse`).
- `confirmClose` (`TerminalWorkspace.swift`) asks about unsent edits first, then `confirmTerminate(count: 1)` for a live tab.
  `confirmTerminate` is also used with a count when quitting (`AppDelegate`) and closing the window (`MainWindowController`).
- `TerminalSessions.follow` polls each tab about once a second: its program, its folder (`host.workingDirectory`, the
  foreground process's cwd, so local tabs only; a remote shell's folder never reaches xpnd), and its agent.
- Claude Code keeps each folder's sessions at `~/.claude/projects/<folder>/<session-id>.jsonl`, `<folder>` being the
  absolute path with every character that isn't a letter or digit turned into `-` (seen: `/Users/jesse/code/apps/xpnd`
  → `-Users-jesse-code-apps-xpnd`). A session may also have a `<session-id>/` folder beside it (subagents). The files
  hold JSON lines; Claude's own title for a session is in `{"type":"ai-title",…}` records, the newest near the end, and
  files reach tens of MB. `claude --continue` resumes the newest in the current folder, `claude --resume <id>` a given
  one. Claude Code has no command to delete a conversation (`claude rm` is for background sessions only).

## Goals

### 1. New tab for connections

- The setting becomes "Open connections in a new tab", on by default, in the same place (Settings → Terminal).
  Off, it behaves as `connectInCurrentTab` on does today.
- Stored under a new key (`connectsInNewTab`), so everyone starts with new tabs; the old key is no longer read.

### 2. Don't ask again when closing a tab

- The one-tab "Terminate?" prompt from `confirmClose` gets NSAlert's suppression checkbox ("Don't ask again").
  Ticked and confirmed, it stops asking; Cancel with it ticked changes nothing.
- Settings → Terminal gets "Ask before closing a running tab" (on by default) to turn it back on.
- Unchanged, always asking: unsent edits on close, and the counted prompt on quit and on closing the window.

### 3. Past agent sessions panel

- **What shows:** for the selected tab, when it's a local shell (`connectionID == nil`) at its prompt, Claude Code's
  sessions for the tab's folder, newest first: Claude's title (or "Untitled session"), and when it was last used
  (the file's modification date, relative: "2 h ago"). At the top, **Continue latest**.
- **Clicking:** Continue latest types `claude --continue` and Return into the tab's shell; a session row types
  `claude --resume <id>` and Return. `<id>` must parse as a UUID, or the row isn't shown. Typing goes through the
  host's `run`, as connections in the current shell do, and only while the shell is at its prompt.
- **Trash:** each row has a trash button that moves `<id>.jsonl` (and `<id>/` if there) to the macOS Trash
  (`FileManager.trashItem`), so it can be got back; no confirmation. A **Clear All** button trashes every session of
  the folder after a confirmation naming the count. Only items directly inside the folder's projects folder whose
  name is a valid session id are ever trashed.
- **The panel:** floats over the terminal's right edge, never resizing it (the sidebar's mouse-over overlay is the
  model). A tab-bar button shows the count ("3 sessions", with the Claude glyph `AgentGlyph` uses) and opens or
  closes it.
- **Settings → Agents → Past sessions**, one picker:
  - **Open by itself** (default): the panel slides in when the selected tab's folder changes to one with sessions,
    and when such a tab is opened or selected with a folder it hasn't offered yet. It slides away when the user
    types in the terminal or clicks in it, and stays away until the next folder change or the button.
  - **Show the button only**: the button, never opening by itself.
  - **On mouse-over**: the button, and resting the pointer at the terminal's right edge slides the panel in; it
    slides away when the pointer leaves.
  - **Off**: nothing: no button, no panel, no reading of `~/.claude`.
- **When it offers itself** (my call): per tab, on a change of folder after the tab's first reading, so a new tab
  opening in a folder (home at launch, say) only shows the button's count; `cd` into a folder, or back into one after
  leaving it, offers again.
- **Sessions open right now** (my call): Claude Code lists its running sessions in `~/.claude/sessions/<pid>.json`
  (`pid`, `sessionId`, `cwd`, …). A session whose entry's `pid` is alive is marked "Open" and has no resume and no
  trash, and Clear All spares it, so a live session's file is never moved while Claude writes to it (that would leave
  a fragment behind). Any failure reading these files marks nothing.
- **Which files are listed** (my call): a `.jsonl` whose first 64 KB has a `"type":"user"` record, so a session that
  never got a message isn't offered. All 131 files on the user's Mac have one.
- Reading: on a folder change (and on opening the panel), off the main thread. For each `.jsonl` in the folder's
  projects folder: its name (the id), modification date, and the newest `ai-title` from its last 256 KB. Nothing read
  is logged; titles are shown, never stored.

## Non-goals

- Remote tabs (a server's sessions): xpnd doesn't know a remote shell's folder. Later, over the Files drawer's SFTP.
- Other agents in this version. Codex (`codex resume --last`, `codex resume <id>`; sessions under
  `~/.codex/sessions/YYYY/MM/DD/`, the folder inside each file) is the next one, once its format is checked against a
  real install; Gemini CLI, Copilot CLI, OpenCode, and Cursor's CLI have resume commands too. The reader keeps one
  agent per type so a second slots in, and the Agents setting gains a per-agent toggle then.
- Opening a new tab to resume when the selected shell is busy.

## Anti-goals

- The panel resizing or reflowing the terminal.
- Typing anything built from a file's contents: only the two fixed commands and a validated UUID.
- Deleting outright: trash only.
- The panel stealing the keyboard: typing must keep going to the shell while it shows.

## Constraints

- CLAUDE.md rules: nothing read from session files is logged; argv/typed-command rules (the typed line is the user's
  own shell, as `SSHCommand.shellLine` is).
- The session files' format is Claude Code's private format: parse defensively, and any failure shows the session as
  "Untitled session" rather than hiding it or erroring.

## Approaches

- Panel: a floating panel over the right edge (picked: opening on every `cd` mustn't reflow the terminal, and mouse-over
  is the same panel with another trigger) vs. sharing the Files drawer's column (resizes the terminal each time).
- Trigger: opening by itself by default, with button-only, mouse-over, and off as the user's settings (the user's call).
- New-tab setting: invert and rename the existing one under a new key (picked: the user wants it on for everyone) vs.
  flip the old key's default (existing saved settings keep `connectInCurrentTab` true, so nobody would see a change).

## Left to the builder

- `GhosttyTerminalHost.run` commits a staged connection socket (`sockets.commit()`). A refused pick leaves one staged,
  so typing `claude …` through `run` would install it. The resume path must not commit: move the commit to the
  connection path, or give `run` a way to skip it.

- The panel's width and look, the mouse-over strip's width and delay (reuse the sidebar's), the button's exact label.
- Where the folder-change detection hooks in (`follow` already reads the folder each second).
- How a long folder path is encoded if Claude Code shortens it (check Claude Code's behaviour for a path over ~200
  characters; until checked, an unmatched folder just shows no sessions).
- Docs: CHANGELOG, README, DEVELOPMENT.md, and the website PR as CLAUDE.md asks.
