import Foundation

// MARK: - Changes tab and commit box (TAM-23)

/// One changed file in a session's worktree, from `git status --porcelain=v2`. Paths are relative to the
/// worktree root and untrusted (a file name is whatever the agent wrote): the host caps them, the app shows
/// them verbatim and never opens them.
public struct ChangedFile: Codable, Equatable, Hashable, Identifiable, Sendable {
  public enum Status: String, Codable, Equatable, Hashable, Sendable {
    case modified
    case added
    case deleted
    case renamed
    case copied
    case typeChanged
    case untracked
    /// An unmerged path: commit and push are refused while any file has this status.
    case conflicted
    /// A status this app version does not know. Decoding never fails on a new value.
    case unknown

    public init(from decoder: any Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = Status(rawValue: raw) ?? .unknown
    }
  }

  public var path: String
  /// The old path of a rename or copy.
  public var originalPath: String?
  public var status: Status
  /// True when the change is (partly) staged in the index.
  public var staged: Bool
  /// Lines added and removed against HEAD; nil for untracked and binary files or when unknown.
  public var additions: Int?
  public var deletions: Int?
  /// What the work tree held at `path` when the host listed it: an opaque stamp that changes whenever the file is
  /// written, replaced or removed. `ClientFrame.commitFiles` sends it back, and the host commits the file only while
  /// it still has this stamp. Nil from hosts that predate it.
  public var version: String?

  public var id: String {
    path
  }

  public init(
    path: String,
    originalPath: String? = nil,
    status: Status,
    staged: Bool = false,
    additions: Int? = nil,
    deletions: Int? = nil,
    version: String? = nil
  ) {
    self.path = path
    self.originalPath = originalPath
    self.status = status
    self.staged = staged
    self.additions = additions
    self.deletions = deletions
    self.version = version
  }
}

/// One ticked file of a commit and the version of it the user saw (`ChangedFile.version`).
public struct CommitFile: Codable, Equatable, Hashable, Sendable {
  public var path: String
  public var version: String

  public init(path: String, version: String) {
    self.path = path
    self.version = version
  }
}

/// A commit as the Changes tab names it: the result line after Commit shows the one it made.
public struct CommitSummary: Codable, Equatable, Hashable, Sendable {
  /// The abbreviated object name git prints (`%h`).
  public var hash: String
  /// The first line of the message, capped at `WireLimits.maxPreviewCharacters`. Untrusted: shown verbatim.
  public var subject: String

  public init(hash: String, subject: String) {
    self.hash = hash
    self.subject = subject
  }
}

/// How far the worktree's branch is from another ref ("origin/feat/x", "origin/main").
public struct BranchComparison: Codable, Equatable, Hashable, Sendable {
  public var ref: String
  public var ahead: Int
  public var behind: Int

  public init(ref: String, ahead: Int, behind: Int) {
    self.ref = ref
    self.ahead = ahead
    self.behind = behind
  }
}

/// One CI check of a pull request, from `gh pr view --json statusCheckRollup`.
public struct PullRequestCheck: Codable, Equatable, Hashable, Sendable {
  public enum State: String, Codable, Equatable, Hashable, Sendable {
    case passing
    case failing
    case pending
    case skipped
    case unknown

    public init(from decoder: any Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = State(rawValue: raw) ?? .unknown
    }
  }

  public var name: String
  public var state: State

  public init(name: String, state: State) {
    self.name = name
    self.state = state
  }
}

/// The worktree branch's pull request for the Changes tab header: more than the inbox badge.
public struct PullRequestDetail: Codable, Equatable, Hashable, Sendable {
  public var number: Int
  public var title: String
  public var state: PullRequestBadge.State
  /// Combined CI status; nil when the PR has no checks.
  public var checks: PullRequestBadge.Checks?
  /// Failing first, then pending, then the rest; capped at `WireLimits.maxPullRequestChecks`.
  public var checkRuns: [PullRequestCheck]
  public var baseBranch: String?
  /// For display only; the app never fetches it on its own.
  public var url: String?

  public init(
    number: Int,
    title: String,
    state: PullRequestBadge.State,
    checks: PullRequestBadge.Checks? = nil,
    checkRuns: [PullRequestCheck] = [],
    baseBranch: String? = nil,
    url: String? = nil
  ) {
    self.number = number
    self.title = title
    self.state = state
    self.checks = checks
    self.checkRuns = checkRuns
    self.baseBranch = baseBranch
    self.url = url
  }
}

/// A session's worktree as the Changes tab shows it: the answer to `ClientFrame.readChanges`, and sent again
/// after every commit and push. The host runs git read-only for it, with a timeout and capped output, and
/// only in the session's own worktree.
public struct WorktreeChanges: Codable, Equatable, Sendable {
  public var sessionId: String
  /// The checked-out branch; nil on a detached HEAD.
  public var branch: String?
  /// Ahead/behind the branch's upstream; nil when it has none.
  public var upstream: BranchComparison?
  /// Ahead/behind the repository's default branch; nil when it cannot be found or this is it.
  public var defaultBranch: BranchComparison?
  /// True when the branch is the default branch (or main/master): commit and push then need a second
  /// confirmation in the app, and the host refuses them without `confirmDefaultBranch`.
  public var isDefaultBranch: Bool
  /// True while any file is unmerged; commit and push are refused.
  public var conflicted: Bool
  /// "merge", "rebase", "cherry-pick" or "revert" while one is in progress; commit and push are refused.
  public var operation: String?
  /// Capped at `WireLimits.maxChangedFiles`, sorted by path.
  public var files: [ChangedFile]
  /// Every changed file, also those cut from `files`: the dirty count.
  public var totalFiles: Int
  public var pullRequest: PullRequestDetail?
  /// The branch's latest commit; nil on an unborn branch and from hosts that predate it.
  public var head: CommitSummary?
  public var capturedAt: Date

