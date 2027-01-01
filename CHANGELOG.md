# Changelog

All notable changes to this project will be documented in this file.

## 0.24.0 - 01-01-2027

### Added
- Google Antigravity CLI (`agy`) support: tabs running `agy` show the folder name and Antigravity's app icon (when installed), appear in the sidebar's Agents list with status, notifications, and sounds, and folders with Antigravity sessions appear in the past sessions panel (`agy --resume` and `agy --continue`, plus Trash). When a folder has both Claude Code and Antigravity sessions, the panel lets you switch between them.

## 0.23.0 - 12-24-2026

### Added
- At a password prompt in a built-in tab (ssh, or sudo on your Mac), other apps can't see what you type, as with Secure Keyboard Entry in Terminal. It ends with the prompt, or when you leave the tab.

### Fixed
- Importing connections no longer changes how your existing ones log in. A file's global or folder password went to every connection here without one, which turned off your SSH keys for them. Imported connections still get the login their file gave them.
- The connection import preview shows every saved login a connection could use, for the server, its gateway, and sudo, and whether the file picked it or it's yours. A file could add a server to a folder with the same name as yours, where it got your saved password without a word.
- Snippets and connections no longer stay paused after a file that couldn't be read is back as it was, such as one saved as UTF-16 and then as UTF-8 again, or a link whose Dropbox or iCloud folder is there again. Every save failed until you quit xpnd.
- A snippet with `#{delay:}` stops if you switch to another app during the wait. The rest of its text, and any Return, went to whatever app was in front. If your snippet types a command that opens an app and then waits, open that app with `#{openApp:}` instead.
- Saving a file opened from the Files drawer goes to the server it came from, over that tab's login. With two tabs of one connection it went through the selected one, which can be another machine behind the same name.
- In the Files drawer, deleting, renaming, or opening one of two files whose names only look alike (an é typed as one character, or as an e with an accent) acts on the one you picked, not always the first. Uploads use the usual form, and find a file already there in the other one, so they no longer make such a twin.
- A folder whose name ends in a space opens in the Files drawer.
- An upload from the Files drawer that stops partway names every file that wasn't sent, not only the one it stopped at, and a file your Mac can't read is no longer blamed on the server.
- Save as Root says why it failed, such as no sudo password set, instead of that the server isn't connected.
- Remote desktop: copying a password on your Mac, or turning clipboard sync off, no longer empties what you copied in Windows.
- Remote desktop: text that came from Windows can be copied on the Mac again after something else and pasted in Windows. It pasted the something else.
- Remote desktop: closing one of two tabs of a connection, clearing the drop folders in Settings, or reconnecting quickly no longer breaks the `xpnd` drive in the tab that's open.
- Importing `~/.ssh/config` keeps every IdentityFile of a host, not only the first, and connects by the host's own name when only that gives the same result as before: `ProxyJump none` under a general rule, `IdentityFile none`, or a `Host 10.*` entry that matches the address alone.
- A connection whose port is set to 22 uses it even when `~/.ssh/config` sets another.
- In a built-in terminal, ⌘← and ⌘→ go to the ends of the line, ⌥← and ⌥→ move by word, and ⌘⌫ clears the line, as in other Mac terminals.
- Right-clicking in a built-in terminal shows Copy, Paste, and Select All, and the Edit menu's items work there. With "Copy selected text" on, a right-click used to replace the clipboard with the word under the pointer.
- Programs that ask a built-in terminal whether it's light or dark get the right answer, and hear about a change. The answer was always light.
- Built-in tabs you aren't looking at no longer draw, which saves power while something prints in them.
- Restore Defaults in Settings → Appearance changes only what that pane shows. It also reset where shells start, opening a shell at launch, connecting in a new tab, and asking before closing.
- Uploads, downloads, and saves in the Files drawer are much faster to a server far away: up to 2 MB is on its way at once, where each 32 KB used to wait for the server's answer.
- Connecting to a remote desktop whose saved password is no longer in the macOS Keychain asks for the password, as it does for 1Password, instead of failing.
- `snippets.yaml` and `connections.yaml` keep accents and other alphabets readable (é, not `\xE9`) the next time xpnd saves them. Emoji are still written as codes.
- A key typed right after a connection's or folder's string stays in the app. It was deleted in the string's place, which left the string's first letter behind.
- Quitting xpnd in the middle of an expansion puts your clipboard back.
- Closing a tab while the Files drawer is uploading asks first, even with "Ask before closing a running tab" off: only part of the file would be on the server.
- Using the Files drawer just as its idle connection closes no longer fails with an error.
- Images pasted into a built-in terminal are deleted the next time xpnd opens, once they're a day old.
- Remote desktop: connection info shows the certificate the server really presented. It showed the last one you accepted for that name, and nothing for a server a certificate authority vouches for.
- Remote desktop: a server can no longer keep reading files you copied on your Mac after you turn clipboard sync off.
- Renaming a file in the Files drawer to a name that's taken, or making a folder with one, says so instead of "The server said: Failure", and never replaces the other file.

## 0.22.1 - 12-15-2026

### Fixed
- Typing a folder's string, such as `;lan`, removes it from the terminal before the folder's menu opens, so closing the menu without picking leaves nothing behind.
- With "Open connections in a new tab" off, typing a connection's string in a built-in shell opens it in a tab of its own, as documented, instead of running in that shell.

## 0.22.0 - 12-15-2026

### Added
- A copy in a built-in terminal shows how many characters were copied, at the terminal's bottom right, for two seconds. That includes copies made by programs in it, such as tmux or vim.

