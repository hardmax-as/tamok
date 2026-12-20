# Security Policy

Tamok watches coding-agent sessions on your own machines over your own Tailscale network and only writes to a session on an explicit tap or user-configured local schedule. We treat security bugs in pairing, write authorization, hook verification, rosta peer verification, local file access, and diagnostics scrubbing as top-priority defects.

## Supported Versions

Security fixes are released on the latest minor version of:

| Component | Supported |
|---|---|
| Tamok for iPhone | Latest App Store release |
| Tamok Workspace for Mac | Latest Sparkle release (`0.3.x`) |
| `tamok-host` & rosta (`tamok-keeper`) | Latest `main` / bundled release |

## Reporting a Vulnerability

**Please do not report security vulnerabilities in public GitHub issues or discussions.**

Instead, report them privately using one of these channels:

1. **GitHub Private Vulnerability Reporting** (preferred): open a draft security advisory under the repository's **Security → Advisories** tab.
2. **Email:** send a report to `security@hardmax.no` (or `support@hardmax.no`) with a clear description, reproduction steps, affected component/version, and impact.

### What to Expect

- **Acknowledgement:** within 3 business days.
- **Triage & fix plan:** within 7 business days for confirmed vulnerabilities.
- **Coordinated disclosure:** we will work with you on a release timeline and credit you in the release notes unless you prefer to remain anonymous.

## Scope & Threat Model

In scope:
- Unauthorized writes to a terminal or coding agent without an explicit user action.
- Bypass of Tailscale identity allow-list, pairing token validation, or rosta code-signature peer verification.
- TOCTOU or incomplete-evidence bypasses in hook-backed permission approvals.
- Path traversal or unauthorized file reads via attachment/diff/file-preview endpoints.
- Secret or PII leakage through crash diagnostics, feedback bundles, logs, or push payloads.
- Prompt injection in terminal output or transcripts causing unintended command execution or network requests.

Out of scope:
- Vulnerabilities inside third-party coding agents (Claude Code, Codex, OpenCode, Gemini CLI, etc.) or Tailscale itself.
- Local root / physical compromise of the Mac running `tamok-host`.
