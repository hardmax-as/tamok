import SwiftUI
import TamokProtocol

struct SessionSearchResume: View {
  let hit: AgentSearchHit
  let host: SessionSearchHost
  let opened: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var target: StartTarget?
  @State private var targets: [StartTarget] = []
  @State private var notice: String?
  @State private var timedOutClaim: UUID?
  @State private var starting = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Resume conversation?").font(.title2.bold())
      Text(verbatim: PlainText.preview(hit.title)).font(.headline)
      let flag = hit.agent == .claude ? "--resume" : "resume"
      Text(verbatim: "\(hit.agent.rawValue) \(flag) \(hit.sessionId.uuidString.lowercased())")
        .font(.caption.monospaced()).textSelection(.enabled)
      Text(verbatim: VTSanitizer.plainText(hit.folder)).font(.callout.monospaced())
      if targets.count > 1 {
        Picker("Terminal", selection: $target) {
          ForEach(targets) { Text(verbatim: VTSanitizer.plainText($0.title)).tag(Optional($0)) }
        }
      }
      if let notice {
        Text(verbatim: notice).font(.callout)
      }
      HStack {
        Button("Cancel") { dismiss() }.disabled(starting)
        Spacer()
        Button("Resume") { resume() }
          .accessibilityIdentifier("session-search-resume")
          .disabled(target == nil || starting || !host.store.connection.isLive)
      }
    }
    .padding(24)
    .interactiveDismissDisabled(starting)
    .resumeCancellationPrompt($timedOutClaim) { claim in
      starting = true
      Task {
        defer { starting = false }
        do throws(ConnectionError) {
          try await host.connection.cancelResumeClaim(claim)
          notice = "Pending resume cancelled. Check the inbox before starting again."
        } catch { notice = error.message }
      }
    }
    .task {
      guard let repo = host.approvedRepo(hit.folder) else {
        notice = "Add this folder to the host’s catalog before resuming."
        return
      }
      do throws(ConnectionError) {
        let options = try await host.connection.readStartOptions(repoId: repo.id, path: hit.folder)
        targets = options.targets
        target = targets.first
        if targets.isEmpty {
          notice = "No terminal is available in this folder."
        }
      } catch { notice = error.message }
    }
  }

  private func resume() {
    guard !starting, let target, let repo = host.approvedRepo(hit.folder) else { return }
    if let session = host.liveSession(hit) {
      opened(session)
      return
    }
    starting = true
    let request = StartSessionRequest(
      sourceId: target.sourceId,
      targetId: target.id,
      place: StartPlace(repoId: repo.id, path: hit.folder),
      agent: hit.agent,
      brief: ""
    )
    Task {
      defer { starting = false }
      do throws(ConnectionError) {
        let result = try await host.connection.resumeSession(.init(
          start: request,
          conversationId: hit.sessionId.uuidString.lowercased()
        ))
        if let session = result.sessionId {
          opened(session)
        }
      } catch {
        notice = error.message
        if case let .server(refusal) = error {
          timedOutClaim = refusal.resumeClaimToCancel
        }
      }
    }
  }
}

public extension View {
  /// Cancelling the reservation never closes a terminal or launches another agent.
  func resumeCancellationPrompt(_ claim: Binding<UUID?>, cancel: @escaping (UUID) -> Void) -> some View {
    alert("Cancel the pending resume?", isPresented: Binding(
      get: { claim.wrappedValue != nil },
      set: {
        if !$0 {
          claim.wrappedValue = nil
        }
      }
    ), presenting: claim.wrappedValue) { id in
      Button("Keep waiting", role: .cancel) {}
      Button("Cancel pending resume", role: .destructive) { cancel(id) }
    } message: { _ in
      Text("""
      Check the terminal first. The agent may still be running. \
      Cancelling lets another device resume this conversation.
      """)
    }
  }
}
