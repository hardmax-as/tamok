# Tamok Workspace for Mac

Open a local agent from **Repositories**, or a shell from **Repositories** or **New Tab**. For sessions on another machine, use **Add Remote Mac**.

The title bar holds **Add Repository or Folder…**, **New Worktree…** and **New Agent…** beside the sidebar button. **More Actions** has **Refresh**, **Add Remote Mac…** and **Local Host Setup…**. **Open in** at the right opens the selected folder in an installed editor, terminal or Finder and remembers the last choice. The list covers Cursor, Zed, VS Code, Xcode, Android Studio, Ghostty, WezTerm, kitty, Terminal and Finder. Apps are found by bundle identifier, and nothing is installed. **$EDITOR** opens a new workspace tab that runs your login shell's `$EDITOR` in that folder. Hover over **Repositories**, **Inbox** or **Mirror** for a one-line description. Double-clicking empty title-bar space follows the system's Desktop & Dock setting (zoom, minimize or nothing). The sidebar list runs under the title bar and the Repositories, Inbox and Mirror picker; rows that scroll up under the traffic lights fade and blur with the system's soft scroll edge effect. The sidebar and title bar use darker glass than the terminal area and stay translucent while another app is active. Reduce Transparency makes them solid. [Window chrome tests](Tests/TamokWorkspaceTests/WindowChromeTests.swift)

## Build and run

From the repository root on macOS 26 or newer with the Xcode Swift 6.2+ toolchain selected:

```sh
apps/macos/build-local
open 'apps/macos/.build/Tamok Workspace.app'
```

Every bundle gets the Aurora Crest (D4) app icon. `build-icon` compiles `AppIcon.icon` with `actool` into `Assets.car`, which holds the macOS 26 light, dark and tinted icons, and `AppIcon.icns`. `scripts/brand/make-icon.swift` generates `AppIcon.icon` and the iPhone icon from one drawing; run it from the repository root after changing the artwork.

## Open a Local Terminal

Under **This Mac**, expand a repository to see its worktrees. The workspace looks for Git checkouts directly under `~/development`. Choose **Add Repository or Folder…** to remember another checkout or an ordinary folder. **Refresh** picks up new worktrees. New Tab shows the selected path and defaults to your home directory on first launch.

Each checkout row shows its branch, with the folder name beneath when it differs, and a yellow **Default** under the main checkout. Uncommitted line counts (`git diff --numstat HEAD`, without external diff drivers or text conversion) refresh every 15 seconds while a Workspace window is on screen, for the checkouts whose files or Git state changed since their last count. Showing a hidden window refreshes them at once. [Refresh tests](Tests/TamokWorkspaceTests/CheckoutChangesTests.swift) A Claude, Codex or OpenCode mark appears when a local agent still runs in that checkout. Branches that share a prefix such as `feat/` or `fix/` collapse under one heading, after the ungrouped branches. Every checkout row shows its pull request: a grey branch icon without one, a green pull-request icon while it is open, a grey one for drafts and closed PRs, and a purple merge icon once merged. A small mark gives the checks on the PR head: green when they pass, yellow while they run, red when one fails; commit statuses such as `local-ci` count as checks. Hover shows the number, title, state and checks; clicking the number opens the PR in the browser. The Workspace runs one read-only `gh pr list` per repository, only while the host on this Mac has `githubLookups` on, and asks once ("Show pull request status?") when that host has `gh` and the user never answered. The answer is saved through the host's settings, never by editing config.json. It refreshes when the window becomes active and at most every two minutes per repository while visible, backing off up to 15 minutes after errors. The open checkout has a rounded highlight. [Sidebar model tests](Tests/TamokWorkspaceTests/WorktreeSidebarTests.swift) · [PR state tests](Tests/TamokWorkspaceTests/WorktreePullRequestsTests.swift) · [Opt-in tests](Tests/TamokWorkspaceTests/PullRequestOptInTests.swift)

