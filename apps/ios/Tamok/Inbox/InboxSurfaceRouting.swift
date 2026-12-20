import SwiftUI
import TamokClient
import TamokProtocol

struct InboxSurfaceRouting: ViewModifier {
  @Environment(AppModel.self) private var model
  @State private var surfaceTarget: HostSessionKey?
  @Binding var path: [String]
  let dismissSheets: () -> Void

  func body(content: Content) -> some View {
    content
      .onOpenURL { url in
        guard url.scheme == "tamok", url.host == "inbox" else { return }
        openSurface(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "session" }?
          .value)
      }
      .onAppIntentExecution(OpenInboxSessionIntent.self) { openSurface($0.target.id) }
      .onAppIntentExecution(OpenInboxIntent.self) { _ in openSurface(nil) }
      .task(id: surfaceTarget) {
        guard let target = surfaceTarget else { return }
        defer {
          if !Task.isCancelled {
            surfaceTarget = nil
          }
        }
        guard let host = model.host(id: target.hostId),
              let session = await PushRouting.waitForSession(reference: target.sessionId, in: host.store),
              !Task.isCancelled else { return }
        path = [HostSessionKey(hostId: host.id, sessionId: session).text]
      }
  }

  private func openSurface(_ key: String?) {
    dismissSheets()
    path = []
    surfaceTarget = key.flatMap { HostSessionKey($0) }.flatMap { PushReference.isValid($0.sessionId) ? $0 : nil }
  }
}
