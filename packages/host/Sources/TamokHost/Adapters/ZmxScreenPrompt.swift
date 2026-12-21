import Foundation
import TamokProtocol

/// Screen evidence for a zmx process. A changed capture starts a new appearance. A failed capture keeps the
/// known wait. Verified appearances (1:1 transcript-matched questions or complete unclipped command dialogs)
/// can be answered once by explicit tap after re-checking the live screen immediately before writing.
struct ScreenPrompt: Sendable {
  let question: ClaudeTranscriptQuestion?
  let dialog: ScreenDialog
  let pid: Int32
  let created: Date?
  let terminalInstance: UUID?
  let appearance: UUID
  let firstSeen: Date

  init(dialog: ScreenDialog, entry: ZmxSessionEntry, instance: UUID?, question: ClaudeTranscriptQuestion?) {
    self.question = question
    self.dialog = dialog
    pid = entry.pid
    created = entry.created
    terminalInstance = instance
    appearance = UUID()
    firstSeen = Date()
  }

  /// The screen evidence ID includes the labels and this observed appearance.
  var id: String {
    dialog.id + "-" + appearance.uuidString.lowercased()
  }

  var isVerifiedAnswerable: Bool {
    if question != nil {
      return true
    }
    return dialog.completeDetail != nil || dialog.refusalChoice != nil
  }

  func canAnswer(_ decision: PermissionDecision, reviewedLiveTerminal: Bool) -> Bool {
    if question != nil {
      return true
    }
    switch decision {
    case .deny:
      return true
    case let .answer(choice):
      guard dialog.choices.contains(choice) else { return false }
      if dialog.refusalChoice != nil, choice == dialog.refusalChoice {
        return true
      }
      if PermissionRequest.isStandingChoice(choice) {
        return false
      }
      return dialog.completeDetail != nil || reviewedLiveTerminal
    case .allow, .customAnswer:
      return false
    }
  }

  var permission: PermissionRequest {
    if var card = question?.card {
      card.id = id
      card.askedAt = firstSeen
      return card
    }
    return dialog.permissionRequest(askedAt: firstSeen, id: id)
  }

  func apply(to summary: inout SessionSummary) {
    // Screen-parsed, so uncertain. Dated when first seen: a hook signal from before the dialog opened
    // does not hide it, a later one (or a held hook permission) wins in the registry.
    // The screen cannot tell an approval from a question. The agent's own record can.
    if summary.state != .needsYou(reason: .permission) {
      summary.state = .needsYou(reason: .question)
    }
    summary.statusSource = .heuristic
    summary.pendingPermission = permission
    summary.capabilities.insert(.answerPermission)
    summary.updatedAt = max(summary.updatedAt, firstSeen)
  }

  func belongs(to entry: ZmxSessionEntry, instance: UUID?) -> Bool {
    entry.pid == pid && entry.created == created && instance == terminalInstance
  }

  /// The same labels and surrounding text in the same process.
  func continues(as next: ScreenPrompt) -> Bool {
    terminalInstance != nil && pid == next.pid && created == next.created && terminalInstance == next.terminalInstance
      && dialog.id == next.dialog.id && dialog.context == next.dialog.context
      && dialog.completeDetail == next.dialog.completeDetail
      && dialog.refusalChoice == next.dialog.refusalChoice && question == next.question
  }
}

/// Maps an explicit user decision on a verified screen prompt to exact PTY keystrokes.
enum VerifiedScreenAnswer {
  enum Action: Equatable, Sendable {
    case keys(Data)
    case customOption(digit: Data, text: String)
  }

  static func action(
    for decision: PermissionDecision,
    dialog: ScreenDialog,
    hasQuestion: Bool,
    reviewedLiveTerminal: Bool = false
  ) throws -> Action {
    switch decision {
    case .allow:
      throw SourceError.notSupported
    case let .answer(choice):
      return try choiceAction(
        choice,
        dialog: dialog,
        hasQuestion: hasQuestion,
        reviewedLiveTerminal: reviewedLiveTerminal
      )
    case .deny:
      if let refusal = dialog.refusalChoice, let index = dialog.choices.firstIndex(of: refusal) {
        return .keys(Data("\(index + 1)".utf8))
      }
      return .keys(Data([0x1B]))
    case let .customAnswer(rawText):
      return try customAction(rawText, dialog: dialog, hasQuestion: hasQuestion)
    }
  }

  private static func choiceAction(
    _ choice: String,
    dialog: ScreenDialog,
    hasQuestion: Bool,
    reviewedLiveTerminal: Bool
  ) throws -> Action {
    guard let index = dialog.choices.firstIndex(of: choice) else { throw SourceError.stalePrompt }
    let isRefusal = dialog.refusalChoice != nil && choice == dialog.refusalChoice
    guard hasQuestion || isRefusal
      || (!PermissionRequest.isStandingChoice(choice) && (dialog.completeDetail != nil || reviewedLiveTerminal))
    else { throw SourceError.notSupported }
    return .keys(Data("\(index + 1)".utf8))
  }

