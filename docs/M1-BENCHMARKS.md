# Tamok Benchmarks & Reproduction Guide

> **Status (December 2026):** Latest verified measurements cover (1) the neutral GitHub-hosted Apple Silicon VM (`macos-26`, Apple M2 Pro Virtual) 9-multiplexer headless suite, (2) the 50-round clean-profile AC desktop + `tamok-host` suite (`Workspace 0.3.1`, Apple M5 Pro), and (3) the 5-round paired 16-tab heavy desktop workload (`Workspace 0.1.14` + direct rosta, Apple M5 Pro). Bare-metal physical Apple M1 (16 GiB / 60 Hz presentation) reference runs remain pending.

## Methodology & Reproduction

Every benchmark below uses the open harness scripts in this repository (`apps/macos/Benchmarks/bench` and `prototypes/keeper-m0/backends.sh` / `compare.py`).

1. **Functional gate first:** Run `scripts/lint`, `scripts/test`, and `scripts/test keeper` on the same revision before timing.
2. **Isolation & power:** Run timed trials on AC power with builds and simulator tests paused. Every Electron app runs with a fresh `--user-data-dir` empty profile; Tamok Workspace, SupaCode, OpenCode Desktop, and `tamok-host` run with isolated empty `HOME` + `CFFIXED_USER_HOME` directories.
3. **Balanced order & uncertainty:** Alternate execution order across rounds, record machine metadata (chip, RAM, macOS build, load average, thermals, swap), and report medians alongside 95 % confidence intervals or round ranges. CPU figures from `proc_pid_rusage` exclude GPU time (`powermetrics` requires `sudo`).

See [`apps/macos/Benchmarks/README.md`](../apps/macos/Benchmarks/README.md) and [`prototypes/keeper-m0/README.md`](../prototypes/keeper-m0/README.md) for the exact harness commands and options, and [`.github/workflows/m1-benchmark.yml`](../.github/workflows/m1-benchmark.yml) for the manual cloud VM workflow.

## Neutral Cloud Apple Silicon Multiplexer Suite

Measured on a clean GitHub-hosted Apple Silicon virtual machine (`macos-26`, `VirtualMac2,1`, Apple M2 Pro Virtual, 5 cores, 14 GiB RAM, `macOS 26.7.3`, 13 December 2026) via [`.github/workflows/m1-benchmark.yml`](../.github/workflows/m1-benchmark.yml). All nine multiplexers aged 300 s detached and 300 s attached (`n = 3` sessions each), then ran four balanced interleaved rounds × 1,000 keys (**4,000 keys/backend, 36,000 timed keystrokes total**, 0 failures).

| Backend (`macos-26` VM) | Detached server (MiB) | Attached server (MiB) | Attached client / relay (MiB) | Attached total (MiB) | Echo p50 (ms, round med / pooled) | Echo p95 (ms, round med) | Echo p99 (ms, round med / pooled) |
|---|---:|---:|---:|---:|---:|---:|---:|
| **rosta (`zig`)** | 1.02 | 1.05 | 10.61 (relay) | 11.69 | 0.219 / 0.214 | 0.329 | 0.374 / 0.457 |
| `zmx 1.0.2` | 2.60 | 2.61 | 1.08 | 14.49 | 0.244 / 0.271 | 0.422 | 0.494 / 0.639 |
| `zmx 0.8.1` | 2.58 | 2.57 | 0.99 | 14.34 | 0.344 / 0.341 | 0.493 | 0.562 / 0.650 |
| `tmux 3.8` | 2.90 | 2.85 | 2.62 | 16.30 | 0.358 / 0.344 | 0.505 | 0.619 / 0.660 |
| `screen 5.0.3` | 1.34 | 1.35 | 1.14 | 13.30 | 0.208 / 0.217 | 0.372 | 0.443 / 0.462 |
| `dtach 0.9` *(no VT)* | 0.75 | 0.75 | 0.86 | 12.39 | 0.146 / 0.149 | 0.290 | 0.351 / 0.433 |
| `abduco 0.6` *(no VT)* | 0.70 | 0.70 | 0.86 | 12.40 | 0.149 / 0.163 | 0.287 | 0.393 / 0.520 |
| `shpool 0.11.7` *(no VT)* | 4.04 | 4.09 | 2.44 | 17.28 | 0.149 / 0.159 | 0.240 | 0.290 / 0.529 |
| `zellij 0.46.1` | 22.17 | 21.66 | 10.80 | 43.31 | 0.431 / 0.451 | 0.610 | 0.728 / 0.949 |

