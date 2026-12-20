import SwiftUI
import TamokClient

struct DraftTemplateEditor: View {
  @State var template: DraftTemplate
  let library: DraftTemplateLibrary
  @State private var error: String?
  @State private var confirmsRemoval = false
  @Environment(\.dismiss) private var dismiss

  private var existing: Bool {
    library.saved.contains { $0.id == template.id }
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("Name") {
          TextField("Template name", text: $template.name)
            .accessibilityIdentifier("template-name")
        }
        Section(template.kind == .brief ? "Brief" : "Slash command") {
          TextEditor(text: $template.text)
            .frame(minHeight: 120)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .accessibilityLabel("Template text")
            .accessibilityIdentifier("template-text")
        }
        if let error {
          Text(verbatim: error).foregroundStyle(Palette.failed)
        }
        if existing {
          Button("Delete template", role: .destructive) { confirmsRemoval = true }
        }
      }
      .navigationTitle(existing ? "Edit template" : "New template")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") { commit(removing: false) }
        }
      }
      .alert("Delete this template?", isPresented: $confirmsRemoval) {
        Button("Delete", role: .destructive) { commit(removing: true) }
        Button("Cancel", role: .cancel) {}
      }
    }
  }

  private func commit(removing: Bool) {
    do {
      if removing {
        try library.remove(template)
      } else {
        try library.save(template)
      }
      dismiss()
    } catch {
      self.error = switch error {
      case .duplicateName: "Choose a name that isn’t already in use."
      case .missingName: "Enter a name."
      case .missingText: "Enter some template text."
      case .missingSlash: "Start a slash command with /."
      case .unavailable, .writeFailed, .builtIn: "Couldn’t save this change on this iPhone. Try again."
      }
    }
  }
}
