import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// The conformance suite every `SessionSource` adapter must pass against its own recorded fixtures
/// (docs/PLAN.md, "All multiplexers, plug and play"). Each adapter supplies a `ConformanceWorld`; the checks
/// here know nothing about the tool behind it.
@Suite(.timeLimit(.minutes(5)))
struct AdapterConformanceTests {
  static let pasteText = "line one\nline two\u{1B}[201~\0 end"
  /// What must reach the pane for `pasteText`: NUL and the paste-end marker removed, so pasted text can
  /// never end the paste early and run as typed keys.
  static let pasteClean = "line one\nline two end"

  @Test(arguments: AdapterUnderTest.allCases)
  func listsSessions(_ adapter: AdapterUnderTest) async throws {
    let world = try await adapter.running()
    defer { world.cleanup() }
    let sessions = try await world.source.discover()
    try #require(!world.expected.isEmpty)
    let prefix = world.source.id + ":"
    for expected in world.expected {
      let session = try #require(sessions.first { $0.id == expected.id }, "\(adapter) lost \(expected.id)")
      #expect(session.id.hasPrefix(prefix) || !expected.id.contains(":"), "\(adapter): id \(session.id)")
      #expect(session.source == world.source.id)
      #expect(session.agent == expected.agent)
      #expect(!session.title.isEmpty && session.title.count <= WireLimits.maxPreviewCharacters)
      #expect(session.capabilities == expected.capabilities, "\(adapter): \(expected.id)")
    }
    #expect(world.received().isEmpty)
    #expect(sessions.count == world.expected.count, "\(adapter): \(sessions.map(\.id))")
  }

