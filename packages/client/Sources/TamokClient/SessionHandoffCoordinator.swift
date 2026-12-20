import Foundation
import Observation
import TamokProtocol

/// One paired destination machine available to receive a session handoff.
public nonisolated struct HandoffHostTarget: Identifiable, Equatable, Hashable, Sendable {
  public var id: String
  public var name: String
  public var repos: [RepoEntry]

  public init(id: String, name: String, repos: [RepoEntry] = []) {
    self.id = id
    self.name = name
    self.repos = repos
  }

  public var gitRepos: [RepoEntry] {
    repos.filter { $0.kind == .git }
  }
}

/// Source session or worktree selected by the user to hand off.
public nonisolated struct HandoffSourceContext: Identifiable, Equatable, Sendable {
  public var id: String {
    "\(sourceHostId)/\(sessionId ?? worktreePath ?? title)"
  }

  public var sourceHostId: String
  public var sourceHostName: String
  public var sessionId: String?
  public var worktreePath: String?
  public var repoName: String
  public var branch: String?
  public var title: String

  public init(
    sourceHostId: String,
    sourceHostName: String,
    sessionId: String? = nil,
    worktreePath: String? = nil,
    repoName: String,
    branch: String? = nil,
    title: String
  ) {
    self.sourceHostId = sourceHostId
    self.sourceHostName = sourceHostName
    self.sessionId = sessionId
    self.worktreePath = worktreePath
    self.repoName = repoName
    self.branch = branch
    self.title = title
  }
}

/// Lifecycle state of an explicit cross-host session handoff flow.
public nonisolated enum HandoffPhase: Equatable, Sendable {
  case idle
  case preparingPreview
  case readyToConfirm(HandoffExportResponse)
  case transferring
  case completed(HandoffImportResponse)
  case failed(String)

  public var isBusy: Bool {
    switch self {
    case .preparingPreview, .transferring: true
    default: false
    }
  }

  public var preview: HandoffExportResponse? {
    if case let .readyToConfirm(response) = self {
      return response
    }
    return nil
  }

  public var result: HandoffImportResponse? {
    if case let .completed(response) = self {
      return response
    }
    return nil
  }

  public var errorMessage: String? {
    if case let .failed(message) = self {
      return message
    }
    return nil
  }
}

/// Orchestrates a two-step, user-confirmed cross-host session handoff:
/// 1. `preparePreview()` exports read-only state from the source host so the user inspects exact counts and byte sizes.
/// 2. `confirmHandOff()` runs ONLY after an explicit user tap, importing into an isolated worktree on the destination.
@Observable
public final class SessionHandoffCoordinator {
  public typealias ClientFactory = @Sendable (String) -> (any SessionHandoffClientProtocol)?

  public let source: HandoffSourceContext
  public let destinations: [HandoffHostTarget]
  private let clientForHost: ClientFactory

  public var selectedDestinationId: String {
    didSet {
      guard oldValue != selectedDestinationId else { return }
      applySuggestedRepoPath()
    }
  }

  public var targetRepoPath: String
  public var customBranchName: String = ""
  public var note: String = ""
  public var includeUncommitted: Bool = true
  public var includeUntracked: Bool = true
  public var writeHandoffNoteFile: Bool = false
  public private(set) var phase: HandoffPhase = .idle

  public init(
    source: HandoffSourceContext,
    destinations: [HandoffHostTarget],
    clientForHost: @escaping ClientFactory
  ) {
    self.source = source
    let filtered = destinations.filter { $0.id != source.sourceHostId }
    self.destinations = filtered
    self.clientForHost = clientForHost
    let initialDestination = filtered.first
    selectedDestinationId = initialDestination?.id ?? ""
    targetRepoPath = Self.suggestedRepoPath(
      repoName: source.repoName,
      in: initialDestination?.gitRepos ?? []
    )
  }

  public var selectedDestination: HandoffHostTarget? {
    destinations.first { $0.id == selectedDestinationId }
  }

