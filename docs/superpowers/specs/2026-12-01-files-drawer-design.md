# Files drawer for SSH tabs: browse the server, edit in your own editor

## Intent

Quick edits to text files on a server, in the editor the user already likes, without leaving the SSH tab. A drawer
beside an SSH tab shows the server's folders, starting where the tab's shell is. Opening a file downloads a private
copy and opens it in the app chosen for its extension; each save in that app uploads the file back over the server's
copy. Mostly the user's own files, with sudo for root-owned ones (`/etc/nginx/…`).

## Goals

- **The drawer.** A Files button in the tab bar (only on an SSH tab whose login is up, `host.uploadSocket != nil`)
  and View → Show/Hide Files open a panel on the right of the terminal. Each tab keeps its own open/shut state and
  folder. The terminal stays usable beside it.
- **Where it starts.** On first open, and from a "Go to shell's folder" button, the drawer asks the server, quietly,
  which folder the tab's interactive shell is in (see "Shell folder" below). When that can't be learned, it opens the
  tab's last browsed folder, else the home folder.
- **Browsing.** A tree: double-click (or Return) on a folder enters it, a disclosure triangle expands it in place, ".."
  goes up, and a path field at the top accepts a typed path. Refresh button. Symlinks show as what they point to.
  Hidden files show, dimmed.
