import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .serialized, .enabled(if: KimiLive.wanted))
struct KimiLiveTests {
  private func tmux(_ world: KimiLive.World) throws -> KimiLive.Tmux {
    try .init(path: #require(ExecutableLocator.find("tmux")), socket: world.dir + "/s")
  }

  /// Waits for a row that fits, and says what it was instead when none does.
  private func row(
    _ registry: SessionRegistry, _ what: String, timeout: Duration = .seconds(20),
    where fits: (SessionSummary) -> Bool
  ) async throws -> SessionSummary {
    let deadline = ContinuousClock.now + timeout
    var last: [SessionSummary] = []
    while ContinuousClock.now < deadline {
      last = await registry.sessions.filter { !$0.id.hasPrefix("fixture:") }
      if let row = last.first(where: fits) {
        print("kimi-live: \(what): \(row.agent) · \(row.title) · \(row.model?.name ?? "-") · \(row.state)")
        return row
      }
      try await Task.sleep(for: .milliseconds(200))
    }
    Issue.record("\(what): \(last.map { "\($0.agent) \($0.title) \($0.state) \($0.agentSessionID ?? "-")" })")
    throw TimeoutError()
  }

  private func chat(_ registry: SessionRegistry, _ id: String) async throws -> [String] {
    try await registry.transcript(sessionID: id, limit: 100).map { "\($0.role.rawValue): \($0.text)" }
  }

  /// The checks of the five-minute list a paired phone can do, over its own connection.
  @Test func aPhoneFollowsAndSteersKimiInTmux() async throws {
    let world = try KimiLive.World()
    defer { world.stop() }
    let tmux = try tmux(world)
    try await tmux.open("one", world.command())
    let host = try await TestHost.start()
    do {
      await host.runtime.register([tmux.source(world)])
      let device = try await host.pairDevice()
      let client = host.connect(token: device.token)
      defer { client.close() }
      try await client.hello(deviceId: device.deviceId)
      let phone = Phone(client: client, tmux: tmux, registry: host.runtime.registry)
      let id = try await startsAndChats(phone)
      try await approvesAndAnswers(phone, id, work: world.work)
      try await interrupts(phone, id)
      try await isRefusedInPanels(phone, id)
    } catch {
      Issue.record(error)
    }
    await tmux.close()
    await host.stop()
  }

  private struct Phone {
    let client: WSClient
    let tmux: KimiLive.Tmux
    let registry: SessionRegistry

    /// The host's answer to a message. The pause keeps to the host's limit of writes per ten seconds.
    func say(_ text: String, to session: String) async throws -> WireErrorCode? {
      try await Task.sleep(for: .seconds(2))
      let id = UUID().uuidString
      try await client.send(.sendText(requestId: id, sessionId: session, text: text))
      return try await client.receive(timeout: .seconds(20)) { $0.writeResult(id) }?.code
    }
  }

  private func startsAndChats(_ phone: Phone) async throws -> String {
    // Kimi makes a session with the first message, so there is a name but no chat before that.
    let new = try await row(phone.registry, "started") { $0.agent == "kimi" }
    #expect(new.title == "Kimi · shop" && new.agentSessionID == nil)
    try await Task.sleep(for: .seconds(2))
    #expect(try await phone.say("plain hello from the phone", to: new.id) == nil)
    let first = try await row(phone.registry, "answered") { $0.preview != nil && $0.state == .idle }
    #expect(first.title == "plain hello from the phone" && first.model?.name == "fixture-model")
    #expect(first.capabilities.isSuperset(of: [.readTranscript, .sendText, .sendKeys]))
    #expect(try await chat(phone.registry, first.id) == [
      "user: plain hello from the phone", "assistant: You said: plain hello from the phone",
    ])
    #expect(try await phone.say("a long answer please", to: first.id) == nil)
    _ = try await row(phone.registry, "long answer") { $0.preview?.hasPrefix("Line 1 of") == true && $0.state == .idle }
    #expect(try await chat(phone.registry, first.id).last?.contains("Line 120 of a long answer.") == true)
    return first.id
  }

  private func approvesAndAnswers(_ phone: Phone, _ id: String, work: String) async throws {
    #expect(try await phone.say("approve this", to: id) == nil)
    _ = try await row(phone.registry, "approval") { $0.state == .needsYou(reason: .permission) }
    #expect(try await phone.say("1", to: id) == .refused, "a 1 would approve")
    #expect(!FileManager.default.fileExists(atPath: work + "/approved.txt"))
    try await phone.tmux.key("1", in: "one")
    _ = try await row(phone.registry, "approved") { $0.state == .idle && $0.preview?.contains("The tool") == true }
    #expect(FileManager.default.fileExists(atPath: work + "/approved.txt"))
    let entries = try await phone.registry.transcript(sessionID: id, limit: 100)
    #expect(entries.last { $0.role == .tool }?.toolResult?.output?.contains("created") == true)

    #expect(try await phone.say("ask me", to: id) == nil)
    _ = try await row(phone.registry, "question") { $0.state == .needsYou(reason: .question) }
    #expect(try await phone.say("1", to: id) == .refused, "a 1 would answer")
    try await phone.tmux.key("1", in: "one")
    try await Task.sleep(for: .milliseconds(700))
    try await phone.tmux.key("1", in: "one")
    _ = try await row(phone.registry, "question answered") { $0.state == .idle }
  }

  private func interrupts(_ phone: Phone, _ id: String) async throws {
    #expect(try await phone.say("slow answer", to: id) == nil)
    _ = try await row(phone.registry, "working") { $0.state == .working }
    try await phone.client.send(.sendKey(requestId: "stop", sessionId: id, key: .escape))
    #expect(try await phone.client.receive(timeout: .seconds(20)) { $0.writeResult("stop") } == .some(nil))
    _ = try await row(phone.registry, "interrupted") { $0.state == .idle }
  }

  /// Panels without a hint at their foot, and shell mode, where a message would run as a command.
  private func isRefusedInPanels(_ phone: Phone, _ id: String) async throws {
    for opener in ["/settings", "/help", "/resume", "/model"] {
      try await phone.tmux.type(opener, in: "one")
      try await Task.sleep(for: .seconds(1))
      let answer = try await phone.say("typed into \(opener)", to: id)
      #expect(answer == .refused, "\(opener)")
      print("kimi-live: \(opener): \(answer?.rawValue ?? "typed")")
      try await phone.tmux.key("Escape", in: "one")
      try await Task.sleep(for: .milliseconds(700))
    }
    try await phone.tmux.key("!", in: "one")
    try await Task.sleep(for: .milliseconds(700))
    #expect(try await phone.say("touch ran-in-the-shell", to: id) == .refused, "shell mode")
    try await phone.tmux.key("Escape", in: "one")
    try await Task.sleep(for: .milliseconds(700))
    #expect(try await phone.say("plain again", to: id) == nil)
    _ = try await row(phone.registry, "input works again") { $0.preview == "You said: plain again" && $0.state == .idle
    }
    #expect(try await !chat(phone.registry, id).contains { $0.contains("typed into") })
  }

  @Test(arguments: KimiLive.environment["TAMOK_TEST_KEEPER"] == nil ? ["tmux"] : ["tmux", "rosta"])
  func eachKimiKeepsItsOwnChatThroughNewAndResume(terminal name: String) async throws {
    let world = try KimiLive.World()
    defer { world.stop() }
    let terminal: any KimiLive.Terminal = try name == "tmux" ? tmux(world) : KimiLive.Rosta(world)
    let registry = SessionRegistry(refreshInterval: .milliseconds(500))
    await registry.register(terminal.source(world))
    await registry.start()
    do {
      try await terminal.open("one", world.command())
      try await terminal.open("two", world.command())
      try await terminal.open("web", world.command("web --no-open --port 0"))
      try await eventually(timeout: .seconds(20)) { await registry.sessions.count { $0.agent == "kimi" } == 2 }
      try await Task.sleep(for: .seconds(3))
      try await keepsApart(registry, terminal)
      // The web server has had time to start and is still no agent.
      let rows = await registry.sessions
      #expect(rows.count { $0.agent == "kimi" } == 2, "\(rows.map(\.agent))")
      print("kimi-live: kimi web in \(name): \(rows.filter { $0.agent != "kimi" }.map(\.agent))")
    } catch {
      Issue.record(error)
    }
    await terminal.close()
    await registry.stop()
  }

  private func keepsApart(_ registry: SessionRegistry, _ terminal: any KimiLive.Terminal) async throws {
    func rests(_ row: SessionSummary) -> Bool {
      [.idle, .done].contains(row.state)
    }
    try await terminal.type("plain alpha", in: "one")
    let alpha = try await row(registry, "one") { $0.title == "plain alpha" && rests($0) }
    try await terminal.type("plain beta", in: "two")
    let beta = try await row(registry, "two") { $0.title == "plain beta" && rests($0) }
    #expect(alpha.id != beta.id && alpha.cwd == beta.cwd)
    #expect(try await chat(registry, alpha.id) == ["user: plain alpha", "assistant: You said: plain alpha"])
    #expect(try await chat(registry, beta.id) == ["user: plain beta", "assistant: You said: plain beta"])

    try await terminal.type("/new", in: "one")
    let fresh = try await row(registry, "/new") {
      $0.id == alpha.id && $0.agentSessionID != nil && $0.agentSessionID != alpha.agentSessionID
    }
    #expect(fresh.title == "Kimi · shop")
    #expect(try await chat(registry, alpha.id).isEmpty)
    try await terminal.type("plain gamma", in: "one")
    _ = try await row(registry, "first message after /new") { $0.id == alpha.id && $0.title == "plain gamma" }

    // One opens Two's session, which Two has open. Both show it, and Two is not disturbed.
    let two = try #require(beta.agentSessionID)
    try await Task.sleep(for: .seconds(1))
    try await terminal.type("/resume", in: "one")
    try await Task.sleep(for: .seconds(2))
    try await terminal.type("plain beta", in: "one")
    _ = try await row(registry, "/resume") { $0.id == alpha.id && $0.agentSessionID == two }
    #expect(try await chat(registry, alpha.id) == ["user: plain beta", "assistant: You said: plain beta"])

    // Long after the last turn, and with nobody typing, an idle Kimi still has its chat.
    try await Task.sleep(for: .seconds(8))
    #expect(await registry.session(beta.id)?.agentSessionID == two)
  }

  /// In rosta Kimi's own status report (OSC 7501) gives the state. The host is unsigned, so it cannot type there; the
  /// check every phone write passes runs against the real screen instead.
  @Test(.enabled(if: KimiLive.environment["TAMOK_TEST_KEEPER"] != nil))
  func rostaShowsKimisOwnStatus() async throws {
    let world = try KimiLive.World()
    defer { world.stop() }
    let rosta = try KimiLive.Rosta(world)
    let registry = SessionRegistry(refreshInterval: .milliseconds(500))
    await registry.register(rosta.source(world))
    await registry.start()
    do {
      try await rosta.open("one", world.command())
      try await followsRosta(registry, rosta)
    } catch {
      Issue.record(error)
    }
    await rosta.close()
    await registry.stop()
  }

  private func followsRosta(_ registry: SessionRegistry, _ rosta: KimiLive.Rosta) async throws {
    let check = TerminalInputCheck(registry: registry, session: "keeper:one")
    let new = try await row(registry, "started in rosta") { $0.agent == "kimi" }
    #expect(new.title == "Kimi · shop")
    try await Task.sleep(for: .seconds(3))
    try await check.check(adapterReadsScreen: false)

    try await rosta.type("approve this", in: "one")
    // Kimi reports its state at once; the host looks for the session every two seconds.
    _ = try await row(registry, "approval in rosta") { $0.state == .needsYou(reason: .permission) }
    let waiting = try await row(registry, "approval in rosta, named") { $0.agentSessionID != nil }
    #expect(waiting.statusSource == .programStatus && waiting.title == "approve this")
    #expect(waiting.state == .needsYou(reason: .permission) && waiting.model?.name == "fixture-model")
    await #expect(throws: WireError.self) { try await check.check(adapterReadsScreen: false) }
    // The card comes from the screen, a moment later, and leaves Kimi's own reason alone.
    let card = try await row(registry, "approval card in rosta") { $0.pendingPermission != nil }
    #expect(card.state == .needsYou(reason: .permission))
    #expect(card.pendingPermission?.choices.first == "Approve once" && card.pendingPermission?.refusalChoice == nil)
    try await rosta.press("1", in: "one")
    let done = try await row(registry, "approved in rosta") { [.done, .idle].contains($0.state) }
    #expect(done.statusSource == .programStatus)
    try await eventually { try await chat(registry, "keeper:one").last == "assistant: The tool answered. Done." }

    try await rosta.type("ask me", in: "one")
    _ = try await row(registry, "question in rosta") { $0.state == .needsYou(reason: .question) }
    await #expect(throws: WireError.self) { try await check.check(adapterReadsScreen: false) }
    try await rosta.escape(in: "one")
    try await rosta.type("slow answer", in: "one")
    _ = try await row(registry, "working in rosta") { $0.state == .working }
    try await rosta.escape(in: "one")
    _ = try await row(registry, "interrupted in rosta") { [.done, .idle].contains($0.state) }
    try await check.check(adapterReadsScreen: false)
  }
}
