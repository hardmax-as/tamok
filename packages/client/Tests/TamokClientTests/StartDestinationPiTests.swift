import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
final class StartDestinationPiTests {
  private let domain: String
  private let defaults: UserDefaults

  init() throws {
    let domain = "start-pi-tests-" + UUID().uuidString
    self.domain = domain
    defaults = try #require(UserDefaults(suiteName: domain))
  }

  isolated deinit {
    defaults.removePersistentDomain(forName: domain)
  }

  @Test func piFollowsTheSelectedHostAndSupportsResume() async throws {
    let old = StartDestinationClient("laptop")
    let installed = StartDestinationClient("mini")
    installed.supportsPi = true
    let merged = InboxMerge.merge([
      source("laptop", "MacBook Pro"),
      source("mini", "Mac mini"),
    ])
    let clients: [String: any HostClient] = ["laptop": old, "mini": installed]
    let destinations = StartDestination.choices(repoId: "/dev/shared", in: merged) { clients[$0] }
    let model = try #require(StartSessionModel(
      destinations: destinations,
      preferences: StartPreferences(defaults: defaults)
    ))

    await model.load()
    #expect(!model.offersPi)
    model.agent = .pi
    #expect(!model.canStart)
    #expect(await model.start() == false)

    let tree = try #require(model.locations.first { $0.id.path == "/wt/mini" })
    model.select(tree)
    await model.load()
    #expect(model.offersPi)
    model.agent = .pi
    model.brief = "Fix the parser"
    #expect(model.command == "pi -- " + model.brief.debugDescription)
    model.conversationId = "2ce610f7-458d-4a55-bf0a-de85d0029fa5"
    #expect(model.command == "pi --session 2ce610f7-458d-4a55-bf0a-de85d0029fa5 -- " + model.brief.debugDescription)
    model.conversationId = ""
    #expect(await model.start())
    #expect(installed.writes == [StartSessionRequest(
      sourceId: "tmux", targetId: "mini-terminal", place: StartPlace(repoId: "/dev/shared", path: "/wt/mini"),
      agent: .pi, brief: model.brief
    )])
  }

  private func source(_ id: String, _ name: String) -> HostInboxSource {
    HostInboxSource(
      host: InboxHost(id: id, name: name),
      sessions: [],
      catalog: RepoCatalog(repos: [RepoEntry(
        id: "/dev/shared",
        name: "shared",
        kind: .git,
        worktrees: [
          WorktreeEntry(path: "/dev/shared", branch: "main", isMain: true),
          WorktreeEntry(path: "/wt/\(id)", branch: id, isMain: false),
        ]
      )], asOf: Date(timeIntervalSince1970: 0))
    )
  }
}
