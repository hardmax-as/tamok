import SwiftUI

struct LocalAgentSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Bindable var draft: LocalAgentDraft
  let workspace: Workspace

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("New Agent").font(.title3.weight(.semibold))
      pathField("Worktree", path: draft.folder, id: "agent.worktree")
      if let program = draft.program {
        Picker("Agent", selection: $draft.choice) {
          ForEach(draft.programs) { program in
            Text(verbatim: program.agent.displayName).tag(Optional(program.agent))
          }
        }
        if !draft.availableAccounts.isEmpty {
          Picker("Account", selection: $draft.accountProfileID) {
            Text("Default").tag(UUID?.none)
            ForEach(draft.availableAccounts) { profile in
              Text(verbatim: profile.name).tag(Optional(profile.id))
            }
          }
        }
        pathField("Executable", path: program.executable, id: "agent.executable")
      } else {
        Text("Install claude, codex, opencode or pi in ~/.local/bin or your PATH, then reopen New Agent.")
      }
      if let message = draft.message {
        Text(verbatim: message).foregroundStyle(.red)
      }
      HStack {
        Button("Resume Previous…") {
          draft.cancel()
          dismiss()
          workspace.beginResumingConversation()
        }
        .accessibilityIdentifier("agent.resumePrevious")
        Spacer()
        Button("Cancel") { draft.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("agent.cancel")
        Button("Start Agent") {
          if draft.confirm(in: workspace) {
            dismiss()
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(draft.program == nil || draft.finished)
        .accessibilityIdentifier("agent.start")
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("agent.preview")
    .padding(24)
    .frame(width: 540)
  }

  private func pathField(_ label: LocalizedStringKey, path: String, id: String) -> some View {
    LabeledContent(label) {
      Text(verbatim: path).textSelection(.enabled)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(verbatim: path))
        .accessibilityIdentifier(id)
    }
  }
}
