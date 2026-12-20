import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
final class StartDestinationOpenCodeTests {
  private let domain: String
  private let defaults: UserDefaults

  init() throws {
    let domain = "start-opencode-tests-" + UUID().uuidString
    self.domain = domain
    defaults = try #require(UserDefaults(suiteName: domain))
  }

  isolated deinit {
    defaults.removePersistentDomain(forName: domain)
  }

  @Test func openCodeSupportsSessionResumeCommandAndStart() async throws {
    let client = StartDestinationClient("mini")
    client.supportsOpenCode = true
    let merged = InboxMerge.merge([
      HostInboxSource(
        host: InboxHost(id: "mini", name: "Mac mini"),
        sessions: [],
        catalog: RepoCatalog(repos: [RepoEntry(
          id: "/dev/shared",
          name: "shared",
          kind: .git,
          worktrees: [WorktreeEntry(path: "/dev/shared", branch: "main", isMain: true)]
        )], asOf: Date(timeIntervalSince1970: 0))
      ),
    ])
    let destinations = StartDestination.choices(repoId: "/dev/shared", in: merged) { _ in client }
    let model = try #require(StartSessionModel(
      destinations: destinations,
      preferences: StartPreferences(defaults: defaults)
    ))

    await model.load()
    model.agent = .opencode
    model.conversationId = "ses_abc123"
    #expect(model.command == "opencode --session ses_abc123")
    model.brief = "Review parser"
    #expect(model.command == "opencode --session ses_abc123 --prompt=" + model.brief.debugDescription)
    #expect(await model.start())
    #expect(client.resumedIds == ["ses_abc123"])
    #expect(client.writes == [StartSessionRequest(
      sourceId: "tmux",
      targetId: "mini-terminal",
      place: StartPlace(repoId: "/dev/shared", path: "/dev/shared"),
      agent: .opencode,
      brief: "Review parser"
    )])
  }
}