- **Footprint:** rosta recorded the lowest attached total across all nine backends (**11.69 MiB**, including the harness relay; **1.02 MiB** detached / **1.05 MiB** attached keeper). Standalone CLI `rosta attach` on Apple M5 Pro (`n = 3`, 120 × 40 PTY) measured **2.42 MiB combined** (1.16 MiB keeper + 1.27 MiB native C `rosta-attach`), and Workspace in-process attach measured **1.16 MiB/tab** with zero attach child processes.
- **Latency:** Among full VT-stateful multiplexers, rosta recorded the lowest p95 (`0.329 ms`) and p99 (`0.374 ms`). Byte-passthrough tools without a VT screen emulator (`dtach`, `abduco`, `shpool`) had lower p50 on the virtual runner because they do not maintain terminal state.
- **Caveats:** Each session runs its own server in the harness, which overstates `tmux` and `shpool` when many sessions share one server. See [`prototypes/keeper-m0/BENCHMARKS.md`](../prototypes/keeper-m0/BENCHMARKS.md) for the raw headless records.

## Clean-Profile Desktop Footprint

Fifty balanced alternating-order rounds (**500 measurements total, 0 failures**, 17 December 2026) ran unattended on AC power on an Apple M5 Pro (`Mac17,9`, 15 logical CPUs, 48 GiB RAM, macOS 27.2) comparing Tamok Workspace `0.3.1` and `tamok-host` (2-thread SwiftNIO `EventLoopGroup` + `MallocSpaceEfficient=1`) against seven desktop agent workspaces. Each target ran in an isolated clean profile, settled 15 s, sampled 15 s at 1 Hz (`bench passive` / `proc_pid_rusage`, 750 samples per target), and quit cleanly before the next launch. A 3-round confirmation run with 20 s settle + 30 s sample agreed closely (Workspace `47.2 MiB`, `tamok-host` `4.89 MiB`, full stack `52.1 MiB`, Herdr `91.4 MiB` + `2.2 MiB` child).

| Desktop app (50 balanced AC rounds, clean profiles) | Stack | Procs | Median RAM excl. children (MiB, mean ± 95 % CI) | IQR (MiB) | Children RAM (MiB) | Idle CPU (%) | Idle wakeups / s | Quiet rounds (`comparable`) |
|---|---|---:|---:|---:|---:|---:|---:|:---:|
| **Tamok Workspace `0.3.1`** *(disposable home)* | Native SwiftUI + AppKit | 1 | 46.2 (`46.27 ± 0.14`) | `46.0–46.4` | 0.0 | 0.04 % | 0.5 / s | 37/50 |
| **`tamok-host`** *(clean idle, 0 sessions)* | Native Swift | 1 | 5.0 (`4.98 ± 0.02`) | `4.9–5.0` | — | 0.86 % | 1.9 / s | 35/50 |
| `tamok-host` *(live daemon, active sessions)* | Native Swift | 1 | 25.2 (`23.37 ± 0.70`) | `20.5–25.3` | — | 4.72 % | 15.3 / s | 38/50 |
| SupaCode `0.11.6` *(disposable home)* | Native SwiftUI + `libghostty` | 1 | 83.1 (`83.09 ± 0.06`) | `83.0–83.2` | 0.0 | 0.18 % | 6.4 / s | 37/50 |
| OpenCode Desktop `2.6.6` *(isolated XDG + home, 10 rounds)*² | Native Rust | 1 | 85.1 (`84.50 ± 1.85`) | `84.5–85.3` | 28.6 | 0.44 % | 13.3 / s | 7/10 |
| Herdr `0.1.21` *(fresh empty workspace)*¹ | Native SwiftUI / Rust | 1 | 88.6 (`88.62 ± 0.04`) | `88.5–88.7` | 2.2 | 0.40 % | 9.3 / s | 34/50 |
| cmux `0.65.2` *(default empty workspace)* | Native AppKit + `libghostty` | 2 | 243.6 (`243.14 ± 1.43`) | `238.0–246.9` | 0.0 | 3.12 % | 138.9 / s | 33/50 |
| Paradev `2.0.16` *(clean `--user-data-dir`)* | Electron | 7 | 544.6 (`545.16 ± 0.91`) | `543.4–547.1` | 0.0 | 0.51 % | 103.8 / s | 25/50 |
| Daintree `0.54.0` *(clean `--user-data-dir`)* | Electron | 8 | 604.2 (`603.24 ± 3.27`) | `598.1–607.9` | 8.6 | 1.55 % | 104.1 / s | 35/50 |
| Orca `1.4.280` *(clean `--user-data-dir`)* | Electron | 7 | 870.9 (`869.16 ± 6.36`) | `852.6–889.0` | 18.7 | 17.60 % | 242.2 / s | 33/50 |

