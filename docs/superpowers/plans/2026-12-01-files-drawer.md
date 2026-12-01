# Files Drawer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A drawer beside an SSH tab (or a shell tab running an xpnd connection) that browses the server over the
tab's own socket, and opens files in a chosen Mac app, uploading each save back over the server's file.

**Architecture:** An SFTP v3 client written in Swift talks to the server's `sftp-server` through an
`ssh -S <socket>` child process (or `sudo … sftp-server` for root). Each tab has a `FilesDrawerModel`. One app-wide
`RemoteEditing` owns opened copies, watches them, and routes each save to a live socket for the same connection.

**Tech Stack:** Swift 6, SwiftUI + AppKit, Foundation `Process`, CryptoKit (SHA-256), Swift Testing. No new
dependencies.

**Spec:** `docs/superpowers/specs/2026-12-01-files-drawer-design.md`

## Global Constraints

- Every server process is `/usr/bin/ssh -F /dev/null -o ControlMaster=no -o ControlPath=<socket> -o BatchMode=yes -T`,
  placeholder host `xpnd`. No other login path, ever.
- Processes get argv. The remote commands are the fixed strings `SFTPLaunch.rootCommand` and
  `SFTPLaunch.shellFolderCommand`, with no file name, path, or user value inside them.
- An SFTP packet over 256 KiB (262144 bytes) ends the session as a protocol error. Reads and writes go in 32 KiB
  (32768-byte) chunks.
- The sudo password goes only into the root process's stdin, only after `SFTPLaunch.sudoPrompt` appears on its stderr.
  It is never logged, copied, or written to a file, and the bytes are zeroed after the write.
- Saves write in place (`OPEN` with WRITE|TRUNC, no CREAT), never via temp+rename.
- Local copies: `<Application Support>/xpnd/edit/<connection id>/<random>/<safe name>`, folders mode 0700. Launch
  cleanup after 7 days.
- Warn before downloading a file over 10 MB (10_000_000 bytes).
- Never log file contents, passwords, or the typing buffer (CLAUDE.md Rules). Logs may name a connection and an
  outcome, never a remote path's contents.
- Swift files are written with the Write tool. `#expect` can't wrap a mutating call. Tests wait with `Task.sleep`,
  never `RunLoop.main.run`, and timeouts sit far from what they measure (CLAUDE.md, Tests).
- One commit per task, Conventional Commits, on `feature/files-drawer`. `make test` passes at every commit.

## Review Focus

1. **Awkward names**: spaces, unicode, a leading `-`, a newline or `/` in a server-sent name. They browse and
   round-trip through SFTP as bytes. A name that can't be made safe locally can't be opened. Tests: Task 2
   `oddNamesRoundTrip`, Task 6 `unsafeNamesAreSanitised`.
2. **Editors save by replacing the file** (new inode, as BBEdit, VS Code, and TextEdit do). The watcher must keep
   firing after a replace. Test: Task 6 `watcherSurvivesAtomicReplace`.
3. **The server file is deleted or renamed while open.** A save must not recreate it somewhere surprising: it fails
   with "no longer exists" and keeps the copy. Test: Task 7 `saveToVanishedFileKeepsCopy`.
4. **ssh ends in a shell tab while the drawer is open, then another connection runs there.** The drawer and the old
   copies must not reach the new server. Tests: Task 4 `newRunGetsNewSocketAndConnection`, Task 7
   `saveWaitsWhenConnectionGone`.
5. **sudo misbehaves**: a wrong password, `requiretty`, no `sftp-server`, or a slow 1Password approval. Each must
   fail with a reason, never hang or send the password twice. Tests: Task 3 `wrongPasswordFails`,
   `noPromptNeedsNoPassword`, `missingServerFails`.

---

### Task 1: SFTP packet encoding and framing

**Files:**
- Create: `Sources/xpnd/Files/SFTPPacket.swift`
- Test: `Tests/xpndTests/SFTPPacketTests.swift`

**Interfaces:**
- Produces:
  - `struct SFTPAttributes: Equatable, Sendable { var size: UInt64?; var uid: UInt32?; var gid: UInt32?; var permissions: UInt32?; var mtime: UInt32?; var isDirectory: Bool; var isSymlink: Bool }`.
    The last two are computed from `permissions & 0o170000` (0o040000 is a directory, 0o120000 a symlink).
  - `struct SFTPEntry: Equatable, Sendable { let name: String; let attributes: SFTPAttributes }`
  - `enum SFTPError: Error, Equatable { case status(code: UInt32, message: String); case protocolError(String); case closed(String) }`.
    `closed` carries stderr's last line.
  - `enum SFTPStatus { static let ok: UInt32 = 0, eof = 1, noSuchFile = 2, permissionDenied = 3, failure = 4 }`
  - `enum SFTPOpenFlag { static let read: UInt32 = 0x1, write = 0x2, create = 0x8, truncate = 0x10, exclusive = 0x20 }`
  - `enum SFTPRequest { case initialize; case realpath(String); case stat(String); case lstat(String); case opendir(String); case readdir(Data); case open(String, flags: UInt32); case read(Data, offset: UInt64, length: UInt32); case write(Data, offset: UInt64, bytes: Data); case close(Data); case fstat(Data); case mkdir(String); case remove(String); case rmdir(String); case rename(String, String) }`,
    with `func encoded(id: UInt32) -> Data`. The result is length-prefixed. INIT carries version 3 and no id.
  - `enum SFTPReply: Equatable { case version(UInt32); case status(id: UInt32, code: UInt32, message: String); case handle(id: UInt32, Data); case data(id: UInt32, Data); case name(id: UInt32, [SFTPEntry]); case attrs(id: UInt32, SFTPAttributes) }`
  - `struct SFTPFramer { static let maxPacket = 262_144; mutating func append(_ bytes: Data) throws(SFTPError) -> [SFTPReply] }`

