import Foundation
import TamokClient
import TamokProtocol

extension SessionDetailModel {
  func allow(_ permission: PermissionRequest) async {
    guard permission.kind == .toolUse else {
      return
    }
    await answer(permission, .allow)
  }

  func requestDeny(_ permission: PermissionRequest) {
    denyMessage = ""
    denyCandidate = permission
  }

  func cancelDeny() {
    denyCandidate = nil
    denyMessage = ""
  }

  struct PendingAnswer {
    let permission: PermissionRequest
    let decision: PermissionDecision
  }

  /// Takes the confirmed denial synchronously, before the alert's dismissal clears the candidate.
  func prepareDeny() -> PendingAnswer? {
    guard let permission = denyCandidate else {
      return nil
    }
    let message = denyMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    denyCandidate = nil
    denyMessage = ""
    return PendingAnswer(permission: permission, decision: .deny(message: message.isEmpty ? nil : message))
  }

  func submit(_ pending: PendingAnswer) async {
    await answer(pending.permission, pending.decision)
  }

  func confirmDeny() async {
    if let pending = prepareDeny() {
      await submit(pending)
    }
  }

  func choose(_ choice: String, for permission: PermissionRequest) async {
    guard permission.kind == .question else {
      return
    }
    await answer(permission, .answer(choice))
  }

  /// Explicit answer tapped while inspecting the live terminal screen.
  func chooseFromLiveTerminal(_ choice: String, for permission: PermissionRequest) async {
    guard mode == .terminal, screen != nil, permission.kind == .question else {
      return
    }
    let needsLiveTerminalReview = permission.isScreenDialog
      && permission.requiresMacReview
      && choice != permission.refusalChoice
    if needsLiveTerminalReview {
      guard permission.permits(.answer(choice), reviewedLiveTerminal: true) else { return }
      await answer(permission, .answer(choice), reviewedID: permission.liveTerminalReviewedID)
    } else {
      await answer(permission, .answer(choice))
    }
  }

  func questionDraft(for id: String) -> String {
    guard session?.pendingPermission?.id == id, customDraft?.id == id else { return "" }
    return customDraft?.text ?? ""
  }

  func setQuestionDraft(_ text: String, for id: String) {
    guard session?.pendingPermission?.id == id else { return }
    customDraft = (id, text)
  }

  func submitCustomAnswer(_ text: String, for permission: PermissionRequest) async {
    await answer(permission, .customAnswer(text))
  }

  func answer(_ review: ReviewedApproval, decision: PermissionDecision) async {
    let permission = review.request
    switch decision {
    case .allow where permission.kind == .toolUse: break
    case let .answer(choice) where permission.kind == .question && permission.choices.contains(choice)
      && permission.permits(decision, reviewedDigest: permission.pages?.digest): break
    default: return
    }
    await answer(permission, decision, reviewedID: review.permissionID)
  }

  private func answer(
    _ permission: PermissionRequest,
    _ decision: PermissionDecision,
    reviewedID: String? = nil
  ) async {
    guard session?.pendingPermission == permission, canAnswer, let client,
          reviewedID != nil || permission.permits(decision) else { return }
    isAnswering = true
    defer { isAnswering = false }
    do {
      try await client.answer(permissionId: reviewedID ?? permission.id, decision: decision, sessionId: sessionId)
      errorMessage = nil
    } catch {
      errorMessage = error.message
    }
  }
}