To keep a repository or folder at the top, choose **Pin to Top** from its context menu or **Worktrees › Pin to Top** (⌥⌘P). Drag places to reorder them, or use **Move Up in Sidebar** and **Move Down in Sidebar** (⌥⌘↑ and ⌥⌘↓) and the matching VoiceOver actions. Pins and order are saved in the workspace's preferences. [Order tests](Tests/TamokWorkspaceTests/SidebarOrderTests.swift)

To create a linked worktree, select a repository or one of its worktrees under **This Mac** and choose **New Worktree…**. Enter a new branch name and check the main checkout, starting commit and destination. The folder follows an existing external worktree’s location or goes under `<repository>-worktrees`. **Create Worktree** selects the new folder. **Cancel** discards the preview. [Local worktree tests](Tests/TamokWorkspaceTests/LocalWorktreeTests.swift)

With a repository or worktree selected, choose **New Agent…**. Pick an installed `claude`, `codex` or `opencode`, check **Executable** and **Worktree**, then choose **Start Agent**. The agent opens in an interactive tab with its own permission and model settings. **Cancel** closes the sheet. If Finder cannot find your CLI, put its executable or a symlink in `~/.local/bin` and reopen the sheet. The app searches its inherited PATH and common installation directories without running shell startup files. [Agent launch and restore tests](Tests/TamokWorkspaceTests/LocalAgentTests.swift)

Choose **New Terminal** (`⌘T`) to start your login shell there. New local terminals use Tamok's bundled **rosta** backend by default (no external `zmx` installation needed). Existing `zmx` sessions remain discovered and attachable, and users who explicitly opt in to `zmx` in **Settings → General** can install `zmx 0.8.1` in `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`. [Backend tests](Tests/TamokWorkspaceTests/LocalRostaBackendTests.swift) · [Legacy zmx discovery tests](Tests/TamokWorkspaceTests/LocalZmxTests.swift)

Switching away from a local terminal detaches its viewer without interrupting the shell. Quitting or updating Workspace saves tabs and leaves every rosta shell or agent running in the background; reopening reattaches automatically. If a child exited, select the worktree and choose **New Terminal** or **New Agent…**. [Working directory, input and PID tests](Tests/TamokWorkspaceTests/LocalTerminalTests.swift)

