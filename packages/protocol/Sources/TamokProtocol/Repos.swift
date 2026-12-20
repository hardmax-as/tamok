import Foundation

// MARK: - Repo catalog and logos (TAM-22)

/// The repositories and folders the user works in, including those with no agent running now, so the app's
/// "By folder" view can offer them as quick entry points ("No agents · start in main"). The host builds it
/// read-only from the agents' own session files and, when installed, SupaCode's repository list
/// (docs/versions/2026-11-28-repo-catalog.md). Sent after the snapshot and whenever it changes. Added in v1
/// without a version bump: older apps cannot decode the `repos` frame and skip it as an unknown frame
/// (`HostTransport.receive`).
public struct RepoCatalog: Codable, Equatable, Hashable, Sendable {
  public var repos: [RepoEntry]
  /// When the host built the catalog.
  public var asOf: Date

  public init(repos: [RepoEntry], asOf: Date) {
    self.repos = repos
    self.asOf = asOf
  }
}

/// One repository (main checkout plus its linked worktrees) or one plain folder.
public struct RepoEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public enum Kind: String, Codable, Equatable, Hashable, Sendable {
    /// A git repository; `id` is the main checkout, the same path as `SessionSummary.repoRoot`.
    case git
    /// A folder outside git (an iCloud folder, a scratch directory); `id` is the folder.
    case folder
    /// A kind this app version does not know. Decoding never fails on a new value.
    case unknown

    public init(from decoder: any Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = Kind(rawValue: raw) ?? .unknown
    }
  }

  /// The absolute path of the main checkout or folder. Sessions match it through `repoRoot`, else `cwd`.
  public var id: String
  /// Display name, normally the last path component.
  public var name: String
  public var kind: Kind
  /// Every worktree of a git repository, main checkout first; nil for folders and from hosts that cannot tell.
  public var worktrees: [WorktreeEntry]?
  /// The newest agent session file the host saw for this repo or folder. A coarse hint for ordering idle
  /// entries only; never shown as a session's last activity.
  public var lastSeenAt: Date?
  /// Present when the host found a logo it can serve (`ClientFrame.readRepoLogo`); nil means a monogram.
  public var logo: RepoLogoInfo?

  public init(
    id: String,
    name: String,
    kind: Kind,
    worktrees: [WorktreeEntry]? = nil,
    lastSeenAt: Date? = nil,
    logo: RepoLogoInfo? = nil
  ) {
    self.id = id
    self.name = name
    self.kind = kind
    self.worktrees = worktrees
    self.lastSeenAt = lastSeenAt
    self.logo = logo
  }
}

/// One checkout of a repository: the main one or a linked worktree.
public struct WorktreeEntry: Codable, Equatable, Hashable, Sendable {
  public var path: String
  /// The checked-out branch; nil when detached.
  public var branch: String?
  public var isMain: Bool

  public init(path: String, branch: String?, isMain: Bool) {
    self.path = path
    self.branch = branch
    self.isMain = isMain
  }
}

/// What the app needs to know about a repo's logo before asking for it.
public struct RepoLogoInfo: Codable, Equatable, Hashable, Sendable {
  /// The first 16 hex digits of the image's SHA-256; a new hash means a new image.
  public var hash: String
  /// `image/png` or `image/jpeg`.
  public var contentType: String
  public var byteCount: Int

  public init(hash: String, contentType: String, byteCount: Int) {
    self.hash = hash
    self.contentType = contentType
    self.byteCount = byteCount
  }
}

/// The answer to `ClientFrame.readRepoLogo`: the image bytes (base64 on the wire), at most
/// `WireLimits.maxRepoLogoBytes`.
public struct RepoLogo: Codable, Equatable, Hashable, Sendable {
  public var repoId: String
  public var hash: String
  public var contentType: String
  public var data: Data

  public init(repoId: String, hash: String, contentType: String, data: Data) {
    self.repoId = repoId
    self.hash = hash
    self.contentType = contentType
    self.data = data
  }
}

public extension WireLimits {
  /// Repos and folders in one catalog; the host keeps the most recently seen.
  static let maxRepos = 200
  /// Worktrees listed per repository.
  static let maxWorktreesPerRepo = 50
  /// A repo logo's bytes. Base64 adds a third, which still fits well inside `maxFrameBytes`.
  static let maxRepoLogoBytes = 96 * 1024
}
