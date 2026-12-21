import Foundation
import Synchronization
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// When the app asks for versions, what it keeps, and what a required update blocks.
@Suite(.timeLimit(.minutes(5)))
struct AppUpdatesTests {
  private let start = Date(timeIntervalSince1970: 1_798_000_000)
  private let day: TimeInterval = 24 * 3600

  /// The App Store and tamok.dev: counts the checks and answers with `answer`.
  private final nonisolated class Store: Sendable {
    private let state: Mutex<(answer: AppUpdateClient.Answer?, checks: Int)>

    init(_ answer: AppUpdateClient.Answer?) {
      state = Mutex((answer, 0))
    }

    var checks: Int {
      state.withLock { $0.checks }
    }

    func answer(_ answer: AppUpdateClient.Answer?) {
      state.withLock { $0.answer = answer }
    }

    func check() -> AppUpdateClient.Answer? {
      state.withLock { state in
        state.checks += 1
        return state.answer
      }
    }
  }

  private final class Clock {
    var now: Date
    init(_ now: Date) {
      self.now = now
    }
  }

  private func defaults() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: "app-updates-\(UUID().uuidString)"))
  }

  private func answer(_ latest: String, minimum: String = "1.0.0") throws -> AppUpdateClient.Answer {
    try AppUpdateClient.Answer(
      release: AppStoreRelease(
        version: #require(AppVersion(latest)), releasedAt: start - 2 * day, minimumOS: #require(AppVersion("26.0"))
      ),
      minimum: #require(AppVersion(minimum))
    )
  }

  private func updates(_ store: Store, _ defaults: UserDefaults, _ clock: Clock, current: String = "1.0.8")
    -> AppUpdates
  {
    AppUpdates(
      defaults: defaults, current: AppVersion(current), system: AppVersion("27.2"), now: { clock.now },
      ask: { store.check() }
    )
  }

  @Test func asksOnceADayEvenWhenTheCheckFails() async throws {
    let (store, defaults, clock) = try (Store(nil), defaults(), Clock(start))
    let updates = updates(store, defaults, clock)
    await updates.checkIfDue(isDemo: false)
    await updates.checkIfDue(isDemo: false)
    #expect(store.checks == 1)
    #expect(updates.notice == nil)
    // A restart does not ask again either.
    let restarted = self.updates(store, defaults, clock)
    clock.now = start + day - 1
    await restarted.checkIfDue(isDemo: false)
    #expect(store.checks == 1)
    clock.now = start + day
    try store.answer(answer("1.0.9"))
    await restarted.checkIfDue(isDemo: false)
    #expect(store.checks == 2)
    #expect(try restarted.notice == .available(#require(AppVersion("1.0.9"))))
    #expect(!restarted.gate.isClosed)
  }

  @Test func theSwitchAndTheDemoStopEveryRequest() async throws {
    let (store, defaults, clock) = try (Store(answer("1.0.9")), defaults(), Clock(start))
    let updates = updates(store, defaults, clock)
    #expect(updates.checksEnabled)
    await updates.checkIfDue(isDemo: true)
    updates.checksEnabled = false
    await updates.checkIfDue(isDemo: false)
    #expect(store.checks == 0)
    #expect(!self.updates(store, defaults, clock).checksEnabled)
    updates.checksEnabled = true
    await updates.checkIfDue(isDemo: false)
    #expect(store.checks == 1)
    #expect(updates.notice != nil)
    updates.checksEnabled = false
    #expect(updates.notice == nil)
  }

  @Test func closingTheLineHoldsAcrossRestartsUntilTheNextVersion() async throws {
    let (store, defaults, clock) = try (Store(answer("1.0.9")), defaults(), Clock(start))
    let updates = updates(store, defaults, clock)
    await updates.checkIfDue(isDemo: false)
    updates.dismiss()
    #expect(updates.notice == nil)
    let restarted = self.updates(store, defaults, clock)
    #expect(restarted.notice == nil)
    clock.now = start + day
    try store.answer(answer("1.0.10"))
    await restarted.checkIfDue(isDemo: false)
    #expect(try restarted.notice == .available(#require(AppVersion("1.0.10"))))
  }

  @Test func aRequirementHoldsAcrossRestartsAndEndsWhenItIsTakenBack() async throws {
    let (store, defaults, clock) = try (Store(answer("1.0.9", minimum: "1.0.9")), defaults(), Clock(start))
    let updates = updates(store, defaults, clock)
    await updates.checkIfDue(isDemo: false)
    let required = try #require(AppVersion("1.0.9"))
    #expect(updates.notice == .required(required))
    #expect(updates.gate.requiredVersion == required)
    updates.dismiss()
    updates.checksEnabled = false
    #expect(updates.notice == .required(required))
    updates.checksEnabled = true

    // Closed from the first moment of the next launch, before any request.
    let restarted = self.updates(store, defaults, clock)
    #expect(restarted.gate.isClosed)
    // The new version itself is free to write.
    #expect(!self.updates(store, defaults, clock, current: "1.0.9").gate.isClosed)

    // An answer that does not arrive changes nothing.
    clock.now = start + day
    store.answer(nil)
    await restarted.checkIfDue(isDemo: false)
    #expect(restarted.gate.isClosed)
    clock.now = start + 2 * day
    try store.answer(answer("1.0.9"))
    await restarted.checkIfDue(isDemo: false)
    #expect(!restarted.gate.isClosed)
  }

  @Test func aRequirementNobodyConfirmsEndsAfterAWeek() async throws {
    let (store, defaults, clock) = try (Store(answer("1.0.9", minimum: "1.0.9")), defaults(), Clock(start))
    let updates = updates(store, defaults, clock)
    await updates.checkIfDue(isDemo: false)
    store.answer(nil)
    clock.now = start + 7 * day
    await updates.checkIfDue(isDemo: false)
    #expect(!updates.gate.isClosed)
  }

  /// Debug builds, tests and snapshots never ask, whatever is stored.
  @Test func thisBuildNeverAsks() async throws {
    #expect(AppUpdates.storeCheck == nil)
    let defaults = try defaults()
    let (store, clock) = try (Store(answer("1.0.9", minimum: "1.0.9")), Clock(start))
    await updates(store, defaults, clock).checkIfDue(isDemo: false)
    let model = AppUpdates(defaults: defaults, current: AppVersion("1.0.8"), now: { clock.now })
    await model.checkIfDue(isDemo: false)
    #expect(model.notice == nil)
    #expect(!model.gate.isClosed)
    #expect(!model.isSimulated)
  }

  @Test func theLaunchArgumentShowsEachState() throws {
    let defaults = try defaults()
    defaults.set("available", forKey: AppUpdates.simulationKey)
    let available = AppUpdates(defaults: defaults, current: AppVersion("1.0.8"))
    #expect(try available.notice == .available(#require(AppVersion("1.0.9"))))
    defaults.set("required", forKey: AppUpdates.simulationKey)
    let required = AppUpdates(defaults: defaults, current: AppVersion("1.0.8"))
    #expect(required.gate.isClosed)
  }

  // MARK: What a required update blocks

  /// Every paired machine shares the app's gate. The demo keeps working, unless the launch argument asks otherwise.
  @Test func pairedMachinesShareTheGateAndTheDemoDoesNot() async throws {
    let (store, clock) = try (Store(answer("1.0.9", minimum: "1.0.9")), Clock(start))
    let defaults = try defaults()
    let updates = updates(store, defaults, clock)
    await updates.checkIfDue(isDemo: false)
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: InMemoryHostRecordStore(), defaults: defaults,
      pushKeys: nil, updates: updates
    )
    let record = try HostRecord(
      id: "h1", endpoint: HostEndpoint(userInput: "studio.tailnet.ts.net"), deviceId: "d", token: "t",
      hostName: "studio", pairedAt: start
    )
    #expect(model.makeLink(record).store.writeGate === updates.gate)
    #expect(model.updateNotice?.requiredVersion != nil)
    model.startDemo()
    #expect(model.updateNotice == nil)
    #expect(!model.hosts.isEmpty)
    #expect(model.hosts.allSatisfy { !$0.store.writeGate.isClosed })
    model.stopAll()
  }

  @Test func onlyStopIsLeftInASession() async {
    let gate = WriteGate()
    let store = HostStore(writeGate: gate)
    var session = SessionSummary(
      id: "s1", title: "Parser", agent: "claude", source: "zmx", cwd: nil, state: .working, statusSource: .hook,
      updatedAt: start, capabilities: [.sendText, .sendKeys, .answerPermission, .readScreen, .readTranscript]
    )
    store.apply(.snapshot(seq: 1, sessions: [session]))
    store.setConnection(.live)
    let client = FakeHostClient()
    let model = SessionDetailModel(sessionId: "s1", store: store, client: client)
    model.draft = "Use pnpm"
    model.attachments = [PendingAttachment(name: "a.md", data: Data("a".utf8), isImage: false)]
    #expect(model.canSend)

    gate.require(AppVersion("1.0.9"))
    #expect(!model.canSend && !model.canCompose && !model.canDeliverNow && !model.canSendQueuedNow)
    #expect(model.currentKeyTarget == nil)
    model.composerFocused = true
    #expect(!model.canMirror && !DeliveryActions(model).canEdit)
    await model.send()
    #expect(client.calls.isEmpty)
    // Stop sends Esc alone and keeps what the user wrote.
    #expect(model.canInterrupt)
    await model.stop()
    #expect(client.calls == [.key(.escape, "s1")])
    #expect(model.draft == "Use pnpm")
    #expect(model.attachments.count == 1)

    session.state = .needsYou(reason: .permission)
    session.pendingPermission = PermissionRequest(
      id: "p1", kind: .toolUse, tool: "Bash", summary: "Run", detail: "ls", choices: [], askedAt: start
    )
    store.apply(.sessionUpdated(seq: 2, session: session))
    #expect(!model.canAnswer)
    gate.require(nil)
    #expect(model.canAnswer)
  }
}