### Changed
- Selecting text in a built-in terminal copies it, by default. This turns it on for everyone once, even if you had it off; Settings → Terminal → "Copy selected text" turns it off.

### Fixed
- Copying a selection of only blank space in a built-in terminal no longer empties the clipboard.

## 0.21.0 - 12-14-2026

### Added
- The xpnd menu has Check for Updates…, under About xpnd, as the menu bar icon's menu already did.

## 0.20.0 - 12-14-2026

### Changed
- About xpnd links to www.xpnd.dev and the support address, contact@xpnd.dev, and its copyright names Jesse.ID.
- Deleting a connection that other connections use as their jump host, or a folder holding one, asks first and says how many would stop connecting.

### Fixed
- Resume in the past sessions panel no longer opens a second copy of a Claude session that opened in another tab after the list was read.
- Undoing a snippet import no longer removes an empty group you had before the import and renamed since.
- Importing a connections export into a Mac that already has those connections no longer adds a second copy of each one that hasn't changed.
- Removing a Choice variable's option while typing in it no longer risks quitting xpnd, or writing what you typed into the option below.
- A remote desktop's Clear, and Settings → Remote Desktop → Clear now, wait for a copy into the drop folder that's still running and no longer hold up xpnd while a big folder is deleted.
- While "As root" in the Files drawer waits for its sudo password, other tabs' idle file sessions still close, so `exit` in those tabs ends them.
- Past sessions' Clear All moves to the Trash just the sessions its question counted, without reading the folder again first, which could hold up xpnd for seconds in a folder with many sessions.
- A remote desktop with a fixed size (such as 1920 × 1080) on a Retina Mac gets that whole workspace. Before, Windows scaled it to 200%, which left half the width and height. Retina resolution applies to Fit.
- Importing `~/.ssh/config` makes a connection for every name on a `Host` line, not just the first; keeps a pattern that shares a line with a name (`Host bastion *.corp`), so the hosts it covers still get its settings; makes one connection for a name on two `Host` lines; and drops a trailing `# comment` from a value, as ssh does.
- Importing connections asks before an imported connection takes a string a folder gets from its name (`;prod` for "Prod"), as it already did for strings you typed.
- A built-in terminal setting (font, theme, and so on), or a switch between light and dark, made while no tab was showing now applies to the next tab you open.
- Skipping a file that's already on the server, after a slow answer, no longer stops the rest of a Files drawer upload with "The connection is no longer up."
- Opening a file in the Files drawer whose server reports an impossibly large size no longer quits xpnd.
- A remote desktop's certificate that names another host than the one you're connecting to is shown as a warning, and Return no longer trusts it.
- A remote desktop through an RD Gateway that shows a logon message, or asks you to agree to a policy, shows it in a sheet. Before, the connect failed without showing it.
- An SSH tab's login ends with the tab even when your ssh config has `ControlPersist`, so a later `ssh` typed in the same shell tab never gets drops or the Files drawer meant for the first server.

## 0.19.0 - 12-11-2026

### Added
- Past sessions: `cd` into a folder where you've used Claude Code, in a shell tab, and a panel slides in from the right with that folder's sessions. Click one to resume it (`claude --resume`), or Continue latest (`claude --continue`); the trash moves a session to the Trash, and a session that's open right now is left alone. Typing puts the panel away, and the tab bar's button brings it back. Settings → Agents → Past sessions opens it by itself (the default), shows only the button, shows it on mouse-over at the terminal's right edge, or turns it off.
- Closing a running tab's question has a "Don't ask again" box. Settings → Terminal → "Ask before closing a running tab" turns the question back on. Quitting, or closing the window, still asks.

### Changed
- Connections open in a new tab by default. Turn off Settings → Terminal → "Open connections in a new tab" to have one picked while you're at a shell's prompt run in that shell, as before.

## 0.18.0 - 12-11-2026

### Changed
- The previews of a tab's pasted images are larger, and the grip at their lower left resizes them (drag down and to the left to grow them); xpnd remembers the size.
- The sidebar's Agents rows give the name the row's width, with just the state's dots and its time at the end, and show what the agent is working on on up to two lines. Pointing at a row shows all of it.
- Settings → Terminal's list of terminal apps shows each app's icon, and marks one that's no longer installed.
- The Files drawer lists folders full of symbolic links much faster, downloads and opens files with fewer round trips, and checks a folder is empty without listing all of it before deleting it.
- A remote desktop sends each mouse move once (it went twice), and draws a full-window desktop without filling it black first.

### Fixed
- The "Password copied" banner shows only over the tab whose password is on the clipboard: connecting to a second server, in a tab or an external terminal, takes the first tab's banner down, and a banner goes when its 30 seconds are up.
- An import's list of snippets that can run things no longer includes ones it isn't importing.
- Saving snippets or connections with nothing changed no longer rewrites the file (or makes a synced folder upload it again).

## 0.17.0 - 12-11-2026

### Added
- Paste an image (⌘V) into a local shell tab: xpnd saves it as a PNG only you can read and pastes its path, which Claude Code shows as `[Image #1]`. Text on the clipboard still pastes as text.
- Drop files from Finder on a local shell tab to paste their paths, as other terminals do; images among them reach Claude Code the same way.
- Previews of the images pasted or dropped into a tab, at the top right of its terminal, newest first, with a button to clear them. Settings → Terminal → Show pasted images turns them off.
- Sounds for agents: Settings → Agents picks one for when an agent in any tab finishes or needs you, and one for when it starts working, from the Mac's alert sounds or a file of your own. Both are off until you choose one. With a finish sound set, the notification makes none of its own.

