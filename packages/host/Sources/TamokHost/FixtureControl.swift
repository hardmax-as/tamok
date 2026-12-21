import Foundation
import Hummingbird
import TamokProtocol

/// Test controls for `tamok-host serve --fixtures`, used by the XCUITest E2E (`scripts/e2e`, TAM-10).
///
/// Exists only in fixture mode: `serve` builds one only when `--fixtures` is set
/// (`TamokCommandLine.fixturePairingCode`), and without it the host has neither the reusable pairing code
/// nor any `/fixtures/*` route (`FixtureModeTests`). Fixture mode serves scripted sessions only, never
/// the user's real ones.
///
/// - `code` is a pairing code that works more than once (each E2E test pairs a fresh app install), and
///   the bearer token for the routes below.
/// - `GET /fixtures/state`: what the fake agents received (terminal bytes), the audit log as written (each
///   intent before its outcome) and the stored attachments (TAM-25).
/// - `POST /fixtures/reset`: back to the seeded sessions, between tests.
/// - `POST /fixtures/sessions/state`: `{"sessionId", "state", "preview"?}` moves a session, as an agent would.
/// - `POST /fixtures/delay-next-text`: holds the next message for 7 seconds, or `{"seconds"}` (at most 60). Longer than
///   the app's request timeout, the message is written but its answer comes too late.
/// - `POST /fixtures/restart`: answers, then calls `restart` (`serve` exits with `restartExitCode` and
///   `scripts/e2e` starts it again on the same port and data directory).
public struct FixtureControl: Sendable {
  /// `serve` exits with this code after `POST /fixtures/restart`; `scripts/e2e` restarts it only then.
  public static let restartExitCode: Int32 = 75

  public let code: String
  /// Differs per process, so a test can tell that `POST /fixtures/restart` really restarted the host.
  public let instance = UUID().uuidString
  public let sources: [FixtureSource]
  public let restart: @Sendable () async -> Void
  /// Also run by `POST /fixtures/reset`: seeds the Changes tab's throwaway repository again (TAM-23).
  public let onReset: @Sendable () async -> Void
  /// The attachment store's folder, listed by `GET /fixtures/state` (TAM-25); nil lists none.
  public let attachmentsDirectory: URL?

  public init(
    code: String,
    sources: [FixtureSource],
    attachmentsDirectory: URL? = nil,
    onReset: @escaping @Sendable () async -> Void = {},
    restart: @escaping @Sendable () async -> Void
  ) {
    self.code = code
    self.sources = sources
    self.attachmentsDirectory = attachmentsDirectory
    self.onReset = onReset
    self.restart = restart
  }

  /// One write a fake agent received. `ptyInput` holds the exact terminal bytes.
  public struct WriteRecord: Codable, Equatable, Sendable {
    public var sessionId: String
    public var kind: String
    public var text: String?
    public var key: String?
    public var decision: String?
    public var ptyInput: [String]?
    /// Live typing (TAM-133): the backspaces before `text`; `key` is "enter" for Send.
    public var deleteCount: Int?
  }

  public struct StateReply: Codable, Equatable, Sendable {
    public var instance: String
    public var writes: [WriteRecord]
    public var audit: [AuditEntry]
    /// Files in the attachment store: absolute path and size.
    public var attachments: [AttachmentRecord] = []
  }

  public struct AttachmentRecord: Codable, Equatable, Sendable {
    public var path: String
    public var byteCount: Int
  }

  struct SetStateRequest: Codable {
    var sessionId: String
    var state: String
    var preview: String?
    var ci: PullRequestBadge.Checks?
  }

  private static func delay(_ body: ByteBuffer) -> Duration {
    let fields = try? JSONDecoder().decode([String: String].self, from: Data(body.readableBytesView))
    return .seconds(min(max(fields?["seconds"].flatMap { Int($0) } ?? 7, 0), 60))
  }

  static func state(named name: String) -> SessionState? {
    switch name {
    case "working": .working
    case "idle": .idle
    case "done": .done
    case "failed": .failed
    case "needsYouInput": .needsYou(reason: .input)
    default: nil
    }
  }

