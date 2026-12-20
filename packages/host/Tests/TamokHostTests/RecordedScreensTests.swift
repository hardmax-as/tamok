import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Screen captures recorded from each real tool (TAM-51) pass through the adapters unchanged: tmux and Zellij
/// end lines with LF, WezTerm with CRLF, kitty and cmux return the text inside their JSON replies.
@Suite(.timeLimit(.minutes(5)))
struct RecordedScreensTests {
  @Test func tmuxAndZellijAndWezTermCapturesAreKept() async throws {
    struct Case {
      var adapter: AdapterUnderTest
      var path: String
      var sessionID: String
    }
    let cases = [
      Case(adapter: .tmux, path: "real/tmux/capture-pane-e.txt", sessionID: "tmux:default:%0"),
      Case(adapter: .zellij, path: "real/zellij/dump-screen-ansi.txt", sessionID: "zellij:work:terminal_0"),
      Case(adapter: .wezterm, path: "real/wezterm/get-text-escapes.txt", sessionID: "wezterm:sock:1"),
    ]
    for item in cases {
      let (adapter, path, sessionID) = (item.adapter, item.path, item.sessionID)
      let recorded = try Fixture.text(path)
      let world = try await adapter.running(screen: recorded)
      defer { world.cleanup() }
      _ = try await world.source.discover()
      let screen = try #require(try await world.source.screen(sessionID: sessionID))
      #expect(screen.vt == recorded, "\(adapter)")
    }
    #expect(try Fixture.text("real/wezterm/get-text-escapes.txt").contains("\r\n"))
    #expect(try !Fixture.text("real/tmux/capture-pane-e.txt").contains("\r"))
  }

  @Test func kittyAndCmuxRepliesCarryTheScreenText() throws {
    let kitty = try KittyProtocol.data(fromReply: Fixture.data("real/kitty/get-text-reply.json"))
    #expect(kitty?.contains("\u{1B}[22;1;31mred") == true)
    let cmux = try CmuxProtocol.result(fromReply: Fixture.data("real/cmux/read-text.json"))
    let text = try #require(cmux["text"] as? String)
    // cmux's capture is plain text: the colour codes the shell printed are gone.
    #expect(text.contains("claude") && !text.contains("\u{1B}"))
  }
}