### Changed
- Agent settings have their own pane, Settings → Agents, in place of the Agents section in Settings → Terminal.

## 0.16.1 - 12-10-2026

### Fixed
- Tabs can be dragged to reorder them, as 0.16.0 meant: in that version a drag on a tab, in the tab bar or the sidebar, didn't start.
- Pointing at a row under Agents or Terminals in the sidebar shows a faint fill, as a tab across the top does, so it's clear the row can be clicked.

## 0.16.0 - 12-10-2026

### Added
- Drag a tab onto another to reorder them, in the tab bar or the sidebar's Terminals and Agents lists: the tab you're over gets an outline, and the dragged tab takes its place. ⌘1 to ⌘9 follow the new order. VoiceOver offers Move Left and Move Right on a tab (Move Up and Move Down in the sidebar).

## 0.15.0 - 12-10-2026

### Added
- **Agents**: a tab running an AI coding agent shows the agent's icon (Claude's, when the Claude app is installed) and the folder it's in, then what it's doing: moving dots while it works, an orange dot when it's waiting for you. The sidebar gets an Agents list of every such tab, on this Mac or a server, with what each says it's working on, its state and for how long; click one to go to its tab. xpnd tells from the tab's own screen (it keeps changing while an agent works), so it needs no setup and works over SSH. Claude Code is recognised here and on servers, Codex and others by name on this Mac; for anything else, right-click the tab and choose Watch This Tab (a long build works too).
- A notification when an agent in a tab you're not looking at starts waiting for you; click it to go to the tab. Settings → Terminal → Agents turns it off, and can also switch to that tab by itself, but only once you've typed nothing in xpnd for 5 seconds, so it never cuts in on a command.
- **Shell below** (⌘J, View → Show Shell Below, or the button in the tab bar): a second shell under the tab's terminal, for running a command beside an agent without leaving its tab. It opens in the folder the agent is in; press ⌘J again in it to hide it (it keeps running), and drag its top edge to resize. On an SSH tab it's a second shell on the server over the tab's own login, with no second password, starting in your home folder.
- **Tabs in the sidebar** (Settings → Terminal → Tabs → Show tabs in the sidebar): the open tabs become a Terminals list at the top of the sidebar, in place of the row across the top. Click a row to go to its tab; the × and the right-click menu work as on a tab, and the heading's + opens a new one. A tab with an agent in it is listed under Agents instead, not twice, and closes and highlights from there. The bar above the terminal keeps the selected tab's name and its buttons.
- Drag a heading in the sidebar (Terminals, Agents, Connections, Snippets) onto another heading to put the sections in your order: the heading you're over lights up, and the dragged section takes its place. xpnd remembers it.

### Changed
- A shell tab's name follows the folder it's in now, not the one it opened in.
- A new terminal tab (the +, or ⌘T) opens in the folder the selected shell tab is in, so a second shell beside an agent or an editor starts where that is. With an SSH or desktop tab selected, or no tab, it opens in the Settings → Terminal folder as before.
- A shell tab is named for the program running in it (`vim`, `ssh`, `claude`), and for its folder again at the prompt, as other terminals do. A connection's tab keeps the connection's name.

### Fixed
- Moving the mouse over a sidebar heading showed a show/hide arrow that pushed the + aside, so the + moved as you reached for it. The headings have no arrow now, and the + stays put.
- Clicking a tab only selected it on its icon or the letters of its name: the space between and around them did nothing, so a short tab such as `~` could take several tries. The whole tab selects now.

## 0.14.0 - 12-06-2026

### Added
- With no tabs open and nothing selected, the window keeps the tab bar's + and shows a start page: New Terminal, and your favorite and recent connections, one click each, in place of "Nothing Selected".
- The sidebar remembers which connection folders and snippet groups are open, across launches, and a renamed group stays open.

## 0.13.0 - 12-04-2026

### Changed
- Text fields in Details have a border, and a focus ring while you type in one.

### Fixed
- A snippet group's Details showed Description twice and no Group name, so Rename did nothing.
- Importing snippets could ask to import 0 snippets: the preview showed before it had the file's snippets.

## 0.12.0 - 12-03-2026

### Added
- A + button after the last tab opens a new terminal tab, like ⌘T.
- Settings → Text Expansion → Sound: play one of the Mac's alert sounds, or an audio file you choose, when a snippet expands.

## 0.11.0 - 12-03-2026

### Added
- Settings → Text Expansion: expansion's settings in a pane of their own, with the snippet picker's shortcut.
- A global Matching setting, Loose (the default) or Strict. A snippet's Matching is now Default, Strict or Loose, and Default follows the global setting. Snippets saved before this follow it too, so they now expand loosely; set one to Strict to keep it waiting for a space or punctuation.
- Excluded apps: keywords and connection strings do nothing in the apps you list. The snippet picker still works there.

### Changed
- The snippets file is now version 2, which leaves out `matching` for a snippet that follows the default. Older xpnd versions can't read it.
- FreeRDP 3.34.1 (security fixes) and OpenSSL 3.5.10.

## 0.10.1 - 12-01-2026

