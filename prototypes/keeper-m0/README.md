# rosta

rosta is Tamok's bundled open-source Zig terminal backend, named after Rostadalen in Målselv. This directory holds the keeper (`tamok-keeper`), the native `rosta-attach` client, their tests and the headless benchmarks.

Each keeper owns one disposable PTY and retains its active screen in libghostty-vt 1.0.2. The comparison runs a Bash child. The detached-status check runs a scripted Python child. The Swift and Zig programs implement connection state, fan-out, detach and resize authority. Both call the same small C layer for Darwin PTY/socket calls and the public VT ABI. This isolates language runtime and dispatch costs. The published timing and footprint measurements predate the Zig status parser below.

The harness creates a mode-0700 temporary working directory per run. The keeper binds a mode-0600 Unix socket there and checks the peer UID. A fresh host relay connects for each viewer. For zmx the relay opens an outer PTY and starts the bundled CLI with a private socket directory and an explicit Bash fixture. Every run starts its own shell with fixed input actions. The no-argument entry point runs the M0 fixture. The Zig keeper also accepts `--shell` for the local K1 experiment below.

## Use rosta from a terminal

Run `scripts/install-host` to install the signed host and its `~/.local/bin/rosta` command. In the shell where you run rosta, set `TAMOK_KEEPER_DIRECTORY` to the same absolute, physical directory you gave the host. `TAMOK_KEEPER_ONLY_DIRECTORY` takes precedence when set. Use the session name from the first column of `rosta ls`. Over SSH, run the commands on the Mac that owns the sessions and allocate a terminal for attach.

```sh
rosta ls
rosta history my-session | less
rosta attach my-session
```

**Press Ctrl-] to detach.** Attach requests both keyboard and size control. If another viewer holds either grant, attach exits before entering raw mode. On success the keeper sends its active screen, then live PTY output. Resizing the local terminal updates the PTY up to the keeper's wide-frame limit of **500 columns by 200 rows** (legacy 4-byte frames cap at `160 × 64`). Detaching releases both grants and leaves the shell running at its last size. A managed keeper checks the host's project signature for the grant. An ordinary local shell accepts its owner. [CLI and terminal tests](rosta_test.py) · [Managed grant tests](managed_test.py)

**A resize repaints.** A terminal changes its own size first, and the session follows a moment later. Lines drawn for the old width can reach the terminal in between and wrap at the wrong column, and a terminal cuts or reflows its rows differently from the keeper's grid. A program that then redraws only what it changed leaves those cells standing. So after a controller's `R` or `Q`, even one that ends at the size the session already has, the keeper clears that viewer's screen and draws the grid again. Other `A` viewers get the same repaint when the grid's size changed (`Shell.test_rosta_attach_keeps_no_leftovers_from_output_that_crossed_a_resize`, `Shell.test_rosta_attach_keeps_no_leftovers_from_a_resize_that_ends_at_the_old_size`, `Shell.test_a_narrower_viewer_keeps_no_leftovers_after_the_size_comes_back`). The repaint is ordinary terminal output, so older clients need no change.

- **When.** 100 ms after the last resize, so a dragged window gets one repaint and not one per step. It waits until the viewer has the output queued before it and the program is not inside an escape sequence (`Shell.test_a_resize_inside_an_escape_sequence_repaints_after_it`).
- **What.** Every line is drawn at its own position, so nothing scrolls into the terminal's history, and a wrapped line stays one line when the terminal is known to be as wide as the session (its own `L`, `N`, `R` or `Q` size, below the frame's limit). Cursor, colours, scroll region, margins and origin, insert and wrap mode are as the program left them. `repaint_check.c`, which `build.sh` runs, compares terminal and grid for 2,000 seeded screens. Character protection (DECSCA) is not drawn.
- **In one piece.** The repaint is one synchronized update (mode 2026), so a terminal that reads it in several pieces shows no half-drawn screen. When the program is inside its own update, the repaint adds neither the start nor the end (`Shell.test_a_repaint_is_one_synchronized_update_and_leaves_the_programs_own_alone`). `LocalRostaRepaintTests` in `apps/macos` checks this and the rows with SwiftTerm, which Workspace uses.
- **Slow viewers.** The repaint shares the viewer's 64 KiB queue with the program's output. When that output needs the room, it replaces what is left of the repaint, and a new one follows. A viewer is dropped only if that new one no longer fits the queue (`Shell.test_a_resize_does_not_cost_a_slow_viewer_its_connection`).
- **Not repainted.** A progressive (`F`) stream, which `rosta tail` prints as a log (`Shell.test_a_resize_is_not_a_screen_dump_in_a_read_only_progressive_stream`), and a screen that takes more than 64 KiB to draw.

tmux also redraws a client in full when its size or the window's changes. It lets several clients of different sizes attach and shows a smaller one a cropped part of the window. rosta has one size owner and refuses a second terminal attach, so an attached terminal differs from the session only while a resize is on its way, and the repaint ends that. The size in an `A` request is a hint: that viewer gets the output of the whole grid, uncropped, and must draw it on a grid of the session's size to show it correctly while the sizes differ.

Listing reads the first status row from each available keeper. A shell without a status report appears with its session name, agent `terminal` and state `unknown`. History prints the retained plain text oldest first, including the current primary grid when available. Both commands work while another viewer controls the session. [Read-only and multi-page tests](rosta_test.py)

