import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ModelClientTests {
  @Test func composerUsesTheLatestSessionEvenIfItsEffortIsUnknown() {
    let store = HostStore()
    var session = Fixtures.session("a", .idle)
    session.agent = "claude"
    func label() -> ComposerModelLabel {
      ComposerModelLabel(agent: session.agent, model: store.sessions["a"]?.model)
    }
    store.apply(.snapshot(seq: 1, sessions: [session]))
    #expect(label().title == "CLI default" && label().effort == nil)
    session.model = SessionModel(name: "opus", effort: "high")
    store.apply(.sessionUpdated(seq: 2, session: session))
    #expect(label().title == "Opus" && label().effort == "high")
    session.model = SessionModel(name: "claude-opus-5-5", effort: "xhigh", observedAt: Date())
    store.apply(.sessionUpdated(seq: 3, session: session))
    #expect(label().title == "Opus 5.5" && label().effort == "xhigh")
    session.model = SessionModel(name: "claude-sonnet-4-6", observedAt: Date())
    store.apply(.sessionUpdated(seq: 4, session: session))
    #expect(label().title == "Sonnet 4.6" && label().effort == nil)
    #expect(ComposerModelLabel(agent: "codex", model: .init(name: "gpt-6.2-sol")).title == "GPT-6.2 Sol")
    #expect(ComposerModelLabel(agent: "claude", model: .init(name: "example-123")).title == "example-123")
    #expect(ComposerModelLabel(agent: "claude", model: .init(name: "two\\nlines", effort: "default"))
      .title == "CLI default")
    let gemini = ComposerModelLabel(agent: "gemini", model: .init(name: "gemini-4-neon", effort: "xhigh"))
    #expect(gemini.identifier == "gemini-4-neon")
    #expect(gemini.title == "Gemini 4 Neon")
    #expect(gemini.effort == "xhigh")
    #expect(ComposerModelLabel(agent: "gemini", model: .init(name: "gemini-4-carbon")).title == "Gemini 4 Carbon")
    #expect(ComposerModelLabel(agent: "gemini", model: .init(name: "gemini-pro-orchestrator"))
      .title == "gemini-pro-orchestrator")
  }

  @Test func setModelDispatchesForClaudeAndGeminiWithSwitchModelCapability() async throws {
    var mutableClaude = Fixtures.session("c1", .idle).withModel(SessionModel(name: "claude-opus-5-5", effort: "high"))
    mutableClaude.agent = "claude"
    mutableClaude.capabilities.insert(.switchModel)
    let claudeRow = mutableClaude

    var mutableGemini = Fixtures.session("g1", .idle).withModel(SessionModel(name: "gemini-4-neon", effort: "xhigh"))
    mutableGemini.agent = "gemini"
    mutableGemini.capabilities.insert(.switchModel)
    let geminiRow = mutableGemini

    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [claudeRow, geminiRow])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .setModel(id, _, _): [.writeResult(requestId: id, error: nil)]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnectionTests().makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection.isLive })
    #expect(store.sessions["c1"]?.capabilities.contains(.switchModel) == true)
    #expect(store.sessions["g1"]?.capabilities.contains(.switchModel) == true)

    let client = ConnectionHostClient(connection: connection)
    let claudeChange = ModelChange(field: .model, value: "sonnet")
    let geminiChange = ModelChange(field: .model, value: "gemini-4-carbon")
    try await client.setModel(claudeChange, sessionId: "c1")
    try await client.setModel(geminiChange, sessionId: "g1")

    let transport = try #require(factory.all.first)
    let sent: [(String, ModelChange)] = await transport.sent.compactMap { frame in
      guard case let .setModel(_, sessionId, change) = frame else { return nil }
      return (sessionId, change)
    }
    #expect(sent.count == 2)
    #expect(sent[0].0 == "c1" && sent[0].1 == claudeChange)
    #expect(sent[1].0 == "g1" && sent[1].1 == geminiChange)
    await connection.stop()
  }

  @Test func keepingAndCancellingASwitchForTheEndOfTheTurnSendsOneFrameEach() async throws {
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [Fixtures.session("a", .working)])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .scheduleModelSwitch(id, _, _), let .cancelModelSwitch(id, _): [.writeResult(
            requestId: id,
            error: nil
          )]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnectionTests().makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection.isLive })
    let client = ConnectionHostClient(connection: connection)
    let plan = ModelSwitchPlan(model: "opus", effort: "xhigh")
    try await client.scheduleModelSwitch(plan, sessionId: "a")
    try await client.cancelModelSwitch(sessionId: "a")
    let transport = try #require(factory.all.first)
    let sent = await transport.sent.compactMap { frame -> String? in
      switch frame {
      case let .scheduleModelSwitch(_, sessionId, sentPlan): sentPlan == plan ? "keep \(sessionId)" : nil
      case let .cancelModelSwitch(_, sessionId): "cancel \(sessionId)"
      case .setModel: "setModel"
      default: nil
      }
    }
    #expect(sent == ["keep a", "cancel a"])
    await connection.stop()
  }

  @Test func explicitTapSendsOneSettingAndKeepsTheObservedModel() async throws {
    let observed = SessionModel(name: "gpt-6-astra", effort: "high")
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [Fixtures.session("a", .idle).withModel(observed)])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .setModel(id, _, _): [.writeResult(requestId: id, error: nil)]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnectionTests().makeConnection(factory, store: store)
    await connection.start()
    #expect(await eventually { store.connection.isLive })
    let transport = try #require(factory.all.first)
    #expect(await transport.sent.allSatisfy {
      if case .setModel = $0 {
        false
      } else {
        true
      }
    })
    let change = ModelChange(field: .effort, value: "low")
    try await ConnectionHostClient(connection: connection).setModel(change, sessionId: "a")
    let changes = await transport.sent.compactMap { frame -> ModelChange? in
      if case let .setModel(_, session, change) = frame, session == "a" {
        change
      } else {
        nil
      }
    }
    #expect(changes == [change])
    #expect(store.sessions["a"]?.model == observed, "A command result must not invent agent settings")
    await transport.deliver(.sessionUpdated(
      seq: 2,
      session: Fixtures.session("a", .idle)
        .withModel(SessionModel(name: "gpt-6-astra", effort: "low"))
    ))
    #expect(await eventually { store.sessions["a"]?.model?.effort == "low" })
    await connection.stop()
  }
}
