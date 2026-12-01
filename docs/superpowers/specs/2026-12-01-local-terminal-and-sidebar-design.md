# Local terminal at launch, and a collapsible sidebar (0.7.0)

## Intent

xpnd is now meant to be text expansion plus a great terminal, so opening it should land in a shell, the way a
terminal app does, with the snippet and connection sidebar out of the way until it's wanted.

## Goals

- A launch that isn't a login-item launch opens the main window with one local shell tab, in the user's home folder
  or a folder set in Settings, with the sidebar collapsed.
- Settings → Terminal: "Start new terminals in" (Home, or a chosen folder; a missing folder falls back to Home) and
  "Open a terminal tab when xpnd starts" (on by default).
- File → New Terminal Tab (⌘T); Duplicate on a local tab opens another shell. A local tab closes when its shell exits.
- The main window's sidebar collapses with its toolbar button and View → Hide/Show Sidebar (⌃⌘S); the state is
  remembered.

## Non-goals

- Hover-to-reveal for the sidebar (it would slide over the shell while selecting text at the left edge).
- Shell integration, splits, per-tab titles from the shell.
- Password offers in local tabs (they stay SSH-only).

## Constraints

- The login-item launch stays in the menu bar (`AppDelegate.launchedAsLoginItem`).
- OSC 52 reads stay denied: local tabs use the same `GhosttyRuntime` config.
- No shell string of xpnd's own: a local tab leaves libghostty's command unset, so libghostty runs the user's login
  shell itself (`login -flp <user> <shell>`); the folder goes in as the surface's working directory.

## Approaches

- Sidebar: a toggle (picked) vs. collapsed by default and shown on hover (rejected above).
- Local tab: libghostty's own default command (picked) vs. starting `$SHELL` through `SSHExec`-style helper (no need:
  nothing to pass and no exit status to keep).
- A tab without a connection: `TerminalSession.connectionID` becomes optional (picked) vs. a synthetic connection
  (would leak into the sidebar's live dots and the launcher).

## Left to the builder

The tab's name (the folder's name, "~" for home), where the Settings rows sit, and the menu wiring.