  public var destinationGitRepos: [RepoEntry] {
    selectedDestination?.gitRepos ?? []
  }

  /// Validation error for user-entered fields before tapping Hand Off.
  public var inputValidationError: String? {
    guard selectedDestination != nil else {
      return "Pair at least one other host to hand off this session."
    }
    let cleanPath = targetRepoPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanPath.isEmpty else {
      return "Choose or enter the destination repository path."
    }
    guard SessionHandoffSafety.isSafeRepoPath(cleanPath) else {
      return SessionHandoffValidationError.invalidRepoPath.message
    }
    let cleanBranch = customBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleanBranch.isEmpty, !SessionHandoffSafety.isSafeHandoffBranch(cleanBranch) {
      return SessionHandoffValidationError.invalidBranchName.message
    }
    if note.count > SessionHandoffLimits.maxNoteCharacters {
      return SessionHandoffValidationError.noteTooLong(limit: SessionHandoffLimits.maxNoteCharacters).message
    }
    return nil
  }

  /// True only when a read-only preview has loaded and destination inputs are valid for an explicit tap.
  public var canConfirmHandOff: Bool {
    guard case .readyToConfirm = phase else { return false }
    return inputValidationError == nil
  }

  /// Step 1 (read-only): exports snapshot from the source host so the user sees exact counts and byte sizes.
  public func preparePreview() async {
    guard !destinations.isEmpty else {
      phase = .failed("Pair at least two hosts before handing off a session.")
      return
    }
    guard let sourceClient = clientForHost(source.sourceHostId) else {
      phase = .failed("Source host \(source.sourceHostName) is not available for handoff.")
      return
    }
    phase = .preparingPreview
    let request = HandoffExportRequest(
      sessionId: source.sessionId,
      worktreePath: source.worktreePath,
      includeUncommitted: includeUncommitted,
      includeUntracked: includeUntracked,
      note: SessionHandoffSafety.sanitizeNote(note)
    )
    do {
      let exported = try await sourceClient.exportHandoff(request)
      if targetRepoPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        targetRepoPath = Self.suggestedRepoPath(
          repoName: exported.summary.repoName,
          in: destinationGitRepos
        )
      }
      phase = .readyToConfirm(exported)
    } catch {
      phase = .failed(error.message)
    }
  }

  /// Step 2 (explicit user confirmation): imports the reviewed bundle into an isolated worktree on the destination.
  public func confirmHandOff() async {
    guard case var .readyToConfirm(exported) = phase else { return }
    if let validationMessage = inputValidationError {
      phase = .failed(validationMessage)
      return
    }
    guard let destination = selectedDestination,
          let destinationClient = clientForHost(destination.id)
    else {
      phase = .failed("Destination host is not available for handoff.")
      return
    }

    exported.note = SessionHandoffSafety.sanitizeNote(note)
    let cleanPath = targetRepoPath.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanBranch = customBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
    let request = HandoffImportRequest(
      targetRepoPath: cleanPath,
      branchName: cleanBranch.isEmpty ? nil : cleanBranch,
      handoff: exported,
      writeHandoffNoteFile: writeHandoffNoteFile
    )
    phase = .transferring
    do {
      let result = try await destinationClient.importHandoff(request)
      phase = .completed(result)
    } catch {
      phase = .failed(error.message)
    }
  }

  public func applySuggestedRepoPath() {
    let repoName = phase.preview?.summary.repoName ?? source.repoName
    targetRepoPath = Self.suggestedRepoPath(repoName: repoName, in: destinationGitRepos)
  }

  public nonisolated static func suggestedRepoPath(repoName: String, in repos: [RepoEntry]) -> String {
    let needle = repoName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if !needle.isEmpty,
       let exact = repos.first(where: {
         $0.name.lowercased() == needle || URL(fileURLWithPath: $0.id).lastPathComponent.lowercased() == needle
       })
    {
      return exact.id
    }
    return repos.first?.id ?? ""
  }

  public nonisolated static func formatBytes(_ count: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(max(0, count)), countStyle: .file)
  }
}