The local attach request is `01 4c cols rows`. A keeper that grants it replies `01 47 00 00`, then streams the existing live screen format. A busy keeper replies `01 42 00 00` and closes. The granted client uses the existing `I` and `R` frames until disconnect. A program busy redrawing reads no input, so the PTY can have no room for an `I` byte. The keeper then holds that one byte and reads nothing more from the controller until the PTY takes it, so the controller stays attached and its input keeps its order in the bounded socket buffer (`Shell.test_input_while_the_child_does_not_read_keeps_the_controller`). Other input (`C`, `R`, `J`) waits behind the held byte. A zero-length write on each turn shows whether the waiting controller hung up, so a new attach is not refused behind a dead one (`Shell.test_a_controller_that_hangs_up_behind_a_held_key_frees_control`). When `rosta detach` (`X`) releases a terminal attach, the keeper drops that viewer's unsent output and ends its stream with `ESC ] 7502 ; released BEL`, which terminals ignore. It closes the connection once that is out, or after a second, so Tamok Workspace stays detached instead of reattaching (`Shell.test_raw_send_display_print_and_detach_frames`, `Shell.test_a_released_controller_gets_the_trailer_even_while_backed_up`). A screen viewer that falls a full 64 KiB output queue behind is still dropped, and a new attach gets the current grid (`Shell.test_a_stalled_controller_is_dropped_and_a_new_attach_repaints_the_screen`). Tamok Workspace reattaches then. Attach requires a keeper built with this request. Older running sessions still support listing and, if they expose `history.v1`, history. [Keeper frame handler](keeper.zig) · [Grant tests](managed_test.py)

## Start and reattach to a disposable shell (Zig only)

The native executable is `rosta` in the build directory. The build creates `zig-keeper` as a hard link to the same executable. Both paths meet the signed launcher’s regular-file check. The installed `~/.local/bin/rosta` command uses the signed host for terminal access. [Command and compatibility tests](rosta_test.py)

Build the keeper as described under **Reproduce on an Apple Silicon Mac**. In a terminal with `EVIDENCE` set to the absolute build directory, start one foreground keeper. Copy the printed directory path for the second terminal.

```sh
session_dir=$(mktemp -d /tmp/tamok-shell.XXXXXX)
printf '%s\n' "$session_dir"
(cd "$session_dir" && exec "$EVIDENCE/rosta" --shell)
```

The current directory must belong to the caller and have mode 0700. The child starts there with the fixed executable and arguments `/bin/bash --noprofile --norc --noediting -i`. Its environment sets `HOME` to the session directory, `HISTFILE=/dev/null`, `PATH=/bin:/usr/bin`, `LC_ALL=C`, `TERM=xterm-256color`, a fixed prompt and the macOS Bash deprecation-warning switch. Startup accepts no executable, script or command string. The shell runs as the local user.

In a second terminal, change to the printed directory and run `python3 -q`. Paste this function and enter a blank line after its definition. Each call attaches to the current screen, displays escaped bytes and detaches. Calling it with a byte string explicitly takes control and types those bytes.

```python
import socket

def visit(keys=None):
    with socket.socket(socket.AF_UNIX) as viewer:
        viewer.settimeout(5)
        viewer.connect("keeper.v1")
        viewer.sendall(b"\x01A\x78\x28")
        if keys is not None:
            viewer.sendall(b"\x01G\0\0")
            viewer.sendall(b"".join(bytes((1, ord("I"), key, 0)) for key in keys))
        viewer.shutdown(socket.SHUT_WR)
        with viewer.makefile("rb") as screen:
            print(repr(screen.read(65536)))

```

Run these calls one at a time. The first prints the initial screen, the second asks Bash for its PID and directory, and the third reads the retained result with a fresh connection. The last call ends the shell and the foreground keeper.

```python
visit()
visit(b"printf 'shell %s in %s\\n' \"$$\" \"$PWD\"\n")
visit()
visit(b"exit\n")
```

**Socket operations.** The local socket uses the same four-byte frames and same-UID check as M0. In shell mode, `A` attaches a screen at the current PTY size. When the screen and its retained rows serialize to more than the viewer's 64 KiB queue, the keeper closes the attaching connection instead (simulator seed `oversized-attach-snapshot`); the host does not use `A`. `G` grants one screen exclusive input and resize control until it disconnects. A busy grant closes the contender. Only the controller may send `01 49 kk 00` (`I`, one literal byte) or change the size with `R`. A non-controller resize has no effect. An unauthorized input frame, a fixture `K` or a failed PTY input write closes that viewer. A `W` status watch accepts no further commands. Opening a screen or watch sends no keystrokes. The keeper can still answer terminal protocol probes from the child.

**Lifetime and limits.** Closing the last viewer releases control and leaves the shell, PTY size and active grid in memory. A second launch in the same directory fails at bind before forking. On normal shell exit the keeper drains the PTY, reaps the child, removes its socket and returns the child's exit code. A crashed keeper can leave a stale socket. Use a fresh directory for a new experiment. The raw local protocol has no input acknowledgements or automatic retry. rosta is the default terminal backend in Tamok Workspace.

**Building with your own Apple team.** Official Hardmax builds sign `tamok-host`, `tamok-keeper`, and Tamok Workspace under the hardened runtime with Hardmax AS's Apple Team ID (`QS22KUQ4QT`), and managed keepers verify that team before granting control. To sign with your own Apple Developer team, update the team ID in [`packages/host/Sources/TamokHost/Adapters/Keeper/KeeperSigning.swift`](../../packages/host/Sources/TamokHost/Adapters/Keeper/KeeperSigning.swift) and [`peer.c`](peer.c) (plus `scripts/sign-host`), rebuild both binaries, and run `KeeperSigningTests`. Without an Apple Developer signing identity, you can still use `zmx`, `tmux`, `herdr`, or plain terminals with `tamok-host` without signing. See [`CONTRIBUTING.md`](../../CONTRIBUTING.md#building-with-your-own-apple-team).

