import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct InboxGroupStoreTests {
  @Test func committedLayoutSurvivesRestartWithPrivatePermissions() async throws {
    let directory = try makeTempDirectory().appending(path: "host")
    let store = InboxGroupStore(directory: directory)
    let first = InboxGroupDefinition(id: UUID(), name: "First")
    let next = InboxGroupDefinition(id: UUID(), name: "Next", tint: .sand)
    try await store.update {
      $0.groups = [first, next]
      try $0.move(.folder(repoId: "/example/repo"), to: first.id)
      try $0.move(.pinnedSession(sessionId: "fixture:one"), to: next.id)
      try $0.reorder([next.id, first.id], previous: [first.id, next.id])
    }
    let file = directory.appending(path: "groups.json")
    #expect(SecureFile.permissions(of: file) == 0o600)
    #expect(SecureFile.permissions(of: directory) == 0o700)
    let restarted = InboxGroupStore(directory: directory)
    let state = try await restarted.snapshot()
    #expect(state.groups == [next, first])
    #expect(state.folders == ["/example/repo": first.id])
    #expect(state.pinnedSessions == ["fixture:one": next.id])
    try await restarted.update { try $0.move(.folder(repoId: "/example/repo"), to: next.id) }
    try await restarted.update { try $0.delete(next.id) }
    #expect(try await restarted.snapshot() == InboxGroups(groups: [first]))
  }

  @Test func rejectsInvalidEditsWithoutChangingCommittedState() async throws {
    let store = try InboxGroupStore(directory: makeTempDirectory())
    let group = InboxGroupDefinition(id: UUID(), name: "Personal")
    try await store.update { $0.groups.append(group) }
    let original = try await store.snapshot()
    for name in [" ", "two\nlines", String(repeating: "a", count: InboxGroups.maxNameCharacters + 1)] {
      await #expect(throws: WireError.self) { try await store.update { $0.groups[0].name = name } }
    }
    await #expect(throws: WireError.self) { try await store.update { $0.groups.append(group) } }
    await #expect(throws: WireError.self) { try await store.update { try $0.reorder([], previous: [group.id]) } }
    await #expect(throws: WireError.self) {
      try await store.update { try $0.move(.folder(repoId: "/repo"), to: UUID()) }
    }
    await #expect(throws: WireError.self) {
      try await store.update {
        $0.groups = (0 ... InboxGroups.maxGroups).map { _ in InboxGroupDefinition(id: UUID(), name: "Same") }
      }
    }
    await #expect(throws: WireError.self) {
      try await store.update { state in
        for index in 0 ... InboxGroups.maxMembers {
          state.folders[String(index)] = group.id
        }
      }
    }
    await #expect(throws: WireError.self) {
      try await store.update { state in
        for index in 0 ..< 80 {
          state.folders[String(repeating: "x", count: 4000) + String(index)] = group.id
        }
      }
    }
    #expect(try await store.snapshot() == original)
  }

  @Test func failedDiskReplacementDoesNotPublishAndCorruptFileSurvivesAnEdit() async throws {
    let directory = try makeTempDirectory()
    let store = InboxGroupStore(directory: directory)
    let observer = Outbox()
    await store.connect(UUID(), outbox: observer)
    let file = directory.appending(path: "groups.json")
    #expect(!FileManager.default.fileExists(atPath: file.path))
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    let group = InboxGroupDefinition(id: UUID(), name: "One")
    await #expect(throws: WireError.self) { try await store.update { $0.groups.append(group) } }
    #expect(try await store.snapshot() == InboxGroups())
    #expect(observer.queuedFrames == 1)

    try FileManager.default.removeItem(at: file)
    let corrupt = Data("invalid JSON".utf8)
    try corrupt.write(to: file)
    let restarted = InboxGroupStore(directory: directory)
    await #expect(throws: WireError.self) { try await restarted.update { $0.groups.append(group) } }
    #expect(try Data(contentsOf: file) == corrupt)
  }
}
