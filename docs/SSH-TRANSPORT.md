# Optional SSH Tunnel Transport

Tamok’s default transport is direct over your private Tailscale network (`tailscale serve` proxying to `127.0.0.1`). When Tailscale is unavailable or you want to reach a remote Linux or macOS machine running `tamok-host` strictly over SSH, you can open an explicit, opt-in SSH local port-forward tunnel.

> **Security invariant:** SSH tunneling never weakens `tamok-host` authentication. The remote host still binds `127.0.0.1` only, still requires a paired device’s `Bearer` token on `/v1/device` and `/v1/ws`, and still enforces `allowedTailscaleLogins` / `requireTailscaleIdentity` whenever configured.

## 1. Preview or open a hardened tunnel

Use `tamok ssh-tunnel` (backed by `SSHTunnelSpec` and `SSHTunnelRunner` in `packages/host/Sources/TamokHost/SSHTunnelTransport.swift`) to validate parameters and generate or launch the hardened SSH command:

```sh
# Dry-run: print the validated command without launching ssh
tamok ssh-tunnel alice@devbox.example.com --local-port 47800 --remote-port 47800 --print
```

Expected output:

```text
ssh -N -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -L 127.0.0.1:47800:127.0.0.1:47800 -- alice@devbox.example.com
```

When you omit `--print`, Tamok invokes `/usr/bin/ssh` directly with the validated argument array (never via a shell):

```sh
tamok ssh-tunnel alice@devbox.example.com --local-port 47800 --remote-port 47800
```

### Hardening rules enforced by `SSHTunnelSpec`

- **Loopback bind only:** `--bind` must be `127.0.0.1`. Wildcard (`0.0.0.0`, `*`) and LAN addresses are rejected so the forwarded host port is never exposed on the local network.
- **No shell execution / no injection:** `destination` and `--identity` reject leading `-`, whitespace, control characters (`0x00–0x20`, `0x7F–0x9F`), and shell metacharacters.
- **Bounded ports:** `--local-port`, `--remote-port`, and optional `--ssh-port` must be in `1...65535`.
- **No remote command or PTY:** `-N -T` disables remote command execution and PTY allocation.
- **Fail-fast & keepalive:** `ExitOnForwardFailure=yes`, `ServerAliveInterval=30`, and `ServerAliveCountMax=3` detect broken tunnels instead of hanging silently.
- **Explicit opt-in only:** Tamok never opens SSH tunnels in the background.

## 2. Pair and connect over the tunnel

1. Start `tamok-host serve` on the remote machine (listening on `127.0.0.1:<remotePort>`, default `47800`).
2. Check identity settings on the remote machine’s `config.json`:
   - If you also use `tailscale serve` with `"requireTailscaleIdentity": true`, requests arriving directly over SSH loopback do not carry a `Tailscale-User-Login` header and are rejected by design. Keep `requireTailscaleIdentity` enabled for Tailscale-only hosts; disable it only when you intentionally connect over a trusted SSH tunnel protected by SSH keys and per-device pairing tokens.
3. Open the tunnel from your local Mac:
   ```sh
   tamok ssh-tunnel alice@devbox.example.com --local-port 47801 --remote-port 47800
   ```
4. Verify health through the tunnel:
   ```sh
   curl -fsS http://127.0.0.1:47801/v1/health
   ```
5. Generate a one-time pairing code on the remote machine (`tamok-host pair`) and pair the client against `http://127.0.0.1:47801` (or the local tunnel endpoint). Once paired, all session reads and explicit user writes flow over the encrypted SSH tunnel using the device’s bearer token.

## 3. Coexistence with Tailscale

- A remote host can serve Tailscale (`tailscale serve`) and accept local loopback SSH forwards on the same `127.0.0.1:<remotePort>` port without opening any public listener.
- Each paired device retains its own revocable token (`tamok-host devices list` / `tamok-host devices revoke <id>`), regardless of whether it connects over Tailscale or an SSH tunnel.
- Closing the `tamok ssh-tunnel` process immediately tears down the local forward without affecting running agents on the remote host.