### Fixed
- Closing a connection's last tab deletes only the copies opened since xpnd started. A copy from an earlier run, which may hold an edit that never reached the server, is kept for the usual week.
- The Files drawer offers Open and Download only for regular files. Opening a device such as `/dev/zero` streamed into the Mac until its disk filled, and a named pipe stalled the drawer until the tab closed.
- When a server stops answering (often after the Mac sleeps or changes Wi-Fi), the Files drawer and saves say "The server stopped answering." after 30 seconds instead of waiting until the tab closes; the next action reconnects.
- Uploading several files no longer stops at the first one the server refuses: the rest are sent, the folder shows what arrived, and the message names the files that didn't.
- A copy you moved or deleted in Finder no longer counts as an unsent edit, which made every tab close and quit ask about it until xpnd restarted.
- Typing `exit` in an SSH tab with the Files drawer open no longer leaves the tab running: ssh waited for the drawer's file session, which stayed open. A file session now closes after 10 seconds unused and reopens on the next action (as root, that fetches the sudo password again).
- Clicking in a document while a snippet's form is open, or while its script runs, now cancels the expansion and leaves the keyword. Before, the snippet's backspaces landed where you clicked and deleted the text there.
- After a snippet pastes into an app that takes more than a second to read it, xpnd no longer puts back a password you had copied, which that app could then paste instead of the snippet. Any other clipboard is still put back.
- `#{key:<name>:<count>}` takes at most 1000 presses and `#{delay:<ms>}` at most a minute; a larger number is underlined and typed as written. A typo like `#{key:tab:100000000}` froze xpnd, and a day-long delay blocked every keyword for a day.
- A snippet with thousands of unclosed `#{name:` no longer freezes xpnd while you import, edit, or expand it.
- A `#{shell:}` script with no `#!` first line now says that line is missing, instead of telling you to run chmod +x on a script that is already executable.
- When macOS grants access but won't let xpnd listen for keywords until it's reopened, the welcome window now says so and offers Reopen xpnd. Before, it said "xpnd is ready", and Done quit the app.
- With Passwords set to send automatically, a connection through a jump host no longer types its password into the jump host's prompt. It waits for the prompt that names the connection's own host; a click on Send Password still sends at any prompt.
- Importing `~/.ssh/config` keeps a host's alias when a pattern entry such as `Host prod-*` also covers it, or when its HostName uses `%h`. Before, it connected to the bare address and lost the pattern's User and ProxyJump, or tried to resolve `%h` literally.
- 1Password errors no longer all read "1Password CLI (op) isn't installed": an item list too large to read or a cancelled request now says so.
- A connection's Host, gateway host, and jump host address drop spaces and line breaks pasted around them, which made ssh say "Could not resolve hostname".
- `connections.yaml` is now written as version 2, so an xpnd older than this one, sharing the file through a synced folder, refuses it instead of saving over the notes and favorites it doesn't know. Version 1 files still load.
- In a remote desktop, copying twice in Windows in quick succession now leaves the second copy on the Mac clipboard, not the first, and something you copy on the Mac is no longer replaced by Windows text that arrives late.
- When Windows rejects the password of a remote desktop behind a gateway with its own login, xpnd asks again for the Windows password only. Before, it also dropped the gateway's correct password and asked for that first, under Windows' rejection.
- With Resize to fit, a remote desktop on a server without display resizing (Windows 7, Server 2008 R2, some xrdp) is letterboxed instead of squeezed to the tab, and a reconnect asks for the tab's size rather than the whole window's.

## 0.10.0 - 12-01-2026

### Added
- A Files drawer beside SSH tabs, which opens when you connect (hide it with the Files button in the tab bar or View → Show Files, ⌥⌘F, or stop it opening in Settings → Files). It lists the server's folders, starting in the folder your shell is in on a Linux server (elsewhere the tab's last folder or your home folder). Double-click a file to open a copy in your editor, and each save there uploads it back over the server's file. You can also rename, delete, make folders, download, copy a path, and drop Finder files on a folder to upload them; a file already there is replaced only if you say so.
- Files you open use the app you set for their extension, else your default editor, else the Mac's plain-text editor, and never the file type's default app. The copies are private to your Mac, marked as downloaded, and kept while the connection has a tab (or a shell tab has run it) and until their saves reach the server.
- If a file changed on the server since you opened it, xpnd asks before overwriting. A save that fails says why, with Retry; one cut off partway says the server's file may be incomplete, and Retry writes it again.
- Turn on As root in the drawer, or save a file as root when permission is denied, using the connection's sudo password. The password is sent only to sudo's own prompt and never copied.
- Closing a connection's last tab or quitting asks first while an edit hasn't reached the server.
- Settings → Files turns the drawer off and chooses the default editor and an app for each extension (also set with Always Open .ext Files With in the drawer).

## 0.9.1 - 12-01-2026

### Fixed
- A folder or connection colour now tints its icon, not its name, in the sidebar, the tabs, the launcher and the quick menu: yellow, green and orange names were hard to read, and a blue name all but vanished on the selection.
- Problems and warnings under fields are no longer red or orange text, which was hard to read: the text is plain and a coloured icon marks it. VoiceOver now reads a problem out when it appears.
- With Reduce Motion on, the sidebar's mouse-over and edge tab appear without sliding.
- VoiceOver in the connection launcher says whether a row is a folder (and open or closed) or which kind of connection it is.
- Settings → Appearance's theme list reads its 819 themes in the background, so it opens without a pause.
- The desktop toolbar's buttons and a tab's close button highlight under the pointer and when pressed, and terminal tabs highlight on hover.
- The desktop toolbar's clipboard button shows sync as filled (on) or outlined (off), as the pin does, instead of dimming as if disabled.
- The drop-file count and the welcome window's step numbers no longer use white on the accent colour, which a yellow or green accent made unreadable.

## 0.9.0 - 12-01-2026

