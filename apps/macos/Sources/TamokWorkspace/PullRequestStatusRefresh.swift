import AppKit
import SwiftUI

/// Keeps the checkout rows' PR state current and asks once whether Tamok may ask GitHub (TAM-157). Refreshes
/// when the window becomes active and on a timer while it is visible; each repository is then asked at most
/// every two minutes (`WorktreePullRequests`), so the timer only checks what is due.
struct PullRequestStatusRefresh: ViewModifier {
  let workspace: Workspace
  @State private var asking: WorkspaceHost?

  func body(content: Content) -> some View {
    content
      .task(id: workspace.local != nil) {
        guard workspace.local != nil else { return }
        while !Task.isCancelled {
          if NSApplication.shared.occlusionState.contains(.visible) {
            await workspace.refreshPullRequests()
          }
          ask()
          // Until a host on this Mac has answered with its settings, look again soon.
          let settled = workspace.localHosts.contains { $0.store.hostSettings != nil }
          try? await Task.sleep(for: .seconds(settled ? 30 : 5))
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        guard workspace.local != nil else { return }
        Task {
          await workspace.refreshPullRequests(activation: true)
          ask()
        }
      }
      .alert(
        "Show pull request status?",
        isPresented: Binding(get: { asking != nil }, set: {
          if !$0 {
            asking = nil
          }
        }),
        presenting: asking
      ) { host in
        Button("Show") { answer(host, allow: true) }
        Button("Not Now", role: .cancel) { answer(host, allow: false) }
      } message: { _ in
        Text(
          "Tamok asks GitHub through gh on this Mac. GitHub sees which repositories Tamok asks about and when. "
            + "Nothing is sent anywhere else. You can change this later in the host's settings."
        )
      }
  }

  private func ask() {
    if asking == nil, let host = workspace.pullRequestQuestionHost {
      asking = host
    }
  }

  private func answer(_ host: WorkspaceHost, allow: Bool) {
    asking = nil
    Task { await workspace.answerPullRequestQuestion(host, allow: allow) }
  }
}

extension View {
  func pullRequestStatusRefresh(_ workspace: Workspace) -> some View {
    modifier(PullRequestStatusRefresh(workspace: workspace))
  }
}
