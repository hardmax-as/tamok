import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Parking from the Workspace sidebar (TAM-138): the host keeps the state, the sidebar moves the row into the Parked
/// group, and a session that needs the user cannot be parked.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SidebarParkingTests {
  private let ridge = FixtureMachine(id: "ridge", name: "Ridge")

  @Test func parkAndSnoozeMoveRowsIntoTheParkedGroupInEveryMode() async throws {
    let workspace = Workspace(fixtures: [ridge])
    await workspace.start(restoring: nil)
    try await eventually { workspace.inbox.sessions.count == 2 }
    let connection = try #require(workspace.hosts.first?.connection)

    try await connection.park(sessionId: "check", until: Date().addingTimeInterval(3600))
    try await eventually { workspace.hosts[0].store.sessions["check"]?.parking != nil }
    for mode in [InboxMode.status, .folder, .recent, .machine, .agent] {
      let groups = workspace.groups(in: mode, inbox: workspace.inbox)
      #expect(groups.last?.kind == .parked, "mode \(mode)")
      #expect(groups.last?.sessions.map(\.id) == ["ridge/check"])
      #expect(!groups.dropLast().flatMap(\.sessions).map(\.id).contains("ridge/check"))
    }

    try await connection.unpark(sessionId: "check")
    try await eventually { workspace.hosts[0].store.sessions["check"]?.parking == nil }
    #expect(!workspace.groups(in: .status, inbox: workspace.inbox).contains { $0.kind == .parked })
    #expect(await ridge.rejectedFrameCount == 0)
  }

  @Test func aSessionThatNeedsTheUserIsNotParked() async throws {
    let workspace = Workspace(fixtures: [ridge])
    await workspace.start(restoring: nil)
    try await eventually {
      if case .needsYou = workspace.hosts.first?.store.sessions["review"]?.state {
        true
      } else {
        false
      }
    }
    let connection = try #require(workspace.hosts.first?.connection)
    await #expect(throws: ConnectionError.self) {
      try await connection.park(sessionId: "review", until: nil)
    }
    #expect(workspace.hosts[0].store.sessions["review"]?.parking == nil)
  }

  /// Returns as soon as `ready` holds; the shared deadline only bounds a real hang (Readiness.swift).
  private func eventually(_ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: Readiness.deadline)
    while !ready(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(ready())
  }
}
