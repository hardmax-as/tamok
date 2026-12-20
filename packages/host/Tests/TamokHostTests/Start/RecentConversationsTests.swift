import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct RecentConversationsTests {
  @Test func metadataWithLongAgentInstructionsIsStillBoundedAndReadable() async throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let id = "2ce610f7-458d-4a55-bf0a-de85d0029fa5"
    let object: [String: Any] = ["type": "session_meta", "payload": [
      "id": id, "cwd": "/repo", "base_instructions": ["text": String(repeating: "x", count: 48 * 1024)],
    ]]
    _ = try dir.write("codex/sessions/rollout.jsonl", JSONSerialization.data(withJSONObject: object))
    let reader = RecentConversations(claude: dir.url.appending(path: "claude"), codex: dir.url.appending(path: "codex"))
    #expect(await reader.list(path: "/repo").map(\.id) == [id])
  }

  @Test func recordedAgentFormatsStillIdentifyTheirFolderAndConversation() async throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    _ = try dir.write("claude/projects/example/transcript.jsonl", Fixture.data("real/claude/transcript.jsonl"))
    _ = try dir.write("codex/sessions/rollout.jsonl", Fixture.data("real/codex/rollout.jsonl"))
    let reader = RecentConversations(claude: dir.url.appending(path: "claude"), codex: dir.url.appending(path: "codex"))
    #expect(await reader.list(path: "/Users/example/project-5").contains {
      $0.agent == .claude && $0.id == "de3acd34-ae7c-4abb-8f8d-c1e3b09e4e1c"
    })
    #expect(await reader.list(path: "/Users/example/project-2").contains {
      $0.agent == .codex && $0.id == "1fb93c88-8060-449d-82b0-ffdeb1ea1072"
    })
  }

  @Test func listsOnlyMatchingFoldersAndValidIdsWithBoundedTitles() async throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let id = "2ce610f7-458d-4a55-bf0a-de85d0029fa5"
    let other = "396edab1-4485-46f3-8f0c-bff678686575"
    _ = try dir.write("claude/projects/-repo/\(id).jsonl", """
    {"type":"user","sessionId":"\(id)","cwd":"/repo","message":{"content":"Hello"}}
    {"type":"custom-title","customTitle":"Cart review"}

    """)
    _ = try dir.write("claude/projects/-repo/\(other).jsonl", "{\"sessionId\":\"\(other)\",\"cwd\":\"/other\"}\n")
    _ = try dir.write("claude/projects/-repo/--resume.jsonl", "{\"cwd\":\"/repo\"}\n")
    _ = try dir.write("codex/sessions/2026/11/28/rollout-\(other).jsonl", """
    {"type":"session_meta","payload":{"id":"\(other)","cwd":"/repo"},"timestamp":"2026-11-28T12:00:00Z"}

    """)
    let reader = RecentConversations(claude: dir.url.appending(path: "claude"), codex: dir.url.appending(path: "codex"))
    let list = await reader.list(path: "/repo")
    #expect(Set(list.map(\.id)) == [id, other])
    #expect(list.first { $0.agent == .claude }?.title == "Cart review")
    #expect(await reader.list(path: "/absent").isEmpty)
  }

  @Test func symlinkedSessionFilesAreNotFollowed() async throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let id = "2ce610f7-458d-4a55-bf0a-de85d0029fa5"
    let outside = try dir.write("outside", "{\"sessionId\":\"\(id)\",\"cwd\":\"/repo\"}\n")
    let project = dir.url.appending(path: "claude/projects/-repo")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: project.appending(path: "\(id).jsonl"), withDestinationURL: outside)
    let reader = RecentConversations(claude: dir.url.appending(path: "claude"), codex: dir.url.appending(path: "codex"))
    #expect(await reader.list(path: "/repo").isEmpty)
  }
}