### Added
- Terminal tabs have a scrollbar: it shows while you're scrolled back through the history or the pointer is at the right edge, and its knob drags.
- Upload files to an SSH server: drop Finder files or folders on its tab, or choose Upload File… from the tab's menu or the connection's in the sidebar. xpnd asks which folder (starting at `~`, then the last one) and copies them with scp over the tab's own login, so no password is asked again. Tabs opened before this update need to reconnect first.
- With the sidebar hidden, pointing at the window's left edge below the tab bar slides out a tab that shows it again.
- Upload File… on a Windows desktop tab copies files into its `xpnd` drive, as a drop on the toolbar does.

## 0.8.0 - 12-01-2026

### Changed
- The sidebar of snippets and connections shows by default again, also when xpnd opens into a terminal; the tab bar's button and ⌃⌘S still hide it.

### Added
- Settings → General → Sidebar → "Show on mouse-over": with tabs open, rest the pointer at the window's left edge and the sidebar slides out over the terminal, and away when you move off.
- A connection picked (double-click, Connect or the launcher) while the selected tab is a shell at its prompt runs in that shell (as `ssh` typed there, after clearing a half-typed line), with passwords offered in that tab while ssh runs. A string typed in the shell and Duplicate still open a tab. Settings → Terminal → "Open connections in the terminal you're using" turns it off.

## 0.7.1 - 12-01-2026

### Fixed
- The sidebar of snippets and connections had no button to bring it back once hidden (only ⌃⌘S): the window has no toolbar. A sidebar button now sits at the left of the tab bar.

## 0.7.0 - 12-01-2026

### Added
- xpnd opens into a terminal: a launch other than at login opens the window with a shell tab in your home folder, or the folder set in Settings → Terminal → "Start new terminals in". "Open a terminal tab when xpnd starts" turns it off.
- File → New Terminal Tab (⌘T) opens another shell, and Duplicate on a shell tab does too. A shell tab closes when the shell exits.
- The sidebar of snippets and connections hides and shows with View → Hide Sidebar (⌃⌘S) or the toolbar button, and xpnd remembers which. It starts hidden when xpnd opens into a terminal.

## 0.6.0 - 12-01-2026

### Changed
- The built-in terminal runs on Ghostty's libghostty instead of SwiftTerm: GPU rendering, Ghostty's font handling (JetBrains Mono built in), and its 800-odd colour themes.
- Settings is a sidebar window like System Settings, with a header on each pane. The terminal's look has its own pane, Appearance, with a live preview; Password Manager is now Passwords and Import/Export is Import & Export.

### Added
- Settings → Appearance: separate light and dark themes from a searchable list with swatches, line height, ligatures on or off, thicker text, and padding.
- Settings → Terminal: Option key as Alt (automatic, both, left, right or never), copy selected text, hide the pointer while typing, and asking before pasting several lines into a tab.
- ⌘+, ⌘− and ⌘0 change a tab's font size; ⌘K clears it.

### Security
- A link a server prints in a tab opens only if it is a web page (http or https), never a file or another app's URL.

## 0.5.0 - 11-21-2026

### Added
- Favorites: star a connection in its Details or right-click menu. With nothing typed, the connection launcher lists your favorites and your last five connections above the folders, and while you search they come first among equal matches.
- Notes on a connection: free text in its Details, which the launcher searches too.
- Settings → Import/Export → Import from SSH Config… adds the hosts in `~/.ssh/config` (HostName, User, Port, IdentityFile, ProxyJump), through the same preview as any import. Patterns like `Host *`, `Include` and `Match` are left out and the preview says so.
- A built-in tab whose ssh failed shows Reconnect, which connects again in the same tab position. Exit status 255 now reads "ssh couldn't connect" instead of a bare number.
- Undo (⌘Z) for deleting, moving and importing snippets, groups, connections and folders. It puts back only what that action changed, so edits made since stay. Only a folder or group with things in it still asks before it goes.
- Right-click a snippet to duplicate it, turn it on or off, move it to another group, or copy its keyword; right-click a group to rename it or turn it on or off. A folder's Details has New Connection and Delete buttons.
- A File menu (New Snippet ⌘N, New Snippet Group, New Connection, Import…, Export…), Edit → Find (⌘F) for the sidebar search, About, Hide and Minimize. The menu bar menu has Open Connection Launcher, and both it and Open Picker show their shortcuts.
- New installs start with a `;date` snippet, and the welcome screen shows the menu bar icon, both shortcuts, and where snippets are edited.
- The picker shows each snippet's group, and says so when nothing matches or there are no snippets yet.
- New variables: `#{input:Label=default}`, `#{choice:Label:a|b|c}` (a pop-up in the input form), `#{longInput:Label}` (several lines), `#{selection}` (the selected text, from the picker), `#{uuid}`, `#{fullName}`, `#{date:+1d}` and `#{time:+2h}`, and `:trim`, `:upper` or `:lower` on `#{clipboard}` and `#{selection}`.
- The snippet editor shows a live preview of what the snippet will type, with fields to try its inputs. Scripts, keys, apps and Shortcuts never run there, and the clipboard is never read.
- Insert Variable opens a form for each variable, and right-clicking a variable offers Edit Variable….
- Variables are coloured in the editor, and one that won't expand gets a red underline with a tooltip saying why.
- New Snippet from Clipboard in the menu bar menu. A copied password is refused.
- ssh connections get a 15-second connect timeout and a 30-second keepalive, after a connection's own SSH options. Turn it off in Settings → Terminal if you set them in `~/.ssh/config`.

