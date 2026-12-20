import AppKit
import SwiftUI

/// Mac Workspace Send Feedback sheet with opt-in scrubbed diagnostics preview, one-click direct
/// feedback submission, support email link, and Copy Feedback fallback (TAM-148, TAM-258).
struct WorkspaceFeedbackSheet: View {
  let diagnostics: WorkspaceFeedbackDiagnostics
  var endpoint: WorkspaceFeedbackSubmission? = WorkspaceFeedbackSubmission.configured()

  @Environment(\.dismiss) private var dismiss
  @State private var category: WorkspaceFeedbackCategory = .bug
  @State private var descriptionText = ""
  @State private var includeDiagnostics = false
  @State private var sending = false
  @State private var sent = false
  @State private var copied = false
  @State private var errorMessage: String?

  private var cleanedDescription: String {
    WorkspaceFeedbackDiagnostics.sanitizeDescription(descriptionText)
  }

  private var canSend: Bool {
    cleanedDescription.count >= WorkspaceDirectFeedbackEndpoint.minDescriptionCharacters && !sending && !sent
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label("Send Feedback", systemImage: "bubble.left.and.exclamationmark.bubble.right")
          .font(.title3.weight(.semibold))
        Spacer()
        Button("Close") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }

      Picker("Category", selection: $category) {
        ForEach(WorkspaceFeedbackCategory.allCases) { item in
          Text(item.title).tag(item)
        }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("workspace.feedback.category")

      VStack(alignment: .leading, spacing: 6) {
        Text("Description").font(.subheadline.weight(.medium))
        TextEditor(text: $descriptionText)
          .font(.body)
          .frame(minHeight: 120)
          .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
          .onChange(of: descriptionText) { _, newValue in
            if newValue.count > WorkspaceFeedbackDiagnostics.maxDescriptionCharacters {
              descriptionText = String(newValue.prefix(WorkspaceFeedbackDiagnostics.maxDescriptionCharacters))
            }
          }
          .accessibilityIdentifier("workspace.feedback.description")
        Text("\(descriptionText.count)/\(WorkspaceFeedbackDiagnostics.maxDescriptionCharacters) characters")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      VStack(alignment: .leading, spacing: 8) {
        Toggle("Include scrubbed diagnostics", isOn: $includeDiagnostics)
          .accessibilityIdentifier("workspace.feedback.diagnosticsToggle")
        Text(
          "Includes only app version, OS version, protocol version, and active adapter names. "
            + "Never includes transcripts, terminal output, file paths, repo names, hostnames, IPs, or secrets."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        if includeDiagnostics {
          ScrollView {
            Text(verbatim: diagnostics.prettyJSON)
              .font(.caption.monospaced())
              .frame(maxWidth: .infinity, alignment: .leading)
              .textSelection(.enabled)
              .padding(8)
          }
          .frame(maxHeight: 110)
          .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
          .accessibilityIdentifier("workspace.feedback.diagnosticsPreview")
        }
      }

      if let errorMessage {
        Text(errorMessage).font(.caption).foregroundStyle(.red)
      } else if sent {
        Text("Feedback sent. Thank you!").font(.caption).foregroundStyle(.green)
      }

      HStack(spacing: 8) {
        Button(copied ? "Copied Feedback" : "Copy Feedback") {
          let formatted = diagnostics.formattedCopy(
            category: category,
            description: descriptionText,
            includeDiagnostics: includeDiagnostics
          )
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(formatted, forType: .string)
          copied = true
        }
        .accessibilityIdentifier("workspace.feedback.copy")

        Button("Email Support") {
          if let url = diagnostics.supportEmailURL(
            category: category,
            description: descriptionText,
            includeDiagnostics: includeDiagnostics
          ) {
            NSWorkspace.shared.open(url)
          }
        }
        .accessibilityIdentifier("workspace.feedback.emailSupport")

        Spacer()

        if let endpoint {
          Button(sent ? "Sent" : (sending ? "Sending…" : "Send Feedback")) {
            Task { await send(to: endpoint) }
          }
          .buttonStyle(.borderedProminent)
          .disabled(!canSend)
          .accessibilityIdentifier("workspace.feedback.submit")
        }
      }
    }
    .padding(20)
    .frame(width: 500)
  }

  private func send(to endpoint: WorkspaceFeedbackSubmission) async {
    sending = true
    errorMessage = nil
    defer { sending = false }
    do {
      try await endpoint.submit(
        category: category,
        description: descriptionText,
        diagnostics: includeDiagnostics ? diagnostics : nil
      )
      sent = true
    } catch {
      errorMessage = "Could not send feedback right now. Use Email Support or Copy Feedback instead."
    }
  }
}
