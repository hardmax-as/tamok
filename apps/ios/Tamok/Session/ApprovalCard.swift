import SwiftUI
import TamokClient
import TamokProtocol

/// A permission prompt or question, with the full command, diff or question text visible before any
/// button (approve with evidence). Nothing is answered without a tap; Deny asks for confirmation.
struct ApprovalCard: View {
  let permission: PermissionRequest
  let agent: String
  let canAnswer: Bool
  let isAnswering: Bool
  let allow: () -> Void
  let deny: () -> Void
  let choose: (String) -> Void
  var customDraft: Binding<String> = .constant("")
  var customAnswer: (String) -> Void = { _ in }

  /// The choice tapped last, marked selected while its answer is on the way.
  @State private var chosen: Int?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center, spacing: 8) {
        Image(systemName: permission.kind == .question ? "questionmark.bubble.fill" : "hand.raised.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Palette.needsYou)
          .frame(width: 28, height: 28)
          .background(Palette.needsYou.opacity(0.14), in: .circle)
        Text(verbatim: heading)
          .font(.hanken(.subheadline, weight: .semibold))
          .foregroundStyle(Palette.inkSecondary)
        Spacer(minLength: 4)
        Text(SessionFormatting.clock(permission.askedAt))
          .font(.hanken(.caption, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
      }
      if let question = permission.question {
        if !question.header.isEmpty {
          Text(verbatim: question.header)
            .font(.hanken(.subheadline, weight: .semibold))
            .foregroundStyle(Palette.inkSecondary)
        }
        Text(verbatim: question.text)
          .font(.hanken(.title3, weight: .bold))
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("approval-summary")
        if let location = permission.detail.range(of: "\n\nWorking directory: ") {
          Text(verbatim: String(permission.detail[location.lowerBound...]).trimmingCharacters(in: .newlines))
            .font(.mono(.footnote))
            .fixedSize(horizontal: false, vertical: true)
        }
      } else {
        Text(verbatim: permission.summary)
          .font(.hanken(.title3, weight: .bold))
          .foregroundStyle(Palette.ink)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("approval-summary")
        if showsMonospaceDetail {
          ScrollView {
            Text(verbatim: permission.detail)
              .font(.mono(.footnote))
              .foregroundStyle(Palette.ink)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(12)
              .textSelection(.enabled)
          }
          .frame(maxHeight: 220)
          .fixedSize(horizontal: false, vertical: true)
          .background(Palette.page, in: .rect(cornerRadius: 10))
          .accessibilityIdentifier("approval-detail")
        }
      }
      if needsLiveTerminalGuidance {
        LiveTerminalGuidanceNotice()
      } else if permission.isScreenDialog, permission.question == nil {
        Text(screenDialogNotice)
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.inkSecondary)
      } else if permission.requiresMacReview {
        IncompleteApprovalNotice(isQuestion: permission.kind == .question)
      }
      actions
    }
    .padding(16)
    .cardBackground(border: Palette.hairline)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("approval-card")
    .onChange(of: isAnswering) { _, answering in
      if !answering {
        chosen = nil
      }
    }
  }

  private var heading: String {
    let name = AgentStyle.name(for: agent)
    return permission.kind == .question ? "\(name) asks" : "\(name) wants to use \(permission.tool)"
  }

  private var needsLiveTerminalGuidance: Bool {
    permission.isScreenDialog && permission.requiresMacReview && permission.pages == nil
  }

  private var showsMonospaceDetail: Bool {
    let trimmed = permission.detail.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    if needsLiveTerminalGuidance, trimmed == "Open the live terminal to inspect this request." {
      return false
    }
    return true
  }

  private var screenDialogNotice: String {
    if !permission.requiresMacReview {
      "Detected from the terminal screen. Tap a choice to send its number."
    } else if permission.pages != nil {
      "Review the complete request before choosing."
    } else {
      "Open the live terminal to inspect and answer this request."
    }
  }

  @ViewBuilder private var actions: some View {
    if !canAnswer {
      Text("This prompt can't be answered from the phone right now. Answer it in the terminal on the Mac.")
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.inkSecondary)
        .accessibilityIdentifier("approval-unavailable")
    }
    if permission.kind == .toolUse, canAnswer {
      HStack(spacing: 10) {
        Button(role: .destructive, action: deny) {
          Text("Deny")
        }
        .buttonStyle(.pill(.destructive))
        .accessibilityIdentifier("approval-deny")
        Button(action: allow) {
          Text("Allow once")
        }
        .buttonStyle(.pill)
        .disabled(permission.requiresMacReview)
        .accessibilityIdentifier("approval-allow")
      }
      .padding(.top, 2)
      .disabled(isAnswering)
    } else if permission.kind == .question {
      VStack(spacing: 8) {
        ForEach(Array(permission.choices.enumerated()), id: \.offset) { index, choice in
          let description = permission.question?.descriptions.dropFirst(index).first ?? ""
          let label = choiceLabel(index, choice, description)
          Group {
            if canAnswer {
              let allowed = permission.permits(.answer(choice))
              SelectableCard(isSelected: chosen == index, isLocked: !allowed) {
                chosen = index
                choose(choice)
              } label: { label }
                .disabled(!allowed)
            } else {
              label.frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .accessibilityElement(children: .combine)
            }
          }
          .accessibilityLabel(Text(verbatim: ["\(index + 1). \(choice)", description].filter { !$0.isEmpty }
              .joined(separator: ". ")))
          .accessibilityIdentifier("approval-choice-\(index)")
        }
        if let question = permission.question, !permission.requiresMacReview {
          CustomQuestionAnswer(permission: permission, draft: customDraft, canSend: canAnswer, send: customAnswer)
          if question.offersChat {
            Button("Chat about this") { choose("Chat about this") }
              .disabled(!canAnswer)
              .buttonStyle(.pill(.secondary))
          }
        }
        if permission.requiresMacReview, permission.tool == "AskUserQuestion" {
          Button("Deny", role: .destructive, action: deny)
            .buttonStyle(.pill(.destructive))
            .accessibilityIdentifier("approval-deny")
            .disabled(!canAnswer)
        }
      }
    }
  }

  private func choiceLabel(_ index: Int, _ choice: String, _ description: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(verbatim: "\(index + 1)")
        .font(.hanken(.subheadline, weight: .semibold))
        .monospacedDigit()
        .foregroundStyle(Palette.inkSecondary)
      VStack(alignment: .leading, spacing: 3) {
        Text(verbatim: choice)
          .font(.hanken(.body, weight: .medium))
          .foregroundStyle(Palette.ink)
        if !description.isEmpty {
          Text(verbatim: description)
            .font(.hanken(.footnote))
            .foregroundStyle(Palette.inkSecondary)
        }
      }
      .multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct LiveTerminalGuidanceNotice: View {
  static let heading = "Inspect in live terminal to answer"
  static let detail =
    "Tamok locks direct Chat taps when a terminal prompt may have extra context. "
      + "Tap Open live terminal below, read the full prompt on screen, then pick a choice at the bottom."

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "terminal")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Palette.needsYou)
        .padding(.top, 2)
      VStack(alignment: .leading, spacing: 3) {
        Text(Self.heading)
          .font(.hanken(.footnote, weight: .semibold))
          .foregroundStyle(Palette.ink)
        Text(Self.detail)
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.inkSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Palette.needsYou.opacity(0.08), in: .rect(cornerRadius: 10))
    .overlay {
      RoundedRectangle(cornerRadius: 10)
        .strokeBorder(Palette.needsYou.opacity(0.32), lineWidth: 1)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("approval-live-terminal-guide")
  }
}

struct IncompleteApprovalNotice: View {
  var isQuestion = false

  var body: some View {
    Label(
      isQuestion ? "Review the full question on the Mac." :
        "Inspect the complete request in the terminal on the Mac.",
      systemImage: "exclamationmark.triangle"
    )
    .font(.hanken(.callout, weight: .semibold))
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityIdentifier("approval-incomplete")
  }
}

extension ApprovalCard {
  init(_ permission: PermissionRequest, model: SessionDetailModel) {
    self.init(
      permission: permission,
      agent: model.session?.agent ?? "",
      canAnswer: model.canAnswer,
      isAnswering: model.isAnswering,
      allow: { Task { await model.allow(permission) } },
      deny: { model.requestDeny(permission) },
      choose: { choice in Task { await model.choose(choice, for: permission) } },
      customDraft: Binding(
        get: { model.questionDraft(for: permission.id) },
        set: { model.setQuestionDraft($0, for: permission.id) }
      ),
      customAnswer: { text in Task { await model.submitCustomAnswer(text, for: permission) } }
    )
  }
}
