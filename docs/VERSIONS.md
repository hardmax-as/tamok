# VERSIONS — verifying real API shapes

Training data lags Swift, SwiftUI, ActivityKit, Xcode, `libghostty-vt`, Tailscale, and coding agent
CLIs. Always verify API shapes against installed SDK headers, official documentation, or running
code rather than memory, and back format assumptions with scrubbed fixtures and unit tests.

When recording a verified platform or tool quirk in a PR or documentation note, include:

```text
## YYYY-MM-DD — <library or tool>@<version>
- What differed from expectations and the real observed behavior
- Where it was verified (SDK header path, fixture, or command)
```
