import SwiftUI
import UIKit

/// In-app Send Feedback form with opt-in scrubbed diagnostics preview, one-tap direct submission,
/// support email link, and Copy Feedback fallback (TAM-148, TAM-258).
struct FeedbackSheet: View {
  let diagnostics: FeedbackDiagnostics
  var endpoint: FeedbackSubmissionEndpoint? = FeedbackSubmissionEndpoint.configured()

  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @State private var category: FeedbackCategory = .bug
  @State private var descriptionText = ""
  @State private var includeDiagnostics = false
  @State private var sending = false
  @State private var sent = false
  @State private var copied = false
  @State private var errorMessage: String?

  private var cleanedDescription: String {
    FeedbackDiagnostics.sanitizeDescription(descriptionText)
  }

  private var canSend: Bool {
    cleanedDescription.count >= TamokDirectFeedbackEndpoint.minDescriptionCharacters && !sending
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("Category") {
          Picker("Category", selection: $category) {
            ForEach(FeedbackCategory.allCases) { item in
              Text(item.title).tag(item)
            }
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("feedback-category")
        }
        .listRowBackground(Palette.card)

        Section {
          TextEditor(text: $descriptionText)
            .frame(minHeight: 130)
            .onChange(of: descriptionText) { _, newValue in
              if newValue.count > FeedbackDiagnostics.maxDescriptionCharacters {
                descriptionText = String(newValue.prefix(FeedbackDiagnostics.maxDescriptionCharacters))
              }
            }
            .accessibilityIdentifier("feedback-description")
        } header: {
          Text("Description")
        } footer: {
          Text("\(descriptionText.count)/\(FeedbackDiagnostics.maxDescriptionCharacters) characters")
        }
        .listRowBackground(Palette.card)

        Section {
          Toggle("Include scrubbed diagnostics", isOn: $includeDiagnostics)
            .accessibilityIdentifier("feedback-diagnostics-toggle")
          if includeDiagnostics {
            Text(verbatim: diagnostics.prettyJSON)
              .font(.mono(.caption))
              .foregroundStyle(Palette.inkSecondary)
              .textSelection(.enabled)
              .accessibilityIdentifier("feedback-diagnostics-preview")
          }
        } footer: {
          Text(
            "Includes only app version, OS version, protocol version, and active adapter names. "
              + "Never includes transcripts, terminal output, file paths, repo names, hostnames, IPs, or secrets."
          )
        }
        .listRowBackground(Palette.card)

        Section {
          if let endpoint {
            Button {
              Task { await send(to: endpoint) }
            } label: {
              HStack {
                Text(sent ? "Feedback Sent" : "Send Feedback")
                Spacer()
                if sending {
                  ProgressView()
                }
              }
            }
            .disabled(!canSend || sent)
            .accessibilityIdentifier("feedback-submit")
          }
          Button {
            if let url = diagnostics.supportEmailURL(
              category: category,
              description: descriptionText,
              includeDiagnostics: includeDiagnostics
            ) {
              openURL(url)
            }
          } label: {
            Label("Email Support", systemImage: "envelope")
          }
          .accessibilityIdentifier("feedback-email-support")
          Button {
            let formatted = diagnostics.formattedCopy(
              category: category,
              description: descriptionText,
              includeDiagnostics: includeDiagnostics
            )
            UIPasteboard.general.string = formatted
            copied = true
          } label: {
            Label(copied ? "Copied Feedback" : "Copy Feedback", systemImage: copied ? "checkmark" : "doc.on.doc")
          }
          .accessibilityIdentifier("feedback-copy")
        } footer: {
          if let errorMessage {
            Text(errorMessage).foregroundStyle(.red)
          } else if endpoint == nil {
            Text("Direct feedback submission is not configured in this build. Use Email Support or Copy Feedback.")
          }
        }
        .listRowBackground(Palette.card)
      }
      .settingsStyle()
      .navigationTitle("Send Feedback")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close") { dismiss() }
            .accessibilityIdentifier("feedback-close")
        }
      }
    }
  }

  private func send(to endpoint: FeedbackSubmissionEndpoint) async {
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
      errorMessage = "Could not send feedback right now. You can email support or copy your feedback instead."
    }
  }
}
