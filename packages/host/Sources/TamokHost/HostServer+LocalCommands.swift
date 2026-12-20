import Foundation
import Hummingbird
import TamokProtocol

extension LocalCommand {
  /// Extended row returned by `/cli/sessions`, backward-compatible with `LocalCommand.Row`.
  struct SessionRow: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var agent: String
    var state: String
    var source: String
    var cwd: String?
    var branch: String?
    var parentSessionId: String?
    var attach: [String]?
  }

  /// Extended start payload accepted by `/cli/start`, backward-compatible with `LocalCommand.StartRequest`.
  struct CLIStartRequest: Codable, Equatable, Sendable {
    var requestId: String
    var path: String
    var newBranch: String?
    var agent: StartAgent
    var brief: String
    var target: String?
    var parentSessionId: String?
  }

  enum CLIEventKind: String, Codable, Equatable, Sendable {
    case sessionAdded = "session_added"
    case sessionUpdated = "session_updated"
    case stateChanged = "state_changed"
    case sessionRemoved = "session_removed"
  }

  /// One structured read-only transition line emitted by `GET /cli/events` (NDJSON, TAM-254).
  /// Never carries terminal contents, transcripts, previews, or secrets.
  struct CLIEvent: Codable, Equatable, Sendable {
    var seq: UInt64
    var type: CLIEventKind
    var timestamp: Date
    var sessionId: String
    var previousState: String?
    var state: String?
    var session: SessionRow?
  }
}

/// The `tamok` command's routes on the hook socket. Like the hooks, they admit only the host's own executable, so a
/// process must run the installed `tamok` (a link to tamok-host) to list, stream events, look up targets or start.
/// Starts pass the start service's gate, idempotency and audit as `LocalCommand.deviceId`.
extension HostServer {
  static let maxLocalCommandBytes = 256 * 1024

  func addLocalCommandRoutes(to router: Router<TamokRequestContext>) {
    router.post("/cli/sessions") { request, context -> Response in
      try await checkLocalHook(request, context)
      return try await Self.reply(localSessionRows())
    }
    router.get("/cli/events") { request, context -> Response in
      try await checkLocalHook(request, context)
      let rawLimit = request.uri.queryParameters.get("limit").map { String($0) }
      let limit: Int?
      if let rawLimit {
        guard let parsed = Int(rawLimit), parsed > 0 else {
          return try Self.failed("limit must be a positive integer.")
        }
        limit = parsed
      } else {
        limit = nil
      }
      let includeSnapshot = request.uri.queryParameters.get("snapshot") != "0"
      return localEventsResponse(limit: limit, includeSnapshot: includeSnapshot)
    }
    router.post("/cli/targets") { request, context -> Response in
      try await checkLocalHook(request, context)
      let body = try await Self.decode(LocalCommand.TargetsRequest.self, from: request)
      return try await Self.reply { try await localTargets(path: body.path) }
    }
    router.post("/cli/start") { request, context -> Response in
      try await checkLocalHook(request, context)
      let body = try await Self.decode(LocalCommand.CLIStartRequest.self, from: request)
      return try await Self.reply { try await localStartWithParent(body) }
    }
    router.post("/cli/keep-awake") { request, context -> Response in
      try await checkLocalHook(request, context)
      let body = try await Self.decode(KeepAwakeCommandRequest.self, from: request)
      return try await Self.reply { try await localKeepAwake(body.mode) }
    }
  }

  /// The sessions every paired phone sees, as structured rows (including optional `parentSessionId`).
  func localSessionRows() async -> [LocalCommand.SessionRow] {
    var rows: [LocalCommand.SessionRow] = []
    for session in await registry.sessions {
      await rows.append(localSessionRow(session))
    }
    return rows.sorted { $0.id < $1.id }
  }

  private func localSessionRow(_ session: SessionSummary) async -> LocalCommand.SessionRow {
    await LocalCommand.SessionRow(
      id: session.id,
      title: LocalCommand.plain(session.title),
      agent: session.agent,
      state: LocalCommand.state(session.state),
      source: session.source,
      cwd: session.cwd,
      branch: session.branch,
      parentSessionId: session.parentSessionId,
      attach: registry.attachCommand(sessionID: session.id)
    )
  }

  /// One start from `tamok start` with optional `--parent <session-id>` metadata linking.
  func localStartWithParent(_ request: LocalCommand.CLIStartRequest) async throws -> StartSessionResult {
    let validParent = try await registry.validateOptionalParent(request.parentSessionId)
    let found = try await localTargets(path: request.path)
    let target: StartTarget? = if let id = request.target {
      found.targets.first { $0.id == id }
    } else {
      found.targets.first
    }
    guard let target else {
      let message = request.target == nil
        ? "No terminal can start a session in \(request.path). Start zmx, tmux or another terminal first."
        : "No start target \(request.target ?? "") for \(request.path). Run tamok targets to see them."
      throw LocalCommand.Failure(message: message)
    }
    let start = StartSessionRequest(
      sourceId: target.sourceId, targetId: target.id,
      place: StartPlace(repoId: found.repoId, path: request.path, newBranch: request.newBranch),
      agent: request.agent, brief: request.brief
    )
    return await starts.startLocally(start, requestId: request.requestId, parentSessionId: validParent)
  }

  /// Streams strictly read-only session lifecycle transitions as compact NDJSON lines.
  func localEventsResponse(limit: Int?, includeSnapshot: Bool) -> Response {
    let registry = registry
    let body = ResponseBody(contentLength: nil) { writer in
      let subscription = await registry.connect(lastSeq: nil)
      do {
        try await Self.streamCLIEventFrames(
          subscription: subscription, limit: limit, includeSnapshot: includeSnapshot,
          registry: registry, writer: &writer
        )
        await registry.disconnect(subscription.id)
        try await writer.finish(nil)
      } catch {
        await registry.disconnect(subscription.id)
        throw error
      }
    }
    return Response(
      status: .ok,
      headers: [
        .contentType: "application/x-ndjson",
        .cacheControl: "no-store",
      ],
      body: body
    )
  }

