import SwiftUI
import TamokClient

extension View {
  /// Opens the session of a tapped notification and reports the session on screen to push.
  func pushRouting(path: Binding<[String]>) -> some View {
    modifier(PushRoutingModifier(path: path))
  }
}

/// A tapped notification carries a session reference, not an id, and does not say which machine's session it is
/// (TAM-55). After a cold launch the machines may not have sent their first snapshots yet, so this waits up to 5 s
/// for one of them to know the session (`PushRouting.sessionKey`), then opens it, or shows the inbox when none
/// ever does.
private struct PushRoutingModifier: ViewModifier {
  @Binding var path: [String]
  @Environment(PushCoordinator.self) private var push
  @Environment(AppModel.self) private var model

  func body(content: Content) -> some View {
    content
      // A session the inbox sees resolved (answered here, on the Mac or elsewhere) drops its stale alert.
      .task(id: model.resolvedPushReferences) {
        await push.reconcileDelivered(resolved: model.resolvedPushReferences)
      }
      .task(id: push.pendingTarget) {
        guard let target = push.pendingTarget else {
          return
        }
        let push = push
        let key = await PushRouting.waitForSession(target: target, hosts: { push.currentRoutingHosts() })
        guard !Task.isCancelled else {
          return
        }
        path = key.map { [$0.text] } ?? []
        push.pendingTarget = nil
      }
      .onChange(of: path, initial: true) { _, path in
        push.setOnScreen(path.last)
      }
      .onDisappear { push.setOnScreen(nil) }
  }
}