  func addRoutes(to router: Router<TamokRequestContext>, audit: AuditLog, hostName: String) {
    router.get("/fixtures/push") { request, context -> Response in
      try authorize(request, context)
      return try Self.checkoutPush(hostName: hostName)
    }
    router.get("/fixtures/state") { request, context -> Response in
      try authorize(request, context)
      let reply = await StateReply(
        instance: instance, writes: writeRecords(), audit: audit.entries(), attachments: attachmentRecords()
      )
      return try HostServer.json(WireCoding.wireEncoder().encode(reply))
    }
    router.post("/fixtures/delay-next-text") { request, context -> Response in
      try authorize(request, context)
      try await sources.first?.delayNextText(Self.delay(request.body.collect(upTo: 4096)))
      return Response(status: .ok)
    }
    router.post("/fixtures/reset") { request, context -> Response in
      try authorize(request, context)
      for source in sources {
        await source.reset()
      }
      await onReset()
      return Response(status: .ok)
    }
    router.post("/fixtures/sessions/state") { request, context -> Response in
      try authorize(request, context)
      let buffer = try await request.body.collect(upTo: 4096)
      guard let body = try? JSONDecoder().decode(SetStateRequest.self, from: Data(buffer.readableBytesView)),
            let state = Self.state(named: body.state)
      else { throw HTTPError(.badRequest) }
      guard let (source, rawID) = route(body.sessionId) else { throw HTTPError(.notFound) }
      do {
        try await source.setState(state, preview: body.preview, sessionID: rawID)
        if let ci = body.ci {
          try await source.setCI(ci, sessionID: rawID)
        }
      } catch {
        throw HTTPError(.notFound)
      }
      return Response(status: .ok)
    }
    router.post("/fixtures/restart") { request, context -> Response in
      try authorize(request, context)
      let restart = restart
      Task {
        // Let the response reach the caller first.
        try? await Task.sleep(for: .milliseconds(200))
        await restart()
      }
      return Response(status: .ok)
    }
  }

  private static func checkoutPush(hostName: String) throws -> Response {
    let session = FixtureDemo.tests(source: "fixture", now: Date()).session
    guard let payload = PushPayload.alert(
      kind: .needsYou, agent: session.agent, hostName: hostName, sessionID: "\(session.source):\(session.id)"
    ) else { throw HTTPError(.internalServerError) }
    return HostServer.json(payload)
  }

  /// Loopback peer, no browser `Origin`, and the fixture code as bearer token.
  private func authorize(_ request: Request, _ context: TamokRequestContext) throws {
    guard HostServer.isLoopback(context.peerIP), request.headers[HeaderNames.origin] == nil else {
      throw HTTPError(.forbidden)
    }
    guard let header = request.headers[.authorization], header.hasPrefix("Bearer "),
          DeviceStore.constantTimeEqual(
            DeviceStore.normalize(String(header.dropFirst("Bearer ".count))),
            DeviceStore.normalize(code)
          )
    else { throw HTTPError(.unauthorized) }
  }

  /// The fixture source and its own id for a wire id (`<source id>:<raw id>`).
  private func route(_ wireID: String) -> (FixtureSource, String)? {
    for source in sources where wireID.hasPrefix(source.id + ":") {
      return (source, String(wireID.dropFirst(source.id.count + 1)))
    }
    return nil
  }

  /// Every stored attachment (unfinished uploads excluded).
  private func attachmentRecords() -> [AttachmentRecord] {
    guard let attachmentsDirectory,
          let files = FileManager.default.enumerator(
            at: attachmentsDirectory,
            includingPropertiesForKeys: [.fileSizeKey]
          )
    else { return [] }
    return files.compactMap { $0 as? URL }.filter { !$0.path.contains("/.partial/") }.compactMap { url in
      guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
      else { return nil }
      return AttachmentRecord(path: url.path, byteCount: size)
    }
  }

  private func writeRecords() async -> [WriteRecord] {
    var records: [WriteRecord] = []
    for source in sources {
      for (write, terminal) in await source.recordedInput {
        switch write {
        case let .text(sessionID, text):
          records.append(WriteRecord(
            sessionId: "\(source.id):\(sessionID)",
            kind: "text",
            text: text,
            ptyInput: terminal
          ))
        case let .paste(sessionID, text):
          records.append(WriteRecord(
            sessionId: "\(source.id):\(sessionID)",
            kind: "paste",
            text: text,
            ptyInput: terminal
          ))
        case let .key(sessionID, key):
          records.append(WriteRecord(
            sessionId: "\(source.id):\(sessionID)",
            kind: "key",
            key: key.rawValue,
            ptyInput: terminal
          ))
        case let .liveDraft(sessionID, deleteCount, text, enter):
          records.append(WriteRecord(
            sessionId: "\(source.id):\(sessionID)",
            kind: "liveDraft",
            text: text,
            key: enter ? TerminalKey.enter.rawValue : nil,
            ptyInput: terminal,
            deleteCount: deleteCount
          ))
        case let .answer(sessionID, _, decision):
          records.append(WriteRecord(
            sessionId: "\(source.id):\(sessionID)",
            kind: "answer",
            decision: Self.describe(decision),
            // Hook answers type nothing; a screen-parsed dialog's answer types its digit (TAM-19).
            ptyInput: terminal.isEmpty ? nil : terminal
          ))
        }
      }
    }
    return records
  }