  private static func streamCLIEventFrames(
    subscription: Subscription,
    limit: Int?,
    includeSnapshot: Bool,
    registry: SessionRegistry,
    writer: inout any ResponseBodyWriter
  ) async throws {
    var states: [String: String] = [:]
    var emitted = 0
    let encoder = WireCoding.wireEncoder()
    for frame in subscription.initial {
      let events = await cliEvents(from: frame, states: &states, emitSnapshot: includeSnapshot, registry: registry)
      if try await writeEventBatch(events, limit: limit, emitted: &emitted, encoder: encoder, writer: &writer) {
        return
      }
    }
    for await frame in subscription.stream {
      if Task.isCancelled {
        return
      }
      let events = await cliEvents(from: frame, states: &states, emitSnapshot: true, registry: registry)
      if try await writeEventBatch(events, limit: limit, emitted: &emitted, encoder: encoder, writer: &writer) {
        return
      }
    }
  }

  private static func writeEventBatch(
    _ events: [LocalCommand.CLIEvent],
    limit: Int?,
    emitted: inout Int,
    encoder: JSONEncoder,
    writer: inout any ResponseBodyWriter
  ) async throws -> Bool {
    for event in events {
      try await writeNDJSON(event, encoder: encoder, writer: &writer)
      emitted += 1
      if let limit, emitted >= limit {
        return true
      }
    }
    return false
  }

  private static func writeNDJSON(
    _ event: LocalCommand.CLIEvent,
    encoder: JSONEncoder,
    writer: inout any ResponseBodyWriter
  ) async throws {
    var data = try encoder.encode(event)
    data.append(0x0A)
    try await writer.write(ByteBuffer(bytes: data))
  }

  static func cliEvents(
    from frame: ServerFrame,
    states: inout [String: String],
    emitSnapshot: Bool,
    registry: SessionRegistry
  ) async -> [LocalCommand.CLIEvent] {
    let timestamp = Date()
    switch frame {
    case let .snapshot(seq, sessions):
      var events: [LocalCommand.CLIEvent] = []
      for session in sessions.sorted(by: { $0.id < $1.id }) {
        let state = LocalCommand.state(session.state)
        states[session.id] = state
        if emitSnapshot {
          let row = await Self.makeRow(session, registry: registry)
          events.append(LocalCommand.CLIEvent(
            seq: seq, type: .sessionAdded, timestamp: timestamp, sessionId: session.id,
            previousState: nil, state: state, session: row
          ))
        }
      }
      return events
    case let .sessionUpdated(seq, session):
      let nextState = LocalCommand.state(session.state)
      let previous = states.updateValue(nextState, forKey: session.id)
      let kind: LocalCommand.CLIEventKind = if previous == nil {
        .sessionAdded
      } else if previous != nextState {
        .stateChanged
      } else {
        .sessionUpdated
      }
      let row = await Self.makeRow(session, registry: registry)
      return [LocalCommand.CLIEvent(
        seq: seq, type: kind, timestamp: timestamp, sessionId: session.id,
        previousState: previous, state: nextState, session: row
      )]
    case let .sessionRemoved(seq, id):
      let previous = states.removeValue(forKey: id)
      return [LocalCommand.CLIEvent(
        seq: seq, type: .sessionRemoved, timestamp: timestamp, sessionId: id,
        previousState: previous, state: nil, session: nil
      )]
    default:
      return []
    }
  }

  private static func makeRow(_ session: SessionSummary, registry: SessionRegistry) async -> LocalCommand.SessionRow {
    await LocalCommand.SessionRow(
      id: session.id,
      title: LocalCommand.plain(session.title),
      agent: session.agent,
      state: LocalCommand.state(session.state),
      source: session.source,
      cwd: session.cwd,
      branch: session.branch,
      parentSessionId: session.parentSessionId,
      attach: registry.attachCommand(sessionID: session.id)
    )
  }

  private func localKeepAwake(_ mode: KeepAwakeMode) async throws -> KeepAwakeMode {
    let change = [SettingChange(key: HostSettingKey.keepAwakeMode, value: .string(mode.rawValue))]
    if let settings {
      _ = try await settings.update(change)
    } else {
      try HostSettingsFile.write(change, directory: config.dataDirectory)
    }
    return mode
  }

  private static func decode<T: Decodable>(_ type: T.Type, from request: Request) async throws -> T {
    guard let buffer = try? await request.body.collect(upTo: maxLocalCommandBytes),
          let value = try? WireCoding.decoder().decode(type, from: Data(buffer.readableBytesView))
    else { throw HTTPError(.badRequest) }
    return value
  }

  private static func reply(_ value: some Encodable) throws -> Response {
    try json(WireCoding.wireEncoder().encode(value))
  }

  /// A failure the command shows the user travels as `LocalCommand.Failure` with status 422.
  private static func reply(_ perform: () async throws -> some Encodable) async throws -> Response {
    do {
      return try await reply(perform())
    } catch let failure as LocalCommand.Failure {
      return try failed(failure.message)
    } catch let error as WireError {
      return try failed(error.message)
    }
  }

  private static func failed(_ message: String) throws -> Response {
    try Response(
      status: .unprocessableContent,
      headers: [.contentType: "application/json"],
      body: ResponseBody(byteBuffer: ByteBuffer(bytes: WireCoding.wireEncoder().encode(
        LocalCommand.Failure(message: message)
      )))
    )
  }
}
