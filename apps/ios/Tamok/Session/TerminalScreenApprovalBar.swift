import SwiftUI
import TamokProtocol

/// Pure decision and copy helper for `TerminalScreenApprovalBar`, kept side-effect-free for unit tests.
enum TerminalApprovalGuidance {
  struct ChoiceItem: Equatable, Identifiable {
    let index: Int
    let choice: String
    var id: Int {
      index
    }
  }

  static func answerableChoices(for permission: PermissionRequest) -> [ChoiceItem] {
    permission.choices.enumerated().compactMap { index, choice in
      permission.permits(.answer(choice), reviewedLiveTerminal: true)
        ? ChoiceItem(index: index, choice: choice)
        : nil
    }
  }

  static func hasBlockedStandingChoices(for permission: PermissionRequest) -> Bool {
    permission.choices.contains { choice in
      choice != permission.refusalChoice && PermissionRequest.isStandingChoice(choice)
    }
  }

  static func instructionText(for permission: PermissionRequest) -> String {
    let answerable = answerableChoices(for: permission)
    let hasStanding = hasBlockedStandingChoices(for: permission)
    if !answerable.isEmpty {
      if hasStanding {
        return "Inspect the screen above, then tap a choice below. Always-allow choices stay on your Mac."
      }
      return "Inspect the screen above, then tap an option below to send its number."
    }
    if hasStanding {
      return "Standing permissions can't be approved from iPhone. Answer on your Mac, or open Keys to send Esc."
    }
    return "Review the screen above and answer on your Mac, or open Keys to send a key."
  }

  /// Uses full-width stacked pills whenever labels are long or there are 2–3 choices so no Codex/Claude option
  /// gets clipped off-screen in a horizontal scroll bar.
  static func prefersVerticalLayout(for choices: [ChoiceItem]) -> Bool {
    choices.count <= 3 || choices.contains { $0.choice.count > 22 }
  }
}

/// Direct terminal-prompt choices shown directly below the live terminal screen so users can always inspect
/// and explicitly answer screen-detected prompts without looping back to Chat.
struct TerminalScreenApprovalBar: View {
  let permission: PermissionRequest
  let model: SessionDetailModel

  private var answerableChoices: [TerminalApprovalGuidance.ChoiceItem] {
    TerminalApprovalGuidance.answerableChoices(for: permission)
  }

  private var instruction: String {
    TerminalApprovalGuidance.instructionText(for: permission)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: "terminal")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Palette.needsYou)
        Text(verbatim: permission.summary)
          .font(.hanken(.footnote, weight: .semibold))
          .foregroundStyle(Palette.ink)
          .lineLimit(1)
        Spacer(minLength: 4)
        Button("Chat") { model.openApprovalInChat() }
          .font(.hanken(.footnote, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("composer-pending")
      }
      Text(instruction)
        .font(.hanken(.caption))
        .foregroundStyle(Palette.inkSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("terminal-approval-guide")
      if !answerableChoices.isEmpty {
        choicesView
      }
    }
    .padding(12)
    .cardBackground(radius: 14, border: Palette.needsYou.opacity(0.6))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("terminal-approval-bar")
  }

  @ViewBuilder private var choicesView: some View {
    if TerminalApprovalGuidance.prefersVerticalLayout(for: answerableChoices) {
      if answerableChoices.count > 3 {
        ScrollView {
          verticalChoices
        }
        .frame(maxHeight: 168)
      } else {
        verticalChoices
      }
    } else {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(answerableChoices) { item in
            choiceButton(item, fullWidth: false)
          }
        }
      }
    }
  }

  private var verticalChoices: some View {
    VStack(spacing: 6) {
      ForEach(answerableChoices) { item in
        choiceButton(item, fullWidth: true)
      }
    }
  }

  private func choiceButton(_ item: TerminalApprovalGuidance.ChoiceItem, fullWidth: Bool) -> some View {
    let isRefusal = item.choice == permission.refusalChoice
    return Button(role: isRefusal ? .destructive : nil) {
      Task { await model.chooseFromLiveTerminal(item.choice, for: permission) }
    } label: {
      Text(verbatim: "\(item.index + 1). \(item.choice)")
        .lineLimit(fullWidth ? 2 : 1)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
    }
    .buttonStyle(.pill(
      isRefusal ? .destructive : (item.index == 0 ? .primary : .secondary),
      fullWidth: fullWidth
    ))
    .disabled(model.isAnswering)
    .accessibilityIdentifier("terminal-approval-choice-\(item.index)")
  }
}
