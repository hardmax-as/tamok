import Foundation
import SwiftTerm
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalTerminalSignalTests {
  @Test func progressUpdatesAndClearsOnTheSameAttachment() async throws {
    let terminal = LocalTerminal()
    let signals = terminal.signals
    func check(_ code: String, _ report: Terminal.ProgressReport?, _ state: SessionState?) async throws {
      feed("9;4;" + code, to: terminal)
      try await expectEventually { signals.progress == report && signals.state == state }
    }
    try await check("1;27", .init(state: .set, progress: 27), .working)
    try await check("4;27", .init(state: .pause, progress: 27), .needsYou(reason: .input))
    try await check("2;30", .init(state: .error, progress: 30), .failed)
    try await check("3", .init(state: .indeterminate, progress: nil), .working)
    try await check("0", nil, nil)
  }

  @Test(arguments: ["9;action required", "777;notify;Title;Body", "bell"])
  func notificationAndBellRequestAttention(sequence: String) async throws {
    let terminal = LocalTerminal()
    if sequence == "bell" {
      terminal.dataReceived(slice: [7])
    } else {
      feed(sequence, to: terminal)
    }
    let signals = terminal.signals
    try await expectEventually { signals.state == .needsYou(reason: .input) }
    signals.acknowledge()
    signals.requestAttention()
    #expect(signals.state == nil)
    signals.requestAttention(at: .now + .seconds(600))
    #expect(signals.state == .needsYou(reason: .input))
  }

  @Test func programRecordsFollowHostUrgencyAndLifetime() async throws {
    let terminal = LocalTerminal()
    let signals = terminal.signals
    for (payload, expected): (String, SessionState?) in [
      ("state=working:id=parent", .working),
      ("state=blocked:id=child:kind=permission", .needsYou(reason: .permission)),
      ("state=blocked:id=other:kind=question", .needsYou(reason: .question)),
      ("state=error:id=parent", .needsYou(reason: .question)),
      ("state=clear:id=other", .needsYou(reason: .permission)),
      ("state=clear:id=child", .failed),
      ("state=done:id=parent", .idle),
      ("state=clear", nil),
    ] {
      feed("7501;" + payload, to: terminal)
      try await expectEventually { signals.state == expected }
    }
  }

  @Test func cwdAcceptsOnlyBoundedLocalDirectories() async throws {
    let terminal = LocalTerminal()
    let signals = terminal.signals
    for invalid in [
      "file://other.invalid/private", "https://localhost/tmp", "file:relative", "file:////server/share",
      "file:///bad%0Aname", "file:///bad%E2%80%AEname", "file://user@localhost/tmp",
      "file:///tmp?run=something", "file:///" + String(repeating: "x", count: 4096),
    ] {
      feed("7;file://localhost/tmp/a%20b", to: terminal)
      try await expectEventually { signals.directory == "/tmp/a b" }
      feed("7;" + invalid, to: terminal)
      try await expectEventually { signals.directory == nil }
    }
  }

  /// Shells report `file://<hostname>/…`. This Mac's names come from the kernel and configd, not reverse DNS (TAM-207).
  @Test func cwdAcceptsThisMacsOwnNames() async throws {
    let terminal = LocalTerminal()
    let signals = terminal.signals
    let names = LocalTerminalSignals.machineNames()
    try #require(!names.isEmpty)
    for name in names + names.map({ String($0.prefix { $0 != "." }) }) {
      feed("7;file://localhost/", to: terminal)
      try await expectEventually { signals.directory == "/" }
      feed("7;file://\(name)/tmp/own-name", to: terminal)
      try await expectEventually { signals.directory == "/tmp/own-name" }
    }
  }

  private func feed(_ payload: String, to terminal: LocalTerminal) {
    terminal.dataReceived(slice: Array(("\u{1B}]" + payload + "\u{1B}\\").utf8)[...])
  }

  private func expectEventually(_ condition: () -> Bool, at location: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition(), sourceLocation: location)
  }
}
