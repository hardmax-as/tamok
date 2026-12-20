import Foundation
@testable import TamokProtocol
import Testing

/// CPU and memory per session (TAM-137): a seq-less side frame that only an app whose hello asked receives.
@Suite(.timeLimit(.minutes(5)))
struct SessionResourcesFixtureTests {
  static let frame = ServerFrame.sessionResources(SessionResources(
    asOf: GoldenFixtureTests.sampleDate,
    sessions: [
      "zmx:tamok-0001~5E0F0C8A-7A57-4A9B-9C1E-3C1A0E6B2F10": SessionResourceUsage(
        cpuPercent: 187.4, memoryBytes: 1_288_490_188, processes: 14, unreadable: 1
      ),
      // First sample with this session: no CPU figure yet.
      "keeper:build": SessionResourceUsage(cpuPercent: nil, memoryBytes: 9_437_184, processes: 2, unreadable: 0),
    ]
  ))

  @Test func sessionResourcesMatchGoldenFile() throws {
    try GoldenFixture.assert(Self.frame, file: "server-session-resources.v1.json")
    #expect(Self.frame.seq == nil)
    // Legacy fixture without listeningPorts decodes cleanly with listeningPorts == nil.
    let legacyURL = GoldenFixtureTests.fixtures.appending(path: "server-session-resources.v1.json")
    guard case let .sessionResources(legacy) = try WireCoding.decoder().decode(
      ServerFrame.self, from: Data(contentsOf: legacyURL)
    ) else {
      Issue.record("expected sessionResources frame")
      return
    }
    #expect(legacy.sessions.values.allSatisfy { $0.listeningPorts == nil })
  }

  @Test func sessionResourcesWithListeningPortsMatchGoldenFile() throws {
    let frame = ServerFrame.sessionResources(SessionResources(
      asOf: GoldenFixtureTests.sampleDate,
      sessions: [
        "zmx:web-dev": SessionResourceUsage(
          cpuPercent: 14.5,
          memoryBytes: 268_435_456,
          processes: 5,
          unreadable: 0,
          listeningPorts: [
            ListeningPort(port: 3000, host: "127.0.0.1", processName: "node", pid: 4120),
            ListeningPort(port: 5173, host: "::1", processName: "vite", pid: 4188),
          ]
        ),
      ]
    ))
    try GoldenFixture.assert(frame, file: "server-session-resources-ports.v1.json")
    #expect(frame.seq == nil)
  }

  @Test func helloAsksForResources() throws {
    var hello = Hello(deviceId: "device-123", lastSeq: nil)
    hello.wantsResources = true
    try GoldenFixture.assert(ClientFrame.hello(hello), file: "client-hello-resources.v1.json")
  }

  /// An app that predates TAM-137 sends no `wantsResources`, so its host never samples for it.
  @Test func anOlderHelloAsksForNothing() throws {
    let golden = try Data(contentsOf: GoldenFixtureTests.fixtures.appending(path: "client-hello.v1.json"))
    guard case let .hello(hello) = try WireCoding.decoder().decode(ClientFrame.self, from: golden) else {
      Issue.record("expected a hello")
      return
    }
    #expect(hello.wantsResources == nil)
  }
}
