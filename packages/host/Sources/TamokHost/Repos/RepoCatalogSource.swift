import Foundation
import TamokProtocol

/// A connection's view of the repo catalog: the current value (nil before the first build) and every change.
public struct RepoCatalogSubscription: Sendable {
  public let id: UUID
  public let current: RepoCatalog?
  public let stream: AsyncStream<RepoCatalog>
}

/// Rebuilds the repo catalog (TAM-22) every `pollInterval` and fans it out to connected clients when it
/// changes, the same way `UsageLimitsSource` does, and serves logos for `ClientFrame.readRepoLogo`.
public actor RepoCatalogSource {
  public typealias Reader = @Sendable (Date) async -> RepoCatalogReading
  /// Reads a logo's bytes: (repo root, relative path) → data, re-checked on every read.
  public typealias LogoReader = @Sendable (String, String) -> Data?

  private let read: Reader
  private let readLogo: LogoReader
  private let pollInterval: Duration
  private let now: @Sendable () -> Date
  private var subscribers: [UUID: AsyncStream<RepoCatalog>.Continuation] = [:]
  private var pollTask: Task<Void, Never>?
  public private(set) var latest: RepoCatalogReading?

  public init(
    pollInterval: Duration = .seconds(300),
    now: @escaping @Sendable () -> Date = { Date() },
    readLogo: LogoReader? = nil,
    read: @escaping Reader
  ) {
    self.read = read
    self.readLogo = readLogo ?? { RepoLogoFinder.read(root: $0, relative: $1) }
    self.pollInterval = pollInterval
    self.now = now
  }

  /// The real sources (`RepoCatalogReader`), read-only.
  public static func local(configuration: RepoCatalogReader.Configuration = .init()) -> RepoCatalogSource {
    let reader = RepoCatalogReader(configuration: configuration, runner: ProcessCommandRunner())
    return RepoCatalogSource { await reader.read(now: $0) }
  }

  public func start() {
    guard pollTask == nil else { return }
    let interval = pollInterval
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.poll()
        try? await Task.sleep(for: interval)
      }
    }
  }

  public func stop() {
    pollTask?.cancel()
    pollTask = nil
    subscribers.values.forEach { $0.finish() }
    subscribers.removeAll()
  }

  public func subscribe() -> RepoCatalogSubscription {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: RepoCatalog.self, bufferingPolicy: .bufferingNewest(2))
    subscribers[id] = continuation
    return RepoCatalogSubscription(id: id, current: latest?.catalog, stream: stream)
  }

  public func unsubscribe(_ id: UUID) {
    subscribers.removeValue(forKey: id)?.finish()
  }

  public func poll() async {
    let next = await read(now())
    guard next.catalog.repos != latest?.catalog.repos || next.logoPaths != latest?.logoPaths else { return }
    latest = next
    for continuation in subscribers.values {
      continuation.yield(next.catalog)
    }
  }

  /// The logo of a catalog entry, or nil when it has none, it changed since the catalog was built (another
  /// hash) or no longer passes the checks.
  public func logo(repoId: String) -> RepoLogo? {
    guard let latest,
          let entry = latest.catalog.repos.first(where: { $0.id == repoId }),
          let info = entry.logo,
          let relative = latest.logoPaths[repoId],
          let data = readLogo(repoId, relative),
          data.count <= WireLimits.maxRepoLogoBytes,
          RepoLogoFinder.hash(data) == info.hash
    else { return nil }
    return RepoLogo(repoId: repoId, hash: info.hash, contentType: info.contentType, data: data)
  }
}

extension RepoCatalogSource {
  /// An isolated keeper-only host may name one repository without reading the user's session history.
  static func keeperRepository(_ root: String) -> RepoCatalogSource {
    RepoCatalogSource { now in
      let result = try? await ProcessCommandRunner().run(CommandRequest(
        "/usr/bin/git", ["-C", root, "worktree", "list", "--porcelain"], timeout: .seconds(2),
        maxOutputBytes: 256 * 1024, environment: GitEnvironment.make(["GIT_TERMINAL_PROMPT": "0"]),
        inheritsEnvironment: false
      ))
      let trees = result
        .flatMap { $0.status == 0 && !$0.truncated ? RepoCatalogParsers.worktrees(porcelain: $0.stdoutString) : nil }
      var repos: [RepoEntry] = []
      if let trees, let main = trees.first, main.path == root, main.isMain {
        repos = [RepoEntry(id: root, name: URL(fileURLWithPath: root).lastPathComponent, kind: .git, worktrees: trees)]
      }
      return RepoCatalogReading(catalog: RepoCatalog(repos: repos, asOf: now))
    }
  }
}