A phone already paired to this Mac automatically sees local rosta sessions through the bundled `tamok-host`. If the workspace reports that phone access is unavailable, open **Local Host Setup…** (or install the standalone LaunchAgent with `scripts/install-host`) and choose **Refresh**. [Installation guide](https://tamok.dev/docs/installation)

## Connect a Remote Mac

Choose **Add Remote Mac…**, enter the host’s HTTPS address and the code from `tamok-host pair`, then choose **Pair**. For a local fixture process, enter its printed `http://127.0.0.1:<port>` address and fixture code. The host appears under **Paired Hosts**. Select a session to open its reader.

Leave **Remember this host** off for a temporary pairing. To reopen a host’s tabs after quitting, turn it on before choosing **Pair**. The workspace stores the host ID, address, device ID, token, name and pairing date as a generic password in the Mac’s default Keychain. Pairing codes, transcripts and screen previews stay in memory.

Re-pair the same address to keep its reader panes. Turning off **Remember this host** when re-pairing makes the replacement temporary. A failed Keychain update leaves the prior local pairing in place. Use **Disconnect** to pause a reader, or **Forget** to close the local connection, remove its saved password and clear that host’s panes. Other hosts keep their readers.

An offline host keeps its panes while the workspace retries. If the host revokes the device, pair again with a fresh code. If the Keychain refuses a credential, the workspace reports it without prompting. Reopen after restoring Keychain access.

## Read side by side

Each split has its own tab bar directly above it, with its own **+** and chevron menu. In a folder, **+** opens a new terminal in that split; for paired readers it opens an empty tab there. A tab takes its name from its session and host, or a local terminal's folder or conversation. Hover over a tab for the full folder path, or the session's host and branch. The selected tab has a thin line on top, in the accent colour in the focused split. A tab's close button appears while the pointer is over that tab, and on the selected tab while the pointer is over its bar. Tabs shrink to fit their split, widest first, before the bar scrolls.

Choose a session in either sidebar layout to show it in the focused tab. Choose **Split Reader** to open a new split at half the window: a local terminal splits into a new shell in the same folder, and a paired reader into a second reader of the same session. Drag the divider between the splits to resize them. Click a tab to select it and focus its split. Each reader has its own transcript scroll view. Long screen lines scroll horizontally. [Split layout tests](Tests/TamokWorkspaceTests/SplitLayoutTests.swift)

| Menu item | Shortcut | Effect |
|---|---|---|
| New Tab | ⌘T | Open an empty tab in the focused split and choose a session in the sidebar. |
| Split Reader | ⌘D | Keep the focused split on the left and focus a new split on the right, at half the window. |
| Split Left / Split Up | | Open the new split on the left or above and focus it. |
| Split Down | ⇧⌘D | Open the new split below and focus it. |
| Equalize Splits | | Move the divider back to the middle. |
| Toggle Split Zoom | ⇧⌘↩ | Show only the focused split, then both again. |
| Select Tab 1–9 | ⌘1 … ⌘9 | Select that tab in the focused split, whose tab bar shows the numbers. |
| Focus Other Split | ⌥⌘] | Move between the two splits. |
| Next Tab / Previous Tab | ⌃Tab / ⌃⇧Tab | Switch tabs within the focused split. |
| Open SupaCode Sessions… (File) | | Open SupaCode's running tabs as Workspace tabs attached to the same zmx sessions. SupaCode keeps its tabs, nothing is restarted, and Close Tab leaves the session running. |
| Continue in New Terminal… (Readers) | | For an opened SupaCode tab running Claude Code or Codex: once you have stopped the agent there, continue the same conversation in a new Workspace terminal. Refused while any session still reports that conversation. |
| Close Tab (File) | ⌘W | Close the focused tab, as its close button does. A split closes with its last tab. The last tab of a folder leaves the window open on the folder's empty state; the paired readers keep one empty tab. |
| Close Window (File) | ⇧⌘W | Close the workspace window. |

Closing a local terminal's tab detaches its viewer only. The shell or agent keeps running under zmx, and **Resume Terminal** reopens it. [Menu tests](Tests/TamokWorkspaceTests/NativeWorkspaceMenuTests.swift) · [Folder tab test](Tests/TamokWorkspaceTests/NativeFolderTabTests.swift)

Each split's chevron menu repeats the split actions for that split. **Move to New Window** (`⇧⌘M`, also in each tab's context menu or by dragging a tab outside the window) pops a tab into its own lightweight window while keeping the same live terminal attachment; closing that window or choosing **Return to Workspace** docks the tab back without reconnecting. Each paired session's tab shows its state (working, needs you, idle, done or failed) before its title. Every split shows its live local terminal, and only the focused split's terminal takes keyboard input. Clicking a terminal in the other split focuses that split first. A terminal restored after relaunch offers **Resume Terminal**. [Live split test](Tests/TamokWorkspaceTests/NativeWorkspaceMenuTests.swift)

The workspace saves each split's tabs, their IDs and order, the focused split, the divider position and remembered host/session keys in local preferences. Layouts saved by earlier versions keep every tab: the tab that was selected keeps its split, and the other tabs join the first split. Temporary hosts leave empty tabs on relaunch. The workspace reads the older scene layout on first use and clears unmatched keys. A missing session on a remembered host keeps its place until you choose a replacement.

## Control a Managed Shell’s Size

On an authorized Mac, focus the reader for a size-enabled managed shell and choose **Take Size Control**. Enter columns and rows, then choose **Apply Size**. To transfer control, choose **Release**, focus the other reader and take control there. Closing the controlling reader preserves the last size. Each new connection requires a fresh grant.

