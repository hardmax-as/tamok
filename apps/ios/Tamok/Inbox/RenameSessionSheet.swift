import SwiftUI
import TamokClient
import TamokProtocol

/// A session to rename, by its machine and that machine's own session summary.
struct RenameTarget: Identifiable, Equatable {
  let hostId: String
  let hostName: String?
  let session: SessionSummary

  var id: String {
    "\(hostId)/\(session.id)"
  }
}

/// Rename a session across every paired device. Saving an empty title or tapping Reset restores the automatic name.
struct RenameSessionSheet: View {
  let target: RenameTarget
  /// Returns the host's refusal in words, or nil once the write succeeded.
  let rename: (String?) async -> String?
  @State private var draft: String
  @State private var working = false
  @State private var refusal: String?
  @FocusState private var fieldFocused: Bool
  @Environment(\.dismiss) private var dismiss

  init(target: RenameTarget, rename: @escaping (String?) async -> String?) {
    self.target = target
    self.rename = rename
    _draft = State(initialValue: VTSanitizer.plainText(target.session.title))
  }

  static func offers(_ session: SessionSummary) -> Bool {
    session.capabilities.contains(.park)
  }

  private var machine: String {
    target.hostName ?? "the Mac"
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Session name", text: $draft)
            .focused($fieldFocused)
            .textInputAutocapitalization(.sentences)
            .submitLabel(.done)
            .onSubmit { save(SessionRename.sanitize(draft)) }
            .accessibilityIdentifier("rename-session-field")
        } header: {
          Text("Display Name")
        } footer: {
          Text("Updates the title on this iPhone and \(machine). Leave blank to restore the automatic name.")
        }
        Section {
          Button("Use Automatic Name") {
            save(nil)
          }
          .accessibilityIdentifier("rename-session-reset")
        }
        if let refusal {
          Section {
            Text(verbatim: refusal)
              .foregroundStyle(Palette.failed)
              .accessibilityIdentifier("rename-session-refusal")
          }
        }
      }
      .navigationTitle("Rename Session")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
            .accessibilityIdentifier("rename-session-cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
          Button {
            save(SessionRename.sanitize(draft))
          } label: {
            if working {
              ProgressView()
            } else {
              Text("Save").fontWeight(.semibold)
            }
          }
          .disabled(working)
          .accessibilityIdentifier("rename-session-confirm")
        }
      }
      .disabled(working)
    }
    .font(.hanken(.body))
    .tint(Palette.ink)
    .presentationDetents([.medium])
    .accessibilityIdentifier("rename-session-sheet")
    .onAppear { fieldFocused = true }
  }

  private func save(_ title: String?) {
    guard !working else { return }
    working = true
    refusal = nil
    Task {
      let failure = await rename(title)
      working = false
      if let failure {
        refusal = failure
      } else {
        dismiss()
      }
    }
  }
}

extension View {
  func sessionRenameSheet(
    target: Binding<RenameTarget?>,
    client: (any HostClient)?
  ) -> some View {
    sheet(item: target) { item in
      RenameSessionSheet(target: item) { title in
        guard let client else { return ConnectionError.notConnected.message }
        do {
          try await client.rename(sessionId: item.session.id, title: title)
          return nil
        } catch let error as ConnectionError {
          return error.message
        } catch {
          return error.localizedDescription
        }
      }
    }
  }
}
