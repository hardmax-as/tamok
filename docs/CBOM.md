# Cryptographic Bill of Materials (CBOM) & PQC Readiness

This document is the authoritative inventory of cryptographic primitives used across the open-source Tamok repository (`apps/`, `packages/`, and `scripts/`). Every cited source path and the ban on disallowed legacy primitives are enforced automatically by `scripts/check-cbom` inside `scripts/lint`. Optional Hardmax-hosted services live in a separate private repository (`tamok-services`) and communicate with Tamok strictly over documented HTTP APIs (`docs/PUSH-RELAY.md`).

## Current Cryptographic Inventory

| Surface | Primitive / Protocol | Key Size / Parameters | Key Storage / Lifecycle | Code Locations |
|---|---|---|---|---|
| **Default transport (tailnet)** | Tailscale WireGuard (`Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s`), Tailscale peer identity (`Tailscale-User-Login`), local loopback, TLS 1.3 for HTTPS/WSS | X25519 ephemeral + static, ChaCha20-Poly1305 (256-bit), BLAKE2s; TLS 1.3 via `URLSession` | Managed by Tailscale daemon / OS TLS stack; no long-lived relay sees session traffic | `packages/host/Sources/TamokHost/HostServer.swift`, `packages/client/Sources/TamokClient/HostTransport.swift` |
| **E2E push previews** | **ChaCha20-Poly1305** AEAD (`CryptoKit.ChaChaPoly`), versioned envelope (`v = 1`) with AAD binding | 256-bit symmetric key (`SymmetricKey(size: .bits256)`), 96-bit random nonce, 128-bit Poly1305 tag | Generated per paired device on host, delivered over authenticated tailnet WebSocket (`ServerFrame.pushKey`), stored in iOS Keychain (app group for NSE) | `packages/protocol/Sources/TamokProtocol/PushPreview.swift`, `packages/host/Sources/TamokHost/Push/DevicePreviewKeys.swift`, `packages/client/Sources/TamokClient/PushPreviewKeyStore.swift`, `packages/client/Sources/TamokClient/PushPreviewDecoder.swift`, `apps/ios/TamokNotifications/NotificationService.swift` |
| **Push relay request auth** | **HMAC-SHA256** canonical request signature + **SHA-256** body digest | 256-bit shared relay secret, 128-bit per-request random nonce, replay window | Per-host secret in host state / Cloudflare Worker storage; opt-in push relay carries minimal metadata and opaque encrypted preview bytes only | `packages/protocol/Sources/TamokProtocol/PushRelay.swift`, `packages/host/Sources/TamokHost/Push/PushRelaySender.swift` |
| **APNs provider auth** | **ES256** (ECDSA over NIST P-256 + SHA-256) short-lived JWTs | P-256 private key (`.p8`), 64-byte raw `r \|\| s` JWS signature | Direct mode: macOS Keychain; Relay mode: Cloudflare Worker secret | `packages/host/Sources/TamokHost/Push/APNsCredentials.swift`, `packages/host/Sources/TamokHost/Push/APNsTokenSigner.swift`, `packages/host/Sources/TamokHost/Push/APNsClient.swift` |
| **macOS Workspace updates (Sparkle)** | **Ed25519 (EdDSA)** archive signatures + Developer ID Application code signing & Apple notarization | 256-bit Ed25519 public key pinned in `SUPublicEDKey` | Private signing key held offline/CI release secret; public key pinned in app `Info.plist` | `apps/macos/Info.plist`, `apps/macos/Distribution/build-dmg`, `apps/macos/Distribution/update-check-helper.swift`, `scripts/workspace-upload` |
| **Host pairing & device tokens** | **SHA-256** token digests (`tokenSHA256`) with constant-time comparison; OS Keychain storage | 256-bit digest; random bearer token | Host stores SHA-256 hash only; iOS and macOS clients store bearer tokens in OS Keychain | `packages/host/Sources/TamokHost/DeviceStore.swift`, `packages/client/Sources/TamokClient/CredentialStore.swift`, `apps/macos/Sources/TamokWorkspace/WorkspaceKeychain.swift` |
| **Action & content integrity** | **SHA-256** digests (`CryptoKit.SHA256`) | 256-bit (or documented truncated prefix for non-secret identifiers) | Ephemeral / per-artifact verification for queued message review (`QueueReview`), hook plans, socket paths, resume records, and repo logos | `packages/protocol/Sources/TamokProtocol/SendQueuedNow.swift`, `packages/host/Sources/TamokHost/Adapters/ClaudeQueue.swift`, `packages/host/Sources/TamokHost/Adapters/GeminiQueue.swift`, `packages/host/Sources/TamokHost/Adapters/HookInstaller.swift`, `packages/host/Sources/TamokHost/Adapters/HookSocket.swift`, `packages/host/Sources/TamokHost/Adapters/Keeper/KeeperResumeRecord.swift`, `packages/client/Sources/TamokClient/HostStore+Repos.swift` |