- **Opening.** Double-click on a file opens it with its app (below). Right-click: Open, Open With ▸ (the Mac's apps
  for that type, then Other…), Always Open “.ext” Files With ▸, Download… (save panel), Copy Path, Rename…, Delete…
  (confirmed), New Folder…, Upload Files Here…, Refresh. A Finder drop on a folder row (or the list's background)
  uploads there.
- **Edit and save back.** The opened copy is watched. Every save uploads it over the server's file and shows
  "Saved nginx.conf to web1" in the tab's existing upload notice. A failed upload shows why, with Retry; the local
  copy is never deleted while it holds an edit that hasn't reached the server.
- **Changed on the server.** Before each upload the server file's size and modification time are compared with what
  they were when it was downloaded (or last uploaded). If they differ, ask: Overwrite, or Keep Mine Here (no
  upload; reveal the local copy in Finder).
- **Sudo.** A "Browse as root" switch in the drawer's header reopens the drawer's file session through `sudo` on the
  server. A save that fails with permission denied offers "Save as root?", which does the same for that file.
  Works whether the server's sudo asks for a password or not.
- **Settings.** A new Settings section, Files: "Show Files for SSH tabs" (on by default); "Open files with": a
  default editor (initially the Mac's default app for plain text) and a list of extension → app rules, editable here
  and filled by "Always Open … With" from the drawer. Files with no extension use a "no extension" rule, else the
  default editor.

## Non-goals

- Merging, version history, or a diff when the server copy changed: the question above is the whole conflict story.
- Editing binary files specially. Any file can be opened; a binary one just round-trips like text.
- RDP tabs, local shell tabs that aren't running a connection, and external terminals.
- Making xpnd the system's default terminal (ssh:// links, .command files, a Finder service): a separate, later PR.
- Replacing Upload File… or its `scp` path; it stays as is.
- Browsing as another user than the login or root.

## Anti-goals (failure even if it works)

- A save that silently leaves the server file truncated, owned by the wrong user, or with different permissions,
  ACLs or security labels.
- A save that reaches a different server than the file came from.
- Typing anything into the user's shell to learn its folder.
- A second login, or any connection that doesn't ride the tab's own socket.
- A password in a log, a fixture, the clipboard, or a file.
- A server-sent name or path that can escape the edit folder on the Mac, or reach a shell on either side.

## Constraints (from the project's rules)

- Every server conversation goes over the tab's connection-sharing socket and nothing else, like `SSHUpload`:
  `/usr/bin/ssh -F /dev/null -o ControlMaster=no -o ControlPath=<socket> -o BatchMode=yes -T`, placeholder host
  `xpnd`. With the master gone it fails; it never logs in itself.
- Processes get argv. The two remote commands (the sudo SFTP server and the shell-folder lookup) are fixed strings
  in the source, with no file name, path, or user value in them.
- Server values reaching the Mac are untrusted: every SFTP length is bounded before allocating, names with `/`, NUL,
  or control characters are refused for local use, and local file names pass through a sanitiser like
  `RDPDropFolder.safeName`.
- The sudo password is a new exception to "passwords are copied, never typed": it goes from the provider into the
  sudo SFTP process's stdin, only after sudo's own prompt appears, and xpnd's copy is zeroed after. CLAUDE.md's
  Rules gain this line and the SFTP-over-socket line in the same PR.
- `make test` stays green; `CHANGELOG.md`, `README.md`, `docs/DEVELOPMENT.md` and CLAUDE.md are updated in the PR; a
  follow-up PR to the website adds the feature.

## Approaches

- **Own SFTP client over the socket (picked).** xpnd speaks SFTP version 3 to the server's `sftp-server` through an
  `ssh -s xpnd sftp` child (pipes), one long-lived session per drawer and mode. Exact names, sizes, permissions and
  times; sudo with a password works because xpnd controls the pipe. Cost: a protocol client and its tests.
- `/usr/bin/sftp` in batch mode, one run per action (rejected by the user): least code, but listings are parsed from
  text, times are to the minute, and sudo only works without a password.
- Rejected outright: sshfs/macFUSE (system extension, its own login), libssh2 (its own login, new dependency), and
  `ls`/`cat` through the server's shell (the shell reads file names; `ls` differs per system).

Layout: a drawer beside the terminal (picked) over a Files switch in the sidebar (hidden in mouse-over mode) and a
separate Files tab (loses the shell).

## How it works (decided)

### SFTP session

- Transport: a `Process` running ssh as above, with `-s` and `sftp` (user mode), stdin/stdout pipes, stderr kept
  (bounded) for error text. One request in flight at a time is enough; requests carry ids anyway.
- Packets used: INIT/VERSION, REALPATH, STAT/LSTAT, OPENDIR/READDIR/CLOSE, OPEN/READ/WRITE/CLOSE, FSTAT, MKDIR,
  REMOVE, RMDIR, RENAME.
- Folder reach (my call): Delete removes files and empty folders only (a non-empty folder says so); Download… and
  Open take files only; a Finder drop of a folder onto the drawer is refused with a pointer to Upload File…, whose
  `scp -r` already handles folders.
- Bounds: a packet over 256 KiB is a protocol error that ends the session; reads and writes go in 32 KiB chunks.
- Tests run the client against the Mac's own `/usr/libexec/sftp-server` as the child (no ssh), in a temporary folder,
  plus byte-level tests of encoding and of malformed or oversized replies.

### Root mode

- The child runs ssh with a fixed remote command instead of `-s`: `sudo -k -S -p <unique prompt> /bin/sh -c '<fixed
  script>'`, where the script finds `sftp-server` at the usual paths (`/usr/lib/openssh/sftp-server`,
  `/usr/libexec/openssh/sftp-server`, `/usr/libexec/sftp-server`, `/usr/lib/ssh/sftp-server`), writes a fixed marker
  line to stdout, then `exec`s it.
- xpnd reads stderr: if the unique prompt appears, it fetches the connection's sudo credential
  (`ConnectionLibrary.sudoCredential(for:)`, which falls back to the login) and writes it plus a newline. It waits for
  the marker on stdout before sending INIT. If sudo needs no password, the marker simply comes first.
- A second prompt, "incorrect password" on stderr, `requiretty`, or no marker within 15 s of the password going in
  (the clock doesn't run while the provider waits for Touch ID or 1Password): end the child and say why in the drawer. No credential set: "No sudo password set for web1", same wording as today.
- No `-t`: without a terminal, sudo's `use_pty` doesn't apply and the binary protocol isn't mangled.

### Saving back to the server

- Always in place (my call): OPEN the existing file with WRITE|TRUNC and write it. That keeps everything SFTP v3
  can't see and a rename would lose: owner, mode, ACLs, SELinux labels, xattrs, hard links, and a symlink stays a
  link (the write follows it). It's what `sudoedit` and vim do for such files. The cost is a short window where a
  dropped connection leaves the server file incomplete: then the notice says so plainly, the local copy stays, and
  Retry rewrites it. No temporary files are left on the server.
- After an upload, the stored size and time are refreshed from FSTAT, so the next save's conflict check is against
  xpnd's own write.

### Connections run in a shell tab (user's call: included)

- "Open connections in the terminal you're using" is on by default, so many SSH sessions are ssh runs inside a local
  shell tab (`TerminalSessions.runInSelectedShell`), whose `connectionID` is nil. The drawer covers them too.
- Each such run gets its own identity: the connection it was started for, and a fresh socket path (today
  `GhosttyTerminalHost.controlSocket` is one path for the host's life, so a later ssh to another server would reuse
  it). The tab records the run's connection while that ssh is what's running.
- When that ssh ends, its socket goes, and with it the drawer's file sessions; the drawer shows the shell tab as
  having no connection. Copies opened during that run keep their connection, so their saves wait until the same
  connection is live again (below), never going out over whatever the tab runs next.
- A shell tab whose ssh wasn't started by xpnd (typed by hand) has no socket and gets no drawer.

### Who owns an open file (my call)

- An opened copy belongs to the connection and server path it came from, not to the tab. A save goes through a live
  file session for that connection: the tab it came from while its ssh is up, else another live tab of the same
  connection (a Reconnect's replacement). With none, the save waits with "Not uploaded: web1 isn't connected" and
  Retry; the next save or Retry after a reconnect uploads.
- The edit folder is `edit/<connection id>/<random>/<name>`. Closing the last tab of a connection with a copy whose
  latest save hasn't uploaded asks first; otherwise copies are deleted when the connection's last tab closes.

### Local copies and watching

- Copies live in `<Application Support>/xpnd/edit/<connection id>/<random>/<sanitised name>`, folders mode 0700, like
  `RDPDropFolder`. One random folder per opened file, so two files with one name don't collide.
- Watched per file with a dispatch source on its folder (editors save by replace), debounced about 300 ms, uploading
  only when the content's hash changed.
- Quitting with copies whose last save hasn't uploaded asks first. At launch, edit folders left by a crash are
  deleted after 7 days, like the drop folder's cleanup.
- Opening uses `NSWorkspace.open(_:withApplicationAt:)`; the Open With list comes from
  `NSWorkspace.urlsForApplications(toOpen:)`.

### Shell folder (Linux)

- A fixed, read-only command over the socket (`ssh … xpnd -- /bin/sh -c '<fixed script>'`): it walks up from its own
  process to the per-connection `sshd` process, takes that process's other children that have a terminal, follows
  each down to its deepest descendant whose `/proc/<pid>/cwd` the user can read, and prints that path (NUL-ended).
- No `/proc`, no answer, or a folder the drawer can't list: fall back (last folder, else home). After `sudo -i` the
  root shell's folder isn't readable, so it shows the user shell's folder before sudo.
- Verified by hand against a Linux server (it can't be unit tested here); the PR body lists the checks.

## Settings and storage

- `AppSettings.files`: a Codable struct in UserDefaults like `builtInTerminal`: `enabled` (true), `defaultEditor`
  (bundle id, nil = the Mac's default), `rules` (`[extension: bundle id]`, lower-cased extension, `""` for none).
- Bundle ids, not paths, so a moved app still matches; a rule whose app is gone falls back to the default editor and
  shows as missing in Settings.

## Left to the builder (marked as my calls)

- The drawer's width (resizable, remembered app-wide) and its keyboard shortcut, checked against the terminal's
  hidden shortcuts and libghostty's keymap.
- Sorting (folders first, then by name, case-insensitive) and whether ".." is a row or a button.
- An opened-file size cap: warn above 10 MB before downloading.
- Exact wording of notices, following the existing upload notice's style.
- How the drawer's SFTP session is torn down: on drawer close after a short idle, on tab close, and when the socket
  goes away.
