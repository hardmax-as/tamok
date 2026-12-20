import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Review 16: the Start sheet kept a permission mode while the phone reconnected to the same Mac, whose host had been
/// rolled back to a version without modes. A mode travels only in `startPermissionSession`, which that host refuses,
/// so the start fails instead of starting with the agent's default permissions.
@Suite(.timeLimit(.minutes(5)))
struct StartPermissionFrameTests {
  nonisolated static let request = StartSessionRequest(
    sourceId: "tmux", targetId: "/tmp/tmux-501/default",
    place: StartPlace(repoId: "/example/shop", path: "/example/shop"), agent: .claude, brief: "Plan the cart"
  )

  nonisolated static func started(_ id: String) -> [ServerFrame] {
    [
      .startResult(StartSessionResult(requestId: id, sessionId: "tmux:new", cwd: "/example/shop")),
      .writeResult(requestId: id, error: nil),
    ]
  }

  nonisolated static func isPermissionStart(_ frame: ClientFrame) -> Bool {
    if case .startPermissionSession = frame {
      true
    } else {
      false
    }
  }

  nonisolated static func isConfiguredStart(_ frame: ClientFrame) -> Bool {
    if case .startConfiguredSession = frame {
      true
    } else {
      false
    }
  }

  @Test(arguments: [nil, "opus"] as [String?])
  func aReconnectToAnOlderHostBetweenChoosingAModeAndStartStartsNothing(model: String?) async throws {
    // Host 0 knows permission modes; host 1, after the rollback, cannot decode the permission start and answers with
    // its request id only, as a host does for an unknown request. It would accept a configured start.
    let factory = FakeHostFactory { index in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .startPermissionSession(id, _, _) where index > 0:
          [.writeResult(requestId: id, error: WireError(code: .notSupported, message: "Unknown request"))]
        case let .startPermissionSession(id, _, _), let .startConfiguredSession(id, _, _): Self.started(id)
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "phone", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    #expect(await eventually { store.connection == .live })
    // The user chose Plan first on the current host; the Mac's host is rolled back before Start.
    await factory.all[0].fail(.transport("host restarted"))
    #expect(await eventually { factory.all.count == 2 && store.connection == .live })

    await #expect(throws: ConnectionError.server(.init(
      code: .notSupported,
      message: "Cannot start with the selected permission mode. Unknown request"
    ))) {
      _ = try await connection.startSession(Self.request, settings: StartSettings(model: model, permission: .plan))
    }
    let sent = await factory.all[1].sent
    #expect(sent.contains(where: Self.isPermissionStart))
    #expect(!sent.contains(where: Self.isConfiguredStart), "never the frame that would drop the mode")

    // Without a mode, model and effort still use the configured start.
    let result = try await connection.startSession(Self.request, settings: StartSettings(model: "opus"))
    #expect(result.sessionId == "tmux:new")
    #expect(await factory.all[1].sent.contains(where: Self.isConfiguredStart))
    await connection.stop()
  }
}
