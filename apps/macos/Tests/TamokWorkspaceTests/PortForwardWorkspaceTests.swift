import AppKit
import Foundation
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Unit tests for Mac Workspace listening-port chips and `ActiveForwardsPopover` (`TAM-245`).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct PortForwardWorkspaceTests {
  @Test func localSessionPortClickOpensLoopbackUrlDirectlyWithoutTunnel() {
    let domain = UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)
    let root = FileManager.default.temporaryDirectory.appending(path: domain)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      defaults?.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let shell = LocalShell(id: UUID(), folder: root.path)
    if let encoded = try? JSONEncoder().encode([shell]) {
      defaults?.set(encoded, forKey: "local.sessions")
    }
    let local = LocalWorkspace(defaults: defaults ?? .standard, home: root, zmxCandidates: [])
    let workspace = Workspace(local: local)
    let key = Workspace.key(for: shell.id)

    let manager = PortForwardManager(socketFactory: StubTunnelFactory(), verifyOnOpen: false)
    var openedURLs: [URL] = []
    let port = ListeningPort(port: 5173, host: "127.0.0.1", processName: "vite", pid: 42)
    let chips = ListeningPortChips(
      workspace: workspace,
      key: key,
      ports: [port],
      compact: true,
      manager: manager,
      openURL: { url in
        openedURLs.append(url)
        return true
      }
    )

    chips.handleClick(port)
    #expect(openedURLs.map(\.absoluteString) == ["http://127.0.0.1:5173"])
    #expect(manager.forwards.isEmpty, "local port click must not create a remote tunnel")
  }

  @Test func activeForwardsPopoverHostsCleanlyAndManagesTunnelLifecycle() async throws {
    let manager = PortForwardManager(socketFactory: StubTunnelFactory(), verifyOnOpen: false)
    defer { manager.closeAll() }

    let endpoint = try PortForwardEndpoint(
      hostId: "mac-studio",
      hostName: "Studio",
      tunnelURL: #require(URL(string: "wss://studio.tailnet.ts.net/v1/tunnels/tcp")),
      token: "tok"
    )
    let forward = await manager.openForward(
      endpoint: endpoint,
      sessionId: "zmx:web",
      port: ListeningPort(port: 3000, host: "127.0.0.1", processName: "node", pid: 100)
    )
    #expect(forward.status == .active && forward.localPort > 0)

    let view = NSHostingView(rootView: ActiveForwardsPopover(
      manager: manager,
      openURL: { _ in true },
      copyURL: { _ in }
    ))
    view.frame = NSRect(x: 0, y: 0, width: 360, height: 220)
    view.layoutSubtreeIfNeeded()
    #expect(view.fittingSize.height > 0)

    manager.close(id: forward.id)
    #expect(manager.activeForwards.isEmpty)
  }
}

private final nonisolated class StubTunnelFactory: TunnelWebSocketFactory {
  func open(endpoint _: PortForwardEndpoint) async throws -> any TunnelWebSocketConnection {
    StubTunnelConnection()
  }
}

private actor StubTunnelConnection: TunnelWebSocketConnection {
  func sendText(_: String) async throws {}
  func sendBinary(_: Data) async throws {}
  func receive() async throws -> TunnelWebSocketMessage {
    throw URLError(.cancelled)
  }

  func close() async {}
}
