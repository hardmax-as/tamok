import SwiftUI
import TamokClient

/// The only connection to either entry point is its editable text.
struct DraftTemplatePicker: View {
  @Binding var draft: String
  @State private var kind: DraftTemplate.Kind
  @State private var editor: DraftTemplate?
  @State private var replacement: DraftTemplate?
  @Environment(\.dismiss) private var dismiss
  private static let library = DraftTemplateLibrary()

  init(draft: Binding<String>, kind: DraftTemplate.Kind) {
    _draft = draft
    _kind = State(initialValue: kind)
  }

  var body: some View {
    NavigationStack {
      List {
        Picker("Template type", selection: $kind) {
          Text("Briefs").tag(DraftTemplate.Kind.brief)
          Text("Slash commands").tag(DraftTemplate.Kind.command)
        }
        .pickerStyle(.segmented)
        .listRowBackground(Color.clear)
        Section("Built-in") {
          ForEach(DraftTemplate.builtIns.filter { $0.kind == kind }) { template in
            selectButton(template)
          }
        }
        Section("My templates") {
          if Self.library.canEdit {
            ForEach(Self.library.saved.filter { $0.kind == kind }) { template in
              HStack {
                selectButton(template)
                Button {
                  editor = template
                } label: {
                  Image(systemName: "pencil")
                    .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Edit \(template.name)")
              }
            }
            Button("New template", systemImage: "plus") {
              editor = DraftTemplate(kind: kind, text: draft)
            }
          } else {
            Text("Your saved templates couldn’t be loaded.")
            Button("Try again") { Self.library.reload() }
          }
        }
      }
      .navigationTitle("Templates")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }.accessibilityIdentifier("templates-cancel")
        }
      }
      .sheet(item: $editor) { template in
        DraftTemplateEditor(template: template, library: Self.library)
      }
      .alert("Replace the current draft?", isPresented: Binding(
        get: { replacement != nil },
        set: {
          if !$0 {
            replacement = nil
          }
        }
      ), presenting: replacement) { template in
        Button("Replace", role: .destructive) { apply(template) }
        Button("Cancel", role: .cancel) {}
      } message: { template in
        Text("Use the text from \(template.name) in this draft?")
      }
    }
  }

  private func selectButton(_ template: DraftTemplate) -> some View {
    Button {
      if draft.isEmpty {
        apply(template)
      } else {
        replacement = template
      }
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: template.name).font(.hanken(.body, weight: .semibold))
        Text(verbatim: template.text)
          .font(.hanken(.subheadline))
          .foregroundStyle(Palette.inkSecondary)
          .lineLimit(2)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: template.name))
    .accessibilityValue(Text(verbatim: template.text))
  }

  private func apply(_ template: DraftTemplate) {
    draft = template.text
    dismiss()
  }
}
