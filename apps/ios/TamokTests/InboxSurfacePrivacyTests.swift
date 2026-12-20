import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct InboxSurfacePrivacyTests {
  private let prompt = "Private first user message"
  private let address = "100.76.54.32"
  private let sessionID = "terminal/private-user-session"

  private func fixture() throws -> HostLink {
    let record = try HostRecord(
      id: HostRecord.newID(), endpoint: HostEndpoint(userInput: address), deviceId: "fixture",
      token: "private-pairing-token", hostName: "", pairedAt: .now
    )
    let store = HostStore()
    let host = HostLink(
      id: record.id, record: record, demoProfile: nil, store: store,
      connection: HostConnection(store: store, deviceId: "fixture", makeTransport: DemoHost().transportFactory())
    )
    let row = SessionSummary(
      id: sessionID, title: prompt, agent: "claude", source: "fixture", cwd: "/private/worktree",
      state: .needsYou(reason: .input), statusSource: .hook, updatedAt: .now, repoRoot: "/private/projects/notebook",
      branch: "private-branch", preview: "private transcript preview"
    )
    store.apply(.snapshot(seq: 1, sessions: [row]))
    return host
  }

  @Test func appGroupFileContainsOnlySurfaceMetadataAndAnOpaqueRoute() throws {
    let host = try fixture()
    // Use a unique sibling of the production file in the actual entitled App Group.
    let directory = try #require(InboxSnapshotStorage.shared.file?.deletingLastPathComponent())
    let file = directory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let storage = InboxSnapshotStorage(file: file, defaults: nil)
    #expect(InboxSurfacePublisher.publish(hosts: [host], paired: [host.id], storage: storage))

    let bytes = try Data(contentsOf: file)
    let root = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    #expect(Set(root.keys) == ["machines", "sessions", "refreshed"])
    let machines = try #require(root["machines"] as? [String])
    #expect(machines == [host.id])
    let rows = try #require(root["sessions"] as? [[String: Any]])
    #expect(rows.count == 1)
    let row = try #require(rows.first)
    #expect(Set(row.keys) == ["id", "title", "machine", "state"])
    #expect(row["title"] as? String == "Claude · notebook")
    #expect(row["machine"] as? String == "Mac")
    #expect(row["state"] as? String == "needsYou")
    let id = try #require(row["id"] as? String)
    let route = try #require(HostSessionKey(id))
    #expect(route.hostId == host.id)
    #expect(PushRouting.sessionId(for: route.sessionId, in: host.store.sessions.values) == sessionID)
    let json = try #require(String(data: bytes, encoding: .utf8))
    for secret in [prompt, address, "private", sessionID] {
      #expect(!json.contains(secret))
    }
  }

  @Test func opaqueDestinationsRemainDistinctAcrossMachinesAndReconnects() throws {
    let first = try fixture()
    let second = try fixture()
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let storage = InboxSnapshotStorage(file: file, defaults: nil)
    let both: Set<String> = [first.id, second.id]
    #expect(InboxSurfacePublisher.publish(hosts: [first, second], paired: both, storage: storage))
    let before = storage.read().sessions
    #expect(Set(before.map(\.id)).count == 2)
    #expect(before.map(\.title) == ["Claude · notebook", "Claude · notebook"])
    _ = InboxSurfacePublisher.publish(hosts: [first], paired: both, storage: storage)
    let retained = storage.read().sessions
    #expect(retained.count == 2)
    #expect(Set(retained.map(\.id)) == Set(before.map(\.id)))
    #expect(InboxSurfacePublisher.publish(hosts: [first], paired: [first.id], storage: storage))
    #expect(storage.read().sessions.map(\.id) == [HostSessionKey(
      hostId: first.id, sessionId: PushReference.forSession(sessionID)
    ).text])
  }

  @Test func labelsRejectAddressesAndUnrecognisedAgentText() throws {
    let host = try fixture()
    var record = try #require(host.record)
    record.hostName = "Studio Mac"
    #expect(InboxSurfaceLabels.machine(record) == "Studio Mac")
    record.displayName = "Office Mac"
    #expect(InboxSurfaceLabels.machine(record) == "Office Mac")
    for name in [address, "mac.tailnet.ts.net", "fd7a:115c:a1e0::1", "https://private.example"] {
      record.hostName = name
      record.displayName = name
      #expect(InboxSurfaceLabels.machine(record) == "Mac")
    }
    var session = try #require(host.store.sessions[sessionID])
    session.agent = prompt
    session.repoRoot = nil
    #expect(InboxSurfaceLabels.session(session) == "Agent")
  }

  @Test func previousSnapshotAndActivityCannotSupplyDisplayText() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(Data(prompt.utf8), forKey: "inboxSnapshot")
    let storage = InboxSnapshotStorage(file: nil, defaults: defaults)
    #expect(storage.discardLegacy())
    #expect(defaults.data(forKey: "inboxSnapshot") == nil)
    #expect(storage.read().sessions.isEmpty)
    let legacy = try JSONSerialization.data(withJSONObject: ["hostID": "fixture", "machine": address])
    let attributes = try JSONDecoder().decode(InboxActivityAttributes.self, from: legacy)
    #expect(attributes.displayName == nil)
  }
}