Packet types: INIT 1, VERSION 2, OPEN 3, CLOSE 4, READ 5, WRITE 6, LSTAT 7, FSTAT 8, OPENDIR 11, READDIR 12,
REMOVE 13, MKDIR 14, RMDIR 15, REALPATH 16, STAT 17, RENAME 18, STATUS 101, HANDLE 102, DATA 103, NAME 104,
ATTRS 105. Attribute flags: SIZE 0x1, UIDGID 0x2, PERMISSIONS 0x4, ACMODTIME 0x8, EXTENDED 0x80000000 (skip the
pairs). Integers are big-endian. Strings are uint32 length plus bytes. MKDIR and OPEN send empty attributes
(flags 0). An unknown reply type is a `protocolError`. So is a non-UTF-8 name: list it with `String(decoding:)`,
but Task 2 marks it unusable.

- [x] **Step 1: Write the failing tests**
  - `initEncodesVersion3`: `SFTPRequest.initialize.encoded(id: 0) == Data([0,0,0,5, 1, 0,0,0,3])`.
  - `openEncodesPathFlagsAndEmptyAttrs`: `.open("/a b", flags: SFTPOpenFlag.write | SFTPOpenFlag.truncate).encoded(id: 7)`
    equals the bytes `len, 3, 0,0,0,7, 0,0,0,4, "/a b", 0,0,0,0x12, 0,0,0,0`.
  - `framerSplitsAndJoins`: feed a STATUS and a HANDLE packet in 3 arbitrary chunks. You get one reply after the
    chunk that completes each.
  - `framerRefusesOversizedPacket`: a length prefix of 262_145 throws `.protocolError`.
  - `nameReplyDecodesAttributes`: a NAME with two entries (one directory 0o040755 with size and mtime, one symlink
    0o120777) decodes to the expected `SFTPEntry`s, and `isDirectory`/`isSymlink` are right.
  - `truncatedFieldsThrow`: a NAME whose count says 5 but holds 1 entry throws, and never crashes or allocates the
    count.
- [x] **Step 2: Run `swift test --filter SFTPPacketTests`.** Expected: FAIL (types undefined).
- [x] **Step 3: Implement the types in `SFTPPacket.swift`.** A small `ByteReader` over `Data`, with bounds-checked
  `uint32()`, `uint64()` and `string()`. It throws `.protocolError("truncated")`. Check every length against the
  remaining bytes before slicing.
- [x] **Step 4: Run `swift test --filter SFTPPacketTests`.** Expected: PASS.
- [x] **Step 5: Commit.** `feat(files): sftp v3 packet encoding and framing`

### Task 2: SFTP client and process transport

**Files:**
- Create: `Sources/xpnd/Files/SFTPClient.swift`
- Test: `Tests/xpndTests/SFTPClientTests.swift`