### Changed
- In `#{input:…}`, an `=` now starts the field's default: `#{input:Name=Ann}` asks for "Name", filled with "Ann". A label that had an `=` in it is split there.
- Importing with conflicts: Replace is marked as the destructive choice, and Skip is the default.
- A disabled snippet, or one in a disabled group, shows dimmed, with a tooltip and "Off" for VoiceOver. Icon-only buttons have tooltips, and the drop drive and NLA options say what they do.
- A strict snippet (the default) now expands when you finish the word, on the space or punctuation after its keyword, which is typed back after the text: `;sig ` becomes `Best `. It no longer fires inside a longer word (`the` in "then"), and a keyword can follow `(` or a quote. Return and Tab don't expand it. Loose snippets still expand the moment you type them.
- The warning that one keyword starts another now appears only when the shorter one fires at once: a loose snippet, or a connection or folder string.

### Fixed
- A snippet pasted into a slow app (Electron or Office under load) no longer pastes your old clipboard instead: xpnd now waits until the app has read the snippet, up to a second, before putting your clipboard back. Your clipboard is saved once per snippet rather than at each piece of text, and is put back before a keyboard shortcut, delay, Open App or Run Shortcut, so `#{shortcut:Cmd+V}` pastes your clipboard and a Shortcut never reads the snippet's text.
- A snippet that includes itself, directly or through others, now says so instead of pasting `#{combo:…}` as text, and snippets nested too deeply (over 16 levels, or so many copies that they would freeze xpnd) stop with a message before anything is typed.
- A Run Shortcut snippet lists your Shortcuts once instead of twice, and when the list can't be read it says so instead of claiming the Shortcut doesn't exist. A script without execute permission says to run `chmod +x` instead of "No script was found".
- A keyword or activation string now saves when you pause typing or press Return, not on every key, so a half-typed `;s` can't fire while you type `;sig`.
- While 1Password or the Keychain waits for Touch ID to open a Windows desktop, snippets and other connections keep working, and a HUD says what it's waiting for. If the item or its password is missing, the desktop opens and Windows asks for the password instead of stopping.
- Connecting to a second host no longer cancels a password still waiting to be sent into the first host's tab.
- Clearing a Windows desktop's drop folder no longer runs on the main thread, so a large folder can't stall the app, and a copy still in progress can't recreate it afterwards.
- Keys typed while a snippet expands are no longer lost or put in front of it: typing `;sig` and carrying on quickly kept the space and let the backspaces eat the keyword's last letters instead. They're typed again after the snippet. If an arrow, Return or other key may have moved the cursor meanwhile, the snippet is cancelled and says so, rather than deleting the wrong text.

## 0.4.0 - 11-15-2026

### Changed
- **Send automatically** types a built-in tab's password by itself only for 15 seconds; after that **Send Password** sends it, for the rest of the minute. A later prompt may be another login's, such as `ssh` to a second server from a root shell that needed no sudo password.
- A keyword or activation string that starts another one (`;d` and `;db`) gets a warning in its editor: typing the longer one fires the shorter first.
- The Details fields (names, host, username, domain, SSH options, jump host, gateway host, alternate shell, a group's name and description) save when typing pauses, on Return, or when you leave them, not on every key, like a snippet's text since 0.3.1.
- A Windows desktop tab shows **Connecting…** while it connects and while it reconnects by itself, instead of a black tab.

### Fixed
- ⌥⌫ (delete a word) no longer leaves xpnd's idea of what you typed out of step, which could make a later keyword delete text you had typed before it.
- "Password copied" shows over the tab that just connected, not another tab of the same connection that may sit at a shell prompt, where pasting would run the password as a command.
- A snippet or connection file that is a symlink to a folder that's offline (Dropbox, iCloud) now shows an error instead of an empty library, and editing no longer replaces the link with a new file.
- A snippet script that prints without end (`yes`, a runaway loop) is stopped once it has printed 8 MB, instead of filling memory until it times out, or forever with no timeout.
- Clearing a Windows desktop's **Gateway host** to retype it no longer deletes the gateway's port and login.
- Importing connections keeps the logins the file gave them. The file's global and folder credentials were dropped, so imported connections used this Mac's credential for a folder of the same name, or none; now they fill levels that have none here, and a connection that would inherit a different one keeps the file's as its own.
- Importing no longer brings in a snippet keyword a connection or folder already answers to, or the other way round, which left both doing nothing. The preview lists what's left out: such snippets aren't imported, and such connections come without their string.
- The snippet import preview lists snippets whose text has a new line, which presses Return when typed as keystrokes, and the message after an import says when snippets went into a group that's turned off.
- After a Windows desktop reconnects, pasting in Windows no longer gives what you copied on the Mac before something you copied in Windows since, and files dropped earlier aren't offered to Windows again.
- The end of a gentle downward scroll on a trackpad no longer jumps a Windows desktop two notches.
- A snippet with `#{runShortcut:}` or `#{openApp:}` naming a Shortcut or app that isn't there fails before anything changes, as the README says, instead of deleting the keyword and typing half the snippet.
- Picking a snippet while another one is still running says so, instead of closing the picker and doing nothing; turning expansion off while a snippet waits says that, not that you left the app.
- Typing a snippet as keystrokes (Screen Sharing, VNC, Windows desktops) uses the main keys for `*` and `+`, not the keypad's, which terminals in keypad mode read as escape codes; and on layouts with dead keys (US International's `'` and `"`) those characters reach the remote machine instead of an "a".
- A mistake in a hand-edited snippets or connections file is described in a sentence ("groups › item 1 › snippets › item 2 has no “text”.") instead of Swift's error dump, and a credential written without `provider:` is read as 1Password instead of making the whole file unreadable.
- ⌘C, ⌘V, ⌘X, ⌘Z and ⌘A reach a Windows desktop as Ctrl shortcuts with a Russian, Greek or other non-Latin input source too, instead of going to xpnd's Edit menu.
- More of the reasons a Windows login is refused are said in words (an account that isn't in Remote Desktop Users, an expired account, missing permission, a server that's still starting...), instead of names like `ERRCONNECT_LOGON_TYPE_NOT_GRANTED`.
- A built-in tab's LANG is always one a server accepts (`zh_CN.UTF-8`, not `zh-Hans_CN.UTF-8`), which ssh passes on and which made servers print "cannot change locale".
- Sending a password into a built-in tab works at a sudo or login prompt in German, French, Spanish, Japanese and other languages, not only English.
- Changing a connection's type with its old default port in the Port field (22, then VNC) clears the field to show the new default, instead of showing 22 and connecting on 5900.
- A nameless item is "Untitled" everywhere, including the question before deleting it; a group's **+** and switch name the group for VoiceOver; and an empty Connections or Snippets list says what to add first.
- A gateway with no login of its own says it uses the connection's login, instead of looking as if one were set.

