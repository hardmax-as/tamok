# Contributing to Tamok

Start with [`docs/CLAUDE.md`](docs/CLAUDE.md) (the operating rules, also for humans) and
[`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

## Setup

```sh
brew install mise      # pinned SwiftFormat/SwiftLint come from mise.toml
scripts/bootstrap      # tools, git hooks, package resolution
scripts/lint
scripts/test           # packages, then the iOS app in the Simulator
```

Requires Xcode 27.2 (the project uses Xcode's JSON project format).

Snapshot tests compare views with the reference images in `apps/ios/Snapshots`. After a deliberate visual
change, re-record them with `TAMOK_RECORD_SNAPSHOTS=1 scripts/test`, look at every changed PNG, and commit
them with the change.

## Building with your own Apple team

Official Hardmax releases sign `tamok-host`, `tamok-keeper` (`rosta`), and Tamok Workspace under the hardened runtime with Hardmax AS's Apple Team ID (`QS22KUQ4QT`), and the keeper verifies its peer's team signature before granting keyboard or size control.

- **Without an Apple Developer signing identity:** you can still build and run `tamok-host`, Tamok Workspace (`apps/macos/build-local`), and all unit/package tests using `zmx`, `tmux`, `herdr`, `Zellij`, or plain terminals as your terminal backend. No code signing is required for those adapters.
- **With your own Apple Developer team:** to sign and run your own `rosta` keeper alongside your own `tamok-host` and Workspace build, replace the team identifier in [`packages/host/Sources/TamokHost/Adapters/Keeper/KeeperSigning.swift`](packages/host/Sources/TamokHost/Adapters/Keeper/KeeperSigning.swift) and [`prototypes/keeper-m0/peer.c`](prototypes/keeper-m0/peer.c) (plus `scripts/sign-host` if you use it locally), rebuild both binaries, and run `swift test --package-path packages/host --filter KeeperSigningTests` to verify that Swift and C signing policies match.

## Rules of the road

- Conventional commits: `<type>(<scope>): <summary>`.
- Lint and tests must pass before every commit; the pre-commit hook checks, it never fixes.
- Session files and terminal output are untrusted input; never log their contents.
- A new dependency, service or target needs a `docs/STACK.md` entry first.

## Licence and Developer Certificate of Origin

All code in this repository up to and including the first public commit was written for, and is owned by, Hardmax AS. From that commit on, contributions are accepted under the Apache License 2.0 (inbound = outbound, Apache-2.0 section 5). You keep the copyright in your contribution.

Sign off every commit (`git commit -s`). By signing off you certify the [Developer Certificate of Origin 1.1](https://developercertificate.org/) for that commit.

- Only a human may sign off. A coding agent must never add `Signed-off-by:`.
- If an AI tool wrote a meaningful part of a commit, add `Assisted-by: <tool> (<model>)` to the commit message and say so in the pull request (see [`AI_POLICY.md`](AI_POLICY.md)).
- You must have read and understood every line you submit. Do not submit output you have reason to believe copies third-party code under a licence that is incompatible with Apache-2.0.
- Maintainers keep your authorship when merging (author field, or `Co-authored-by:` on squash merges).
- You agree that your contribution may be changed, combined with other code and shipped in Tamok's apps without your name in the app. You are credited in the project history.
- Changelog entries for work by outside contributors end with the pull request and your GitHub username, for example `([#123](https://github.com/hardmax-as/tamok/pull/123) by @octocat)`. They show as links in the update window, the release notes and on tamok.dev. Tell us in the pull request if you would rather not be named.

Your name and e-mail in commits and sign-offs become part of the public, permanent project history (DCO clause (d)). Hardmax AS keeps them to record where code came from (legitimate interest, GDPR Art. 6(1)(f)). See [tamok.dev/privacy](https://tamok.dev/privacy).
