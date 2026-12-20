# Benchmark record

## Nine-multiplexer local (M5 Pro) & neutral cloud VM (`macos-26`) records · 2026-12-13

Two 9-multiplexer cohorts added pinned `zmx 1.0.2` against Workspace `0.2.10` (500 × 200 wide PTY support):

- **Neutral GitHub-hosted Apple Silicon VM (`macos-26`, Apple M2 Pro Virtual, 5 cores, 14 GiB RAM, macOS 26.7.3, 4 rounds × 1,000 keys = 36,000 keys, `M0_PACING=sleep`):**
  - **Attached footprint (#1 lightest of all 9):** rosta (`zig`) **11.69 MiB** total (**1.02 MiB** detached / **1.05 MiB** attached keeper) vs `dtach` 12.39, `abduco` 12.40, `screen 5.0.3` 13.30, `zmx 0.8.1` 14.34 (`2.58` server), `zmx 1.0.2` 14.49 (`2.60` server), `tmux 3.8` 16.30 (`2.90` server), `shpool 0.11.7` 17.28, and `zellij 0.46.1` 43.31 MiB.
  - **Echo latency (#1 fastest full VT multiplexer):** rosta **0.219 / 0.329 / 0.374 ms** (round-med p50 / p95 / p99; pooled `0.214 / 0.457 ms`) vs `zmx 1.0.2` `0.244 / 0.422 / 0.494 ms` (−10 % p50, −22 % p95, −24 % p99), `zmx 0.8.1` `0.344 / 0.493 / 0.562 ms`, `tmux 3.8` `0.358 / 0.505 / 0.619 ms`, `screen 5.0.3` `0.208 / 0.372 / 0.443 ms`, and `zellij 0.46.1` `0.431 / 0.610 / 0.728 ms`.
- **Local Apple M5 Pro (`Workspace 0.2.10`, 10 balanced rounds × 1,000 keys = 90,000 keys + 300 s/300 s footprint):**
  - **Attached footprint (#1 lightest of all 9):** rosta **11.71 MiB** total (`1.45` detached / `1.48 MiB` attached keeper) vs `abduco` 12.59, `dtach` 12.68, `zmx 0.8.1` 14.66 (`3.01` server), `zmx 1.0.2` 14.90 (`3.03` server), `tmux` 17.38, `shpool` 17.78, `zellij` 43.66 MiB.
  - **Echo latency (#1 fastest median p50, 7/10 round wins):** rosta **0.269 ms** round-med p50 (**0.277 ms** pooled) vs `abduco` 0.298, `screen` 0.322, `dtach` 0.323, `zmx 0.8.1` 0.333, `shpool` 0.337, `zmx 1.0.2` 0.341 (−21 % p50), `tmux` 0.380, `zellij` 0.756 ms.
  - **CLI `rosta attach` (`n = 3`, `0.2.10` signed `tamok-keeper` + `rosta-attach`):** detached **1.094 MiB**, attached **1.157 MiB** + `rosta-attach` **1.266 MiB** = **2.423 MiB combined** (still lighter than every other multiplexer). Full tables in [`docs/M1-BENCHMARKS.md`](../../docs/M1-BENCHMARKS.md#neutral-cloud-apple-silicon-multiplexer-suite).

## Forked peer verification & native `rosta-attach` · 2026-12-12

On the same Apple M5 Pro (`Mac17,9`, macOS 27.2, `Workspace 0.1.14`), macOS `Security.framework` / `CoreFoundation` peer verification moved into a short-lived forked helper (`verified_terminal_peer`), Workspace switched to direct in-process `LocalRostaTransport`, and CLI `rosta attach` switched to the native C `rosta-attach` binary.

- **CLI `rosta` (`n = 3` sessions, 120 × 40 PTY):** detached `tamok-keeper` **1.094 MiB** (`[1.094, 1.094, 1.094]`), verified attached `tamok-keeper` **1.156 MiB** (`[1.156, 1.156, 1.156]`, down −46.4 % from `2.157 MiB`), native C `rosta-attach` client **1.250 MiB** (`[1.250, 1.250, 1.250]`), **2.406 MiB combined** (lighter than `dtach 0.9` at `2.45 MiB`, `abduco 0.6` at `2.47 MiB`, `screen 4.00.03` at `3.16 MiB`, `zmx 0.8.1` at `4.47 MiB`, `tmux 3.8` at `7.21 MiB`, and `zellij 0.46.1` at `32.90 MiB`).
- **Workspace `0.1.14` (5 paired rounds, 16 tabs):** direct in-process `LocalRostaTransport` uses **1.16 MiB/tab** (`18.57 MiB` across 16 keepers, 0 attach processes) vs `68.40 MiB` (`4.28 MiB/tab`, 32 processes) for `zmx 0.8.1` — saving **45.5 MiB** total RAM (`160.4` vs `205.9 MiB`, 5/5 rounds) and **277.7 MiB** vs SupaCode `0.11.6` (`438.1 MiB`, 5/5 rounds). See [`docs/M1-BENCHMARKS.md`](../../docs/M1-BENCHMARKS.md#heavy-16-tab-desktop-workload).

## Eight-multiplexer headless record · Zig 0.17.1 ReleaseFast · 2026-12-11

Mac17,9, Apple M5 Pro, 15 logical CPUs, 48 GiB, arm64 macOS 27.2, AC power, nominal thermal state. rosta (`zig-keeper`, `Workspace 0.1.9`) ran side by side against seven installed multiplexers: `zmx 0.8.1`, `tmux 3.8`, `zellij 0.46.1`, `shpool 0.11.7`, `screen 4.00.03`, `dtach 0.9`, and `abduco 0.6`. `footprint.sh` held three sessions per backend for 300 s detached and 300 s attached, followed by ten balanced interleaved rounds of 1,000 keys each (**10,000 keys per backend, 80,000 timed keystrokes total**, 0 failures). One-minute load ranged from 3.48 to 5.07.

| Backend | Detached backend (MiB) | Attached backend (MiB) | PTY p50 ± 95 % CI (ms) | PTY p95 ± 95 % CI (ms) | PTY p99 ± 95 % CI (ms) | Parse p95 ± 95 % CI (ms) | rosta wins (p50/p95) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | :---: |
| **rosta (`zig`)** | **1.43** | **1.48** | **0.282 ± 0.002** | **0.390 ± 0.007** | **0.482 ± 0.013** | **0.423 ± 0.008** | baseline |
| `abduco 0.6` (no VT) | 1.17 | 2.47 | 0.320 ± 0.002 | 0.441 ± 0.006 | 0.555 ± 0.018 | 0.451 ± 0.007 | 10/10 · 10/10 |
| `dtach 0.9` (no VT) | 1.17 | 2.45 | 0.329 ± 0.002 | 0.459 ± 0.014 | 0.578 ± 0.028 | 0.470 ± 0.014 | 10/10 · 10/10 |
| `screen 4.00.03` | 1.59 | 3.16 | 0.322 ± 0.004 | 0.447 ± 0.008 | 0.565 ± 0.027 | 0.457 ± 0.007 | 10/10 · 10/10 |
| `shpool 0.11.7` | 4.56 | 7.42 | 0.329 ± 0.004 | 0.457 ± 0.012 | 0.566 ± 0.015 | 0.467 ± 0.013 | 10/10 · 10/10 |
| `zmx 0.8.1` | 3.02 | 4.47 | 0.341 ± 0.008 | 0.472 ± 0.012 | 0.585 ± 0.030 | 0.506 ± 0.014 | 10/10 · 10/10 |
| `tmux 3.8` | 3.43 | 7.21 | 0.369 ± 0.004 | 0.514 ± 0.013 | 0.624 ± 0.028 | 0.525 ± 0.013 | 10/10 · 10/10 |
| `zellij 0.46.1` | 22.38 | 32.90 | 0.621 ± 0.032 | 0.909 ± 0.030 | 1.120 ± 0.069 | 0.932 ± 0.031 | 10/10 · 10/10 |

In five additional interleaved rounds with a 9.3 MiB non-repeating Swift source corpus, rosta held **1.49 / 2.73 / 21.73 MiB** at 0 / 1 / 64 MiB of output (retaining all 64 MiB compressed in place) compared to `zmx 0.8.1` at 3.05 / 12.81 / 13.37 MiB (capped around 10 MiB), and stayed faster on 1,000 keys sent immediately after a 10 MiB burst (**0.279 / 0.398 ms** p50/p95 vs 0.336 / 0.463 ms). Across 1 → 32 detached sessions (15 s settle), rosta scaled linearly at **1.09 MiB/session** (**34.76 MiB** at 32 sessions vs `zmx` **98.89 MiB**) with **0.000 % CPU and 0.00 wakeups/s** over 60 s idle at 16 sessions (`herdr 0.9.5` single server: 10.95 MiB, 0.031 % CPU, 7.98 wakeups/s). See [`docs/M1-BENCHMARKS.md`](../../docs/M1-BENCHMARKS.md) for full app and backend results.

## Keeper against zmx, headless · Zig 0.17.1 ReleaseFast · 2026-12-07

Mac17,9, Apple M5 Pro, 15 logical CPUs, 48 GiB, arm64 macOS 27.2, on AC power. The keeper uses libghostty-vt 1.0.2 with history compression, blank terminal page reclamation at rest, and the allocator settings the host passes to every keeper. zmx is 0.8.1. `backends.sh all zig zmx` ran with build queues paused. One-minute load was 4.4 to 5.5.

No display is involved. Memory is the physical footprint of each process. The echo timer starts when the key is written to the viewer's connection and stops when the echoed byte arrives there.

### Physical-footprint cohorts

Each row is the mean per session in MiB, with three sessions aged 300 seconds against a zero-session viewer baseline aged 300 seconds. All four configurations ran in the same window. The total adds the viewer delta, the harness's relay and the backend's own processes, and leaves out the shell.

| Backend | View | Viewer Δ | Harness relay | Keeper | External server | External client | Shell | Total |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Keeper | Detached | 0.00 | 0 | 1.02 | 0 | 0 | 1.48 | 1.02 |
| Keeper | Attached | 0.08 | 9.85 | 1.06 | 0 | 0 | 1.48 | 11.00 |
| zmx | Detached | 0.02 | 0 | 0 | 3.06 | 0 | 1.39 | 3.07 |
| zmx | Attached | 0.07 | 9.97 | 0 | 3.04 | 1.44 | 1.39 | 14.51 |

The keeper holds a detached session in 1.02 MiB where the zmx daemon holds it in 3.06 MiB. Attached, the keeper's 1.06 MiB compares with 4.47 MiB for the zmx daemon and its attached client. The Python relay belongs to the harness and costs both about the same.

The sessions of this harness print little, so the keeper's history and its terminal pages are almost empty here. A keeper that has printed 900 to 6,000 rows and rests holds 1.2 to 1.4 MiB, and one that has verified its host for keyboard control holds about 2.0 MiB. The zmx figures for such sessions were not measured.

### Headless echo

Four balanced rounds of 1,000 keys per backend (keeper, zmx; zmx, keeper; and again). Every round passed the replay and resize checks before timing. Values are nearest-rank p50 / p95 / p99 in milliseconds from the individual samples.

| Round | Backend | PTY arrival p50 / p95 / p99 | Headless parse p50 / p95 / p99 |
| ---: | --- | ---: | ---: |
| 1 | Keeper | 0.268 / 0.445 / 0.521 | 0.290 / 0.491 / 0.572 |
| 1 | zmx | 0.317 / 0.462 / 0.548 | 0.337 / 0.495 / 0.588 |
| 2 | Keeper | 0.274 / 0.412 / 0.528 | 0.296 / 0.443 / 0.558 |
| 2 | zmx | 0.347 / 0.518 / 0.636 | 0.369 / 0.560 / 0.692 |
| 3 | Keeper | 0.280 / 0.425 / 0.517 | 0.302 / 0.464 / 0.564 |
| 3 | zmx | 0.346 / 0.494 / 0.589 | 0.368 / 0.530 / 0.630 |
| 4 | Keeper | 0.283 / 0.413 / 0.526 | 0.305 / 0.451 / 0.569 |
| 4 | zmx | 0.324 / 0.481 / 0.578 | 0.345 / 0.515 / 0.619 |
| Pooled, 4,000 keys | Keeper | 0.278 / 0.427 / 0.523 | 0.300 / 0.467 / 0.569 |
| Pooled, 4,000 keys | zmx | 0.335 / 0.485 / 0.596 | 0.357 / 0.521 / 0.643 |

The keeper's p50 was lower than zmx's in each of the four rounds, by 0.04 to 0.07 ms. These times are far below the 2026-11-29 record further down. That run had a one-minute load of 25.9 to 38.6 where this one had 4.4 to 5.5, it ran its backends in the same window where this one ran them one after the other, and it used an earlier keeper. The two runs show that difference in conditions. They do not separate the effect of any one of them.

This run does not measure a presented frame, the Mac app or the production host, and it is one window on one machine. The raw-evidence directory `backends-0707` holds the per-key arrays, every footprint sample and `machine.txt`.

## Pinned comparison · Zig 0.17.1 ReleaseFast · 2026-11-29

Mac17,9, 15 logical CPUs, 48 GiB, arm64 macOS 27.2 (26B123), Apple Swift 6.4.2 (`-O -swift-version 6`), Apple Clang 21.0.0 (`-O2` for shared C) and zmx 0.8.1. The official Zig archive SHA-256 was `75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d`. Both prototypes used libghostty-vt 1.0.2 XCFramework SHA-256 `15477209ce86ad1c944f217e925c84acf796ecc51aba7a935aaa1a7769890bd6`, macOS static archive SHA-256 `fcbb29db7655373cad6460c0fcc7eec4d5a0b08b396708b4cab3da0aea2c6c5f`. Build manifests include source and executable hashes.

### Repeated headless echo

Each of the nine runs has 1,000 valid keys. All three backends passed the replay and resize checks before timing. Values are nearest-rank p95 / p99 in milliseconds, computed from individual samples. Across the three rounds, the common measurement window was 148.8, 151.9 and 154.8 seconds. System load was sampled every five seconds.

| Round | Backend | PTY arrival p95 / p99 | Headless parse p95 / p99 | Actual dispatch spacing p50 / p95 | One-minute load range |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 | swift | 70.3 / 98.1 | 72.6 / 101.0 | 146.5 / 197.7 | 31.3–38.6 |
| 1 | zig | 76.8 / 115.4 | 80.1 / 119.0 | 146.8 / 207.4 | 31.3–38.6 |
| 1 | zmx | 88.3 / 122.7 | 92.6 / 128.9 | 153.7 / 216.9 | 31.3–38.6 |
| 2 | swift | 79.3 / 114.3 | 80.6 / 121.6 | 147.1 / 204.9 | 30.7–38.1 |
| 2 | zig | 77.6 / 104.1 | 79.2 / 116.0 | 147.8 / 206.1 | 30.7–38.1 |
| 2 | zmx | 91.8 / 124.3 | 97.0 / 132.8 | 154.4 / 221.4 | 30.7–38.1 |
| 3 | swift | 78.1 / 109.1 | 80.2 / 109.2 | 151.2 / 205.8 | 25.9–33.1 |
| 3 | zig | 76.5 / 104.7 | 77.2 / 110.2 | 152.3 / 204.9 | 25.9–33.1 |
| 3 | zmx | 97.7 / 121.2 | 98.9 / 122.4 | 158.2 / 224.1 | 25.9–33.1 |

The 25 ms sleep began after each reply. Median time between actual dispatches was 146.5–158.2 ms across these runs. The recorded socket times include Bash, PTY transport, the host relay and scheduling. Swift had the lowest socket p95 in round 1 and Zig in rounds 2 and 3. This loaded-machine ranking gives no consistent latency winner. Presented p95/p99 remain unmeasured for all three backends.

The raw-evidence directory contains the per-key arrays, dispatch offsets, UTC timestamps, five-second load and swap telemetry, binary manifests, preflight logs and failed attempts. The recomputed stable results JSON has SHA-256 `c091cf4dfffa40ea423ff9c5e5a5d7baa8ad0f1e895181dcf71af76ea798d523`. The separate 0.15.2 report has SHA-256 `c0856a311f934bfdd285aca9076980fcf57cc647e351f8b29bd565673e2b0d7f`. Raw samples remain local.

### Simultaneous physical-footprint cohorts

Each row is the mean per session in MiB after at least 300 seconds, using three sessions and one zero-session viewer baseline aged for at least 300 seconds. All six configurations ran in the same window. One-minute system load was 38.9 at session creation and 33.5 at sampling. The total includes the viewer delta, host relays and keepers. Raw byte records retain the baseline, final viewer footprint and every component sample.

| Backend | View | Viewer Δ | Host relay | Keeper | External server | External client | Child | Harness total |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Swift | Unopened | 0.02 | 0 | 1.41 | 0 | 0 | 1.42 | 1.43 |
| Swift | Attached | 0.10 | 8.78 | 1.47 | 0 | 0 | 1.43 | 10.36 |
| Zig | Unopened | 0.02 | 0 | 1.32 | 0 | 0 | 1.42 | 1.34 |
| Zig | Attached | 0.10 | 8.72 | 1.40 | 0 | 0 | 1.42 | 10.22 |
| zmx | Detached | 0.08 | 0 | 0 | 3.03 | 0 | 1.35 | 0.08 |
| zmx | Attached | 0.13 | 8.84 | 0 | 3.03 | 1.40 | 1.36 | 8.97 |

The observed Zig keeper used 0.09 MiB less per unopened session and 0.07 MiB less when attached. One cohort of this synthetic shell cannot establish the advantage across session types. The zmx daemon and attached CLI add 3.03 and 1.40 MiB per session respectively. The real Mac UI and production host were absent from this measurement.

## Exploratory run · Zig 0.15.2 ReleaseFast · 2026-11-29

**Keep zmx as the default. The language decision stays open.** All three backends restored the uninterrupted fixture’s text and cursor, kept the same live child, ignored the second viewer’s resize and accepted the controller’s resize. The spike exercised terminal state, process lifetime and the local host relay. Display presentation and integrated Mac UI/host footprint remain unmeasured.

Mac17,9, arm64, 15 logical CPUs, 48 GiB, macOS 27.2 (26B123), Apple Swift 6.4.2, Zig 0.15.2 and bundled zmx 0.8.1. The matched runs overlapped for 159 seconds. One-minute system load was 31.3 at the start and 29.8–31.9 at finish. Other builds were active. The machine had 18.9 GiB of swap in use shortly before this run.

| Backend · 1,000 keys each | PTY echo at viewer socket p95 / p99 (ms) | Headless VT parse complete p95 / p99 (ms) | Presented p95 / p99 |
| --- | ---: | ---: | --- |
| Swift | 103.7 / 176.2 | 105.0 / 182.4 | Unmeasured |
| Zig | 97.9 / 158.7 | 99.4 / 166.4 | Unmeasured |
| zmx | 121.4 / 205.1 | 121.7 / 205.1 | Unmeasured |

Five-minute physical footprints below are in MiB per session. Viewer is the change from the five-minute zero-session baseline divided by three. Relay, keeper, child and each external zmx process are the mean of three independently sampled processes. The harness total is viewer change + relay + keeper. Adding the external columns gives the total cost excluding the synthetic shell.

| Backend | View | Viewer Δ | Host relay | Keeper | External server | External client | Child | Harness total | Load start → end |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| Swift | Unopened | 0.02 | 0 | 1.42 | 0 | 0 | 1.40 | 1.44 | 84.5 → 32.0 |
| Swift | Attached | 0.12 | 8.66 | 1.50 | 0 | 0 | 1.42 | 10.28 | 84.5 → 31.2 |
| Zig | Unopened | 0.02 | 0 | 1.32 | 0 | 0 | 1.41 | 1.34 | 108.0 → 41.2 |
| Zig | Attached | 0.09 | 8.66 | 1.39 | 0 | 0 | 1.41 | 10.14 | 108.0 → 40.3 |
| zmx | Detached | 0.07 | 0 | 0 | 3.03 | 0 | 1.35 | 0.07 | 23.6 → 25.3 |
| zmx | Attached | 0.12 | 8.76 | 0 | 3.03 | 1.40 | 1.36 | 8.89 | 23.6 → 25.3 |

The Zig keeper used about 0.1 MiB less than Swift in these samples. The footprint runs used different load windows, and the Python relay accounted for most of the attached harness footprint. This single cohort per backend cannot establish a reproducible language advantage.

The separate serial sensitivity run used the same 0.15.2 artifact and 1,000 keys per backend. Its windows differed markedly. The Swift/Zig ordering reversed on this run.

| Backend | PTY arrival p95 / p99 ms | Parsed p95 / p99 ms | One-minute load start → end |
| --- | ---: | ---: | --- |
| Swift | 85.1 / 134.2 | 88.6 / 140.7 | 32.4 → 42.0 |
| Zig | 105.8 / 152.1 | 113.3 / 165.1 | 40.6 → 34.4 |
| zmx | 299.6 / 546.6 | 339.1 / 611.8 | 95.4 → 45.5 |

One attempted overlapping repetition timed out during replay setup on all three backends and produced zero latency samples. The subsequent harness allows 60 seconds for setup and retains the 8-second per-key deadline. Failed runs and four-key smoke summaries are indexed with the local raw evidence.

## TAM-77 acceptance evidence

The tests use an arm64 Darwin shim shared by the Swift and Zig event loops, one serialized libghostty-vt handle per keeper and the 1.0.2 public headers. Both executables drop the observer on a short or blocked nonblocking write. The application holds no per-viewer output backlog. The socket send-buffer request is 16,384 bytes.

| Check | Evidence and remaining scope |
| --- | --- |
| Viewer isolation at saturation | The ABI test filled a socket with 16,384 successful one-byte writes through the keeper send function. The next byte was rejected and the receiver drained exactly the accepted bytes. In a separate live test, a stalled observer disconnected while a healthy viewer consumed 64 paced 8 KiB bursts, then a newly attached viewer recovered the same screen. |
| Bounds and errors | Four simultaneous clients, four-byte request frames, 4 KiB PTY reads, a 64 KiB snapshot buffer, and a 160 × 64 resize limit. The live test rejected protocol major 2 and a 255 × 255 resize, then continued with the same child. The VT history limits request 128 lines and 64 KiB; library page granularity affects actual allocation. |
| Reattach and sizing | Each backend’s live smoke compared active-screen text and cursor to its uninterrupted fixture, confirmed the child PID, attempted a smaller observer resize and checked the controller’s resize via the kernel PTY. |
| Borrowed C data | The ABI test copied the borrowed OSC title into caller storage, changed the title, freed the terminal and checked the copied bytes. Keeper snapshot export uses a caller-owned fixed buffer. Disconnect during an allocated continuation export remains open. |
| Deterministic replay | Fixed case 68 sends a CUP prefix, detaches, finishes CUP while detached, then reconnects. The expected JOIN text location, full formatted text and cursor match the uninterrupted run. The fixture source and build manifest identify its chunks and revision. Protocol sequence, mode/status equivalence, per-viewer query reply counts and seeded randomized fault simulation remain open. |
| Ownership and failure paths | The keeper owns the master and reaps its child on normal exit. The PTY master is marked close-on-exec. Failed allocation during a live resize, post-spawn failure injection and descriptor-leak accounting remain open. The observed resize and reattach footprints are point samples and do not measure transient peaks. |


For the stricter replay rerun, the receiving viewer had to consume the complete incomplete-CUP prefix before detaching. The ignored observer output was 15,438 bytes for Swift and 15,436 bytes for Zig before EOF. Keeper-only footprint samples before resize, after resizing to 160 × 64, and after returning to 120 × 40 and reattaching were respectively 1,573,272 / 1,524,120 / 1,966,488 bytes for Swift and 1,458,560 / 1,409,408 / 1,802,624 for Zig. These are live boundary-test samples, distinct from the five-minute cohort results.
