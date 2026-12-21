---
title: Benchmarks & Methodology
description: Transparent, reproducible memory, CPU, wakeup, and keystroke-latency benchmarks comparing rosta against 8 multiplexers and Tamok Workspace against 7 desktop apps.
section: security-benchmarks
order: 2
popular: true
popularDesc: Neutral cloud VM 9-multiplexer results, clean-profile 8-app desktop comparison, and methodology.
keywords: [benchmarks, performance, ram, memory, cpu, wakeups, latency, rosta, zmx, tmux, orca, supacode, opencode]
---

Performance claims only matter when the hardware, profile isolation, commands, and caveats are published alongside the numbers. Every benchmark below was captured with Tamok's open harness scripts (`apps/macos/Benchmarks/bench` and `prototypes/keeper-m0/backends.sh` / `compare.py`).

<div class="doc-callout" data-tone="note">
  <p class="doc-callout-title">Hardware &amp; pending baseline note</p>
  <p>Multiplexer results were measured both on a neutral GitHub-hosted Apple Silicon VM (<code>macos-26</code>, Apple M2 Pro Virtual) and locally on an Apple M5 Pro (48 GiB, macOS 27.2). Desktop app comparisons ran on AC power on the same Apple M5 Pro. Physical bare-metal Apple M1 (16 GiB / 60 Hz) presentation runs remain pending and are clearly marked as such.</p>
</div>

## 1. Nine-multiplexer suite on neutral cloud Apple Silicon (`macos-26` VM)

Run on a clean GitHub-hosted Apple Silicon runner (`VirtualMac2,1`, Apple M2 Pro Virtual, 5 cores, 14 GiB RAM, `macOS 26.7.3`, 13 December 2026): 300 s detached + 300 s attached aging (`n = 3` sessions each), followed by 4 balanced interleaved rounds × 1,000 keys (**36,000 timed keystrokes total**, 0 failures).

| Backend (`macos-26` VM) | Detached server | Attached server | Attached total *(incl. relay)* | Echo p50 *(round med)* | Echo p95 | Echo p99 |
|---|---:|---:|---:|---:|---:|---:|
| **rosta (`zig`)** | **1.02 MiB** | **1.05 MiB** | **11.69 MiB** | **0.219 ms** | **0.329 ms** | **0.374 ms** |
| `zmx 1.0.2` | 2.60 MiB | 2.61 MiB | 14.49 MiB | 0.244 ms | 0.422 ms | 0.494 ms |
| `zmx 0.8.1` | 2.58 MiB | 2.57 MiB | 14.34 MiB | 0.344 ms | 0.493 ms | 0.562 ms |
| `tmux 3.8` | 2.90 MiB | 2.85 MiB | 16.30 MiB | 0.358 ms | 0.505 ms | 0.619 ms |
| `screen 5.0.3` | 1.34 MiB | 1.35 MiB | 13.30 MiB | 0.208 ms | 0.372 ms | 0.443 ms |
| `dtach 0.9` *(no VT)* | 0.75 MiB | 0.75 MiB | 12.39 MiB | 0.146 ms | 0.290 ms | 0.351 ms |
| `abduco 0.6` *(no VT)* | 0.70 MiB | 0.70 MiB | 12.40 MiB | 0.149 ms | 0.287 ms | 0.393 ms |
| `shpool 0.11.7` *(no VT)* | 4.04 MiB | 4.09 MiB | 17.28 MiB | 0.149 ms | 0.240 ms | 0.290 ms |
| `zellij 0.46.1` | 22.17 MiB | 21.66 MiB | 43.31 MiB | 0.431 ms | 0.610 ms | 0.728 ms |

- **Lightest attached footprint of all nine multiplexers:** **11.69 MiB** total (**1.02 MiB** detached / **1.05 MiB** attached keeper).
- **Lowest p95 &amp; p99 latency among the full VT-stateful multiplexers tested:** lower than `zmx 1.0.2` across p50/p95/p99 (`0.219 / 0.329 / 0.374 ms` vs `0.244 / 0.422 / 0.494 ms`), `tmux 3.8` (`0.358 ms` p50), and `zellij 0.46.1` (`0.431 ms` p50).
- **Local M5 Pro 10-round suite (90,000 keys, `0.2.10`):** rosta again led attached footprint (**11.71 MiB** vs `zmx 1.0.2` 14.90 MiB) and median p50 latency (**0.269 ms**, 7/10 round wins across all 9 backends vs `zmx 1.0.2` 0.341 ms); standalone CLI `rosta attach` measured **2.42 MiB** combined (1.16 MiB keeper + 1.27 MiB native C client) and Workspace in-process attach measured **1.16 MiB/tab**.

## 2. Clean-profile 50-round AC desktop comparison (8 apps + trimmed `tamok-host`)