## 0.3.1 - 11-10-2026

### Changed
- **Importing snippets always shows what will be added** before anything is imported, and lists snippets that press keys along with those that run scripts, open apps, run Shortcuts or send shortcuts.
- A Windows desktop with **Network Level Authentication** on now connects with it or not at all, and the old "RDP security" mode is never used. For a server without Network Level Authentication, turn the option off for that connection.
- **Delete** (⌫) deletes the item selected in the sidebar, snippets and groups have a right-click **Delete…**, and a connection's Details has **Delete Connection…**.
- The snippet picker, the connection launcher, the sidebar and the 1Password chooser do less work per key press, which shows with large libraries. The 1Password chooser lists an account once and filters as you type, and has **Try Again** after an error.
- A snippet's text is saved when typing pauses, not on every key, which kept large libraries and synced folders busy.

- A connection's extra SSH options now come before the ones xpnd adds for its credential, so yours win (ssh keeps the first value it is given): `-o PubkeyAuthentication=yes` reaches a server that wants a key and a password.
- Messages in the corner of the screen stay up longer the longer they are, and VoiceOver reads them.

### Fixed
- A snippet's input form closes when you switch to another app, which cancels the expansion: it used to stay open, take an answer and throw it away, and stop every other keyword until it was closed.
- **Send Password** goes to the tab that just opened, not to another tab of the same connection, and ends when its tab closes.
- Deleting a snippet or a connection asks first, like deleting a group or a folder that holds something: a delete can't be undone.
- A new connection now shows in the sidebar: its folder opens, as does every folder above anything you select.
- Recording a shortcut in Settings no longer swallows keys typed in other xpnd windows, such as a terminal tab.
- A Windows password could be sent to a server that skipped Network Level Authentication, without a certificate question.
- Expanding a snippet on the Mac no longer offers it to connected Windows desktops, or replaces what you copied in Windows.
- A refused Windows login says why in the password sheet, and cancelling it ends the tab with that reason instead of "cancelled". "Access denied" no longer looks like a wrong password.
- A Windows desktop on a non-Retina screen is no longer drawn at double size.
- Taking a screenshot (⌘⇧4) or using another ⌘ shortcut of macOS's in a Windows desktop no longer opens the Start menu; nor does ⌘ with a scroll.
- Importing says how many snippets or connections it added and skipped, and says so when a file holds none, instead of "Imported." every time. File errors read as sentences.

## 0.3.0 - 11-07-2026

### Added
- **Use the macOS Keychain instead of 1Password** in Settings → Password Manager, with **New Password** in the credential picker.
- A warning when a terminal's Secure Keyboard Entry hides keywords from xpnd.
- Built-in terminal tabs show when a login or sudo password is on the clipboard, with a countdown and **Clear**.
- **Passwords** setting for built-in tabs: **Copy to clipboard**, **Send on click** (⌘⇧P), or **Send automatically** at the password prompt.

### Fixed
- Passwords and expanded snippets no longer reach your other devices through Universal Clipboard.
- Switching apps or turning expansion off stops a snippet's running script, so a stuck script no longer blocks every keyword.
- Saving no longer replaces a symlinked `snippets.yaml` or `connections.yaml` with a plain file.
- A VNC username containing `:` is no longer split into a username and password.

## 0.2.1 - 11-06-2026

### Fixed
- xpnd no longer crashes while connected to a Windows desktop when that desktop shows its own mouse pointer.

### Changed
- The copyright holder is Jesse Stilwell, and the app no longer says "All rights reserved", which didn't fit the MIT license.

## 0.2.0 - 11-06-2026

### Fixed
- The mouse pointer in a Windows desktop tab is the right size with Retina on, instead of twice as big.
- A Windows desktop tab no longer covers the tab bar, so you can switch tabs while it is showing.
- The import preview lists the existing connections a Replace removes even when the file adds only folders.
- The color picker's swatches show their colors in the open menu instead of white circles.
- A folder string like `;dev` is now deleted when you pick a row from its menu, not before the menu opens, so none of it is left behind in the terminal; Esc keeps what you typed.
- With more than one 1Password account, Settings → Password Manager asks which is yours instead of guessing the first, and the status check now asks 1Password for access rather than reporting "not signed in" on a working setup.
- Settings → Password Manager has a "Use the login for sudo" switch; turn it off to stop sudo falling back to the login password, so you can have no global sudo password without clearing the login.

