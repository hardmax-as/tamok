# Push relay — HTTP API v1

Tamok's push key belongs to Hardmax AS, so only a host signed and provisioned with that key can send to APNs
directly. Every other host can opt in to the **Tamok push relay**, a service Hardmax AS runs on
Cloudflare Workers at `https://tamok-push.hardmax.no` (preview stage: `https://tamok-push-preview.hardmax.no`).

This document is the contract that `tamok-host` and the app implement. The relay's own code is
proprietary and lives outside the public repository; nothing in the Apache-2.0 code depends on it
except over this API. Decisions are summarized in `docs/STACK.md`.

## What the relay sees and keeps

- **Sees:** the phone's APNs token and environment (at registration and refresh); per push, a kind
  and an agent from fixed lists, the opaque session reference (`PushReference`), a pairing-specific Focus reference and the preview box
  that the host sealed with the phone's own key. Never a host name, repo, prompt or code in
  the clear.
- **Keeps:** per registration, the handle, the APNs token, the environment and the created and
  last-used times. No payload, no IP address, no user agent; the Worker writes no logs.
- **Deletes** a registration when the phone or the host unregisters it, when APNs says the token is
  dead (410, `BadDeviceToken`, `DeviceTokenNotForTopic`), and after 60 days without a push or refresh.
- **Renders** the visible alert itself from the kind and agent, so Hardmax's key can only ever put
  these fixed strings on a lock screen. With a preview, the phone's Notification Service Extension
  replaces them with the decrypted title and body, exactly as with direct push.

| kind | visible title | visible body |
|---|---|---|
| `needs-you` | "<Agent> needs you" | "Open Tamok to answer." |
| `failed` | "<Agent> failed" | "Open Tamok to see what happened." |
| `done` | "<Agent> is done" | "Open Tamok to see the result." |
| `limit` | "<Agent> usage limit" (thread `tamok-limits`) | "Open Tamok for details." |
| `ci-failed` | "CI failed" (thread `tamok-ci`) | "Open Tamok to see the checks." |
| `ci-recovered` | "CI recovered" (thread `tamok-ci`) | "Open Tamok to see the checks." |
| `test` | "Tamok test" | "Sent through the Tamok push relay." |

`<Agent>` is Claude, Codex, OpenCode or Agent (`agent`: `claude`, `codex`, `opencode`, `agent`).

## Who holds what

One registration per phone **and** paired host: a phone paired with two Macs in relay mode has two.

| Party | Holds | May |
|---|---|---|
| Phone (Keychain) | handle, owner key | refresh the token, unregister |
| Host (`devices.json`, 0600) | handle, send key | push, unregister |
| Relay | `REGISTRATION_KEY` (a Worker secret) | derive both keys from the handle; it stores no key per registration |

The host never sees the APNs token in relay mode. Unpairing on the phone unregisters that host's
registration; revoking the device on the host does the same from the host's side.

## Endpoints

All bodies are JSON. Every answer has `cache-control: no-store`. Errors are `{"error": "<code>"}`.

### `POST /v1/registrations` (phone, unsigned)

Body (≤ 1 KB): `{"token": "<hex APNs token>", "environment": "sandbox" | "production"}`.
Answer `201`: `{"handle": "<22 base64url>", "ownerKey": "<43 base64url>", "sendKey": "<43 base64url>"}`.
Limited to 10 a minute per client address (the address is a counter key in memory, never stored).

### `PUT /v1/registrations/{handle}` (phone, owner key)

Body as above. Refreshes the token (also after it changed) and the last-used time. `200 {"ok": true}`,
or `404 unknown-registration` when it is gone: register again.

### `DELETE /v1/registrations/{handle}` (phone with the owner key, or host with the send key)

`200 {"ok": true}`, also when it was already gone.

### `POST /v1/registrations/{handle}/push` (host, send key, `tamok-relay-host` required)

Body (≤ 4 KB):

```json
{"v": 1, "kind": "needs-you", "agent": "claude",
 "session": "0123456789abcdef0123456789abcdef",
 "focus": "abcdef0123456789abcdef0123456789",
 "preview": {"v": 1, "kid": "0123456789abcdef", "box": "<base64, ≤ 3072 characters>"}}
```

The host may omit `session`, `focus` and `preview`. When present, `focus` requires a `session` and must contain 32 lowercase hex characters. The relay copies it to `aps.filter-criteria` even when previews are off. Older relays ignore the field. `directAndRelaySessionCriteriaArePerPairingEvenWithoutPreviews` covers both routes.

The relay sends
`apns-collapse-id` = `session`, `apns-expiration` = now + 1 h, priority 10, push type `alert`.