**Local checks.** `scripts/test keeper` builds the keeper with the cached pinned toolchain and runs all of its suites. To run single suites by hand, from the repository root with `EVIDENCE` pointing at the build directory, run the following commands.

```sh
export PYTHONDONTWRITEBYTECODE=1
p=prototypes/keeper-m0
python3 "$p/shell_test.py"
python3 "$p/compare.py" zig --smoke
python3 "$p/status_test.py"
```

`Shell.test_lifecycle` compares the serialized VT snapshots before and after every viewer detaches, including cursor and mode bytes. It verifies Bash's PID, parent and changed working directory, two simultaneous screen attachments, exact input received by a blocking read, resize ownership and handoff, duplicate startup, final output, child reaping and socket removal. `Shell.test_shell_exit_code` checks that `exit 17` reaches the invoking process. `Shell.test_launch_requires_exact_arguments_and_private_directory` covers invalid arguments, directory permissions and an occupied path. The smoke test exercises the original benchmark child. `HostFixture.test_integration_fixture_entry_point` exercises the original no-argument status FIFO and watch through blocked, working, clear and exit.

## Experimental managed shell (Zig)

Run `"$EVIDENCE/rosta" --managed-shell` in a fresh mode-0700 directory to start the same disposable Bash child. Same-UID observers can attach a screen, watch status or request a preview. To take control, a screen must send `G` while control is free. The keeper checks the connected peer against the host signature from `scripts/install-host`. A failed check or busy grant closes the requesting connection. Only the granted connection can send input or resize. Closing it releases control at the last PTY size. Paired hosts observe by default. A project-signed host with `TAMOK_KEEPER_MANAGED_SEND=1` can negotiate Send on a managed shell.

Run the following from the repository root with the pinned build artifacts in `EVIDENCE`. Set `TAMOK_TEST_SIGNED_HOST` to a signed project host that supports `TAMOK_KEEPER_ONLY_DIRECTORY` to include the live identity test. That test starts a separate host on an ephemeral loopback port with its own data and keeper directories.

```sh
TAMOK_TEST_SIGNED_HOST="$HOME/.local/bin/tamok-host" \
    prototypes/keeper-m0/build.sh managed-test
```

`ManagedShell.test_lifecycle` repeats the shell checks with a temporary keeper that accepts Apple's signed `/usr/bin/nc` as the controller. `Production.test_fixture_identity_cannot_claim_control` checks that the regular binary refuses that same peer. The build removes the fixture binary on exit.

**Where the peer check runs.** The check needs Security.framework, which adds about 0.5 MiB to a process once loaded and about 2 MiB after one successful check. The keeper links neither Security nor CoreFoundation and loads them at the first check in a process.

- **Grants.** The keeper checks `J`, `C`, `G` and `L` in its own process.
- **Size-control admission.** With `--size-control`, a serial worker in the keeper checks each new connection’s kernel audit token. The event loop closes the connection unless it receives a positive answer within 1.5 seconds. `ManagedShell.test_stalled_size_admission_serves_the_controller_and_refuses_the_late_peer` checks that the existing controller can type and read its shell output while a new connection waits.
- **Watch capability lines.** The name a `W` handshake returns only tells the watcher what to offer, and every grant is checked again. The keeper therefore starts a copy of its own executable with `--verify-peer`, the connection as descriptor 3, a pipe as standard output, `/dev/null` as standard input and error, and an empty environment. The copy writes `H` for the host or `O` for another peer and exits. The keeper never runs a watch's check itself, also after a grant has loaded Security, so a keeper that is only watched never loads it. If the copy cannot start or ends without a valid answer, the watcher gets the read-only capability line. A keeper whose executable has been removed therefore offers new watchers reading only. The arguments, descriptors and answer bytes of `--verify-peer` are a contract with running keepers, which start whatever program is at their path.
- **A watch waits, the session does not.** The keeper's event loop polls the pipe in place of that watch connection, so PTY output, the controller and other viewers are served while the copy runs. After 1.5 seconds without an answer the keeper signals the copy and answers the watcher with the read-only capability line. The host drops a watch that has no status row after 2 seconds, so the answer reaches it in time and the session is listed for reading. That watch stays read-only until the host opens a new one. The keeper waits for no child: it signals the copy and removes its process entry on a later turn of the loop.

`ManagedShell.test_verified_watch_leaves_the_peer_check_out_of_the_keeper` bounds the keeper's footprint growth across three verified watches and shows that the first grant loads the check. `ManagedShell.test_watch_is_read_only_when_its_executable_is_gone` deletes the executable before the watch, which is then read-only while a grant still succeeds. `ManagedShell.test_watch_is_read_only_when_the_child_gives_no_answer` puts a program that exits without an answer, and one that writes another byte, at the keeper's path. `ManagedShell.test_stalled_watch_check_does_not_hold_the_shell` puts one there that never answers: a command typed meanwhile runs and its output arrives, the watcher is offered a read-only session at the deadline, and the copy's process entry is gone soon after. `ManagedShell.test_stalled_watch_check_after_a_grant_does_not_hold_the_shell` repeats that in a keeper that has loaded Security. `KeeperWatchCheckTests.stalledWatchCheckListsTheSessionForReading` runs the host's monitor against such a keeper and gets the session with read-only capabilities. The seeded streams in `stream_properties.zig` run watches against a copy that answers, ends without an answer or never answers, and check that only a verified host is offered more than reading. `Production.test_replaced_executable_changes_the_advertisement_but_never_a_grant` puts a keeper that accepts `nc` at the running keeper's path: `nc` is then offered the keyboard and is still refused `J`, `C`, `L` and `G`.

