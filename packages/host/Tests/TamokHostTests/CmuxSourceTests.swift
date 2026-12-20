import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CmuxProtocolTests {
  @Test func socketStatusSaysWhetherTamokIsAdmitted() throws {
    // `cmux socket-status --json` on this Mac with cmux's defaults (recorded 2026-11-28).
    let recorded = Data("""
    {"configured_mode":"cmuxOnly","effective_mode":"cmuxOnly","forced_value_status":"unmanaged",
     "live_enforcement":"not_observed","managed":false,"managed_source":null,
     "observation_scope":"profile_and_socket_path","policy_key":"SocketControlMode",
     "socket_path":"/Users/example/.local/state/cmux/cmux.sock","socket_path_state":"absent"}
    """.utf8)
    let status = try #require(CmuxProtocol.status(fromJSON: recorded))
    #expect(status == CmuxSocketStatus(mode: "cmuxOnly", socketPath: "/Users/example/.local/state/cmux/cmux.sock"))
    #expect(!status.admitsTamok)
    #expect(CmuxSocketStatus(mode: "automation", socketPath: "/s").admitsTamok)
    #expect(CmuxSocketStatus(mode: "allowAll", socketPath: "/s").admitsTamok)
    #expect(!CmuxSocketStatus(mode: "password", socketPath: "/s").admitsTamok)
    #expect(CmuxProtocol.status(fromJSON: Data("nope".utf8)) == nil)
  }

  @Test func surfacesFromTheRecordedTree() throws {
    let result = try CmuxProtocol.result(fromReply: Fixture.data("real/cmux/tree.json"))
    let surfaces = CmuxProtocol.surfaces(result)
    #expect(surfaces.map(\.id) == [
      CmuxConformance.shellSurface, CmuxConformance.claudeSurface, CmuxConformance.codexSurface,
    ])
    #expect(surfaces.map(\.tty) == ["ttys034", "ttys021", "ttys022"])
    #expect(surfaces[1].workspaceTitle == "claude-repo")
  }

  @Test func refusalsAndErrorsAreTyped() throws {
    #expect(throws: CmuxError.accessDenied) {
      try CmuxProtocol.result(fromReply: Fixture.data("real/cmux/refused.txt"))
    }
    #expect(throws: CmuxError.failed("invalid_params")) {
      try CmuxProtocol.result(fromReply: Fixture.data("real/cmux/key-error.json"))
    }
    #expect(throws: CmuxError.failed("not_found")) {
      try CmuxProtocol.result(fromReply: Fixture.data("real/cmux/not-found.json"))
    }
  }

  @Test func keysAvoidTheOnesCmuxEncodesDifferently() {
    #expect(CmuxProtocol.keyAction(.ctrlI) == ("surface.send_text", "\t"))
    #expect(CmuxProtocol.keyAction(.ctrlM) == ("surface.send_text", "\r"))
    #expect(CmuxProtocol.keyAction(.one) == ("surface.send_text", "1"))
    #expect(CmuxProtocol.keyAction(.ctrlJ) == ("surface.send_key", "ctrl+j"))
    #expect(CmuxProtocol.keyAction(.shiftTab) == ("surface.send_key", "shift+tab"))
  }
}

/// CmuxSource with a fake transport: the exact requests. Nothing real is run.
@Suite(.timeLimit(.minutes(5)))
struct CmuxSourceTests {
  @Test func pasteNeverPressesCmuxsOwnSubmitKey() async throws {
    let (world, transport) = try await CmuxConformance.runningWithTransport(screen: "")
    defer { world.cleanup() }
    _ = try await world.source.discover()
    try await world.source.paste(text: "hello", sessionID: "cmux:\(CmuxConformance.claudeSurface)")
    let paste = try #require(transport.requests.first { $0["method"] as? String == "terminal.paste" })
    let params = paste["params"] as? [String: Any] ?? [:]
    #expect(params["submit_key"] as? String == "none")
    #expect(params["text"] as? String == "hello")
    #expect(params["surface_id"] as? String == CmuxConformance.claudeSurface)
  }

  @Test func readsOnlyTheTreeAndTheScreen() async throws {
    let (world, transport) = try await CmuxConformance.runningWithTransport(screen: "screen")
    defer { world.cleanup() }
    _ = try await world.source.discover()
    let screen = try await world.source.screen(sessionID: "cmux:\(CmuxConformance.shellSurface)")
    #expect(screen?.vt == "screen")
    let methods = Set(transport.requests.compactMap { $0["method"] as? String })
    #expect(methods == ["system.tree", "surface.read_text"])
  }
}
