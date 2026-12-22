import Foundation
import TamokProtocol

/// The Changes tab in the store (TAM-23). Untrusted text: paths, titles and diff lines are capped again here.
public extension HostStore {
  func changes(for sessionId: String) -> WorktreeChanges? {
    worktreeChanges[sessionId]
  }

  func diff(sessionId: String, path: String) -> FileDiff? {
    fileDiffs[Self.diffKey(sessionId, path)]
  }

  /// The "Whole PR" view's latest answer (TAM-54).
  func branchDiff(for sessionId: String) -> BranchDiff? {
    branchDiffs[sessionId]
  }

  /// Answers to one request: transcripts, PR details, changes, diffs, uploads and file reads.
  internal func applyReply(_ frame: ServerFrame) {
    switch frame {
    case .pullRequestDetails: keepPullRequestReply(frame)
    case .worktreeCleanup: keepWorktreeCleanupReply(frame)
    case let .subagentTranscript(value): applySubagentTranscript(value)
    case let .changes(value): applyChanges(value)
    case let .fileDiff(value): applyFileDiff(value)
    case let .branchDiff(value): applyBranchDiff(value)
    // Uploads and file reads (TAM-25, HostConnection+Attachments.swift).
    case .attachmentStored, .fileContent: keepFileReply(frame)
    default: break
    }
  }

  /// At most `maxChangedFiles` files and `maxDiffLines` lines over all files, each line and path capped.
  internal func applyBranchDiff(_ value: BranchDiff) {
    var copy = value
    var budget = WireLimits.maxDiffLines
    copy.truncated = value.truncated || value.files.count > WireLimits.maxChangedFiles
    copy.files = value.files.prefix(WireLimits.maxChangedFiles).map { entry in
      var entry = entry
      entry.file.path = String(entry.file.path.prefix(WireLimits.maxPathCharacters))
      entry.file.originalPath = entry.file.originalPath.map { String($0.prefix(WireLimits.maxPathCharacters)) }
      if entry.lines.count > budget {
        copy.truncated = true
      }
      entry.lines = entry.lines.prefix(budget).map { line in
        var line = line
        line.text = WireLimits.truncate(line.text, to: WireLimits.maxDiffLineCharacters)
        return line
      }
      budget -= entry.lines.count
      return entry
    }
    copy.branch = value.branch.map { String($0.prefix(256)) }
    copy.baseRef = String(value.baseRef.prefix(256))
    copy.mergeBase = String(value.mergeBase.prefix(64))
    branchDiffs[value.sessionId] = copy
  }

  internal static func diffKey(_ sessionId: String, _ path: String) -> String {
    sessionId + "\u{1F}" + path
  }

  internal func applyChanges(_ value: WorktreeChanges) {
    var copy = value
    copy.files = value.files.prefix(WireLimits.maxChangedFiles).map { file in
      var file = file
      file.path = String(file.path.prefix(WireLimits.maxPathCharacters))
      file.originalPath = file.originalPath.map { String($0.prefix(WireLimits.maxPathCharacters)) }
      return file
    }
    copy.branch = value.branch.map { String($0.prefix(256)) }
    if var pull = value.pullRequest {
      pull.title = WireLimits.truncate(pull.title, to: WireLimits.maxPreviewCharacters)
      pull.checkRuns = Array(pull.checkRuns.prefix(WireLimits.maxPullRequestChecks))
      copy.pullRequest = pull
    }
    worktreeChanges[value.sessionId] = copy
    // A diff of a file that is no longer changed is stale.
    let listed = Set(copy.files.map(\.path))
    fileDiffs = fileDiffs.filter { _, diff in diff.sessionId != value.sessionId || listed.contains(diff.path) }
  }

  internal func applyFileDiff(_ value: FileDiff) {
    var copy = value
    copy.lines = value.lines.prefix(WireLimits.maxDiffLines).map { line in
      var line = line
      line.text = WireLimits.truncate(line.text, to: WireLimits.maxDiffLineCharacters)
      return line
    }
    copy.truncated = value.truncated || value.lines.count > WireLimits.maxDiffLines
    fileDiffs[Self.diffKey(value.sessionId, value.path)] = copy
  }

  /// Drops the changes and diffs of every session id for which `gone` is true.
  internal func dropChanges(where gone: (String) -> Bool) {
    worktreeChanges = worktreeChanges.filter { !gone($0.key) }
    fileDiffs = fileDiffs.filter { !gone($0.value.sessionId) }
    branchDiffs = branchDiffs.filter { !gone($0.key) }
  }
}

/// The requests: reads answered by a frame and a `writeResult`, and the commit box's two writes.
public extension HostConnection {
  /// A read runs up to four git commands one after another on the host, each stopped after 5 s there, and the host
  /// answers one request at a time. The phone waits that long before it says the host did not answer.
  static let gitReadExtraTimeout: Duration = .seconds(20)

  func readChanges(sessionId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(
      .readChanges(requestId: id, sessionId: sessionId), id: id, pending: nil, extraTimeout: Self.gitReadExtraTimeout
    )
  }

  func readDiff(sessionId: String, path: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(
      .readDiff(requestId: id, sessionId: sessionId, path: path), id: id, pending: nil,
      extraTimeout: Self.gitReadExtraTimeout
    )
  }

  /// The "Whole PR" view (TAM-54): lands in `HostStore.branchDiffs`.
  func readBranchDiff(sessionId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(
      .readBranchDiff(requestId: id, sessionId: sessionId), id: id, pending: nil,
      extraTimeout: Self.gitReadExtraTimeout
    )
  }

  /// Only from the Commit button. git hooks and signing may take a while: the timeout is longer.
  func commit(sessionId: String, message: String, paths: [String], confirmDefaultBranch: Bool)
    async throws(ConnectionError)
  {
    let id = Self.requestId()
    let frame = ClientFrame.commit(
      requestId: id, sessionId: sessionId, message: message, paths: paths, confirmDefaultBranch: confirmDefaultBranch
    )
    try await write(frame, id: id, pending: nil, extraTimeout: .seconds(60))
  }

  /// Only from the Commit button, to a host whose changes carry versions: each file with the version the user saw.
  func commit(sessionId: String, message: String, files: [CommitFile], confirmDefaultBranch: Bool)
    async throws(ConnectionError)
  {
    let id = Self.requestId()
    let frame = ClientFrame.commitFiles(
      requestId: id, sessionId: sessionId, message: message, files: files, confirmDefaultBranch: confirmDefaultBranch
    )
    try await write(frame, id: id, pending: nil, extraTimeout: .seconds(60))
  }

  /// Only from the Push button.
  func push(sessionId: String, confirmDefaultBranch: Bool) async throws(ConnectionError) {
    let id = Self.requestId()
    let frame = ClientFrame.push(requestId: id, sessionId: sessionId, confirmDefaultBranch: confirmDefaultBranch)
    try await write(frame, id: id, pending: nil, extraTimeout: .seconds(60))
  }
}
