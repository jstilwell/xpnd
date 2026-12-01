# Sidebar visible by default, hover mode, and connections in the terminal you're using (0.8.0)

## Intent

0.7.0 hid the sidebar at launch and every connection opened a new tab. The user wants the sidebar there by default
(collapsible, or shown on mouse-over), and a connection picked while working in the launch shell to run in that shell.

## Goals

- The sidebar is visible by default, also when xpnd opens into a terminal (no launch collapse). The tab bar's button
  and ⌃⌘S still toggle it, remembered.
- Settings → General → Sidebar: **Always shown** (default) or **Show on mouse-over**. In mouse-over mode, with tabs
  open, the sidebar column is hidden; resting the pointer at the window's left edge (a short delay) slides the sidebar
  out over the terminal, and it slides away when the pointer leaves it. The button and ⌃⌘S open and close it. With no
  tabs the sidebar always shows (unchanged).
- Settings → Terminal → "Open connections in the terminal you're using" (on by default): a built-in-tab connection
  (`LaunchPlan.builtInTab`) while the selected tab is a local shell at its prompt types the ssh command line
  (`SSHCommand.shellLine`, as typed into Terminal.app) and Return into that shell, and that tab gets the password offers.
  A busy shell (anything but the shell in the foreground), an ssh or RDP tab, or the setting off: a new tab, as now.

## Non-goals

- Replacing the shell with an ssh surface in the same tab.
- The "ssh couldn't connect" bar for an ssh typed into a shell (ssh's own message shows).

## Constraints

- Typing goes into xpnd's own surface (`ghostty_surface_key`), not through CGEvents.
- Password sending keeps its prompt check (`isPasswordPrompt` on the cursor's row) for local tabs too.
- Mouse-over reveal floats over the terminal (no column resize, so the shell never reflows).

## Approaches

- Reuse: type into the shell (picked: back at the prompt after ssh exits) vs. replace the tab's surface.
- Sidebar: a General setting between the two behaviours (picked) vs. hover only.
- Where reuse happens: the app's `openTab` (picked: `ConnectionService` stays unchanged, offers follow the returned id).

## Left to the builder

The hot strip's width and delay, the overlay's width and material.