  @Test(arguments: AdapterUnderTest.allCases)
  func mapsStatusThroughTheEnrichers(_ adapter: AdapterUnderTest) async throws {
    let world = try await adapter.running()
    defer { world.cleanup() }
    let sessions = try await world.source.discover()
    for expected in world.expected {
      let session = try #require(sessions.first { $0.id == expected.id })
      #expect(session.state == expected.state, "\(adapter): \(expected.id)")
      #expect(session.statusSource == expected.statusSource, "\(adapter): \(expected.id)")
      if expected.agent == "claude" {
        #expect(session.statusSource != .heuristic)
      }
      if expected.capabilities.contains(.readTranscript) {
        let entries = try await world.source.transcript(sessionID: expected.id, limit: 5)
        #expect(!entries.isEmpty, "\(adapter): no transcript for \(expected.id)")
      } else {
        await #expect(throws: SourceError.notSupported) {
          try await world.source.transcript(sessionID: expected.id, limit: 5)
        }
      }
    }
    #expect(world.received().isEmpty)
  }

  @Test(arguments: AdapterUnderTest.allCases)
  func capsTheScreenCapture(_ adapter: AdapterUnderTest) async throws {
    let fixture = adapter.screenCapture
    let world = try await adapter.running(screen: fixture.input)
    defer { world.cleanup() }
    _ = try await world.source.discover()
    #expect(world.received().isEmpty)
    for expected in world.expected {
      if expected.capabilities.contains(.readScreen) {
        let screen = try #require(try await world.screen(sessionID: expected.id))
        #expect(screen.sessionId == expected.id)
        #expect(screen.vt == fixture.expected)
        if let size = fixture.size {
          #expect(screen.columns == size.columns && screen.rows == size.rows)
        }
      } else {
        await #expect(throws: SourceError.notSupported) {
          try await world.source.screen(sessionID: expected.id)
        }
      }
    }
    #expect(world.received().isEmpty)
  }

  @Test(arguments: AdapterUnderTest.allCases)
  func sendIsABracketedPasteThenEnter(_ adapter: AdapterUnderTest) async throws {
    let world = try await adapter.running()
    defer { world.cleanup() }
    _ = try await world.source.discover()
    #expect(world.received().isEmpty)
    for expected in world.expected {
      guard expected.capabilities.contains(.sendText) else {
        let before = world.received()
        await #expect(throws: adapter.inputRefusal) {
          try await world.source.send(text: Self.pasteText, sessionID: expected.id)
        }
        #expect(world.received() == before)
        continue
      }
      try await world.source.send(text: Self.pasteText, sessionID: expected.id)
      let bytes = world.bytes(for: expected.target)
      #expect(bytes == CanonicalKeys.bracketed(Self.pasteClean) + "\r", "\(adapter): \(expected.id)")
    }
    // Every write went to the target of the session it was meant for.
    let targets = Set(world.expected.map(\.target))
    #expect(world.received().allSatisfy { targets.contains($0.target) })
  }

  @Test(arguments: AdapterUnderTest.allCases)
  func pasteHasNoEnter(_ adapter: AdapterUnderTest) async throws {
    let world = try await adapter.running()
    defer { world.cleanup() }
    _ = try await world.source.discover()
    #expect(world.received().isEmpty)
    for expected in world.expected {
      guard expected.capabilities.contains(.sendText) else {
        let before = world.received()
        await #expect(throws: adapter.inputRefusal) {
          try await world.source.paste(text: Self.pasteText, sessionID: expected.id)
        }
        #expect(world.received() == before)
        continue
      }
      try await world.source.paste(text: Self.pasteText, sessionID: expected.id)
      #expect(world.bytes(for: expected.target) == CanonicalKeys.bracketed(Self.pasteClean))
      // Empty text writes nothing at all.
      try await world.source.paste(text: "\0", sessionID: expected.id)
      try await world.source.send(text: "", sessionID: expected.id)
      #expect(world.bytes(for: expected.target) == CanonicalKeys.bracketed(Self.pasteClean))
    }
  }

  @Test(arguments: AdapterUnderTest.allCases)
  func mapsEveryKeyIncludingTheKeysSheet(_ adapter: AdapterUnderTest) async throws {
    let world = try await adapter.running()
    defer { world.cleanup() }
    _ = try await world.source.discover()
    #expect(world.received().isEmpty)
    for expected in world.expected {
      guard expected.capabilities.contains(.sendKeys) else {
        let before = world.received()
        await #expect(throws: adapter.inputRefusal) {
          try await world.source.send(key: .escape, sessionID: expected.id)
        }
        #expect(world.received() == before)
        continue
      }
      var bytes = ""
      for key in TerminalKey.allCases {
        try await world.source.send(key: key, sessionID: expected.id)
        bytes += CanonicalKeys.bytes(key)
        #expect(world.bytes(for: expected.target) == bytes, "\(adapter): \(key.rawValue)")
      }
    }
  }

  @Test(arguments: AdapterUnderTest.allCases)
  func unknownSessionsAreRefusedWithoutWriting(_ adapter: AdapterUnderTest) async throws {
    let world = try await adapter.running()
    defer { world.cleanup() }
    _ = try await world.source.discover()
    let unknown = world.source.id + ":no-such-session"
    await #expect(throws: (any Error).self) {
      try await world.source.send(text: "hi", sessionID: unknown)
    }
    await #expect(throws: (any Error).self) {
      try await world.source.send(key: .enter, sessionID: unknown)
    }
    #expect(world.received().isEmpty)
  }

  @Test(arguments: AdapterUnderTest.allCases)
  func notRunningMeansNoSessionsNoErrorsNoProcessLeftBehind(_ adapter: AdapterUnderTest) async throws {
    let world = try await adapter.notRunning()
    defer { world.cleanup() }
    let first = try await world.source.discover()
    let second = try await world.source.discover()
    #expect(first.isEmpty && second.isEmpty)
    for call in world.calls() {
      #expect(world.probesWhenNotRunning.contains(call), "\(adapter) ran \(call) while not running")
    }
    #expect(world.received().isEmpty)
  }
}
