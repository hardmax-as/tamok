import Foundation
import TamokProtocol

/// A permission prompt held open by the broker, with the keys used to find its session.
public struct HeldPermission: Equatable, Sendable {
  public let agent: AgentKind
  public let request: PermissionRequest
  public let claudeSessionID: String
  public let zmxSession: String?
  public let cwd: String?
}

public enum BrokerError: Error, Equatable, Sendable {
  case unknownPermission
}

/// Holds Claude Code `PermissionRequest` hook calls until a paired client answers, the user answers at
/// the Mac, the hold times out, or the host shuts down. Never holds longer than `timeout`.
public actor PermissionBroker {
  public enum Outcome: Equatable, Sendable {
    /// A client decided; the body is the documented `hookSpecificOutput` JSON.
    case decided(Data)
    case timedOut
    /// The user answered at the Mac (PostToolUse, PermissionDenied, Stop, ...).
    case cleared
    case shutDown
    case cancelled

    /// The HTTP body to send back: the decision JSON, or empty (= no decision, the terminal prompt stays).
    public var responseBody: Data {
      if case let .decided(body) = self {
        return body
      }
      return Data()
    }
  }

  private struct Pending {
    let evidence: Data?
    let held: HeldPermission
    let hook: ClaudePermissionHook
    let continuation: CheckedContinuation<Outcome, Never>
    let timeoutTask: Task<Void, Never>
  }

  private let timeout: Duration
  private let clock: any Clock<Duration>
  private var pending: [String: Pending] = [:]
  private var order: [String] = []
  private var isShutDown = false
  private var onChange: (@Sendable () async -> Void)?

  public init(timeout: Duration, clock: any Clock<Duration> = .continuous) {
    self.clock = clock
    self.timeout = timeout
  }

  /// Called after every change to the held set (the registry re-reads `held`).
  public func setOnChange(_ handler: @escaping @Sendable () async -> Void) {
    onChange = handler
  }

  var hasPendingRequests: Bool {
    !pending.isEmpty
  }

  /// Currently held prompts, oldest first.
  public var held: [HeldPermission] {
    order.compactMap { pending[$0]?.held }
  }

  /// Holds until resolved. Returns at the latest after `timeout`.
  public func hold(
    _ hook: ClaudePermissionHook,
    zmxSession: String?,
    now: Date = Date(),
    agent: AgentKind = .claude,
    payload: Data? = nil
  ) async -> Outcome {
    guard !isShutDown else { return .shutDown }
    let review = HookApproval(hook: hook, agent: agent, payload: payload, now: now)
    let id = review.request.id
    let held = HeldPermission(
      agent: agent,
      request: review.request,
      claudeSessionID: hook.sessionID,
      zmxSession: zmxSession.map { String($0.prefix(HookLimits.maxIDCharacters)) },
      cwd: hook.cwd
    )
    let timeout = timeout
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
        let timeoutTask = Task {
          try? await clock.sleep(for: timeout)
          guard !Task.isCancelled else { return }
          self.finish(id, .timedOut)
        }
        pending[id] = Pending(
          evidence: review.evidence,
          held: held,
          hook: hook,
          continuation: continuation,
          timeoutTask: timeoutTask
        )
        order.append(id)
        notify()
      }
    } onCancel: {
      Task { await self.finish(id, .cancelled) }
    }
  }

  /// Answers a held prompt from a client. Throws `HookAnswerError` when the decision does not fit.
  public func resolve(permissionID: String, decision: PermissionDecision, reviewedDigest: String? = nil) throws {
    guard let entry = pending[permissionID] else { throw BrokerError.unknownPermission }
    let reviewed = reviewedDigest != nil && reviewedDigest == entry.held.request.pages?.digest
    if entry.held.request.requiresMacReview, !reviewed {
      guard case .deny = decision else {
        throw WireError(code: .refused, message: "Load the complete request before approving it.")
      }
    }
    if case .customAnswer = decision, !entry.held.request.permits(decision) {
      throw WireError(code: .refused, message: "Enter an answer within the message length limit.")
    }
    let body = try entry.hook.responseBody(for: decision, agent: entry.held.agent)
    finish(permissionID, .decided(body))
  }

  func page(permissionID: String, digest: String, offset: Int) throws -> (Data, Int) {
    guard let entry = pending[permissionID], let bytes = entry.evidence,
          entry.held.request.pages?.digest == digest, bytes.indices.contains(offset)
    else { throw SourceError.stalePrompt }
    return (bytes.subdata(in: offset ..< min(offset + ApprovalEvidence.pageBytes, bytes.count)), bytes.count)
  }

  public func owns(permissionID: String) -> Bool {
    pending[permissionID] != nil
  }

  /// The user answered at the Mac: release matching holds with no decision.
  public func clear(claudeSessionID: String, scope: ClaudeHookEvent.Clears, agent: AgentKind = .claude) {
    let candidates = order
      .filter { pending[$0]?.held.claudeSessionID == claudeSessionID && pending[$0]?.held.agent == agent }
    switch scope {
    case .none:
      return
    case .all:
      for id in candidates {
        finish(id, .cleared)
      }
    case let .tool(name):
      if let id = candidates.first(where: { pending[$0]?.held.request.tool == name }) {
        finish(id, .cleared)
      }
    }
  }

  /// Releases every hold with no decision and refuses new ones.
  public func shutdown() {
    isShutDown = true
    for id in order {
      finish(id, .shutDown)
    }
  }

  private func finish(_ id: String, _ outcome: Outcome) {
    guard let entry = pending.removeValue(forKey: id) else { return }
    order.removeAll { $0 == id }
    entry.timeoutTask.cancel()
    entry.continuation.resume(returning: outcome)
    notify()
  }

  private func notify() {
    guard let onChange else { return }
    Task { await onChange() }
  }
}