  private static func customAction(_ rawText: String, dialog: ScreenDialog, hasQuestion: Bool) throws -> Action {
    guard hasQuestion,
          let customIndex = dialog.choices.firstIndex(where: ScreenDialog.isCustomOption)
    else { throw SourceError.notSupported }
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          trimmed.utf8.count <= WireLimits.maxComposerCharacters,
          !trimmed.contains("\n"), !trimmed.contains("\r"),
          trimmed.utf8.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) })
    else {
      throw WireError(
        code: .refused,
        message: "Enter a single-line answer without control characters.",
        noSessionInput: true
      )
    }
    // Reject if the custom option row already carries wrapped draft text.
    if dialog.optionDetails.indices.contains(customIndex), !dialog.optionDetails[customIndex].isEmpty {
      throw SourceError.notSupported
    }
    return .customOption(digit: Data("\(customIndex + 1)".utf8), text: trimmed)
  }
}

public extension ZmxSource {
  /// Types the chosen option for a verified screen-read appearance at most once, after re-reading the live
  /// screen to confirm the exact same dialog is still showing in the same terminal instance.
  func answer(permissionID: String, decision: PermissionDecision, sessionID: String) async throws {
    try await answer(permissionID: permissionID, decision: decision, sessionID: sessionID, reviewedLiveTerminal: false)
  }

  func answer(
    permissionID: String,
    decision: PermissionDecision,
    sessionID: String,
    reviewedLiveTerminal: Bool
  ) async throws {
    if case .allow = decision {
      throw SourceError.notSupported
    }
    let record = try await writableRecord(for: sessionID)
    let key = record.entry.socketKey
    guard let prompt = prompts[key], prompt.id == permissionID,
          prompt.belongs(to: record.entry, instance: record.instance),
          !spentPrompts.contains(prompt.appearance)
    else { throw SourceError.stalePrompt }
    if case let .answer(choice) = decision, !prompt.dialog.choices.contains(choice) {
      throw SourceError.stalePrompt
    }
    guard prompt.canAnswer(decision, reviewedLiveTerminal: reviewedLiveTerminal) else {
      throw WireError(
        code: .refused,
        message: "Open the live terminal to inspect and answer this request.",
        noSessionInput: true
      )
    }
    let action = try VerifiedScreenAnswer.action(
      for: decision,
      dialog: prompt.dialog,
      hasQuestion: prompt.question != nil,
      reviewedLiveTerminal: reviewedLiveTerminal
    )
    let peer = try await verifiedTerminal(for: record)
    guard let liveScreen = await plainScreen(record.entry),
          let liveDialog = ScreenDialog.parse(liveScreen)
    else { throw SourceError.stalePrompt }
    let liveQuestion = ClaudeTranscriptQuestion.read(record.enrichment, dialog: liveDialog)
    let livePrompt = ScreenPrompt(
      dialog: liveDialog, entry: record.entry, instance: record.instance, question: liveQuestion
    )
    // Re-read after the await: another discovery or concurrent tap may have consumed this appearance.
    guard let current = prompts[key], current.appearance == prompt.appearance,
          !spentPrompts.contains(prompt.appearance),
          prompt.continues(as: livePrompt),
          livePrompt.canAnswer(decision, reviewedLiveTerminal: reviewedLiveTerminal)
    else {
      throw WireError(
        code: .refused,
        message: "The prompt changed before your tap arrived. Check the updated request.",
        noSessionInput: true
      )
    }
    prompts[key] = nil
    spentPrompts = Array((spentPrompts + [prompt.appearance]).suffix(Self.maxSpentPrompts))
    try await deliver(action, to: peer)
  }

  private func deliver(_ action: VerifiedScreenAnswer.Action, to peer: any InteractiveTerminal) async throws {
    switch action {
    case let .keys(bytes):
      try peer.input(bytes)
    case let .customOption(digit, text):
      try peer.input(digit)
      try await Task.sleep(for: .milliseconds(150))
      for (index, chunk) in ZmxParsers.textChunks(text).enumerated() {
        if index > 0 {
          try await Task.sleep(for: max(configuration.enterDelay, .milliseconds(80)))
        }
        try peer.input(Data(chunk.utf8))
      }
    }
  }

  func approvalEvidence(permissionID: String, sessionID: String) async throws -> Data {
    let record = try await record(for: sessionID)
    guard let prompt = prompts[record.entry.socketKey], prompt.id == permissionID,
          prompt.belongs(to: record.entry, instance: record.writable ? record.instance : nil),
          let detail = prompt.dialog.completeDetail else { throw SourceError.stalePrompt }
    return Data(detail.utf8)
  }
}