## Documented Non-Cryptographic Exception

- **`scripts/workspace-upload`** (and its test mock **`apps/macos/Distribution/test_upload.py`**): computes MD5 (`hashlib.md5`) strictly for the S3/R2 HTTP `Content-MD5` / `ETag` upload integrity header required by the S3 API. Upload authentication uses AWS SigV4 (`AWS4-HMAC-SHA256`), and client update authenticity is enforced independently by Sparkle Ed25519 (`SUPublicEDKey`) and Apple notarization.
- No other MD5, SHA-1, DES/3DES, RC4, ECB-mode, or RSA (< 2048-bit) primitives are permitted anywhere in the repository.

## Post-Quantum Cryptography (PQC) Readiness & Future Phase 7 Relay Contract

### Current Posture
- **Symmetric primitives:** `ChaCha20-Poly1305` (256-bit keys), `HMAC-SHA256`, and `SHA-256` already retain 128-bit post-quantum security against Grover's algorithm and require no algorithm replacement.
- **Direct transport:** Default traffic stays inside the user's own Tailscale tailnet (WireGuard) or loopback; Tamok does not operate a third-party session relay in Phases 1–6.
- **Classical asymmetric surfaces to monitor:** APNs ES256 JWTs (controlled by Apple's APNs spec, short-lived tokens not vulnerable to harvest-now-decrypt-later) and Sparkle Ed25519 release signatures (authenticity only, not confidentiality).

### Phase 7 Relay Contract (Crypto-Agile Hybrid PQC)
If Tamok introduces an opt-in relay that carries session data outside the user's tailnet (Phase 7), it **must** satisfy all of the following before shipping:

1. **Versioned, crypto-agile envelopes (`v2`+):** Every encrypted envelope carries an explicit integer version and algorithm suite identifier so peers can negotiate upgrades without breaking older clients.
2. **Hybrid post-quantum key establishment:** Key agreement across any relay **must** use hybrid **ML-KEM-768 + X25519** (NIST FIPS 203, aligned with the CNSA 2.0 transition timeline) combined through **HKDF-SHA256** into domain-separated traffic keys. Pure classical key agreement (X25519 or P-256 alone) is disallowed for relay-traversed session payloads.
3. **256-bit symmetric AEAD:** Session and preview payload encryption **must** keep 256-bit symmetric keys (`ChaCha20-Poly1305` or `AES-256-GCM`) with unique per-message nonces and authenticated envelope metadata (AAD).
4. **Zero plaintext at the relay:** The relay never holds decryption or key-agreement private keys; it forwards only opaque ciphertext and minimal routing metadata.

## Automated Enforcement

`scripts/check-cbom` runs as part of `scripts/lint` and enforces:
1. `docs/CBOM.md` exists and every cited repository file path in `docs/CBOM.md` resolves to an existing file.
2. Source files across `apps/`, `packages/`, and `scripts/` contain zero disallowed legacy primitives (`CC_MD5`, `Insecure.MD5`, `Insecure.SHA1`, `hashlib.md5`, `kCCAlgorithmDES`, `kCCAlgorithm3DES`, `kCCAlgorithmRC4`, `kCCOptionECBMode`, or RSA keys `< 2048` bits), except the documented S3 `Content-MD5` allowlist above.