### Added
- xpnd checks for updates and installs them, with signed releases from updates.xpnd.dev.
- xpnd has its own app icon and menu bar symbol: a prompt with lines growing out of it.
- A folder can have an icon (terminal, PC, desktop, server rack, network, cloud, shield, home or building) in its Details, to tell Linux and Windows folders apart at a glance. It shows in the sidebar, the folder menu and the launcher; subfolders don't inherit it.
- A small green dot at the right of a sidebar row shows a connection that is connected in a tab.
- A connection open in a tab can be disconnected from its sidebar menu or its Details (Disconnect, after the usual confirmation), even while it is still connecting, and Show Session jumps to its tab.
- RDP connections: Windows desktops open as tabs beside SSH, with the domain login (`DOMAIN\user` or a separate domain) and password from 1Password, an RD Gateway, dynamic resize or a fixed size letterboxed in the tab, certificate and login prompts (asked again at once when the server rejects the login), and auto-reconnect after a lost connection. Settings → Remote Desktop and each connection's RDP options set the display, clipboard and sound. FreeRDP (Apache 2.0) is bundled.
- A Windows desktop tab shares a per-connection drop folder as drive `xpnd`; Settings → Remote Desktop and each connection's RDP options turn it on or off, and Settings → Remote Desktop clears the folders never, on disconnect or after 7 days, or right away.
- A toolbar at the top of a Windows desktop tab (point at the top edge, or ⌘⇧N) has Ctrl+Alt+Del, Win+R, full screen, display size (with "Set as this connection's default"), audio, clipboard sync, the drop folder, Reconnect, Disconnect and connection details.
- Files dropped from Finder onto a Windows desktop are pasted into the window under the pointer; dropped on the toolbar they are copied into the `xpnd` drive.
- Files and folders copied in Finder can be pasted into a Windows desktop tab.
- Snippets are typed into a Windows desktop tab as keystrokes.
- Snippets typed in Screen Sharing, VNC and RDP clients, and VMs are typed as keystrokes on the remote machine instead of pasted; Settings → General can type them everywhere.
- A “+” on each snippet group row and “New Snippet” in its right-click menu add a snippet to it; double-clicking a folder or group opens or closes it.
- Hold ⌘ while picking a connection in a folder menu, the launcher, or when double-clicking it in the window, to connect with sudo just that once, using its sudo credential, its folder's or the global one.
- Folders and connections can have a color from a small palette; a connection without one takes the nearest folder's, and the name shows in that color in the sidebar, the folder menu and the launcher.
- A built-in terminal: double-clicking a connection (or Connect) opens it as a tab on the right of the main window, and a tab can be duplicated or closed. The editor opens over the tabs as a card, and snippets expand inside tabs.
- "xpnd (built-in)" is a choice in Settings → Terminal for when no terminal is in front; typing a connection's string while a tab is focused opens a new tab.
- Settings → Terminal → Built-in terminal sets the font, size, colors, cursor, blink and scrollback.
- Closing the window or quitting asks before it terminates open terminal sessions.

- Connections to SSH and VNC servers, kept in folders and in a YAML file you can edit by hand.
- Typing a connection's activation string connects, and typing a folder's opens a numbered menu of its connections.
- A connection launcher, opened by Control-Option-Command-C, searches your connections.
- Connecting types the command into a terminal that's in front, or opens Terminal, iTerm2, Ghostty, or your own command.
- Connections can use 1Password items for the login, an SSH key, and the sudo password, set per connection, per folder, or for all of them.
- Passwords are copied concealed and cleared after 30 seconds unless you've copied something else since, and are never typed.
- Connections can jump through a typed host, or through another saved connection that uses a 1Password SSH key, add SSH options, and offer the sudo password after login.
- Import and export connections as YAML, with a preview of what will run, and of existing connections a Replace removes or re-points, before anything changes.
- The main window's sidebar search filters snippets and connections.
- A broken `connections.yaml` is flagged in the HUD and the menu bar menu, and pauses only connection strings.

### Changed
- Drag connections, folders, snippets and snippet groups in the sidebar to reorder them or move them into another folder or group; dropping under a folder puts the item in it.
- The sidebar adds folders, connections and snippet groups from a “+” beside each heading, and shows the version and a Settings button at the bottom.
- xpnd is now a Dock app with a main window for connections and snippets, and it keeps running in the menu bar when you close it.
- Snippets are edited in the main window instead of Settings.
- Settings has General, Terminal, Password Manager, and Import/Export sections.
- A broken `snippets.yaml` pauses only snippets, and the HUD says connection strings still work.

## 0.1.0 - Unreleased

### Added

- Typing a keyword in any app replaces it with its snippet's text, strictly (the whole word) or loosely (the end of what you've typed).
- Snippets can use variables for the clipboard, the date and time (with shifts and custom formats), environment variables, and other snippets.
- A snippet can ask for values when it fires, in one small form near the window you're typing in.
- If you switch to another app while a snippet's form is open or its script runs, the expansion is cancelled instead of being typed into the wrong app.
- A snippet can press keys, send a shortcut, wait, put the caret where you want it, open an app, run a macOS Shortcut, or run a script.
- Your clipboard is put back, with everything on it, after each expansion.
- A picker, opened by a shortcut you can change (Control-Option-Command-Space to start), searches snippets and inserts the one you choose.
- Settings has groups of snippets you can turn on or off, an editor with an Insert Variable menu, and general options for launching at login and turning expansion off.
- Snippets live in a YAML file you can edit by hand, and xpnd reloads it when it changes.
- Import and export snippets as YAML, choosing what happens to keywords that already exist, and confirming any imported snippet that would run a script, open an app, run a Shortcut, or send a keyboard shortcut.
- The menu bar icon turns expansion on or off, opens the picker and Settings, and offers update checks once releases are set up.
- A welcome window walks you through allowing Input Monitoring and Accessibility.
- Signed updates through Sparkle, which you can turn off in Settings.