² **OpenCode Desktop:** OpenCode 2.6.0 replaced Electron with a native Rust app on 17 December 2026, after the 50-round suite had measured 2.5.1. On 21 December, `2.6.6` was measured in ten rounds with the same runner, settle time and sample length, in alternating order with two controls. Both controls landed within 3 % of the 50-round figures. [OpenCode 2.6.0](https://opencode.ai/changelog/v2.6.0)

| 10 rounds, 21 December 2026 | Procs | Median RAM excl. children (MiB, mean ± 95 % CI) | Range (MiB) | Children RAM (MiB) | Idle CPU (%) | Idle wakeups / s | Quiet rounds (`comparable`) |
|---|---:|---:|---:|---:|---:|---:|:---:|
| OpenCode Desktop `2.6.6` (Rust) | 1 | 85.1 (`84.50 ± 1.85`) | `80.2–89.2` | 28.6 | 0.44 % | 13.3 / s | 7/10 |
| Control: OpenCode Desktop `2.5.1` (Electron) | 5 | 254.4 (`255.05 ± 3.51`) | `247.7–266.7` | 41.9 | 1.59 % | 40.2 / s | 6/10 |
| Control: Tamok Workspace `0.3.1` | 1 | 47.4 (`47.42 ± 0.45`) | `46.4–48.3` | 0.0 | 0.04 % | 0.5 / s | 7/10 |

In the 50-round suite of 17 December, OpenCode Desktop `2.5.1` had a median of 256.4 MiB (`257.86 ± 1.14`), plus 32.6 MiB in children.

¹ **Load invariance & caveat:** Filtering strictly to quiet `comparable: true` rounds (`load1m < 3.75`) shifts medians by less than 0.3 % (`Tamok Workspace 46.20`, `tamok-host 4.99`, `SupaCode 83.12`, `Herdr 88.61`, `cmux 242.83`, `OpenCode 255.99`, `Paradev 544.79`, `Daintree 606.19`, `Orca 873.83 MiB`). Combined idle Tamok full stack (Workspace + `tamok-host`) measured **51.2 MiB** across 2 processes (`71.4 MiB` with the live host watching active sessions). Clean-profile idle RAM captures baseline runtime overhead; see the 16-tab workload below for active multi-tab behavior.

## Heavy 16-Tab Desktop Workload

Five balanced interleaved rounds (12 December 2026, Apple M5 Pro, AC power, `0.00 MiB` swap, nominal thermals) compared Tamok Workspace `0.1.14` (direct in-process rosta + Metal), Tamok Workspace `0.1.14` (`zmx 0.8.1` + Metal), and SupaCode `0.11.6` (isolated source build, `libghostty` + `zmx 0.8.1`) in a 1080 × 840 window with 10 Git repositories × 3 linked worktrees (40 checkouts). Each round ran 10 launches (50/arm), idle sampling at 0/1, 4, and 16 tabs (20 s settle + 30 s sample), 1,000 ScreenCaptureKit-timed keys (5,000/arm), 100 random tab switches (500/arm), 30 s of 4-tab 100 lines/s output flood, and a 10 MiB burst. All 15 runs completed with 0 missed keys, 0 missed switches, and 0 frames > 50 ms.

| Metric (median across 5 rounds; pooled where noted) | Workspace `0.1.14` (rosta) | Workspace `0.1.14` (`zmx`) | SupaCode `0.11.6` |
|---|---:|---:|---:|
| Idle RAM, 16 tabs — total (app + helpers + shells) | 160.4 MiB (mean 163.4) | 205.9 MiB (mean 205.7) | 438.1 MiB (mean 439.0) |
| Idle RAM, 16 tabs — helpers (16 keepers/daemons) | 18.6 MiB (`1.16/tab`) | 68.4 MiB (`4.28/tab`) | 65.3 MiB (`4.08/tab`) |
| Idle RAM, 16 tabs — app only | 121.8 MiB | 117.8 MiB | 353.0 MiB |
| Idle process count, 16 tabs (app + helpers + shells) | 33 procs (`0` attach) | 49 procs (`16` attach) | 49 procs (`16` attach) |
| Idle RAM, 4 tabs — total (helpers) | 117.4 MiB (`4.6 MiB`) | 126.0 MiB (`17.5 MiB`) | 275.9 MiB (`16.3 MiB`) |
| Idle RAM, 0 tabs (SupaCode min 1 tab) | 65.4 MiB | 65.3 MiB | 140.2 MiB |
| Idle CPU / wakeups, 16 tabs | 0.58 % / 4.4 / s | 0.58 % / 3.7 / s | 0.68 % / 24.5 / s |
| Key to glyph, p50 / p95 / p99 (round med) | 16.8 / 24.4 / 29.2 ms | 16.7 / 26.4 / 30.6 ms | 25.8 / 35.0 / 35.7 ms |
| Key to glyph, pooled 5,000 keys (p50 / p95 / p99) | 16.7 / 26.8 / 30.7 ms | 16.6 / 26.8 / 30.9 ms | 25.1 / 35.0 / 35.8 ms |
| Input leg / output leg, pooled 5,000 keys p50 | 0.82 / 15.77 ms | 0.83 / 15.78 ms | 0.89 / 24.20 ms |
| Launch to window / first typed key, warm p50 | 451.6 / 1,303.6 ms | 447.0 / 1,321.8 ms | 550.8 / 2,669.3 ms |
| First tab / second tab request to typing, warm p50 | 56.0 / 45.4 ms | 63.1 / 49.3 ms | 88.1 / 73.7 ms |
| Tab switch, pooled 500 switches (p50 / p95)¹ | 51.3 / 68.2 ms | 45.6 / 64.2 ms | 53.0 / 62.7 ms |
| 4-tab 100 l/s flood: total CPU (app / helpers) | 16.04 % (`13.4` / `1.4`) | 18.44 % (`15.0` / `2.4`) | 32.47 % (`29.1` / `2.3`) |
| 4-tab 100 l/s flood: total RAM / fps | 217.7 MiB / 60.1 fps | 234.4 MiB / 60.2 fps | 299.9 MiB / 60.2 fps |
| 10 MiB burst: writer done / total / total CPU / RAM | 139.5 / 206.3 ms / 202.8 % / 228.7 MiB | 199.4 / 257.2 ms / 275.3 % / 247.3 MiB | 200.2 / 221.4 ms / 372.2 % / 352.4 MiB |

¹ Display capture paced at 60 Hz (`60.1 fps` flood, `16.67 ms` per frame) during this run.

## Reporting Standards

Published benchmark updates include the fixture and commands, hardware manifest, version numbers, raw timing distributions, failed or excluded rounds with reasons, and separate sections for bare-metal and cloud VM hardware. Corrections or replication reports are welcome via GitHub Issues.
