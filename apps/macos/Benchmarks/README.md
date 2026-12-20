# Terminal App Benchmark

This harness measures any macOS terminal app from its bundle path. It runs the same fixture shell, workload and capture method against each app, so Tamok Workspace and the reference desktop app can be compared on one machine. It needs no `sudo`, adds no package dependency and is not part of the Workspace build. [Qualification method](../../../docs/M1-BENCHMARKS.md)

## Run It

Run `apps/macos/Benchmarks/test-memory-guard` to check the parser and sampling rules without opening Workspace.

```sh
app=$(apps/macos/Benchmarks/build-tamok)          # optimized Workspace with its own bundle identifier
apps/macos/Benchmarks/bench run --app "$app" --profile tamok --label workspace \
  --suites idle --tabs 0,4,16                      # background: no keyboard focus taken
apps/macos/Benchmarks/bench run --app "$app" --profile tamok --label workspace --foreground \
  --suites launch,keys,switch,flood,burst          # takes keyboard focus for several minutes
apps/macos/Benchmarks/bench passive --bundle-id <id> --seconds 60   # read-only sample of a running app
```

`bench` compiles the Swift sources and the C fixture shell with `swiftc -O` and `clang -O2` into `~/Library/Caches/tamok-benchmark`, keyed by a hash of the sources. Each `run` writes one JSON report to `--out` (default `./benchmark-results`). The report holds raw samples, distributions, the machine manifest and the app's version and executable hash. Its `comparable` field is false when the one-minute load average exceeded a quarter of the cores at the start or end. Treat such numbers as harness checks only.

`build-tamok` builds `-c release -Xswiftc -DTAMOK_KEYBOARD_FIXTURE`, copies `Sparkle.framework` into `Contents/Frameworks` and `TamokClient_TamokClient.bundle` into `Contents/Resources` as `build-local` does (without them the app stops at launch), and gives the bundle the identifier `local.tamok.benchmark-workspace`. The flag enables the disposable workspace: a private preferences suite, a Keychain file and a home under the per-user temporary directory, without any source of external sessions. `TB_PROFILE=1` adds `get-task-allow` so Instruments can attach. Leave it off for timed runs.

| Option | Default | Meaning |
|---|---|---|
| `--suites` | all six | `launch`, `idle`, `keys`, `switch`, `flood`, `burst` |
| `--launches` | 10 | Fresh launches. The first is reported separately from the rest. |
| `--tabs`, `--settle`, `--idle` | `0,4,16`, 20 s, 60 s | Idle tab counts, settling time before each sample and sample length |
| `--keys`, `--switches` | 1000, 100 | Spaced keys and tab switches |
| `--flood-tabs`, `--flood-rate`, `--flood-seconds` | 4, 100, 60 | Output workload |
| `--burst-bytes` | 10 MiB | One tab writes this much as fast as the app accepts it |
| `--repos`, `--worktrees` | 10, 3 | Fixture Git repositories for the Workspace sidebar (40 checkouts) |
| `--new-tab-menu`, `--select-tab-menu` | `File>New Tab`, `Window>Select Tab %d` | Menu paths for the `generic` profile |
| `--first-tab-button` | none | `generic` profile: a button, matched by title or accessibility description, that opens the first terminal when the New Tab menu item stays disabled until a terminal has focus |
| `--terminal-on-launch` | off | `generic` profile: the app opens a terminal by itself on launch |
| `--app-env` | none | `KEY=VALUE` for the app under test's environment; repeat for more. The harness's run variables win over the same key |
| `--after-launch` | none | A command run once the window is up, with `TB_APP_PID`, `TB_DEVELOPMENT` and `TB_RUN` set, for example to add the fixture repositories through the app's own CLI |
| `--window-size` | unchanged | `WIDTHxHEIGHT` in points, applied through Accessibility before measuring. The harness retries for 3 s until the window has that frame, and fails if it never does |
| `--window-origin` | `80,60` | `X,Y` of the window's top-left corner in points, for example to keep it clear of a system alert |
| `--app-arg` | none | An argument for a `generic` app; repeat for more, for example a private data directory |
| `--select-tab-key` | none | `generic` profile: select tab N with a key instead of a menu item, for example `cmd+%d`. The key goes to the app's process only |
| `--switch-pattern` | `random` | `random` switches to one of the other tabs at random; `cycle` always goes to the next tab |
| `--next-tab-menu` | none | With `--switch-pattern cycle`, the menu item that shows the next tab, for apps without one per tab. The harness tracks the selected tab and reaches tab N by pressing it |
| `--capture` | `window` | `region` films the window's area of the display instead of the window, for apps whose tabs are separate windows in the same frame |
| `--max-footprint` | none | Comma-separated `TABS=MIB` pairs with finite positive limits, for example `0=60,4=80,16=95`. The guard writes its report and exits with status 2 if the mean exceeds a limit, a required tab count is missing, or any app footprint read in its window fails. |