## Inspect the In-Process Fixtures

Launch the development demo with `open -n 'apps/macos/.build/Tamok Workspace.app' --args --fixtures`. Its readers use their own layout and in-memory host connections.

1. In **Repositories**, select **Review trail notes** under **trails → main**. Read the host on the row, in the detail header and in the transcript and screen preview. Select the other host’s copy of the same session.
2. Switch to **Inbox**. Ridge’s review appears under **Needs you** after its simulated hook update. Use Tab to move between controls and the arrow keys to navigate the list. Each session’s accessibility label includes its title, host and state.
3. With Valley’s review open, use **Disconnect Ridge fixture** under **Fixture Hosts**. Valley’s detail stays open. Reconnect Ridge. Its replacement snapshot retires **Check route names** and adds **Read updated map**. The screen preview for Ridge’s review shows the new pass number.
4. Disconnect Valley with its review selected. The detail becomes unavailable. Reconnect to read the same Valley session. A retired selection stays unavailable even when another host still has its local ID.
5. Open **Read updated map** on the reconnected fixture, split it and scroll one reader to the last route. Check that the other reader keeps its place. Use the menu shortcuts to switch splits, open a tab, return and close a tab. Check the focus ring and navigate the remaining reader with Full Keyboard Access enabled.

## Development signing

The local build copies the linker-signed ad-hoc executable into an unsealed app bundle. On macOS 27.2, `codesign -d -r-` reports a designated requirement tied to the executable’s code hash. Bundle verification reports a missing resource seal. A rebuild can change its code requirement and prevent access to items written by an earlier build. The workspace suppresses Keychain prompts and reports an inaccessible credential or failed update. Access across app updates requires a stable signing identity and designated requirement.

## Focused Verification

To check the installed **New Agent…** sheet on a reserved Mac desktop, give the test runner Accessibility access and run the following. The test launches the exact development bundle in the background and presses controls in that process’s accessibility tree. It uses a substitute executable, a disposable checkout, Keychain and preferences, and private zmx sockets. It records the child PID across quit and reopen without posting keyboard events. [Native agent test](Tests/TamokWorkspaceTests/NativeLocalAgentTests.swift)

```sh
apps/macos/build-local
TAMOK_ALLOW_FOREGROUND_TESTS=1 TAMOK_TEST_AGENT_BUNDLE="$PWD/apps/macos/.build/Tamok Workspace.app" \
  scripts/test-package -j 2 -Xswiftc -j2 --package-path apps/macos \
  --filter installedWorkspaceStartsAndReopensFixtureAgent
```

On a reserved desktop, run the local worktree check against the debug app bundle. It uses a disposable main checkout, sibling, preferences, Keychain and terminal sockets. It checks the preview, cancellation, branch and folder collisions, selection after reopening and the new shell’s working directory. [Native worktree test](Tests/TamokWorkspaceTests/NativeLocalWorktreeTests.swift)

```sh
apps/macos/build-local
TAMOK_ALLOW_FOREGROUND_TESTS=1 TAMOK_TEST_LOCAL_BUNDLE="$PWD/apps/macos/.build/Tamok Workspace.app" \
  scripts/test-package -j 2 -Xswiftc -j2 --package-path apps/macos \
  --filter installedWorkspaceCreatesAndSelectsLocalWorktree
```

`LocalRostaRepaintTests` compares SwiftTerm with a real keeper's grid after a resize. Build a keeper with `prototypes/keeper-m0/build.sh zig` and set `TAMOK_TEST_KEEPER` to its `rosta`; without it the test is skipped.

`LocalTerminalTests` uses a disposable repository, a linked worktree and private zmx sockets. To include a reader paired before the shell starts, point `TAMOK_TEST_LOCAL_ZMX_HOST` at a host build with the `TAMOK_ZMX_ONLY` test configuration. The test uses the phone’s Swift client on macOS.