| Answer | Meaning | Host does |
|---|---|---|
| `200 {"ok": true}` | APNs accepted it | — |
| `400 bad-request` | not the schema above | fix the host |
| `401 unauthorized` | bad signature or key | drop the registration; the phone registers again |
| `401 clock-skew` | valid signature, time more than 5 min off | keep it; fix the Mac's clock |
| `404 unknown-registration` | deleted or expired | drop it; the phone registers again |
| `410 gone` | APNs said the token is dead; the relay deleted it | drop it |
| `413 too-large` | body over the cap | fix the host |
| `429 rate-limited` | `retry-after` seconds | skip this push |
| `502 apns-rejected`, `502 apns-unavailable`, `503 no-key` | APNs or relay trouble | skip, report as failed |

Limits: per registration a burst of 20, then one push per 30 s (exact, in the registration's Durable
Object); per host install id 120 a minute (approximate, per Cloudflare location).

### `GET /v1/health`

`200 {"ok": true}`.

## Signatures

Signed requests carry:

```
tamok-relay-key:       owner | send
tamok-relay-time:      <unix seconds>
tamok-relay-host:      <host install id: 16–64 base64url characters; push requests>
tamok-relay-signature: base64url(HMAC-SHA256(key, canonical))
```

```
canonical = "tamok-relay-v1" LF METHOD LF path LF time LF host LF hex(SHA-256(body))
```

`path` is the URL path without query; `host` is empty when the header is absent; the key is the
base64url-decoded 32-byte owner or send key. The relay checks the signature before the time, so only
a key holder learns that its clock is off. A request is valid for ±300 s.

The vector `packages/protocol/Fixtures/push-relay-signature-vector.v1.json`, computed with `openssl`,
pins the key derivation and three signed requests; the relay's tests carry an identical copy.

## How tamok-host and the app use it

- **Opt-in on the host.** Direct APNs stays the default. Relay mode is on with `"pushRelay": true` in
  `config.json`, `TAMOK_PUSH_RELAY=1`, or Settings → Notifications on the phone ("Through the Tamok push relay",
  allow-listed key `pushRelay`, applied after a restart); push itself must be on too. `"pushRelayURL"` may pick the
  preview relay; anything that is not an https origin falls back to production (`PushRelayConfigTests`). Settings also
  reports whether the Mac holds the APNs keys, checked without reading them or prompting (`pushDirectAvailable`).
- **Route first.** A relay-mode host sends `ServerFrame.pushRoute` right after `hello`, before any session frame,
  with whether it already holds this device's registration. A direct host sends nothing new. The app sends its APNs
  token only after the host's first frame shows it is not a relay host
  (`PushRelayOverTheWireTests`, `HostConnectionPushRouteTests`).
- **No token on a relay host.** The app registers with the relay itself and sends `ClientFrame.registerPushRelay`
  (handle, send key, environment, relay origin). The host stores it in `devices.json` (0600) and keeps no APNs token;
  a raw token from an app that predates the relay is dropped unread. A registration for another relay is refused.
- **One registration per phone and Mac.** The app keeps each one (with the owner key and the token the relay holds)
  in that Mac's Keychain record. It refreshes when the token changes, when the host says it holds none, or weekly, and
  registers again when the relay lost it; offline it never sends a stale token (`PushRelayRegistrarTests`). It only
  ever contacts the two Hardmax relays, whatever a host names.
- **Cleanup.** Removing a Mac on the phone deletes its registration at the relay (`PushRelayAppModelTests`); revoking
  a device on the Mac (phone or `tamok-host devices revoke`) does the same from the host's side
  (`revokingADeviceDeletesItsRelayRegistration`). A host that gets `404`, `410` or `401 unauthorized` drops the
  registration, and the phone registers again on its next connect (`PushRelayRoutingTests`).
- **What the host sends.** A kind and an agent from the fixed lists, the session and Focus references and the preview sealed
  with the phone's key; never the host name or any text (`aPushIsSignedWithTheSendKeyAndCarriesNoFreeText`).
  `tamok-host push-test` and Settings → "Send test notification" go through the relay in relay mode; the log says
  `relay production 200`.

## Setup screen wording (the app, when a host offers relay mode)

> **Notifications through the Tamok push relay**
>
> This Mac has no Apple push key, so Tamok can send its notifications through a relay that Hardmax AS
> runs on Cloudflare. The relay receives this iPhone's push token and, for each notification, only a
> generic alert such as "Claude needs you". The message itself is end-to-end encrypted: only this
> iPhone can read it, not Hardmax and not Apple. The relay keeps the push token and when it was
> registered and last used. It does not store or log message content, your IP address or anything
> about your sessions. Turning this off or unpairing deletes the registration.
>
> [Use the push relay]  [Not now]