Every idle run also prints a `memory` line and writes `memory` into the report: the app's mean footprint at each tab count and, against the run with no tabs, its increment per terminal, with the helpers' increment (multiplexer processes) beside it, counting the multiplexer separately.

## Guards

- **Ready window.** Before it resizes the window, the harness waits up to 90 s until the app answers Accessibility, and logs the wait (`accessibility ready after N ms`). A start-up that blocks the main thread is therefore reported, not mistaken for a resize failure.
- **No alert over the window.** After placing the window, the harness fails the session if a window of CoreServicesUIAgent, UserNotificationCenter or SecurityAgent overlaps it. The idle suite reads process counters and no frames, so there it prints a note and continues. The harness never touches such a window.
- **Keys go only to the measured app.** Before every synthetic key and every tab switch, the harness checks that the topmost ordinary window belongs to the app under test. Otherwise it stops the key or switch suite with an error. Keys are posted to the app's process, never to the system event stream.

## How Each Metric Works

Every tab runs the fixture shell. The harness launches the app with `ZDOTDIR` pointing at a private `.zshenv` that replaces only an interactive zsh with [`fixture-shell.c`](fixture-shell.c). The shell registers itself, accepts commands on a FIFO and timestamps every key it reads and every echo it writes with `CLOCK_UPTIME_RAW`. The harness uses the same clock, and ScreenCaptureKit display times are converted to it.

| Metric | Method | Can see | Cannot see |
|---|---|---|---|
| Launch to window | Launch Services opens a new instance. The window server's list is polled every 2 ms for an on-screen normal window owned by that pid. | Process start, app initialization, first window | Whether the window is drawn and usable |
| Launch to typing | When the app is frontmost, the harness opens a terminal unless the profile says the app opens one itself. Once the fixture registers, it posts `p` every 5 ms until the fixture reads one. | Window, terminal creation, shell start and keyboard focus, end to end | A true cold start (see below) |
| Tab to typing | The first tab's clock starts when the harness presses the profile's first-tab control. Its Accessibility search for that control comes before and is reported apart (`tab-search`), as is the press until the app answers (`tab-press`). The harness then opens a second tab through the profile's next-tab menu item, the same item in every app, and times the press to the fixture's start (`second-tab-shell`) and to the first key it reads (`second-tab-to-typing`). | Menu or button action, terminal creation, shell start and keyboard focus, per tab | When an app that opens its first terminal by itself started it. Its first-tab clock starts at the end of setup, so only the second tab compares across apps. |
| Idle CPU, wakeups, memory | `proc_pid_rusage` at both ends of the window and physical footprint once a second. Processes are grouped as app, helpers and children. | CPU on all cores, package idle and interrupt wakeups, physical footprint including graphics memory the process owns. CPU of short-lived children the process already reaped, such as `git`, appears as reaped CPU. | GPU time, WindowServer compositing, and the CPU of children that exit unreaped |
| Key to glyph | One key at a time is posted to the app's pid. The fixture repaints a 24 × 3 block of full-block glyphs red or green. A ScreenCaptureKit stream of that block reports the display time of the first frame showing the new color. The next key follows 25–50 ms later. | Total latency, plus an input leg (dispatch to the fixture's read) and an output leg (fixture write to frame) | The display panel's scan-out after composition, and the HID and window-server routing that a physical key also passes through |
| Tab switch | Each of four tabs paints its own color. An Accessibility press on the profile's "select tab" menu item starts the clock. The first frame showing the target color stops it. | Menu action, view switch and first correct frame | Keyboard-shortcut matching, which takes well under a millisecond |
| Flood | Four tabs print 100 lines a second for the set time while tab 1 is visible. The harness records every frame ScreenCaptureKit composites for the window. | Frame rate, frame intervals and their share within 1.5 refresh periods or 1.5 output periods, plus CPU of all processes over the same window | The app's own frame deadlines. ScreenCaptureKit can drop frames under load, the same for every app. |
| Burst | Tab 1 writes the burst as fast as the PTY accepts it, then paints an end marker. The clock runs to the first frame showing the marker. | Time until the end of a large dump is on screen, with CPU over the same window | Where the bytes queue (multiplexer, PTY or app) |

### Launch environment