## Read retained history (Zig)

The Zig keeper reserves 64 MiB of virtual address space for history before it
starts its child. macOS backs the ring a page at a time as rows arrive. Set
`TAMOK_KEEPER_HISTORY_BYTES` in the keeper or launching host environment to
choose a decimal byte count from 32768 through 67108864. Invalid values fail
startup. The ring stores rendered primary-screen rows and evicts complete rows
oldest first. The existing `TAMOK_KEEPER_HISTORY_ROOT` separately enables the
local disk reader. [History fixtures](history_test.py)

A ring of 1 MiB or more is kept packed (TAM-145). It is divided into blocks of
262,144 bytes. Once the writer is 65,536 bytes past a block, the block waits to
be packed. The event loop packs one waiting block in place with LZFSE each time
it has had nothing to handle for 20 ms, counted from the end of the last handler,
and returns the pages the block no longer needs. A poll that another deadline
or a signal ends early packs nothing. A block is packed as four pieces of 65,536
bytes with a poll between them, so input that arrives meanwhile waits for one
piece and the rest of the block follows after the next quiet period. Output that keeps arriving is therefore stored plain and packed
when it stops. A block that does not shrink by an eighth stays plain. The keeper loads
libcompression and reserves its work memory when the first block is ready, so a
session with little history pays for neither. Positions, cursors, eviction and the
budget count plain bytes, so readers see no difference. A page read unpacks into
one spare block, which the keeper returns after the reply. A write into a packed
block unpacks it in place first. `history_ring.zig` runs a packed ring against a
plain ring through appends, long rows, reflows, resets, page reads and packing one
piece at a time, and fails if a readable byte lies in memory the ring gave back.
Its three quiet-period tests cover a slow handler, a poll cut short and input
between the pieces of a block.
`History.test_packed_ring_keeps_every_row_through_eviction_and_reflow` fills an
8 MiB ring past its budget in a real keeper, waits for the footprint to fall
below five eighths of the budget, reflows the ring twice and fills it again.

The terminal's blank pages go back to the system when a session rests (TAM-145).
libghostty-vt zeroes a grid page it will use again and keeps it, so a session
that has printed 800 rows holds 800 KiB of page memory of which 370 to 720 KiB is
zero bytes. Between one and two seconds after the last event it handled, the
event loop overwrites every run of three or more resident all-zero pages of that
memory with a copy of untouched memory (`blank_pages.c`, `rest.zig`). A zero page reads the same before and
after, so the terminal is unchanged, and a page costs memory again when it is next
read or written. The visit is a row of steps that each ask the kernel about at most
8 regions and 16 pages. The loop polls without waiting between two steps, and
anything that arrives is handled first and ends the visit. `blank_pages_check.c` runs in `build.sh` and requires the same VT
dump from a terminal that keeps its pages and one that gives them back after
every batch of a seeded stream, that many visits in a row leave little blank
memory behind, and that every step stays within its limits in an address space of
1,500 fragments and in one with 64 MiB reserved. `History.test_blank_terminal_pages_go_back_after_a_rest`
waits for the footprint of a real keeper to fall, then compares its screen and
its archived rows, prints into the pages that were given back and reflows.

Paired clients request the newest window with `readTerminalHistory`. The optional
`older` cursor on a response becomes `before` on the next request. Each page holds
up to 256 earlier physical rows. The newest page also includes the current primary
grid when it fits. Earlier pages end immediately before the previous page. A single row that
exceeds the page size continues at a UTF-8 scalar boundary. A rendered row
larger than the entire retention budget evicts its predecessors and leaves a
size marker. Eviction or a reflow can expire a cursor. A new newest-window request starts again. The
keeper owns the bytes until it exits. A viewer may detach or replace the paired
host between reads. [Paired restart test](../../packages/host/Tests/TamokHostTests/KeeperPairedHistoryTests.swift)

The local `history.v1` name is a hard link to the session socket. The host checks
its device and inode when discovering support. The one-shot request consists of
`01 48 00 00` and an eight-byte big-endian exclusive position (zero for newest).
The reply holds `01 48`, the column count (zero if unspecified), a reserved zero,
the next eight-byte cursor, a four-byte payload length and the plain UTF-8 text.
The frame cap is 65,536 bytes including its header. An empty page has zero text
bytes and a zero cursor. An invalid position closes the socket without a reply.
The reader takes no control grant. [Keeper](keeper.zig) · [Host reader](../../packages/host/Sources/TamokHost/Adapters/Keeper/KeeperHistory.swift)

## One-shot paired screen preview (Zig)

The host requests a status watch with `01 57 01 00`. A supporting keeper sends the ASCII line `screen-v1\n` once, immediately before its initial status row. Older Zig keepers return their ordinary status row. The host advertises `readScreen` only for a watch with the preamble and a valid row. A legacy `01 57 00 00` watch starts with the ordinary row on either keeper.

For each capture the host opens a fresh, same-UID socket to the watched endpoint and sends `01 53 00 00`. The response fields are in wire order.