**Interfaces:**
- Consumes: Task 1's types.
- Produces:
  - `protocol SFTPTransport: AnyObject, Sendable { func write(_ data: Data) async throws(SFTPError); func read() async throws(SFTPError) -> Data; func close() }`.
    `read` returns empty `Data` at EOF.
  - `final class SFTPProcess: SFTPTransport, @unchecked Sendable`, with
    `init(executable: URL, arguments: [String]) throws(SFTPError)` and
    `var stderrTail: String { get }` (the last 4 KiB). It also has `func readStderr() async -> Data` (empty at EOF)
    for Task 3's handshake, and `func readStdout() async -> Data` (the raw stdout, before framing).
  - `protocol RemoteFiles: AnyObject, Sendable`, with `realpath(_:) -> String`, `list(_:) -> [SFTPEntry]` (no `.` or
    `..`; a symlink entry's attributes come from `stat` of its target, keeping `isSymlink` from `lstat`),
    `stat(_:) -> SFTPAttributes`, `download(_ path: String, to: URL) -> SFTPAttributes`,
    `overwrite(_ path: String, from: URL) -> SFTPAttributes` (OPEN with WRITE|TRUNC, no CREAT; write; FSTAT; CLOSE),
    `create(_ path: String, from: URL)` (WRITE|CREAT|TRUNC, for uploads), `makeFolder(_:)`, `remove(_:)`,
    `removeFolder(_:)`, `rename(_:to:)` and `close()`. Each is `async throws(SFTPError)`.
  - `actor SFTPClient: RemoteFiles`, with `init(transport: any SFTPTransport, pending: Data = Data()) async throws(SFTPError)`.
    The init sends INIT and expects VERSION 3. `pending` is stdout bytes already read past the ready marker.

One request in flight at a time (an actor-serialized `request(_:) -> SFTPReply` with incrementing ids). A reply id
that doesn't match is a `protocolError`. A transport EOF becomes `.closed(stderrTail)`. `download` writes to the
URL, which must not exist yet: create it 0600.

- [x] **Step 1: Write the failing tests.** They run against the Mac's server: `SFTPProcess(executable: URL(filePath: "/usr/libexec/sftp-server"), arguments: [])`,
  with `FileManager` temp folders.
  - `listsFolderWithoutDots`: make `a.txt` and folder `d`. `list(tmp)` names are exactly `["a.txt", "d"]` in any
    order, and `d` is a directory.
  - `downloadThenOverwriteKeepsMode`: chmod `a.txt` to 0o640. Download it, change the local copy, and overwrite. The
    server file has the new bytes and still has mode 0o640. The returned `size` equals the new length.
  - `overwriteOfMissingFileFails`: `overwrite(tmp + "/gone", …)` throws `.status(code: SFTPStatus.noSuchFile, …)`,
    and no file `gone` exists afterwards.
  - `oddNamesRoundTrip`: the names `"my file.txt"`, `"ünï.conf"` and `"-rf"` are listed, downloaded and
    overwritten correctly.
  - `largeFileChunks`: a 200 KB file downloads byte-identical.
  - `serverExitBecomesClosed`: closing the transport mid-session makes the next call throw `.closed`.
- [x] **Step 2: Run `swift test --filter SFTPClientTests`.** Expected: FAIL.
- [x] **Step 3: Implement `SFTPProcess` and `SFTPClient`.** Read with a `Pipe`'s `fileHandleForReading` on a
  background thread feeding an `AsyncStream<Data>`. Terminate the process in `close()` and in `deinit`.
- [x] **Step 4: Run `swift test --filter SFTPClientTests`.** Expected: PASS.
- [x] **Step 5: Commit.** `feat(files): sftp client over a child process`

### Task 3: Launch commands, sudo handshake, shell folder lookup

**Files:**
- Create: `Sources/xpnd/Files/SFTPLaunch.swift`
- Test: `Tests/xpndTests/SFTPLaunchTests.swift`

**Interfaces:**
- Consumes: `SFTPProcess`, `SFTPClient`, `RemoteFiles`.
- Produces:
  - `enum SFTPLaunch`, with these members:
    - `static let ssh = URL(filePath: "/usr/bin/ssh")`
    - `static func base(socket: String) -> [String]` returns
      `["-F", "/dev/null", "-o", "ControlMaster=no", "-o", "ControlPath=" + socket, "-o", "BatchMode=yes", "-T"]`
    - `static func userArguments(socket:) -> [String]` returns `base + ["-s", "xpnd", "sftp"]`
    - `static func rootArguments(socket:) -> [String]` returns `base + ["--", "xpnd", rootCommand]` (`--` before the host, so ssh parses nothing after it)
    - `static func shellFolderArguments(socket:) -> [String]` returns `base + ["--", "xpnd", shellFolderCommand]`
    - `static let sudoPrompt = "xpnd-sudo-prompt:"` and `static let readyMarker = "xpnd-sftp-ready\n"`
    - `static func shellFolder(from output: Data) -> String?` returns the first NUL-ended field when it starts with
      `/` and has no control characters, else nil.
  - `struct SudoHandshake`, with
    `enum Step: Equatable { case waiting, sendPassword, ready(pending: Data), failed(String) }`,
    `mutating func stderr(_ bytes: Data) -> Step` and `mutating func stdout(_ bytes: Data) -> Step`.
    A second prompt fails with "The sudo password was refused." `requiretty` in stderr fails with "This server's
    sudo needs a terminal." `xpnd: no sftp-server` fails with "No sftp-server on the server."
  - `enum SFTPConnector { static func connect(executable: URL, arguments: [String], asRoot: Bool, password: @Sendable () async -> String?, readyTimeout: Duration = .seconds(15)) async throws(SFTPError) -> SFTPClient }`.
    For root it runs the handshake. It asks `password()` only on `.sendPassword`, and a nil password fails with
    "No sudo password set". It writes the password and `\n`, then zeroes its `[UInt8]` copy. The 15 s starts after
    the write (or at launch when no prompt comes). On a timeout it closes and throws `.closed("sudo didn't finish
    starting the file server.")`.

The fixed commands (algorithms the signatures don't determine). Copy them exactly:

```swift
static let rootCommand = #"sudo -k -S -p 'xpnd-sudo-prompt:' /bin/sh -c 'for p in /usr/lib/openssh/sftp-server /usr/libexec/openssh/sftp-server /usr/libexec/sftp-server /usr/lib/ssh/sftp-server; do if [ -x "$p" ]; then printf "xpnd-sftp-ready\n"; exec "$p"; fi; done; echo "xpnd: no sftp-server" >&2; exit 127'"#

static let shellFolderCommand = #"/bin/sh -c 'p=$$; while [ "$p" -gt 1 ]; do case "$(cat /proc/$p/comm 2>/dev/null)" in sshd*) break;; esac; p=$(ps -o ppid= -p "$p" | tr -d " "); [ -n "$p" ] || exit 0; done; [ "$p" -gt 1 ] || exit 0; for s in $(ps -o pid=,tty= --ppid "$p" | awk "\$2 != \"?\" {print \$1}"); do best=$(readlink "/proc/$s/cwd" 2>/dev/null); c=$s; while c=$(ps -o pid= --ppid "$c" | head -n 1 | tr -d " "); [ -n "$c" ]; do d=$(readlink "/proc/$c/cwd" 2>/dev/null) && best=$d; done; [ -n "$best" ] && printf "%s\0" "$best"; done'"#
```

- [x] **Step 1: Write the failing tests.**
  - `argumentsRideTheSocketOnly`: `userArguments(socket: "/tmp/s")` equals the exact array above. `rootArguments`
    ends with `["--", "xpnd", SFTPLaunch.rootCommand]`.
  - `fixedCommandsHoldNoInput`: for two different sockets, the last argument of `rootArguments` and
    `shellFolderArguments` is identical to `rootCommand` / `shellFolderCommand` (nothing is spliced in);
    `rootCommand` contains `sudoPrompt` and `shellFolderCommand` contains `/proc/`.
  - `shellFolderParsing`: `"/etc/nginx\0/home/me\0"` gives `/etc/nginx`. `"relative\0"`, `""` and
    `"/a\u{1b}b\0"` give nil.
  - Handshake unit tests: a prompt then the marker gives `.sendPassword` then `.ready(pending:)`, carrying bytes
    after the marker. The marker alone gives `.ready` (`noPromptNeedsNoPassword`). Two prompts give `.failed`
    (`wrongPasswordFails`). `xpnd: no sftp-server` gives `.failed` (`missingServerFails`).
  - Connector integration, with `/bin/sh` standing in for ssh+sudo, `asRoot: true` and the arguments
    `["-c", #"printf 'xpnd-sudo-prompt:' >&2; read pw; [ "$pw" = secret ] && printf 'xpnd-sftp-ready\n' && exec /usr/libexec/sftp-server; printf 'xpnd-sudo-prompt:' >&2; sleep 5"#]`:
    - `connectsWithPassword`: the password `"secret"` gives a client whose `realpath(".")` is non-empty.
    - `connectRefusesWrongPassword`: `"nope"` throws `.closed("The sudo password was refused.")`, with
      `password()` called once.
    - `connectTimesOut`: `readyTimeout: .milliseconds(300)` with a script that never prints throws within 30 s.
- [x] **Step 2: Run `swift test --filter SFTPLaunchTests`.** Expected: FAIL.
- [x] **Step 3: Implement `SFTPLaunch`, `SudoHandshake` and `SFTPConnector`.**
- [x] **Step 4: Run `swift test --filter SFTPLaunchTests`.** Expected: PASS.
- [x] **Step 5: Commit.** `feat(files): sudo and shell-folder launch over the tab's socket`

### Task 4: Each ssh run in a shell tab gets its own socket and connection

**Files:**
- Modify: `Sources/xpnd/Terminal/GhosttyTerminalHost.swift`. `controlSocket` becomes `private var`. A local host's
  `sharing(_:)` mints a fresh `SSHUpload.socketPath()` per call. An ssh tab keeps one.
- Modify: `Sources/xpnd/Terminal/TerminalSession.swift`. `runInSelectedShell(_:for:)`, and the session fields below.
- Modify: `Sources/xpnd/Main/MainWindowController.swift:123`, to pass `connection.id`.
- Test: `Tests/xpndTests/TerminalSessionsTests.swift` and `Tests/xpndTests/GhosttyTerminalHostTests.swift`

**Interfaces:**
- Produces:
  - `TerminalSessions.runInSelectedShell(_ command: SSHCommand, for connection: Connection.ID) -> TerminalSession.ID?`.
    It records `runConnectionID` on success.
  - `TerminalSession.runConnectionID: Connection.ID?`
  - `TerminalSession.filesConnectionID: Connection.ID?` is `connectionID ?? runConnectionID`, and nil unless
    `kind == .terminal && host.uploadSocket != nil`.
  - `TerminalSessions.fileSocket(for connection: Connection.ID, preferring: TerminalSession.ID?) -> String?`. It
    returns the preferred session's socket when its `filesConnectionID` matches, else any live match.

- [x] **Step 1: Write the failing tests.** Give `FakeHost` a settable `uploadSocket` and a `sharing` that records the
  socket it minted.
  - `newRunGetsNewSocketAndConnection`: two `runInSelectedShell` calls for connections A and B (taking lines) give
    `filesConnectionID == B`. `fileSocket(for: A, …)` is nil.
  - `filesConnectionNeedsLiveSocket`: an ssh tab with `uploadSocket = nil` has `filesConnectionID == nil`.
  - In `GhosttyTerminalHostTests`, `localSharingMintsFreshSocket`: two `sharing` calls on a local host return
    different `-S` paths. This needs the host's socket minting factored into a testable static,
    `static func nextSocket(isLocal: Bool, current: String?) -> String?`.
- [x] **Step 2: Run `swift test --filter TerminalSessionsTests` and `--filter GhosttyTerminalHostTests`.** Expected: FAIL.
- [x] **Step 3: Implement.** Update the one caller in `MainWindowController.openTab`.
- [x] **Step 4: Run `make test`.** Expected: all pass.
- [x] **Step 5: Commit.** `feat(terminal): each connection run in a shell tab gets its own socket`

### Task 5: Files settings and its Settings pane

**Files:**
- Create: `Sources/xpnd/Files/FilesSettings.swift`
- Create: `Sources/xpnd/Settings/FilesSettingsView.swift`
- Modify: `Sources/xpnd/App/AppSettings.swift` (a `files` key and property, like `builtInTerminal`)
- Modify: `Sources/xpnd/Settings/SettingsWindow.swift` (a `.files` case: title "Files", symbol `folder.fill`, tint
  `.teal`, subtitle "The Files drawer on SSH tabs, and which apps open which files.")
- Test: `Tests/xpndTests/FilesSettingsTests.swift`

**Interfaces:**
- Produces:
  - `struct FilesSettings: Codable, Equatable, Sendable { var enabled = true; var defaultEditor: String?; var rules: [String: String] = [:] }`.
    The values are bundle ids.
  - `static func ruleKey(for fileName: String) -> String` returns the lower-cased extension, `""` for none, and
    `""` for a dotfile like `.bashrc`.
  - `func editor(for fileName: String) -> String?` checks the rule, then `defaultEditor`. nil means the Mac's
    default for plain text.
  - `AppSettings.files: FilesSettings`, decoded with `decodeIfPresent` defaults so older defaults load.
- [x] **Step 1: Write the failing tests.**
  - `ruleKeys`: `nginx.conf` gives `"conf"`, `README.MD` gives `"md"`, `Dockerfile` gives `""`, `.bashrc` gives
    `""`, `a.tar.gz` gives `"gz"`.
  - `editorPrefersRule`: with rules `["conf": "com.barebones.bbedit"]` and default `"com.microsoft.VSCode"`,
    `x.conf` gives BBEdit and `x.yml` gives VS Code.
  - `decodesOldDefaults`: `{}` decodes to `enabled == true` with empty rules. In `AppSettingsTests`, `files`
    round-trips through UserDefaults.
- [x] **Step 2: Run `swift test --filter FilesSettingsTests`.** Expected: FAIL.
- [x] **Step 3: Implement the struct, the `AppSettings` property, and the pane.** The pane has a Toggle "Show Files
  for SSH tabs" and a "Default editor" row, with Choose… (an `NSOpenPanel` on `/Applications` for `.application`,
  storing `Bundle(url:)?.bundleIdentifier`) and Reset. It also has a rules list (extension, app name and icon via
  `NSWorkspace.urlForApplication(withBundleIdentifier:)`, marked "missing" when nil) with remove.
- [x] **Step 4: Run `make test`.** Expected: PASS.
- [x] **Step 5: Commit.** `feat(settings): files section with per-extension editors`

### Task 6: Edit copies folder and save watcher

**Files:**
- Create: `Sources/xpnd/Files/EditFolder.swift`
- Test: `Tests/xpndTests/EditFolderTests.swift`

**Interfaces:**
- Produces:
  - `enum EditFolder`, with these members:
    - `static func root() -> URL` (Application Support/xpnd/edit)
    - `static func newCopyURL(connectionID: Connection.ID, remoteName: String, root: URL) throws -> URL`. It makes
      `<root>/<id>/<UUID>/` at 0700 and returns `<that>/<safe name>`. The name comes from
      `RDPDropFolder.safeName(_:existing: [])`, and an empty result becomes `"file"`.
    - `static func clear(connectionID:root:)`
    - `static func cleanUp(root:now:)` removes connection folders whose newest content is older than 7 days.
  - `final class SaveWatcher`, with `init(file: URL, debounce: Duration = .milliseconds(300), onSave: @escaping @MainActor () -> Void)`.
    It watches the file's folder with `DispatchSource.makeFileSystemObjectSource(.write)`, debounced, and its
    `cancel()` stops it.
- [x] **Step 1: Write the failing tests.**
  - `copyFolderIsPrivate`: the made folder has POSIX permissions 0o700 and the file URL is inside root.
  - `unsafeNamesAreSanitised`: `"../x"`, `"a/b"` and `"\u{7}bell"` all give a last component without `/` or
    control characters, and the URL stays under root.
  - `cleanUpKeepsRecent`: a folder 8 days old is removed and one 1 day old is kept. Set modification dates with
    `setAttributes`.
  - `watcherSurvivesAtomicReplace`: write, then replace via a temp file and `replaceItemAt`, twice, about 1 s
    apart. `onSave` fires at least twice within 30 s.
- [x] **Step 2: Run `swift test --filter EditFolderTests`.** Expected: FAIL.
- [x] **Step 3: Implement.** Call `cleanUp` once at launch from `AppDelegate`, where `RDPDropFolder`'s launch cleanup
  runs.
- [x] **Step 4: Run `swift test --filter EditFolderTests`.** Expected: PASS.
- [x] **Step 5: Commit.** `feat(files): private edit copies and a save watcher`

### Task 7: RemoteEditing: open, upload on save, conflicts, routing

**Files:**
- Create: `Sources/xpnd/Files/RemoteEditing.swift`
- Modify: `Sources/xpnd/Connections/ConnectionService.swift` (add
  `func sudoPassword(for id: Connection.ID) async -> String?`, using `library.sudoCredential(for:)` and the existing
  `fetchPassword`)
- Test: `Tests/xpndTests/RemoteEditingTests.swift`

**Interfaces:**
- Consumes: `RemoteFiles`, `EditFolder`, `SaveWatcher`, `SFTPAttributes`, `SFTPStatus`.
- Produces:
  - `@MainActor @Observable final class RemoteEditing`, with
    `init(files: @escaping @MainActor (Connection.ID, Bool) async throws(SFTPError) -> any RemoteFiles, confirmOverwrite: @escaping @MainActor (EditedFile) async -> Bool, notify: @escaping @MainActor (Connection.ID, EditNotice) -> Void, openApp: @escaping @MainActor (URL, String?) -> Void, root: URL = EditFolder.root())`.
    `files` throws `.closed("not connected")` when no live socket exists.
  - `struct EditedFile: Identifiable, Equatable { let id: UUID; let connectionID: Connection.ID; let connectionName: String; let remotePath: String; var asRoot: Bool; let localURL: URL; var baseline: SFTPAttributes; var uploadedHash: Data }`
  - `enum EditNotice: Equatable { case saved(String); case waiting(String, file: UUID); case failed(String, file: UUID, offerRoot: Bool) }`
  - `func open(_ remotePath: String, connectionID:, connectionName:, asRoot: Bool, editor: String?) async throws(SFTPError)`
  - `func saved(_ id: UUID) async` (the watcher calls this)
  - `func retry(_ id: UUID, asRoot: Bool? = nil) async`
  - `func hasUnsent(_ connectionID: Connection.ID) -> Bool`
  - `func discard(_ connectionID: Connection.ID)`, which cancels the watchers and `EditFolder.clear`s

Rules: hash with SHA-256. An unchanged hash means no upload. Before uploading, `stat` the path. When `size` or `mtime`
differ from `baseline`, call `confirmOverwrite`, and on false notify `.failed("Not saved: <name> changed on
<server>", …)`. After an upload the baseline becomes the overwrite's returned attributes and `uploadedHash` the new
hash. A permission-denied status gives `offerRoot: true` when `!asRoot`. `noSuchFile` gives "<name> no longer exists
on <server>". A connection that isn't live gives `.waiting("Not uploaded: <server> isn't connected", …)`.

- [x] **Step 1: Write the failing tests** with a `FakeRemoteFiles`: an in-memory dictionary of path to
  (bytes, attrs), a `live` flag, and a `denied` set.
  - `openDownloadsAndOpensEditor`: the copy exists with the server bytes, and `openApp` is called with
    (copy URL, editor).
  - `unchangedSaveDoesNotUpload`
  - `changedSaveUploadsAndRefreshesBaseline`
  - `serverChangeAsksAndCanRefuse`: bump the fake's mtime, have `confirmOverwrite` return false. The server bytes
    stay unchanged and a `.failed` notice goes out.
  - `saveToVanishedFileKeepsCopy`: remove the path from the fake. The notice says "no longer exists", the copy
    still exists, and the fake has no new path.
  - `saveWaitsWhenConnectionGone`: `files` throws `.closed`, giving `.waiting`. Make it live, `retry`, and the
    upload happens.
  - `permissionDeniedOffersRoot`, then `retry(id, asRoot: true)` uploads through the root fake.
  - `hasUnsentTracksFailedSaves` and `discardRemovesCopies`.
- [x] **Step 2: Run `swift test --filter RemoteEditingTests`.** Expected: FAIL.
- [x] **Step 3: Implement.** Tests drive `saved(_:)` directly. The watcher is wired in `open`.
- [x] **Step 4: Run `swift test --filter RemoteEditingTests`.** Expected: PASS.
- [x] **Step 5: Commit.** `feat(files): upload edited copies on save, with conflict checks`

### Task 8: FilesDrawerModel: browsing and file operations

**Files:**
- Create: `Sources/xpnd/Files/FilesDrawerModel.swift`
- Modify: `Sources/xpnd/Terminal/TerminalSession.swift` (`var files: FilesDrawerModel?`, `var filesShown = false`,
  `var lastFilesFolder: String?`)
- Test: `Tests/xpndTests/FilesDrawerModelTests.swift`

**Interfaces:**
- Consumes: `RemoteFiles`, `SFTPEntry`, `SFTPError`.
- Produces:
  - `@MainActor @Observable final class FilesDrawerModel`, with
    `init(client: @escaping @MainActor (Bool) async throws(SFTPError) -> any RemoteFiles, shellFolder: @escaping @MainActor () async -> String?, lastFolder: String?)`.
  - `struct Row: Identifiable, Equatable { let id: String /* full path */; let entry: SFTPEntry; let depth: Int; var expanded: Bool; let isUsable: Bool }`.
    `isUsable` is false for a name with `/`, NUL, a control character, or invalid UTF-8.
  - The state: `path: String`, `rows: [Row]`, `asRoot: Bool`, `problem: String?` and `loading: Bool`.
  - `func start() async` tries `shellFolder()`, then `lastFolder`, then `realpath(".")`. Each is tried in turn when
    listing the previous fails.
  - `go(to:)`, `up()`, `refresh()`, `toggle(_ row:)`, `setRoot(_:)` (re-lists the same path), and
    `goToShellFolder()`, each `async`.
  - `newFolder(named:in:)`, `rename(_:to:)`, `delete(_:)` (files and empty folders; a non-empty folder sets
    `problem = "“d” isn't empty."`), and `upload(_ urls: [URL], into folder: String)` (files only; a folder sets
    `problem` and points at Upload File…), each `async`.
  - `static func needsSizeWarning(_ attributes: SFTPAttributes) -> Bool` is true when `size > 10_000_000`.

Sort folders first, then by `localizedStandardCompare`. Show hidden files. A child row's path is
`folder == "/" ? "/" + name : folder + "/" + name`.

- [x] **Step 1: Write the failing tests** with the `FakeRemoteFiles` from Task 7 (move it to
  `Tests/xpndTests/FakeRemoteFiles.swift`).
  - `startsInShellFolderElseLastElseHome`: three cases, including a shell folder that fails to list falling back to
    `lastFolder`.
  - `sortsFoldersFirst`
  - `toggleInsertsChildrenAtDepth`
  - `deleteRefusesNonEmptyFolder`
  - `rootSwitchRelists` (the fake records `asRoot`)
  - `uploadRefusesFolders`
  - `sizeWarningAt10MB`: exactly 10_000_000 gives false, and 10_000_001 gives true.
  - `unusableNamesCantOpen`: an entry named `"a\nb"` has `isUsable == false`.
- [x] **Step 2: Run `swift test --filter FilesDrawerModelTests`.** Expected: FAIL.
- [x] **Step 3: Implement.**
- [x] **Step 4: Run `swift test --filter FilesDrawerModelTests`.** Expected: PASS.
- [x] **Step 5: Commit.** `feat(files): drawer model for browsing and file actions`

### Task 9: The drawer UI, wiring, and close/quit questions

**Files:**
- Create: `Sources/xpnd/Files/FilesDrawer.swift` (SwiftUI)
- Create: `Sources/xpnd/Files/FileSessions.swift` (`@MainActor final class FileSessions`: caches one `SFTPClient` per
  (socket, asRoot); `client(socket:asRoot:connectionID:) async throws(SFTPError) -> any RemoteFiles`;
  `prune(liveSockets: Set<String>)` closes the clients of dead sockets; `shellFolder(socket:) async -> String?` runs
  `SFTPLaunch.shellFolderArguments` through `ProcessRunner.run` with a 10 s timeout)
- Modify: `Sources/xpnd/Terminal/TerminalWorkspace.swift` (a Files button in the tab bar when
  `AppSettings.shared.files.enabled && session.filesConnectionID != nil`, `folder` / `folder.fill`, with
  accessibility label "Show Files"/"Hide Files"; the drawer in an `HStack` right of `TerminalHostView`, resizable
  220–600 pt, width remembered in `@AppStorage("filesDrawerWidth")`; the upload banner shows `EditNotice`s with
  Retry and Save as Root buttons)
- Modify: `Sources/xpnd/Main/MainWindowController.swift` (owns `FileSessions` and `RemoteEditing`, wires
  `ConnectionService.sudoPassword`, `confirmOverwrite` as a sheet alert with "Overwrite" and "Keep Mine", and
  `openApp` via `NSWorkspace.shared.open(_:withApplicationAt:configuration:)`, falling back to `open(_:)` when the
  editor is nil; calls `prune` when sessions change, and `discard(connectionID)` when a connection's last tab closes)
- Modify: `Sources/xpnd/App/AppDelegate.swift` (View → Show/Hide Files, ⌥⌘F, enabled only when the selected tab
  has a `filesConnectionID`; check no other ⌥⌘F binding exists in `installMainMenu` or `TerminalWorkspace`'s hidden
  shortcuts)
- Modify: `Sources/xpnd/Terminal/TerminalSession.swift` / `TerminalWorkspace.swift` `close` and the
  quit path (`confirmTerminate`): closing a connection's last tab, or quitting, while
  `remoteEditing.hasUnsent(...)` asks "Some edits haven't reached <server>. Close anyway?" (Close / Cancel)
- Test: `Tests/xpndTests/MainWindowLogicTests.swift` (pure helpers only)

**Interfaces:**
- Consumes: every earlier task.
- Produces: `static func lastTab(of connection: Connection.ID, closing: TerminalSession.ID, in sessions: [TerminalSession]) -> Bool`
  on `TerminalSessions`, for the close question.

Row context menu: Open, Open With ▸ (`NSWorkspace.shared.urlsForApplications(toOpen: <the local copy's UTType from
the extension>)` and Other…), Always Open “.ext” Files With ▸ (the same list, writing `AppSettings.shared.files.rules`),
Download… (an `NSSavePanel`, then `download`), Copy Path, Rename…, Delete… (`NSAlert`, destructive), New Folder…,
Upload Files Here…, and Refresh. A double-click on a folder enters it. On a file it warns past 10 MB, then calls
`RemoteEditing.open` with `AppSettings.shared.files.editor(for:)`. Drops use `.dropDestination(for: URL.self)` on
rows and the list background. Rows with `!isUsable` are dimmed and their Open items disabled.

- [x] **Step 1: Write the failing test.** `lastTabOfConnection`: two tabs of A with one closing gives false, and a
  single tab gives true. A shell tab whose `runConnectionID` is A counts.
- [x] **Step 2: Run `swift test --filter MainWindowLogicTests`.** Expected: FAIL.
- [x] **Step 3: Implement the UI and wiring.**
  - Follow `HoverButtonStyle` and the existing banner styles. Keep the drawer's text at system sizes, with
    accessibility labels on icon buttons.
  - `notify` sets `TerminalSession.editNotice: EditNotice?` on the session `fileSocket(for:preferring: selected)`
    finds, else on the selected tab.
  - "Keep Mine" in the conflict alert reveals the copy in Finder
    (`NSWorkspace.shared.activateFileViewerSelecting`).
  - Closing the drawer leaves its clients cached until `prune` (the spec leaves the idle teardown to the builder;
    a socket's end is enough).
- [x] **Step 4: Run `make test`, then `make app`.** Expected: all tests pass and the app bundles.
- [ ] **Step 5: Check by hand with `./bin/run.sh`** against a Linux server (or a user-level sshd on 127.0.0.1, as in
  CLAUDE.md):
  - The drawer opens in the shell's folder.
  - BBEdit and TextEdit saves upload.
  - Changing the file on the server asks before overwriting.
  - Root mode works with and without a sudo password.
  - Exiting ssh in a shell tab then connecting elsewhere leaves old copies waiting.
  - `printf '\e]52;c;?\a'` in a tab gets no reply.
- [x] **Step 6: Commit.** `feat(files): files drawer beside ssh tabs`

### Task 10: Docs and rules

**Files:**
- Modify: `CHANGELOG.md` (unreleased: "Files drawer for SSH tabs: browse the server, open files in your editor, and
  saves upload back, with sudo when needed"; "Settings → Files: choose apps per extension")
- Modify: `README.md` (what xpnd does, and the Files section)
- Modify: `docs/DEVELOPMENT.md` (a Files bullet under "How it works", naming `SFTPPacket`, `SFTPClient`,
  `SFTPLaunch`, `FileSessions`, `RemoteEditing`, `FilesDrawerModel`, `EditFolder` and their roles; Settings now
  lists Files)
- Modify: `CLAUDE.md` Rules, adding:
  - "The Files drawer's SFTP runs `/usr/bin/ssh` over a tab's own socket only (`SFTPLaunch.base`); its two remote
    commands are fixed strings."
  - "The sudo password for root file access goes into the sudo process's stdin after its own prompt, never the
    clipboard, a log or a fixture; xpnd's copy is zeroed."
  - "Saves write in place: never temp+rename, which drops ACLs and labels."
  - Under Platform findings, what the hand check of `shellFolderCommand` showed (distro, OpenSSH version).
- Modify: `docs/superpowers/plans/2026-12-01-files-drawer.md` (check off the steps)

- [x] **Step 1: Make the edits.**
- [x] **Step 2: Run `make test`.** Expected: PASS.
- [x] **Step 3: Commit.** `docs: files drawer in readme, development notes and rules`
- [ ] **Step 4: Open the website PR** in `~/code/websites/xpnd.dev` per its CLAUDE.md (the showcases and the
  trust section, which should mention that files stay on the Mac only while open). Then open this repo's PR with
  `gh pr create`. Its body carries Task 9's checklist.
