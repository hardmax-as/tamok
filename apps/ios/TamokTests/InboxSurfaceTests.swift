import ActivityKit
import AppIntents
import Foundation
import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct InboxSurfaceTests {
  private let date = Date(timeIntervalSince1970: 1_800_000_000)

  private var sample: InboxSnapshot {
    let a = InboxSurfaceSession(
      id: "a/task",
      title: "Review migration",
      machine: "Studio",
      state: .needsYou
    )
    let b = InboxSurfaceSession(
      id: "b/task",
      title: "Review migration",
      machine: "Laptop",
      state: .working
    )
    return InboxSnapshot(machines: ["a", "b"], sessions: [b, a], refreshed: date)
  }

  @Test func widgetAndIntentUseThePairedMachineIdentity() async throws {
    let inbox = sample
    #expect(inbox.counts == [.needsYou: 1, .working: 1])
    #expect(inbox.firstWaiting?.machine == "Studio")
    #expect(inbox.answer == "1 session needs you. Review migration on Studio is first.")
    let query = InboxSessionQuery(snapshot: { inbox })
    #expect(try await query.entities(matching: "migration").map(\.id) == ["b/task", "a/task"])
    let resolved = try await query.entities(for: ["gone/task", "a/task"])
    #expect(resolved.map(\.machine) == ["Studio"])
    let intent = OpenInboxSessionIntent()
    intent.target = try #require(resolved.first)
    #expect(intent.target.id == inbox.firstWaiting?.id)
    #expect(OpenInboxIntent().target == .inbox)
    let url = try #require(InboxDestination.url(session: "a/task & #1"))
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    #expect(components.queryItems?.first?.value == "a/task & #1")
  }

  @Test func activityStartsOnceWithTheMacsCountsAndEnds() async throws {
    let store = HostStore()
    let record = try HostRecord(
      id: HostRecord.newID(), endpoint: HostEndpoint(userInput: "100.76.54.32"), deviceId: "fixture",
      token: "fixture", hostName: "", pairedAt: date
    )
    let host = HostLink(
      id: record.id,
      record: record,
      demoProfile: nil,
      store: store,
      connection: HostConnection(
        store: store,
        deviceId: "fixture",
        makeTransport: DemoHost().transportFactory()
      )
    )
    let row = SessionSummary(
      id: "fixture",
      title: "Local fixture",
      agent: "fixture",
      source: "fixture",
      cwd: nil,
      state: .working,
      statusSource: .hook,
      updatedAt: date
    )
    store.apply(.snapshot(seq: 1, sessions: [row]))
    let manager = MachineActivities()
    try #require(manager.pushType == nil)
    try manager.start(host)
    let activity = try #require(manager.active[host.id])
    #expect(activity.pushToken == nil)
    #expect(activity.attributes.displayName == "Mac")
    #expect(activity.content.state == LiveActivityCounts(states: [.working]))
    try manager.start(host)
    #expect(manager.active[host.id]?.id == activity.id)
    await manager.stop(host)
    #expect(manager.active[host.id] == nil)
  }

  @Test func snapshotPersistsAndClearsTheLastMachine() {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let storage = InboxSnapshotStorage(file: file, defaults: nil)
    #expect(storage.read().answer == "Open Tamok to load your inbox.")
    #expect(storage.save(sample))
    #expect(storage.read() == sample)
    #expect(storage.save(InboxSnapshot(machines: ["a"], refreshed: date)))
    #expect(storage.read().answer == "No sessions needed you at the last inbox update.")
    #expect(storage.save(InboxSnapshot()))
    #expect(storage.read().sessions.isEmpty)
  }

  @Test func widgetAndAnswerSnapshots() {
    for compact in [true, false] {
      let view = InboxSurfaceView(snapshot: sample, compact: compact)
        .padding(12).environment(\.timeZone, .gmt)
        .environment(\.locale, Locale(identifier: "en_US"))
      TamokSnapshot.assert(
        view,
        named: compact ? "small" : "medium",
        appearance: .light,
        width: compact ? 170 : 360,
        height: 170
      )
    }
    TamokSnapshot.assert(
      InboxAnswerView(answer: sample.answer),
      named: "intent",
      appearance: .dark,
      width: 350,
      height: 90
    )
  }
}