  public init(
    sessionId: String,
    branch: String?,
    upstream: BranchComparison? = nil,
    defaultBranch: BranchComparison? = nil,
    isDefaultBranch: Bool = false,
    conflicted: Bool = false,
    operation: String? = nil,
    files: [ChangedFile],
    totalFiles: Int? = nil,
    pullRequest: PullRequestDetail? = nil,
    head: CommitSummary? = nil,
    capturedAt: Date
  ) {
    self.sessionId = sessionId
    self.branch = branch
    self.upstream = upstream
    self.defaultBranch = defaultBranch
    self.isDefaultBranch = isDefaultBranch
    self.conflicted = conflicted
    self.operation = operation
    self.files = files
    self.totalFiles = totalFiles ?? files.count
    self.pullRequest = pullRequest
    self.head = head
    self.capturedAt = capturedAt
  }

  /// True when commit and push must be refused: conflicts or an operation in progress.
  public var blocksWrites: Bool {
    conflicted || operation != nil
  }
}

/// One line of a unified diff, parsed by the host.
public struct DiffLine: Codable, Equatable, Hashable, Sendable {
  public enum Kind: String, Codable, Equatable, Hashable, Sendable {
    case context
    case added
    case removed
    /// "@@ -1,4 +1,5 @@ func parse()"
    case hunk
    /// File headers and notes ("new file mode 100644", "\ No newline at end of file").
    case meta
    case unknown

    public init(from decoder: any Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = Kind(rawValue: raw) ?? .unknown
    }
  }

  public var kind: Kind
  /// The line without its leading "+", "-" or " ", capped at `WireLimits.maxDiffLineCharacters`.
  public var text: String
  public var oldLine: Int?
  public var newLine: Int?

  public init(kind: Kind, text: String, oldLine: Int? = nil, newLine: Int? = nil) {
    self.kind = kind
    self.text = text
    self.oldLine = oldLine
    self.newLine = newLine
  }
}

/// One file's diff against HEAD (working tree and index together): the answer to `ClientFrame.readDiff`.
public struct FileDiff: Codable, Equatable, Sendable {
  public var sessionId: String
  public var path: String
  public var lines: [DiffLine]
  /// True when lines were cut to fit `WireLimits.maxDiffLines` or the frame.
  public var truncated: Bool
  public var binary: Bool

  public init(sessionId: String, path: String, lines: [DiffLine], truncated: Bool = false, binary: Bool = false) {
    self.sessionId = sessionId
    self.path = path
    self.lines = lines
    self.truncated = truncated
    self.binary = binary
  }
}

public extension WireLimits {
  static let maxChangedFiles = 300
  static let maxPathCharacters = 1024
  static let maxDiffLines = 2000
  static let maxDiffLineCharacters = 400
  static let maxCommitMessageCharacters = 4096
  static let maxPullRequestChecks = 40
}

// MARK: - Whole PR (TAM-54)

/// One file of a whole-PR diff: how it changed between the merge base and HEAD, with its lines.
public struct BranchDiffFile: Codable, Equatable, Identifiable, Sendable {
  public var file: ChangedFile
  /// This file's lines; empty for a binary file, or when the diff's line budget ran out before this file
  /// (`BranchDiff.truncated` is then set).
  public var lines: [DiffLine]
  public var binary: Bool

  public var id: String {
    file.path
  }

  public init(file: ChangedFile, lines: [DiffLine], binary: Bool = false) {
    self.file = file
    self.lines = lines
    self.binary = binary
  }
}

/// The Changes tab's "Whole PR" view: the branch against its pull request's base, from
/// `git diff <merge-base>..HEAD` in the session's own worktree. The answer to `ClientFrame.readBranchDiff`.
/// Committed changes only (the working tree is the tab's other view), read-only, capped like `FileDiff`.
public struct BranchDiff: Codable, Equatable, Sendable {
  public var sessionId: String
  /// The checked-out branch; nil on a detached HEAD.
  public var branch: String?
  /// What the branch is compared with: the pull request's base ("origin/main"), else the default branch.
  public var baseRef: String
  /// The merge base of `baseRef` and HEAD, abbreviated.
  public var mergeBase: String
  /// Commits on the branch since the merge base.
  public var commits: Int
  /// In diff order, capped at `WireLimits.maxChangedFiles`.
  public var files: [BranchDiffFile]
  /// Every changed file, also those cut from `files`.
  public var totalFiles: Int
  /// True when files or lines were cut: the lines of all files together are capped at `WireLimits.maxDiffLines`
  /// and at one frame.
  public var truncated: Bool
  public var capturedAt: Date

  public init(
    sessionId: String,
    branch: String?,
    baseRef: String,
    mergeBase: String,
    commits: Int,
    files: [BranchDiffFile],
    totalFiles: Int? = nil,
    truncated: Bool = false,
    capturedAt: Date
  ) {
    self.sessionId = sessionId
    self.branch = branch
    self.baseRef = baseRef
    self.mergeBase = mergeBase
    self.commits = commits
    self.files = files
    self.totalFiles = totalFiles ?? files.count
    self.truncated = truncated
    self.capturedAt = capturedAt
  }

  /// Lines over all files.
  public var lineCount: Int {
    files.reduce(0) { $0 + $1.lines.count }
  }
}