Launch Services gives an app the environment of the process that launches it, plus the variables the harness sets. Started from a terminal inside another terminal app, the app under test would inherit that app's session variables, such as `ZMX_SESSION`, its socket path and its tab identifiers. An inherited `ZMX_SESSION` makes every `zmx attach` in the app under test exit at once, so its tabs open without a shell. The `bench` script therefore runs the harness with the environment an app gets from the Dock: `HOME`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR`, `LANG` and launchd's default `PATH`.

### Process groups

The app is launched with a unique `TB_RUN_ID` in its environment. Every process that inherits it, such as a zmx client, a zmx daemon or a fixture shell, belongs to the run, together with the app's descendants. Fixture shells and other shells are reported as **children** and excluded from the app's figures. Everything else is a **helper**. Apps that pass their environment to their shells are grouped the same way. For an app that scrubs its environment, only its descendants are found, and the report's process counts show it. At the end the harness quits the app and ends every process that still carries the run's tag. It never signals a process without that tag.

### Input reaches only the launched instance

Keys go to the launched pid through `CGEvent.postToPid`, never to the session-wide event tap. A focus change can never send them to another app. On macOS 27.2, Command chords posted this way did not trigger SwiftUI menu shortcuts in Workspace, even as a full Command-down, key, Command-up sequence. The harness therefore opens and selects tabs through Accessibility actions on the launched instance's menu items and buttons. SwiftUI fills a menu only when it opens, so the harness opens and cancels a menu once when an item is missing or disabled. A menu can only be opened while its app is active, and buttons work in the background.

### What needs `sudo`

Nothing in the harness does. Two measurements remain unavailable without it:

- **GPU and package power.** `powermetrics` needs root. Without it, a GPU renderer's drawing cost is invisible to the CPU figures, while a CPU renderer's drawing counts in full. Workspace currently draws with Core Graphics on the CPU. Report this beside any CPU comparison with a GPU-rendered app.
- **Cold launch.** Emptying the file cache needs `sudo purge`. The first launch of each series is reported as `first-…`. It is cold only if the cache was purged beforehand.

## Measure the Reference Desktop App (Phase 2)

Preferences are stored per user and bundle identifier. `CFFIXED_USER_HOME` moves Foundation's home directory and so every file an app keeps under `~`, but on macOS 27.2 it did not move preferences. A second instance of an app the user already runs would read and write the user's own settings, saved tabs included. The harness refuses an app that is already running or already has preferences in `~/Library/Preferences`, except builds made for the benchmark: `build-tamok` and identifiers starting with `local.benchmark.`. It clears such a build's preferences before each launch.

The owner chose to build the reference app from its published source, which its licence permits for internal use and non-commercial research. The build lives in a scratch folder outside every repository and is never published. Before building, change the local copy so that it cannot reach the owner's own instance:

- a bundle identifier starting with `local.benchmark.`, so it gets its own preferences;
- its own Keychain service names, URL scheme and exported type identifiers, so it never reads the owner's credentials or receives the owner's links;
- no automatic update checks, and no analytics or crash-reporting keys.

Launch it with the harness's `generic` profile. Pass the paths of its tab menu items, for example `--new-tab-menu "File>New Terminal Tab" --select-tab-menu "File>Select Tab>Select Tab %d"`. If its New Tab menu item stays disabled until a terminal has focus, find what opens the first terminal. A button in the empty pane can be passed with `--first-tab-button`, but only if Accessibility exposes its title or description. If the app opens a terminal by itself once a checkout is focused, focus one in the `--after-launch` command and pass `--terminal-on-launch`. When no tab starts the fixture, the report says how many presses found an enabled control. The launch environment points `CFFIXED_USER_HOME`, `HOME`, `XDG_CONFIG_HOME` and `ZMX_DIR` into the run directory, so files, agent hook settings and terminal sessions stay there. Fingerprint the owner's preferences, application support, caches and agent settings before and after each run, and compare them. While the owner's own instance runs, it rewrites its preferences file every few seconds to a minute, so a changed hash alone does not show a leak. Also confirm that the copy's source never names the owner's preferences domain, and log each write time of that file with whether the copy was running.

If a source build is not possible, two fallbacks remain:

1. **A dedicated macOS account** with both apps installed. Nothing in the owner's account is touched. It needs an account password and about 30 minutes of setup.
2. **Back up and restore the owner's own state** while the owner has quit the app: copy and checksum its preferences (also through `defaults export`), application support, configuration, caches and HTTP storage into a timestamped folder outside `/tmp`, run, then restore every path, remove what the run added and verify the checksums, also after a failure or interrupt. A dry run lists what would be saved and restored.

In every case, run the two apps in paired, interleaved rounds with the same fixture shell, window size and repositories.