| Bytes | Meaning |
| --- | --- |
| 0–1 | Version `01`, operation `53` (ASCII S) |
| 2–3 | Legacy preview dimensions (1–160 cols, 1–64 rows; wide-PTY screens use `N`/`Q`/`S` wide frames up to `500 × 200`) |
| 4–7 | Unsigned big-endian UTF-8 VT payload length, at most 65,536 bytes |
| 8 onward | Exactly that many bytes, followed by EOF |

The keeper measures the grid and formats its active cells in one event-loop turn. This works on either terminal buffer and excludes scrollback. It sends the frozen response on the nonblocking socket and immediately releases the viewer slot. The host accepts only a complete response within two seconds. A full viewer table, formatting overflow, short write or invalid response can skip a capture. A subscribed host retries on its usual screen polling interval. The four local viewer slots are shared by status watches, captures and live viewers.

`Endpoint.test_one_shot_preview_is_framed_atomic_and_bounded` keeps a capture unread while the child switches buffers and publishes a status update. It checks overflow, recovery and the child's input queue. `KeeperPairedTests.pairedScreenAfterLastDetachPreservesLocalShellControl` pairs with a disposable loopback host, reads Bash's retained grid after detach, then checks input and kernel PTY size with a local controller attached. The paired screen subscription exposes periodic previews. Standalone shell control uses the local viewer socket.

Build the pinned Zig keeper first using the reproduction steps below. Keep its source directory available to the scripted child. From the repository root run the focused host and paired checks.

```sh
export TAMOK_TEST_KEEPER="$EVIDENCE/rosta"
export TAMOK_TEST_HOST="$EVIDENCE/host-build/debug/tamok-host"
swift build --package-path packages/host --scratch-path "$EVIDENCE/host-build" \
    --force-resolved-versions -j 3 --product tamok-host
swift test --package-path packages/host --scratch-path "$EVIDENCE/host-build" \
    --force-resolved-versions -j 3 --filter Keeper
```

To include an older v0 keeper binary in that run, set `TAMOK_TEST_LEGACY_KEEPER` to that executable path, with its fixture source directory still available. `olderKeeperRetainsStatusThroughPairedHost` checks its capabilities, write refusal, clear, reconnect and exit through the same host.

## Replay a keeper recovery schedule

`recovery.sh` runs `KeeperPairedTests.seededShellRecovery` sequentially for seeds **68, 83 and 85**. Pass one unsigned 32-bit integer to replay a single schedule. Use the pinned archives from **Reproduce on an Apple Silicon Mac** below. From the repository root, with `EVIDENCE` set to their absolute build directory, run the following commands.

```sh
p=prototypes/keeper-m0
"$p/build.sh" zig
swift build --package-path packages/host --force-resolved-versions -j 3 --product tamok-host
"$p/recovery.sh"
"$p/recovery.sh" 85
```

The launcher runs the Swift test and all its fixture children. Each seed gets a fresh private directory, an interactive Bash child, an ephemeral loopback host and one pairing. The Python driver shuffles eight events and chooses the PTY dimensions, burst lengths and cursor targets. The same seed repeats the operations. Each successful run prints a SHA-256 digest of the schedule and the elapsed fixture time. A failure prints the seed, invariant and replay command. The driver has a 90-second watchdog per seed.

| Event | What the test checks |
|---|---|
| Burst and detach | Bash redraws the same row repeatedly and moves the cursor away from the last text. A live viewer leaves between two halves of one cursor movement. A preview reader closes one byte into a v1 payload. A fresh capture must decode to the expected cells and cursor. |
| Slow observer | One reader keeps the old preview pending while a second reads the next grid. A separate live observer stops draining during 32 acknowledged bursts and must reach EOF while the controller advances. |
| Control and size | A smaller local viewer attempts a resize and a busy grant. The controller must still deliver input. After a controller handoff, the next grant must retain the kernel PTY size. Bash reports its PID, parent and dimensions on every burst. |
| Paired host replacement | The paired client checks its read-only capability and an explicit write refusal. The test stops the first host, advances two events, starts a replacement over the same private pairing store, then reads the retained screen and the next live update with the original device token. |

The shell's output marker follows its last cursor command. Readers compare the decoded grid and cursor with an independently constructed expected screen using the pinned VT library. Polling deadlines bound waits for these markers. Transport chunk boundaries, timestamps and process IDs can vary across runs.

On 30 November 2026 the corpus passed twice on an Apple M5 Pro (Mac17,9), arm64 macOS 27.2 (26B123), with Zig 0.17.1 ReleaseFast, libghostty-vt 1.0.2, Swift 6.4.2 and system Python 3.9.6. The paired test took 12.305 s and 62.129 s. Both runs produced 40 acknowledged bursts per seed and the following schedule digests.

| Seed | PTY size | Schedule SHA-256 |
|---|---|---|
| 68 | 105x31 | `3837bb77d237949b7a5123ab7e6b9493c51dbf7d05d7ccad09ac8ec4e9a65ca2` |
| 83 | 97x31 | `8cc3a6d0697793fa6baa872900ae0bbf8889d94ef0a080aa53a8e343dab583a3` |
| 85 | 88x33 | `8e1b5843acb6b6cf181383600e3c01a9533d035a61c0ce5c47453aed09348d46` |

This historical M0/K1 note recorded the initial disposable-shell milestone; rosta has since shipped as Tamok Workspace's default terminal backend with direct in-process attach (`LocalRostaTransport`), wide PTYs (`500 × 200`), progressive scrollback streaming, splits, and restart-surviving layouts. [Keeper conformance fixtures](../../packages/host/Tests/TamokHostTests/Conformance/KeeperConformance.swift)

