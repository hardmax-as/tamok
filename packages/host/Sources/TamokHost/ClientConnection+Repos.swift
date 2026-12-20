import Foundation
import TamokProtocol

// MARK: - Repo catalog and logos (TAM-22)

extension ClientConnection {
  /// After the snapshot: the repo catalog (when the host has one), then every change. Returns the cleanup.
  func forwardRepos() async -> () async -> Void {
    let server = server
    guard let subscription = await server.repos?.subscribe() else {
      return {}
    }
    if let current = subscription.current {
      outbox.yield(.repos(current))
    }
    let forwarder = Task { [outbox] in
      for await value in subscription.stream {
        outbox.yield(.repos(value))
      }
    }
    return {
      forwarder.cancel()
      await server.repos?.unsubscribe(subscription.id)
    }
  }

  /// Requests that concern this device rather than a session: push registration and repo logos.
  func handleDeviceRequest(_ frame: ClientFrame) async {
    switch frame {
    case .listGroups, .createGroup, .renameGroup, .setGroupTint, .deleteGroup, .reorderGroups, .reorderGroupsIfCurrent,
         .moveGroupMember:
      await handleGroups(frame)
    case let .readLocalModels(requestId):
      let id = String(requestId.prefix(128))
      guard server.localModels != nil else {
        let error = WireError(code: .notSupported, message: "This host does not report local models.")
        outbox.yield(.writeResult(requestId: id, error: error))
        return
      }
      if case .dropped = inventoryRequests.continuation.yield(id) {
        let error = WireError(code: .rateLimited, message: "An inventory read is already pending.")
        outbox.yield(.writeResult(requestId: id, error: error))
      }
    case let .readRepoLogo(requestId, repoId):
      await readRepoLogo(requestId: requestId, repoId: repoId)
    case let .readWorktreeCleanup(requestId):
      await readWorktreeCleanup(requestId: requestId)
    case let .removeWorktree(requestId, repositoryRoot, path, confirmDirty):
      await removeWorktree(requestId: requestId, repositoryRoot: repositoryRoot, path: path, confirmDirty: confirmDirty)
    case .liveActivityToken, .registerPushToken, .registerPushRelay, .viewing, .requestTestPush:
      await handlePush(frame)
    default:
      // Host settings from the phone (TAM-50, ClientConnection+Settings.swift).
      await handleSettings(frame)
    }
  }

  /// `ClientFrame.readRepoLogo`: the logo, then one `writeResult`. A read: no write gate, no audit. A repo the
  /// catalog does not list, or one without a logo, is answered `notSupported` and nothing else.
  func readRepoLogo(requestId: String, repoId: String) async {
    let requestId = String(requestId.prefix(128))
    let repoId = String(repoId.prefix(WireLimits.maxPathCharacters))
    guard let logo = await server.repos?.logo(repoId: repoId) else {
      let error = WireError(code: .notSupported, message: "No logo for this repository")
      outbox.yield(.writeResult(requestId: requestId, error: error))
      return
    }
    outbox.yield(.repoLogo(logo))
    outbox.yield(.writeResult(requestId: requestId, error: nil))
  }
}

// MARK: - Fixture mode

public extension FixtureDemo {
  /// Invented repos for `serve --fixtures`: the four repos the fixture sessions run in, with worktrees, one
  /// idle repo and one idle folder. `shop` has a logo (`fixtureLogo`); the rest get monograms.
  static func repoCatalog(now: Date) -> RepoCatalogReading {
    func worktree(_ path: String, _ branch: String?, main: Bool = false) -> WorktreeEntry {
      WorktreeEntry(path: path, branch: branch, isMain: main)
    }
    let repos = [
      RepoEntry(
        id: "/Users/demo/dev/shop", name: "shop", kind: .git,
        worktrees: [
          worktree("/Users/demo/dev/shop", "main", main: true),
          worktree("/Users/demo/.supacode/repos/shop/feat-auth", "feat/auth"),
          worktree("/Users/demo/.supacode/repos/shop/fix-checkout-flake", "fix/checkout-flake"),
        ],
        lastSeenAt: now.addingTimeInterval(-5), logo: RepoLogoFinder.info(for: fixtureLogo)
      ),
      RepoEntry(
        id: "/Users/demo/dev/api", name: "api", kind: .git,
        worktrees: [worktree("/Users/demo/dev/api", "docs/openapi", main: true)],
        lastSeenAt: now.addingTimeInterval(-3600)
      ),
      RepoEntry(
        id: "/Users/demo/dev/engine", name: "engine", kind: .git,
        worktrees: [worktree("/Users/demo/dev/engine", "fix/core", main: true)],
        lastSeenAt: now.addingTimeInterval(-30)
      ),
      RepoEntry(
        id: "/Users/demo/dev/infra", name: "infra", kind: .git,
        worktrees: [worktree("/Users/demo/dev/infra", "main", main: true)],
        lastSeenAt: now.addingTimeInterval(-600)
      ),
      RepoEntry(
        id: "/Users/demo/dev/marketing-site", name: "marketing-site", kind: .git,
        worktrees: [
          worktree("/Users/demo/dev/marketing-site", "main", main: true),
          worktree("/Users/demo/.supacode/repos/marketing-site/pricing-page", "feat/pricing-page"),
        ],
        lastSeenAt: now.addingTimeInterval(-3 * 86400)
      ),
      RepoEntry(
        id: "/Users/demo/Documents/Notes", name: "Notes", kind: .folder, lastSeenAt: now.addingTimeInterval(-86400)
      ),
    ]
    return RepoCatalogReading(
      catalog: RepoCatalog(repos: repos, asOf: now),
      logoPaths: ["/Users/demo/dev/shop": "apple-touch-icon.png"]
    )
  }

  /// A 4×4 PNG in the fixture shop's colour (invented), served as its logo.
  static let fixtureLogo = Data(
    base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGNQnpIFRwzEcQDRcxIR"
      + "PbXJ3QAAAABJRU5ErkJggg=="
  ) ?? Data()

  /// The fixture catalog as a source: no files read; `shop`'s logo comes from memory.
  static func repoSource() -> RepoCatalogSource {
    RepoCatalogSource(
      readLogo: { root, _ in root == "/Users/demo/dev/shop" ? fixtureLogo : nil },
      read: { repoCatalog(now: $0) }
    )
  }
}