On a reserved desktop, set `TAMOK_ALLOW_FOREGROUND_TESTS=1`, `TAMOK_TEST_LOCAL_BUNDLE` to the installed development app and `TAMOK_TEST_LOCAL_ZMX_HOST` to that host binary. Run the test below to check first-responder focus, real keyboard events, the paired reader, quit and reopen. The test isolates preferences, Keychain and zmx sessions. The iPhone app check requires a simulator or a physical phone.

```sh
scripts/test-package -j 2 -Xswiftc -j2 --package-path apps/macos \
  --filter installedLocalWorkspaceFocusesAndReopensThePhoneSession
```

Run the Mac tests with an existing host binary to include the loopback integration check.

```sh
TAMOK_TEST_HOST="$HOME/.local/bin/tamok-host" scripts/test-package -j 2 -Xswiftc -j2 --package-path apps/macos
scripts/lint
```

`PairedWorkspaceTests.pairedReadersSurviveOneFixtureProcessRestart` starts two fixture processes in private temporary directories on OS-assigned loopback ports. Both processes advertise the same local session IDs. The test opens them in one split and distinguishes their transcripts by timestamp and their screens by fixture state. It restarts one process, closes its pane and changes the surviving process’s screen. It also re-pairs a host with two distinct visible sessions and checks for empty write and audit records. Omit `TAMOK_TEST_HOST` for the fast tests.

`WorkspaceTests` covers both sidebar layouts, selection restoration and replacement snapshots using the in-process fixtures. `ReaderLayoutTests` checks the subscription frames for same-session splits, tab switches and window closure, plus layout restoration and the model’s focus choices. These tests run without a window.

For a desktop-independent input check, set `TAMOK_TEST_ZMX_HOST` to a private, project-signed host binary and run the Mac package tests. The focused-responder test calls the AppKit entry points directly in two hidden windows, uses a private pasteboard and checks the bytes received by a disposable zmx PTY. The transport test exercises expiry, cancellation and peer replacement. Both run without Accessibility, Screen Recording or desktop event posting.

The native fixture launchers request a background launch and relaunch. Tests that drive pairing fields, menus or keyboard input through Accessibility require a dedicated GUI session or a desktop explicitly reserved for the run. Set `TAMOK_ALLOW_FOREGROUND_TESTS=1` for that command only.

`RememberedWorkspaceTests` uses a private in-memory record store to exercise replacement, write/delete failures, missing credentials, revocation, offline recovery and forgetting. It passes only layout identities through a private preferences domain. To exercise the Security framework and the native Add Host sheet, run the following after building the debug bundle. The native test creates a disposable Keychain, launches the exact bundle twice and removes its Keychain and preferences afterward. It requires existing Accessibility access in a logged-in desktop session.

```sh
TAMOK_TEST_HOST="$HOME/.local/bin/tamok-host" \
TAMOK_ALLOW_FOREGROUND_TESTS=1 \
TAMOK_TEST_WORKSPACE="$PWD/apps/macos/.build/Tamok Workspace.app" \
  scripts/test-package -j 2 -Xswiftc -j2 --package-path apps/macos --filter NativeRestoreTests
```

To check the built bundle through Launch Services, quit Tamok Workspace and run this from the repository root in a logged-in Mac desktop session with Accessibility access.

```sh
TAMOK_ALLOW_FOREGROUND_TESTS=1 swift -j 2 apps/macos/Smoke/WindowSmoke.swift
```

The smoke check opens the bundle with `--fixtures`, selects Ridge’s review and presses the reader controls through that process’s accessibility tree. It checks the workspace title and onscreen window bounds on first open and after closing and reopening the window. It checks native focus as the right pane opens, the left pane takes focus and the surviving right pane keeps its transcript and screen. Physical keyboard shortcuts, VoiceOver and independent scroll positions still require the hands-on fixture check above.

## Build a private host distribution candidate

On the build Mac, choose a new image path in a private directory and run:

