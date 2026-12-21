import SwiftUI
import TamokProtocol

/// Permission and terminal-answer controls shown above the composer in `SessionDetailView`.
struct SessionDialogControls: View {
  let session: SessionSummary
  let model: SessionDetailModel

  var body: some View {
    if session.source == "opencode", model.mode == .chat,
       session.state == .needsYou(reason: .permission) || session.state == .needsYou(reason: .question)
    {
      Text("OpenCode is waiting for your answer in its terminal.")
        .font(.hanken(.footnote))
        .accessibilityIdentifier("opencode-terminal-answer")
    }
    if let permission = session.pendingPermission, model.mode == .chat {
      if permission.requiresMacReview, permission.pages != nil || permission.kind == .toolUse {
        ApprovalEvidenceActions(permission: permission, model: model)
      } else if permission.kind == .toolUse {
        ApprovalCard(permission, model: model)
      } else if permission.requiresMacReview, model.capabilities.contains(.readScreen) {
        OpenLiveTerminalButton { model.openLiveApprovalTerminal() }
      }
    }
    if session.pendingPermission == nil, model.mode != .terminal, session.capabilities.contains(.readScreen),
       session.state == .needsYou(reason: .permission) || session.state == .needsYou(reason: .question)
    {
      OpenLiveTerminalButton { model.openLiveApprovalTerminal() }
    }
  }
}

struct OpenLiveTerminalButton: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Label("Open live terminal", systemImage: "terminal")
    }
    .buttonStyle(.pill(.primary))
    .accessibilityIdentifier("open-live-terminal")
  }
}

struct SessionDetailErrorBanner: View {
  let error: String
  let dismiss: () -> Void

  var body: some View {
    HStack(alignment: .top) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(Palette.needsYou)
      Text(verbatim: error)
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.ink)
      Spacer(minLength: 4)
      Button("Dismiss", action: dismiss)
        .font(.hanken(.footnote, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .accessibilityIdentifier("detail-error-dismiss")
    }
    .padding(12)
    .cardBackground(radius: 12)
    .accessibilityIdentifier("detail-error")
  }
}

/// Where the user writes in Chat and Terminal: the composer, what replaces it while the agent waits for an answer, or
/// why nothing can be sent while an app update is required. Stop stays in every case.
struct SessionReplyArea: View {
  let session: SessionSummary
  let model: SessionDetailModel
  let voice: VoiceModel?

  var body: some View {
    if let version = model.requiredUpdate {
      UpdateRequiredBar(version: version, stop: model.canInterrupt ? { Task { await model.stop() } } : nil)
    } else if session.pendingPermission != nil {
      PendingComposerView(session: session, model: model)
    } else {
      ComposerView(model: model, voice: voice)
    }
  }
}

/// The ordinary composer makes room for the request while the agent awaits an answer.
struct PendingComposerView: View {
  let session: SessionSummary
  let model: SessionDetailModel

  var body: some View {
    if model.mode == .chat {
      Text(chatGuidanceText)
        .font(.hanken(.footnote)).foregroundStyle(Palette.inkSecondary)
        .accessibilityIdentifier("composer-pending")
    } else if model.mode == .terminal,
              let permission = session.pendingPermission,
              permission.isScreenDialog,
              model.canAnswer
    {
      if model.screen != nil {
        TerminalScreenApprovalBar(permission: permission, model: model)
      } else {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Loading live terminal screen…")
            .font(.hanken(.footnote))
            .foregroundStyle(Palette.inkSecondary)
          Spacer(minLength: 4)
          Button("Chat") { model.openApprovalInChat() }
            .font(.hanken(.footnote, weight: .medium))
            .foregroundStyle(Palette.inkSecondary)
            .accessibilityIdentifier("composer-pending")
        }
        .padding(12)
        .cardBackground(radius: 12, border: Palette.hairline)
        .accessibilityIdentifier("terminal-approval-loading")
      }
    } else {
      Button("Open the request in Chat") { model.openApprovalInChat() }
        .accessibilityIdentifier("composer-pending")
    }
  }

  private var chatGuidanceText: String {
    if let permission = session.pendingPermission,
       permission.isScreenDialog,
       permission.requiresMacReview,
       permission.pages == nil,
       model.capabilities.contains(.readScreen)
    {
      return "Tap Open live terminal above to inspect the screen and answer."
    }
    return session.pendingPermission?.kind == .question
      ? "Answer the question above to resume messaging."
      : "Review the request above to resume messaging."
  }
}