## Detached Program Status in the Zig Fixture

A host can attach after a permission report and see which activity needs attention, even when the child reported with zero viewers. The child uses the Program Status Protocol (OSC 7501), revision 0.4. The host reads the result through fixture-local socket operations. [Public protocol specification](https://www.superlogical.com/rex/docs/build/program-status)

| Request to `keeper.v1` (hex) | Response |
| --- | --- |
| `01 57 00 00` (`W`) | Immediately sends the most urgent record. Sends another summary after each accepted replacement or removal. Each UTF-8 row has six tab-separated fields (state, kind, progress, effective app, title and message) in that order. LF ends the row. Empty fields denote absent values. An empty store sends the single-field row `none\n`. |
| `01 44 ii 00` (`D`) | Returns one UTF-8 row and closes the socket. The first field is the record ID (empty for the root), followed by a tab and the same six fields as `W`. The unsigned byte `ii` selects index 0 through 255, oldest update first. An absent index returns `none\n`. Each request reads the current store. Indices can change between requests. |

The host receives plain display text and the effective app of the selected record. The row buffer caps are 2,400 bytes for `W` and 2,529 bytes for `D`, including LF. A lower-priority update can repeat the current `W` row. The host can discard incomplete rows on disconnect and reattach for a current summary. A command on an established watch closes it. Terminal input belongs to the separate `A` screen connection. Only the fixed capability reply and primary device attribute reply flow from the status parser to the child. The keeper answers a bare probe once, using the request's BEL or ST terminator and listing the five supported states and three blocked kinds. [Pinned response fixture](https://github.com/ghostty-org/ghostty/blob/573c4a21e02311ae87844af26b6a7a179f82858e/src/terminal/c/terminal.zig#L5515)

**Selection and lifetime.** The keeper ranks blocked, working, error, done and idle in descending order. Among equals the latest update wins. A report replaces all fields at its exact path. A missing app inherits from the nearest ancestor with an app, including the root. Clearing `job` removes `job` and its descendants while preserving `jobs`. A shell prompt or child exit removes working and blocked records at every depth. The watcher receives any resulting summary before EOF on exit. RIS clears every record. Neither a screen switch nor a soft reset clears the store.

**Bounds.** The scanner accepts at most 4,096 bytes per OSC, including framing. IDs have up to eight 1–32-byte ASCII segments and 128 bytes overall. Inserting a 257th distinct ID evicts the least recently updated record. The event loop owns one 4 KiB PTY read and one pending fixed reply of at most 80 bytes. Up to four viewers share the keeper. Each socket requests a 16 KiB send buffer. Live Zig viewers retain up to 64 KiB of unsent VT per slot. Status watches still close on a short write.

The record store has a compile-time ceiling of 384 KiB. Each record owns its ID, app, title and up to 512 bytes of message. The root and up to 64 children can each retain a longer message of up to 2,048 bytes. When all child long-message buffers are in use, another long child message retains its longest complete UTF-8 prefix within 512 bytes, dropping a trailing emoji joiner at the cut. Replacing, clearing or evicting a record releases its buffer. The keeper validates the entire input before trimming for storage.

**Text.** Title and message accept up to 192 and 2,048 decoded UTF-8 bytes. Invalid UTF-8, over-limit input or a C0, DEL or C1 control rejects the report. Display preserves the original UTF-8 spelling, combining marks, variation selectors and pictographs. Unicode 17.0 format characters drop out, including bidi overrides. An emoji joiner survives between pictographs, including after a variation selector or skin-tone modifier. Line and paragraph separators become spaces and outer whitespace is trimmed. Consumers should render fields as plain text associated with the originating socket. They must never interpret a status row as authorization.

### Verify a Host Observer

The disposable fixture below starts a keeper in a private directory. Its first reports create an idle root with app `fixture` and a blocked permission request at `build/check`. Once `status-phase` contains `blocked`, point the host observer at `$fixture_dir/keeper.v1`. Its first `W` row contains the inherited app and the message `Gjennomgå 東京 👩🏽‍💻`.

```sh
# Set EVIDENCE to the absolute path containing the built rosta executable.
fixture_dir=$(mktemp -d /tmp/tamok-status.XXXXXX)
mkfifo -m 600 "$fixture_dir/status-steps"
(cd "$fixture_dir" && exec "$EVIDENCE/rosta") &
keeper_pid=$!
```

Write one step at a time with `printf 'working\n' > "$fixture_dir/status-steps"`, then `clear`, then `exit` in the same way. After `working` or `clear`, the child atomically updates `status-phase` once it receives the following DA1 reply. The last step closes the PTY. Reap the fixture with `wait "$keeper_pid"`. The automated check drives this entry point through the socket.

```sh
python3 prototypes/keeper-m0/status_test.py HostFixture.test_integration_fixture_entry_point
```

The full `status_test.py` run also exercises ancestor replacement, independent siblings, ties, prompt/reset/exit, eviction at 256 records, long-message exhaustion and reuse, Unicode text limits, observer isolation and exact reply bytes with zero, one and two viewers. `program_status.zig` and `status_text.zig` test frame limits, owned bytes and UTF-8 cut points.

**Scope.** The fixture ends when its child exits. In production, Tamok Workspace uses rosta as its default local terminal backend with native OSC 7501 and OSC 7577 support.

## Reproduce on an Apple Silicon Mac

From the repository root, set an absolute evidence directory outside the checkout. The fetch script verifies the two release archive SHA-256 digests before extraction. The build script uses the installed Apple compiler, the pinned Zig 0.17.1 compiler and the macOS slice of the XCFramework. The default zmx path is in relay.py. Set `M0_ZMX` to an absolute executable path on another Mac. The measured binary’s SHA-256 was `5b473c87e72aa1dbe35d7b6f40a2ab80edacb2800d7598ba3f05f70c2f21aa1b`.

```sh
export EVIDENCE="$(mktemp -d /tmp/keeper-evidence.XXXXXX)"
export PYTHONDONTWRITEBYTECODE=1
p=prototypes/keeper-m0
"$p/fetch.sh"
"$p/build.sh"
"$EVIDENCE/zig-aarch64-macos-0.17.1/zig" test "$p/program_status.zig" -O ReleaseSafe \
    --cache-dir "$EVIDENCE/zig-cache" --global-cache-dir "$EVIDENCE/zig-global"
python3 "$p/status_test.py"
python3 "$p/boundaries.py"
"$p/failures.sh"
"$p/footprint.sh"
for round in 1 2 3; do "$p/echo.sh" || break; done
python3 "$p/report.py" > "$EVIDENCE/results.json"
scripts/lint
```

Use `compare.py swift --smoke` for a four-key functional check. A full echo run requires the replay, resize and four warm-up echoes to succeed. Each footprint configuration runs the selected executable through the same live smoke before its warm-up period. Pass backend names to rerun a subset, for example `footprint.sh zig zmx`. Builds publish binaries by rename after linking succeeds. Each footprint JSON replaces its predecessor only after the measurement and cleanup succeed.

## Simulate the keeper with seeded faults (TAM-164)

`sim_keeper.zig` runs the keeper's real event loop (`keeper.runObserved`) against an in-memory `io.h`, linked in place of `io.c`. Each seed builds one scenario (`sim/schedule.zig`):

- a managed or size-controlled shell;
- 4–14 viewer connections, each with a role: screen, terminal attach (`L`), watch, one-shot grid, keyboard grant, paste, status or an invalid frame;
- PTY output with colours, cursor moves, wide and combining characters, terminal queries the keeper must answer, and sometimes a burst larger than a viewer's 64 KiB queue.

Until 600 simulated milliseconds, reads and writes are partial, sockets return `EAGAIN`, readers are slow or stalled, the PTY sometimes has no room for a screen keystroke, and connections close abruptly. After that the faults stop, and a fresh connection must get the keyboard and deliver its turn.

A model of the protocol predicts every byte each viewer must receive. A second libghostty-vt terminal fed the same output supplies the screens. It is set up like the keeper's terminal: it tracks the first active row, as the keeper's history does, because libghostty grows a grid with a tracked row differently, and it reflows the primary screen with its scrollback limits lifted. The model never asks the keeper who owns input or which bytes a viewer is owed. After every event the simulator checks:

- no viewer receives a byte out of order or twice, and the keeper's queue for a viewer holds exactly the bytes still owed;
- at most one viewer holds input, and only that live viewer's bytes reach the PTY;
- a keystroke the PTY had no room for reaches it before anything else from its owner, and the keeper reads nothing more from that owner meanwhile;
- buffers stay within their bounds;
- the keeper closes a connection only for a reason the model allows;
- once the faults stop, every connected viewer receives everything, and the last keyboard turn arrives.

```sh
zig build test                              # includes the named seeds in sim/seeds.txt and seeds 0..199
zig build sim -- --seeds 100000             # a long local range
zig build sim -- --seed 4711 --trace        # one seed, every simulated event printed
```

On 6 December 2026, seeds 0–99,999 passed in about 40 minutes on the project Mac, including the wait for a build slot.

Each failure is appended to `~/.tamok-sim/failures.jsonl` with its seed, error, step, simulated time and commit, marked `-dirty` when tracked keeper files have local changes. A crash is recorded the same way, and the run continues at the next seed. So is a seed that runs longer than `--seed-timeout` seconds of wall-clock time (default 60). The keeper can stall between simulated polls, where the simulator's own progress check never runs, so the supervisor kills the simulator and records the seed as `timeout`. `--max-failures` must be at least 1. [Supervisor tests](sim/run_test.py) When a seed finds a keeper bug, fix the keeper and add the seed to `sim/seeds.txt` with a name. Seeds that exposed a gap in the model are named there too. The simulator refuses to run in GitHub Actions.

**Injected-bug check.** `sim/injected-bug.patch` makes the keeper drop the last byte of output it queues behind earlier output, the kind of mistake that loses a byte for a slow screen viewer. With the patch applied, 161 of the 204 fixed seeds failed with `ReplayOrLiveFIFO` on 6 December 2026:

```sh
git apply sim/injected-bug.patch
zig build sim -- --fixed --max-failures 250  # must fail
git apply -R sim/injected-bug.patch
```

## Compare with other multiplexers (TAM-167)

`compare.py` also attaches tmux, GNU screen, dtach, abduco, shpool and Zellij through their own clients in a PTY, as it does zmx. The relay in `relay.py` holds one attach command per tool.
- **Isolation.** Each session runs `fixture.sh` in its own temporary directory with its own sockets, `HOME` and XDG directories, so it cannot reach a session outside the run.
  - shpool gets `--dir`, because it otherwise starts the shell in the account's home directory.
  - abduco gets a socket path instead of a session name. Its own path adds the user and host name, and a long host name can pass the 104-byte socket limit.
  - Cleanup also stops any process whose command line names the session's directory, such as a server whose session never became usable.
- **Attach and detach.** The first attach creates the session. Closing the client's PTY detaches it; screen and shpool are detached with their own command first.
- **Zellij.** Under this headless client Zellij ignores a layout's command and opens its default shell. The relay therefore starts the session in the background, runs the fixture in a new pane with `zellij run`, and closes every other pane before the first client attaches.
- **A fixture that never starts.** The client's screen is written to the mode's stderr before the run fails.
- **Preflight.** The keepers and zmx keep the replay and resize preflight. The other tools skip it, because their replay, multi-client and sizing rules differ by design, and run the warm-up and the timed echo only.
- **Echo endpoint.** For those tools the echo ends when the parsed grid holds one more `<a>`/`<b>` marker than before the key and the newest marker is the key's, because a redrawing multiplexer may resend older markers. The raw-bytes timestamp is that chunk's arrival; the parsed timestamp follows its parse.

`backends.sh` runs `footprint.sh` first, then four balanced echo rounds of 1,000 keys (forward, reverse, forward, reverse), for every backend given. The footprint goes first so that a slow echo phase cannot starve it. `backends.sh footprint` and `backends.sh echo` run one phase. Each configuration and round prints a timestamped line when it starts and ends. The machine, runner image, tool versions and pacing are written with the raw results to `$EVIDENCE/backends`. `M0_KEYS` and `M0_SETTLE` shorten a harness check; results keep 1,000 keys and 300 s.

- **Pacing.** The pause before each key is a 25 ms `time.sleep`. On GitHub's virtual Mac that sleep took 28–185 ms (median 84–127 ms per backend), so the runner sets `M0_PACING=spin`, which waits by spinning and keeps the 25 ms interval. Each echo result records its pacing.

- **One server per session.** Each session gets its own server, which overstates tmux and shpool: one server normally holds all their sessions.
- **screen on macOS.** The system's screen starts each window through `login`, which runs as root, so its footprint is reported as null.
- **Zellij's default interface.** Zellij keeps its default tab and status bars, as tmux keeps its status line.

The manual `m1-benchmark` workflow runs both phases once on GitHub's standard Apple-silicon runner (`macos-26`). Because hosted runner hardware can vary across runs, `backends.sh` records its own machine manifest. Verified 9-multiplexer cloud VM results are published in `README.md`, `BENCHMARKS.md`, and `docs/M1-BENCHMARKS.md`.

## Workload and endpoints

One uninterrupted replay supplies the reference grid. The second replay pauses after clearing the grid and printing BEGIN. Closing the viewer also exits its host relay. The harness releases the child to finish 20 timed updates with zero viewers, including an alternate-screen switch, combining mark and wide character. A new relay and viewer restore the grid. A second viewer advertises 80 × 24 against the 120 × 40 session. Both decode the logical grid with the same headless VT library. The oracle compares formatted active-screen text and cursor coordinates with the uninterrupted replay. The fixture reports its kernel PTY size after each resize attempt. The keeper's physical size changes only when the explicitly granted viewer resizes. zmx uses its native leadership policy.

The four-byte request format is major (1), operation, x, y. A attaches with viewport dimensions. In fixture mode G takes free size control, R requests columns/rows and K sends one whitelisted fixture key. Closing releases control. An accepted screen attachment receives a bounded VT snapshot followed by live bytes. The Zig keeper resumes short writes when the socket becomes writable. Exceeding the 64 KiB queue drops that viewer. The Swift benchmark drops a viewer on a short write. The benchmark relay connects directly to the local keeper.

The echo script runs all three workloads together and saves each backend’s start and end times, load averages and individual samples in a fresh evidence subdirectory. Each timed loop sends 1,000 alternating keys with a 25 ms pause after each response. One clock starts before dispatch. The first timestamp ends when the viewer receives the complete Bash echo through the relay. The second ends after the viewer parses those bytes with libghostty-vt. The raw arrays and nearest-rank p95/p99 for both endpoints are recorded. Neither endpoint observes display presentation.

The footprint pass runs six configurations side by side. Each starts one headless viewer process and warms the VT library, waits five minutes for the zero-session baseline, then creates three shells and samples Darwin physical footprint after another five minutes. The mean per session, `mean_incremental_bytes`, is (viewer change + relay total + keeper total) / 3. Children and external processes have their own entries. `mean_total_bytes` also adds each backend's own server, intermediate and client processes. Compare backends on that figure: a multiplexer has no keeper process, so its first figure leaves out the server that holds the session. The two keepers can start unopened. The zmx CLI creates each detached session by attaching once. Python viewer and relay footprints characterize this harness only.

The decision thresholds are 25 ms p95 and 40 ms p99 to a presented echo, and mean incremental physical footprint of 2 MiB per listed unopened session and 12 MiB per attached terminal. This headless workload has no display presentation timestamp. Metal/SwiftTerm presentation and the integrated UI/host memory deltas remain open gates.

## M0 decision

Keep zmx as the production default and TAM-68 open. All three backends passed the disposable reconnect and resize checks. Across three loaded-machine rounds of 1,000 keys each, Swift and Zig exchanged the lowest PTY-arrival p95. The matched five-minute attached harness means were 10.36 MiB for Swift and 10.22 MiB for Zig. A follow-up AppKit/Metal probe measured visible echoes and native fixture footprints. The [benchmark record](BENCHMARKS.md) includes pinned headless rounds and process attribution.