```sh
apps/macos/Distribution/build-dmg "$TMPDIR/Tamok-candidate.dmg"
apps/macos/Distribution/check-dmg "$TMPDIR/Tamok-candidate.dmg"
```

The first command builds both release products for the build Mac's architecture (pass `--release` or `--universal` for Universal2 `arm64` + `x86_64`) and assembles
a read-only DMG. The default bundle ID is `local.tamok.distribution-fixture`. Pass the same
`--bundle-id` to both commands to qualify an approved identifier. The check mounts the image
privately and reads `/v1/health` from its bundled host on an ephemeral loopback port with
synthetic sessions. It stops the fixture and ejects the image. Run
`python3 apps/macos/Distribution/test_packaging.py` for the interrupted-build and retry checks, and
`python3 apps/macos/Distribution/test_upload.py` for the release upload against a fake S3 endpoint.

### Enable the packaged local host

Move Workspace to Applications or your personal Applications folder and open **Tamok Workspace →
Local Host Setup…**. Choose **Enable Host**. If macOS requires background approval, use **Open Login
Items & Extensions**, allow Workspace, then return to the setup sheet. The sheet refreshes while
open. A healthy result shows the loopback port of the bundled helper. A pending result means the
service still needs approval or its helper has yet to answer the health request.

A developer LaunchAgent, host binary, legacy data folder or listener on the developer host port
blocks Enable. Existing installations need a separate migration. The packaged service stores data
under `~/Library/Application Support/<bundle-id>/Host`. It asks for the port it used last, and a free port when
that one is taken or on its first start, and records the port in `listening-port` in that folder.
To stop it, choose **Disable Host**. Before replacing a candidate, disable the old copy, install the
replacement with the same identifier and enable it again. Keep the data folder to retain host state.
[Service lifecycle tests](Tests/TamokWorkspaceTests/HostSetupTests.swift)

With the local host healthy, **Local Host Setup…** reads Tailscale's node and Serve status and offers **Publish on Tailscale & Show QR** (which runs the bundled helper to publish port `8443` and display a scannable one-time pairing QR code directly inside Workspace), alongside manual Terminal commands if preferred. Every route action runs the bundled helper pinned to the service's data folder: `publish` creates a route only on a free `8443` and records it in `serve-route.json`; `pair --url` creates a code only while that route still reaches the host; and **Remove Tamok's Serve Route…** removes only the exact route Tamok created.
[Serve route tests](../../packages/host/Tests/TamokHostTests/ServeRouteCommandTests.swift) ·
[Phone setup fixture tests](Tests/TamokWorkspaceTests/PhoneSetupCheckTests.swift) ·
[Pairing command tests](Tests/TamokWorkspaceTests/HostPairingCommandsTests.swift) ·
[Installation guide](https://tamok.dev/docs/installation)

For an upgrade check, pass `--upgrade-from /path/to/previous.dmg` to `check-dmg`. Both images
must use the same bundle identifier and service manifest format. In a disposable home, the check
pairs a synthetic phone once on the older helper. It checks that the same device can authenticate
after switching to the newer helper and after switching back. Both must reject the consumed code.
The fixture uses an in-memory preview-key store.
[Mounted image check](Distribution/check-dmg)

Workspace terminals run on the bundled **rosta** backend by default (with optional explicit `zmx` opt-in in Settings). Observing another supported terminal uses that terminal’s adapter. Starting a provider CLI requires a separate provider installation.
[Setup design](../../docs/STACK.md#mac-host-distribution-candidate-tam-129-proposed)

External qualification requires the integrator's security audit review, owner-approved signing,
notarization and a fresh Mac account. Download a quarantined candidate there and open it through
Finder. With no developer tools, enable the service, resolve background approval, pair a physical
iPhone, quit Workspace and verify the phone can still observe a supported external terminal.
Repeat across an app upgrade and Disable. Check that device records survive, the owned listener
stops and unrelated Serve routes and terminal sessions keep working.