  static func describe(_ decision: PermissionDecision) -> String {
    switch decision {
    case .allow: "allow"
    case .deny: "deny"
    case let .answer(text), let .customAnswer(text): "answer:\(text)"
    }
  }
}

// MARK: - serve --fixtures

extension TamokCommandLine {
  /// The reusable pairing code for `serve --fixtures`: `TAMOK_FIXTURE_PAIRING_CODE` when it is a valid
  /// code (at least 8 letters or digits), else a random one. Always nil without `--fixtures`: a real
  /// host never has a reusable code (`FixtureModeTests.fixturePairingCodeExistsOnlyWithFixtures`).
  public static func fixturePairingCode(
    fixtures: Bool,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> String? {
    guard fixtures else { return nil }
    if let given = environment["TAMOK_FIXTURE_PAIRING_CODE"].map(DeviceStore.normalize),
       given.count >= DeviceStore.codeLength, given.count <= 64
    {
      return given
    }
    var generator = SystemRandomNumberGenerator()
    return String((0 ..< DeviceStore.codeLength).map { _ in
      DeviceStore.codeAlphabet.randomElement(using: &generator) ?? "A"
    })
  }

  /// The fixture sources and controls when (and only when) `--fixtures` is set; none otherwise.
  static func serveSources(
    config: HostConfig,
    fixtures: Bool
  ) async -> ServeSetup {
    let restart = RestartSignal()
    // One switch for both GitHub readers (inbox badges, Changes details); fixture mode only has a fake gh.
    let github = fixtures ? GitHubLookups.fixtures() : GitHubLookups(allowed: config.githubLookups == true)
    guard let code = fixturePairingCode(fixtures: fixtures) else {
      // Real adapters come and go with their tools: `SourceRegistration.detector(for:)` registers them.
      return ServeSetup(
        sources: [], restart: restart, changes: SourceRegistration.changes(lookups: github), github: github
      )
    }
    let sources = await FixtureSource.demoSources()
    // Only announce a generated code. Automated fixtures already have the one they supplied.
    if ProcessInfo.processInfo.environment["TAMOK_FIXTURE_PAIRING_CODE"].map(DeviceStore.normalize) != code {
      printError("fixture pairing code: \(code) (reusable; fixture mode only)")
    }
    let worktrees = FixtureWorktrees(directory: config.dataDirectory)
    do {
      try await worktrees.seed()
    } catch {
      printError("fixture: could not create the Changes tab's demo repository")
    }
    let control = FixtureControl(
      code: code,
      sources: sources,
      attachmentsDirectory: AttachmentStore(dataDirectory: config.dataDirectory).directory,
      onReset: { try? await worktrees.seed() },
      restart: { await restart.fire() }
    )
    return ServeSetup(
      sources: sources, control: control, restart: restart, changes: worktrees.service(), github: github
    )
  }

  /// The settings environment for `serve` (TAM-50), with the restart handler below.
  static func serveSettings(config: HostConfig, fixtures: Bool, setup: ServeSetup) throws -> HostSettingsService
    .Environment
  {
    var environment = try SourceRegistration.settingsEnvironment(
      config: config, fixtures: fixtures, restart: restartHandler(setup.restart, fixtures: fixtures)
    )
    environment.githubLookups = setup.github
    return environment
  }

  /// Restart from the phone (TAM-50): only when something starts the host again, launchd's KeepAlive or
  /// scripts/e2e in fixture mode. Agents are never touched.
  static func restartHandler(_ signal: RestartSignal, fixtures: Bool) -> (@Sendable () async -> Void)? {
    guard fixtures || SourceRegistration.runsUnderLaunchd() else { return nil }
    return { await signal.fire() }
  }

  /// After `POST /fixtures/restart` or a restart from the phone (TAM-50): shut down and exit with `code`.
  static func exitOnRestart(_ restart: RestartSignal, runtime: HostRuntime, code: Int32) {
    Task {
      await restart.wait()
      await runtime.shutdown()
      // Cancelling the server here lets serve() return success before the supervisor receives the restart code.
      exit(code)
    }
  }
}

/// What `serve` registers: the sources, the fixture controls (fixture mode only) and the restart signal.
struct ServeSetup {
  var sources: [any SessionSource]
  var control: FixtureControl?
  var restart: RestartSignal
  var changes: ChangesService
  var github: GitHubLookups
}

/// Fired once by `POST /fixtures/restart`; `serve` then shuts down and exits for `scripts/e2e` to restart it.
actor RestartSignal {
  private var fired = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func fire() {
    fired = true
    waiters.forEach { $0.resume() }
    waiters.removeAll()
  }

  func wait() async {
    if fired {
      return
    }
    await withCheckedContinuation { waiters.append($0) }
  }
}
