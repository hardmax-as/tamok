# Linux and WSL2 host support (`tamok-host`)

Tamok's host daemon (`tamok-host`) and wire protocol (`TamokProtocol`) build and run on Linux
(`aarch64-linux-gnu`, `x86_64-linux-gnu`, and Windows Subsystem for Linux 2) alongside macOS.

## Prerequisites

- **Swift 6.2+** Linux toolchain (tested on `swift:6.2-noble` / Ubuntu 24.04).
- Standard Linux `/proc` and `/sys` filesystems (available on native Linux and WSL2).
- Optional transport: [Tailscale](https://tailscale.com) (`tailscale serve`) or SSH port
  forwarding (`tamok ssh-tunnel` / `ssh -L`; see [`docs/SSH-TRANSPORT.md`](SSH-TRANSPORT.md)).

## Building and testing on Linux

Build `tamok-host` directly on a Linux machine or inside WSL2:

```sh
swift build --package-path packages/host --product tamok-host -c release
```

Verify both `TamokProtocol` and `TamokHost` in a local Linux container from macOS using
OrbStack or Docker:

```sh
scripts/test-linux
```

`scripts/test-linux` mounts the repository read-only into `swift:6.2-noble`, copies `packages/`
into an isolated `/work` directory so macOS `.build/` artifacts are untouched, runs
`swift test --no-parallel` for `packages/protocol` and `packages/host`, and cross-compiles
`prototypes/keeper-m0` (`rosta`) C and Zig object files for `aarch64-linux-gnu` and
`x86_64-linux-gnu` when the local Zig toolchain is present.

## Data directory and secrets

- **Data directory:** `$TAMOK_DATA_DIR` if set, else `$XDG_DATA_HOME/tamok`, else
  `~/.local/share/tamok` (created with mode `0700`).
- **Push preview keys:** Stored in `preview-keys.json` inside the private data directory with
  mode `0600` (replacing macOS Keychain storage).
- **APNs direct push:** macOS Keychain APNs keys are unavailable on Linux; use the opt-in push
  relay (`docs/PUSH-RELAY.md`) if push notifications are desired from a Linux host.

## Platform behavior and security parity

- **Process inspection (`/proc`):** `LinuxProcessTable` reads bounded `/proc/<pid>/stat`,
  `/proc/<pid>/status`, `/proc/<pid>/cmdline`, `/proc/<pid>/cwd`, `/proc/<pid>/exe`,
  `/proc/<pid>/fd`, `/proc/stat` (`btime`), `/proc/sys/kernel/random/boot_id`, and
  `/proc/net/tcp{,6}` with strict byte and entry caps. Process names containing spaces or
  parentheses are parsed via the last `)` in `/proc/<pid>/stat`.
- **Power status (`/sys/class/power_supply`):** `LinuxPowerSupply` reads bounded `type`,
  `online`, `capacity`, and `status` files under `/sys/class/power_supply/*` and maps laptops,
  desktops, and VMs to `HostPower`.
- **Local hook socket authentication (`SO_PEERCRED`):** `HookSocket.trustedPeer` uses
  `SO_PEERCRED` on Linux (`cred.uid == geteuid()` and `/proc/<pid>/exe` matching
  `/proc/self/exe`) so local hook authentication is never weakened compared to macOS
  `LOCAL_PEERTOKEN`.
- **Cryptography:** On Linux, `TamokProtocol` and `TamokHost` use `swift-crypto` (`5.2.0`,
  already pinned in `packages/host/Package.resolved`) under `#if canImport(CryptoKit) ... #else
  import Crypto #endif`, keeping macOS and iOS dependencies unchanged.
- **Session sources:** `tmux`, `zmx`, `herdr`, Claude Code, Codex, OpenCode, Pi, and Kimi Code adapters
  build and run on Linux.

## WSL2 notes

- WSL2 runs a real Linux kernel with `/proc`, `/sys`, `AF_UNIX`, and `SO_PEERCRED`, so
  `tamok-host` behaves identically to native Linux.
- Expose `tamok-host` to your iPhone over Tailscale installed inside WSL2 (`tailscale serve`),
  or forward the loopback port over SSH.
- Keep repositories on the Linux filesystem (for example `~/src/...`) rather than `/mnt/c` for
  fast filesystem metadata and git status checks.

## Known limitations vs macOS

- **Image thumbnails (`ImageIO` / `CoreGraphics`):** Full image downloads work; JPEG thumbnail
  generation and terminal QR rendering (`CoreImage`) are unavailable on Linux.
- **SQLite-backed optional features (`SQLite3`):** Full-text transcript search (`SearchDatabase`),
  Codex SQLite conversation index lookups, and Orca SQLite identity links return unavailable on
  Linux when the system `SQLite3` Swift module is absent.
- **Phone-initiated Git commits:** Read-only Changes and Branch Diff work on any Git 2.x; phone
  commits verify the destination branch via config-based `reference-transaction` hooks (`git hook
  list`), which requires a Git build that supports `git hook list` (older distro builds such as
  Ubuntu 24.04's Git 2.43 cleanly refuse phone commits rather than weakening the check).
- **macOS-only frameworks:** `IOKit` keep-awake assertions, `SystemConfiguration` ComputerName
  queries, `AppKit` Orca checks, and Apple `Security.framework` hardened-runtime code signing
  for managed `rosta` shell launch are macOS-only. `rosta`'s Zig/C sources cross-compile to
  `aarch64-linux-gnu` and `x86_64-linux-gnu`, while final linking awaits a Linux `libghostty-vt`
  archive. On Linux, `rosta`'s `peer.c` host check enforces same-UID `SO_PEERCRED` (`cred.pid > 0`
  and `cred.uid == geteuid()`) plus `/proc/<pid>/exe` pointing to a regular, non-group/world-writable
  `tamok-host` binary owned by `geteuid()` or root (the Linux same-UID trust boundary, rather than
  macOS code signing + Hardened Runtime).
