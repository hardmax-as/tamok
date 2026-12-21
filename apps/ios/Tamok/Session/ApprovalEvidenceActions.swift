import SwiftUI
import TamokClient
import TamokProtocol

struct ApprovalEvidenceActions: View {
  let permission: PermissionRequest
  let model: SessionDetailModel
  @State private var reviewing = false

  var body: some View {
    if model.mode == .terminal, permission.isScreenDialog, permission.pages == nil {
      EmptyView()
    } else {
      VStack(alignment: .leading, spacing: 8) {
        Text(verbatim: permission.summary).font(.headline).lineLimit(2)
        HStack(spacing: 8) {
          if permission.kind == .toolUse || permission.tool == "AskUserQuestion" {
            Button("Deny", role: .destructive) { model.requestDeny(permission) }
              .buttonStyle(.pill(.destructive, fullWidth: false))
              .disabled(!model.canAnswer)
          } else if let choice = permission.refusalChoice {
            Button("Decline", role: .destructive) { Task { await model.choose(choice, for: permission) } }
              .buttonStyle(.pill(.destructive, fullWidth: false))
              .disabled(!model.canAnswer)
          }
          if permission.pages != nil {
            Button("Review complete request") { reviewing = true }
              .buttonStyle(.pill(.primary, fullWidth: false))
              .disabled(!model.isLive)
          } else if model.mode != .terminal, model.capabilities.contains(.readScreen) {
            Button { model.openLiveApprovalTerminal() } label: {
              Label("Open live terminal", systemImage: "terminal")
            }
            .buttonStyle(.pill(.primary, fullWidth: false))
            .accessibilityIdentifier("open-live-terminal")
          } else if model.mode == .terminal {
            Text("Inspect the live terminal above and use the controls below.")
              .font(.hanken(.footnote))
              .foregroundStyle(Palette.inkSecondary)
          } else {
            Text("Review this request in the agent’s terminal on your Mac.")
              .font(.hanken(.footnote))
              .foregroundStyle(Palette.inkSecondary)
          }
        }
      }
      .padding(12)
      .cardBackground(border: Palette.hairline)
      .sheet(isPresented: $reviewing) { PagedApprovalReview(permission: permission, model: model) }
      .onChange(of: permission) { reviewing = false }
      .onChange(of: model.isLive) { reviewing = false }
    }
  }
}

struct PagedApprovalReview: View {
  let permission: PermissionRequest
  let model: SessionDetailModel
  var allowsAnswer = true
  @Environment(\.dismiss) private var dismiss
  @State private var review: ReviewedApproval?
  @State private var error: String?
  @State private var attempt = 0

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text(verbatim: permission.summary).font(.headline)
          if let review {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(review.blocks.indices, id: \.self) { index in
                Text(verbatim: review.blocks[index])
                  .font(.mono(.body))
                  .fixedSize(horizontal: false, vertical: true)
                  .textSelection(.enabled)
              }
            }
            if !allowsAnswer {
              Text("Answer this request on the Mac.")
            } else if let version = model.requiredUpdate {
              UpdateRequiredBar(version: version)
            } else if permission.kind == .toolUse {
              Button("Allow once") { submit(review, .allow) }
                .buttonStyle(.pill)
            } else {
              ForEach(
                permission.choices.filter { permission.permits(.answer($0), reviewedDigest: permission.pages?.digest) },
                id: \.self
              ) { choice in
                let isRefusal = choice == permission.refusalChoice
                Button(choice, role: isRefusal ? .destructive : nil) { submit(review, .answer(choice)) }
                  .buttonStyle(.pill(isRefusal ? .destructive : .primary))
              }
            }
          } else if let error {
            Text(verbatim: error)
            Button("Try again") { attempt += 1 }
          } else {
            ProgressView("Loading complete request")
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
      }
      .navigationTitle("Review " + permission.tool)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .task(id: attempt) {
        guard let client = model.client else { return }
        error = nil
        do throws(ConnectionError) {
          review = try await client.readApprovalEvidence(permission, sessionId: model.sessionId)
        } catch { self.error = error.message }
      }
    }
  }

  private func submit(_ review: ReviewedApproval, _ decision: PermissionDecision) {
    guard allowsAnswer else { return }
    dismiss()
    Task { await model.answer(review, decision: decision) }
  }
}
