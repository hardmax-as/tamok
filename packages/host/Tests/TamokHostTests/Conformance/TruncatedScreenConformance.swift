import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// A capture cut at `WireLimits.maxScreenBytes` keeps the top of the screen. A dialog at the bottom is then outside
/// the retained bytes, so finding no dialog in what is left proves nothing: the tmux, WezTerm and Zellij adapters
/// treat such a capture as unread (TAM-208), as the zmx adapter does.
@Suite(.timeLimit(.minutes(5)))
struct TruncatedScreenConformanceTests {
  static let dialog = """
    Do you want to proceed?
  ❯ 1. Yes
    2. Yes, and don't ask again
    3. No
  """
  static let spinner = "✶ Tinkering… (1s · thinking with high effort)\n"
  static let filler = String(repeating: "build output ", count: 15) + "\n"

  /// Output past the cap, then the dialog; with `status`, a live status line a few lines above the cap (far enough
  /// above the dialog that the dialog parser, which gives up when it sees a status line, still finds the dialog).
  static func screen(status: Bool) -> String {
    let lines = WireLimits.maxScreenBytes / filler.utf8.count - 3
    return String(repeating: filler, count: lines) + (status ? spinner : "") + String(repeating: filler, count: 40)
      + dialog
  }

  /// The dialog is on the full screen and missing from the bytes a capped capture keeps.
  static func retained(_ screen: String) throws -> String {
    let retained = try #require(String(bytes: Data(screen.utf8).prefix(WireLimits.maxScreenBytes), encoding: .utf8))
    try #require(screen.utf8.count > WireLimits.maxScreenBytes)
    try #require(ScreenDialog.parse(screen) != nil && ScreenDialog.parse(retained) == nil)
    return retained
  }

  @Test func tmuxRefusesABroadcastOnACappedScreen() async throws {
    let screen = Self.screen(status: false)
    try #require(TerminalBroadcastWriter.permitsInput(Self.retained(screen)), "the retained bytes alone would pass")
    let (world, runner) = try await TmuxConformance.runningWithRunner(screen: screen)
    defer { world.cleanup() }
    _ = try await world.source.discover()
    let source = try #require(world.source as? TmuxSource)
    for expected in world.expected {
      #expect(await source.screenAllowsBroadcast(expected.id) == false, "\(expected.id)")
    }
    let reads = runner.requests.filter { TmuxConformance.verb($0) == "capture-pane" }
    try #require(!reads.isEmpty)
    #expect(reads.allSatisfy { $0.maxOutputBytes == WireLimits.maxScreenBytes }, "the fake cuts like the real one")
    #expect(world.received().isEmpty)
  }

  @Test func weztermReadsNothingFromACappedScreen() async throws {
    let screen = Self.screen(status: true)
    let status = try #require(ScreenActivity.statusLine(Self.retained(screen)), "the retained bytes hold a status")
    let (world, runner) = try await WezTermConformance.runningWithRunner(screen: screen)
    defer { world.cleanup() }
    let sessions = try await world.source.discover()
    let reads = runner.requests.filter {
      WezTermConformance.verb($0) == "get-text" && !$0.arguments.contains("--escapes")
    }
    try #require(!reads.isEmpty, "a row consulted the plain screen")
    #expect(reads.allSatisfy { $0.maxOutputBytes == WireLimits.maxScreenBytes })
    #expect(sessions.allSatisfy { $0.inboxRow?.activityLine != status })
    #expect(world.received().isEmpty)
  }

  @Test func zellijReadsNothingFromACappedScreen() async throws {
    let screen = Self.screen(status: true)
    let status = try #require(ScreenActivity.statusLine(Self.retained(screen)), "the retained bytes hold a status")
    let (world, runner) = try await ZellijConformance.runningWithRunner(screen: screen)
    defer { world.cleanup() }
    let sessions = try await world.source.discover()
    let reads = runner.requests.filter {
      ZellijConformance.verb($0) == "dump-screen" && !$0.arguments.contains("--ansi")
    }
    try #require(!reads.isEmpty, "a row consulted the plain screen")
    #expect(reads.allSatisfy { $0.maxOutputBytes == WireLimits.maxScreenBytes })
    #expect(sessions.allSatisfy { $0.inboxRow?.activityLine != status })
    #expect(world.received().isEmpty)
  }

  @Test func rexReadsNothingFromACappedScreen() async throws {
    let screen = Self.screen(status: true)
    let status = try #require(ScreenActivity.statusLine(Self.retained(screen)), "the retained bytes hold a status")
    let (world, runner) = try await RexConformance.runningWithRunner(screen: screen)
    defer { world.cleanup() }
    let sessions = try await world.source.discover()
    let reads = runner.requests.filter {
      RexConformance.verb($0) == "capture" && !$0.arguments.contains("--ansi")
    }
    try #require(!reads.isEmpty, "a row consulted the plain screen")
    #expect(reads.allSatisfy { $0.maxOutputBytes == WireLimits.maxScreenBytes })
    #expect(sessions.allSatisfy { $0.inboxRow?.activityLine != status })
    #expect(world.received().isEmpty)
  }
}