Measured 17 December 2026 on AC power (Apple M5 Pro, macOS 27.2, `bench passive` / `proc_pid_rusage`, **50 balanced alternating rounds**, 15 s settle + 15 s 1 Hz sample, **500 measurements total, 0 failures**). Every Electron app ran with a fresh `--user-data-dir` empty profile, Tamok Workspace, SupaCode, and OpenCode Desktop ran in isolated empty `HOME` + `CFFIXED_USER_HOME` directories, and trimmed `tamok-host` (2-thread SwiftNIO + `MallocSpaceEfficient=1`, matching its LaunchAgent) was measured both clean idle (`0` sessions) and live steady state:

| Desktop app (clean profiles, 50 AC rounds) | Stack | Procs | Median RAM (95% CI, excl. children) | Idle CPU | Idle wakeups / s | Notes |
|---|---|---:|---:|---:|---:|---|
| **Tamok Workspace `0.3.1`** | Native SwiftUI + AppKit | 1 | 46.2 MiB (`±0.14`) | 0.04% | 0.5 / s | Standalone Workspace |
| **`tamok-host`** *(clean idle / live active)* | Native Swift | 1 | 5.0 / 25.2 MiB (`4.96` med, mean `4.98 ±0.02`) | 0.86% / 4.72% | 1.9 / 15.3 / s | Full stack: 51.2 MiB idle (2 procs, 2.5 / s); 71.4 MiB live |
| SupaCode `0.11.6` | Native SwiftUI + `libghostty` | 1 | 83.1 MiB (`±0.06`) | 0.18% | 6.4 / s | — |
| OpenCode Desktop `2.6.6` (10 rounds, 21 December) | Native Rust | 1 | 85.1 MiB (`±1.85`) | 0.44% | 13.3 / s | `+28.6 MiB` in 2 children |
| Herdr `0.1.21`¹ | Native SwiftUI / Rust | 1 | 88.6 MiB (`±0.04`) | 0.40% | 9.3 / s | `+2.2 MiB` child |
| cmux `0.65.2` | Native AppKit + `libghostty` | 2 | 243.6 MiB (`±1.43`) | 3.12% | 138.9 / s | — |
| Paradev `2.0.16` | Electron | 7 | 544.6 MiB (`±0.91`) | 0.51% | 103.8 / s | — |
| Daintree `0.54.0` | Electron | 8 | 604.2 MiB (`±3.27`) | 1.55% | 104.1 / s | `+8.6 MiB` child |
| Orca `1.4.280` | Electron | 7 | 870.9 MiB (`±6.36`) | 17.60% | 242.2 / s | `+18.7 MiB` child |

**OpenCode Desktop:** OpenCode 2.6.0 replaced Electron with a native Rust app on 17 December 2026, after the 50-round suite had measured 2.5.1 (256.4 MiB). Version 2.6.6 was measured on 21 December with the same method over ten rounds, with 2.5.1 (254.4 MiB) and Tamok Workspace (47.4 MiB) as controls; both landed within 3% of the 50-round figures. [OpenCode 2.6.0](https://opencode.ai/changelog/v2.6.0)

1. **Statistical stability &amp; Herdr settle note:** Filtering strictly to quiet `comparable: true` rounds (`load1m < 3.75`) shifts every median by less than `0.3%` (Tamok Workspace `46.20`, `tamok-host` `4.99`, SupaCode `83.12`, Herdr `88.61`, Orca `873.83 MiB`). Even against Herdr's deeper 20 s-settled memory floor (`59.1 MiB` on 16 December), Tamok's complete Mac + iPhone stack (`51.2 MiB`) remains lower.

## 3. Heavy 16-tab desktop workload (40 worktrees, 5 interleaved rounds)

Measured on Apple M5 Pro (`Workspace 0.1.14`, 10 Git repos × 3 linked worktrees = 40 checkouts, 5,000 ScreenCaptureKit-timed keys/arm, 500 tab switches/arm, 4-tab 100 lines/s output flood, 10 MiB burst, `0.00 MiB` swap, 0 missed keys):

| Metric (median across 5 rounds) | **Workspace (rosta + Metal)** | **Workspace (`zmx` + Metal)** | **SupaCode `0.11.6`** |
|---|---:|---:|---:|
| **Idle RAM, 16 tabs (total)** | **160.4 MiB** | 205.9 MiB (−22%) | 438.1 MiB (−63%) |
| **Helper RAM, 16 tabs** | **18.6 MiB** (`1.16/tab`) | 68.4 MiB (`4.28/tab`) | 65.3 MiB (`4.08/tab`) |
| **Process count, 16 tabs** | **33 procs** (`0` attach) | 49 procs (`16` attach) | 49 procs (`16` attach) |
| **Key to glyph (p50 / p95 / p99)** | **16.8 / 24.4 / 29.2 ms** | 16.7 / 26.4 / 30.6 ms | 25.8 / 35.0 / 35.7 ms |
| **4-tab 100 l/s flood CPU** | **16.04%** | 18.44% | 32.47% |
| **Idle CPU / wakeups (16 tabs)** | **0.58% / 4.4 / s** | 0.58% / 3.7 / s | 0.68% / 24.5 / s |
