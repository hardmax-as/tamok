import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct AgentIdentityTests {
  @Test func namesProgramsAndUsesDistinctBundledMarks() throws {
    for (program, name, mark) in [
      ("claude-code", "Claude", AgentIdentity.Mark.claude),
      ("Claude Code", "Claude", .claude), ("CODEX", "Codex", .codex),
      ("OpenCode", "OpenCode", .opencode), ("gemini", "Gemini", .gemini),
      ("Antigravity", "Gemini", .gemini), ("agy", "Gemini", .gemini),
      ("pi", "Pi", .pi), ("pi-coding-agent", "Pi", .pi),
      ("kimi", "Kimi", .kimi), ("kimi-code", "Kimi", .kimi),
      ("shell", "Shell", .shell), ("zsh", "Shell", .shell),
      ("Small Helper", "Small Helper", .other), ("codex-wrapper", "codex-wrapper", .other),
      ("  ", "Agent", .other),
    ] {
      let identity = AgentIdentity(program: program)
      #expect(identity.name == name)
      #expect(identity.mark == mark)
      #expect(identity.label == name)
    }
    let marks = try AgentIdentity.Mark.allCases.map { mark in
      let url = try #require(mark.imageURL)
      return try Data(contentsOf: url)
    }
    #expect(Set(marks).count == AgentIdentity.Mark.allCases.count)
  }

  @Test func sessionLabelUsesTheObservedModelWhileAChangeIsPending() throws {
    let url = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "protocol/Fixtures/session-model.v1.json")
    var session = Fixtures.session("s", .working)
    session.agent = "codex"
    session.model = try WireCoding.decoder().decode(SessionModel.self, from: Data(contentsOf: url))
    #expect(AgentIdentity(session: session).label == "Codex · gpt-6-astra")
  }

  @Test func appendsOnlyAKnownModelAsPlainText() {
    #expect(AgentIdentity(program: "codex", model: "GPT-6 Astra").label == "Codex · GPT-6 Astra")
    #expect(AgentIdentity(program: "claude", model: " \n ").label == "Claude")
    #expect(AgentIdentity(program: "Quiet\nHelper", model: "\u{1B}[1m**local**\u{1B}[0m").label
      == "Quiet Helper · **local**")
  }

  @Test func readingTheProtocolRowsInEveryLayoutSendsNoSessionActions() async throws {
    let url = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "protocol/Fixtures/server-inbox-rows.v1.json")
    let snapshot = try WireCoding.decoder().decode(ServerFrame.self, from: Data(contentsOf: url))
    let factory = FakeHostFactory { _, _ in snapshot }
    let store = HostStore()
    let connection = HostConnectionTests().makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.sessions.count == 2 })
    let transport = try #require(factory.all.first)
    for mode in InboxMode.allCases {
      let groups = InboxLayout.make(
        sessions: Array(store.sessions.values), catalog: nil, preferences: InboxPreferences(mode: mode),
        now: InboxLayoutTests.now
      )
      let identities = groups.flatMap(\.sessions).map(AgentIdentity.init(session:))
      #expect(identities.map(\.label).sorted() == ["Claude", "Codex"], "\(mode)")
    }
    await connection.stop()
    let frames = await transport.sent
    #expect(frames.allSatisfy { frame in
      switch frame {
      case .hello, .ping: true
      default: false
      }
    })
  }

  @Test func agentGroupsKeepHostKeysPinsAndSelectedSort() {
    func source(_ host: String, _ program: String, _ title: String) -> HostInboxSource {
      var session = InboxLayoutTests.session("same", ago: 5, title: title)
      session.agent = program
      return HostInboxSource(host: InboxHost(id: host, name: host), sessions: [session], catalog: nil)
    }
    let merged = InboxMerge.merge([
      source("one", "claude", "Z"), source("two", "claude-code", "A"),
      source("three", "codex", "Pinned"), source("four", "Helper", "X"),
    ])
    let groups = InboxLayout.make(
      sessions: merged.sessions, catalog: nil,
      preferences: InboxPreferences(mode: .agent, sort: .nameAZ, pinned: ["three/same"]),
      now: InboxLayoutTests.now, hosts: merged.hosts
    )
    #expect(groups.map(\.title) == ["Pinned", "Claude", "Helper"])
    #expect(groups.flatMap(\.sessions).map(\.id) == ["three/same", "two/same", "one/same", "four/same"])
    #expect(merged.origin(of: "two/same")?.session.agent == "claude-code")
  }
}
