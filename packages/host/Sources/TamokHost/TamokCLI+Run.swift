#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Dispatch
import Foundation
import Synchronization
import TamokProtocol

private struct EventStreamRequest: Sendable {
  let socketPath: String
  let path: String
  let limit: Int?
  let timeout: Int
}

extension TamokCLI {
  /// The running host's local socket for one data directory (the hooks' socket).
  struct Client: Sendable {
    static let maxEventLineBytes = 64 * 1024
    static let maxHeaderBytes = 16 * 1024

    let socketPath: String
    /// A start may create a worktree and run its setup script first.
    var timeout = 120

    init(directory: URL) {
      socketPath = HookSocket.address(directory: directory).path
    }

    init(socketPath: String) {
      self.socketPath = socketPath
    }

    /// Posts `body` and decodes the answer; a refusal arrives as `LocalCommand.Failure`.
    func post<T: Decodable>(_ path: String, _ body: some Encodable, as _: T.Type) async throws -> T {
      let reply = try await HookSocket.post(
        socketPath: socketPath, path: path, headers: ["Content-Type": "application/json"],
        body: WireCoding.wireEncoder().encode(body), timeout: timeout
      )
      let decoder = WireCoding.decoder()
      if reply.status == 422, let failure = try? decoder.decode(LocalCommand.Failure.self, from: reply.body) {
        throw failure
      }
      guard reply.status == 200 else { throw LocalCommand.Failure(message: "tamok-host answered \(reply.status).") }
      return try WireCoding.decoder().decode(T.self, from: reply.body)
    }

    /// Connects to read-only `GET /cli/events` and invokes `onLine` for each NDJSON line until EOF, `limit`, or stop.
    func streamEvents(
      limit: Int?,
      includeSnapshot: Bool = true,
      shouldStop: @escaping @Sendable () -> Bool = { false },
      onLine: @escaping @Sendable (String) -> Void
    ) async throws {
      let query = [limit.map { "limit=\($0)" }, includeSnapshot ? nil : "snapshot=0"].compactMap(\.self)
      let path = query.isEmpty ? "/cli/events" : "/cli/events?" + query.joined(separator: "&")
      let request = EventStreamRequest(socketPath: socketPath, path: path, limit: limit, timeout: timeout)
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(with: Result {
            try Self.readEventStream(request, shouldStop: shouldStop, onLine: onLine)
          })
        }
      }
    }

    private static func readEventStream(
      _ request: EventStreamRequest,
      shouldStop: @escaping () -> Bool,
      onLine: (String) -> Void
    ) throws {
      let fd = socket(AF_UNIX, PlatformSocket.stream, 0)
      guard fd >= 0 else { throw UnixSocketClient.Failure.unavailable }
      defer { _ = PlatformC.close(fd) }
      var time = timeval(tv_sec: request.timeout, tv_usec: 0)
      let size = socklen_t(MemoryLayout.size(ofValue: time))
      guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
            PlatformSocket.disableSigpipe(fd),
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, size) == 0
      else { throw UnixSocketClient.Failure.unavailable }
      try UnixSocketClient.connect(fd, path: request.socketPath)
      guard HookSocket.trustedPeer(fd) else { throw UnixSocketClient.Failure.unavailable }
      try writeAll(fd, Data("GET \(request.path) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n".utf8))
      var reader = CLIEventStreamReader(fd: fd, shouldStop: shouldStop)
      guard let head = try reader.readHeaders() else { return }
      if head.status == 422,
         let failure = try? WireCoding.decoder().decode(
           LocalCommand.Failure.self, from: reader.readRemainingBody(chunked: head.chunked)
         )
      {
        throw failure
      }
      guard head.status == 200 else { throw LocalCommand.Failure(message: "tamok-host answered \(head.status).") }
      try reader.streamLines(chunked: head.chunked, limit: request.limit, onLine: onLine)
    }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
      try data.withUnsafeBytes { buffer in
        var offset = 0
        while offset < buffer.count {
          let written = send(
            fd, buffer.baseAddress?.advanced(by: offset), buffer.count - offset, PlatformSocket.sendNoSignalFlags
          )
          if written < 0, errno == EINTR {
            continue
          }
          guard written > 0 else { throw UnixSocketClient.Failure.unavailable }
          offset += written
        }
      }
    }
  }

  private struct Empty: Codable {}

  static func execute(
    _ command: Command,
    client: Client,
    output: @escaping @Sendable (String) -> Void = { line in
      print(line)
      fflush(nil)
    }
  ) async throws -> Int32 {
    switch command {
    case let .list(json):
      let rows = try await client.post("/cli/sessions", Empty(), as: [LocalCommand.SessionRow].self)
      let encoded = try String(bytes: WireCoding.wireEncoder().encode(rows), encoding: .utf8) ?? "[]"
      output(json ? encoded : table(rows))
    case let .events(json, limit):
      try await runEvents(json: json, limit: limit, client: client, output: output)
    case let .targets(path):
      let found = try await client.post(
        "/cli/targets", LocalCommand.TargetsRequest(path: path), as: LocalCommand.Targets.self
      )
      output("TARGET\tSOURCE\tTITLE")
      for target in found.targets {
        output("\(target.id)\t\(target.sourceId)\t\(oneLine(target.title))")
      }
    case let .start(request):
      let result = try await client.post("/cli/start", request, as: StartSessionResult.self)
      if let error = result.error {
        throw LocalCommand.Failure(message: error.message)
      }
      output("Started \(result.sessionId ?? "a new session") in \(result.cwd ?? request.path)")
    case let .attach(id):
      return try await runAttach(id: id, client: client)
    case let .sshTunnel(tunnel):
      return try await SSHTunnelRunner.run(tunnel, output: output)
    }
    return 0
  }

  private static func runEvents(
    json: Bool,
    limit: Int?,
    client: Client,
    output: @escaping @Sendable (String) -> Void
  ) async throws {
    let stopped = Mutex(false)
    let previous = signal(SIGINT, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    source.setEventHandler { stopped.withLock { $0 = true } }
    source.resume()
    defer {
      source.cancel()
      signal(SIGINT, previous)
    }
    try await client.streamEvents(
      limit: limit,
      shouldStop: { stopped.withLock { $0 } },
      onLine: { line in output(json ? line : formatEventLine(line)) }
    )
  }

  private static func runAttach(id: String, client: Client) async throws -> Int32 {
    let rows = try await client.post("/cli/sessions", Empty(), as: [LocalCommand.SessionRow].self)
    guard let row = rows.first(where: { $0.id == id }) else {
      throw LocalCommand.Failure(message: "No session \(id). Run tamok ls to see them.")
    }
    guard let command = row.attach, !command.isEmpty else {
      throw LocalCommand.Failure(
        message: "A \(row.source) session cannot be attached from here. Open it in \(row.source)."
      )
    }
    return replaceProcess(with: command)
  }

  /// "SESSION STATE AGENT TITLE FOLDER", one session per line; titles are plain text on one line.
  static func table(_ rows: [LocalCommand.Row]) -> String {
    (["SESSION\tSTATE\tAGENT\tTITLE\tFOLDER"] + rows.map { row in
      [row.id, row.state, row.agent, oneLine(row.title), row.cwd ?? "-"].joined(separator: "\t")
    }).joined(separator: "\n")
  }

  static func table(_ rows: [LocalCommand.SessionRow]) -> String {
    (["SESSION\tSTATE\tAGENT\tTITLE\tFOLDER"] + rows.map { row in
      [row.id, row.state, row.agent, oneLine(row.title), row.cwd ?? "-"].joined(separator: "\t")
    }).joined(separator: "\n")
  }

  static func formatEventLine(_ jsonLine: String) -> String {
    guard let data = jsonLine.data(using: .utf8),
          let event = try? WireCoding.decoder().decode(LocalCommand.CLIEvent.self, from: data)
    else { return jsonLine }
    let state = event.state ?? "-"
    return "\(event.seq)\t\(event.type.rawValue)\t\(event.sessionId)\t\(state)"
  }

  static func oneLine(_ text: String) -> String {
    String(LocalCommand.plain(text).split(whereSeparator: \.isNewline).joined(separator: " ").prefix(120))
  }

  /// Runs the multiplexer's own attach client in place of this process; returns only when that fails.
  private static func replaceProcess(with command: [String]) -> Int32 {
    var arguments = command.map { strdup($0) }
    arguments.append(nil)
    execv(command[0], &arguments)
    TamokCommandLine.printError("tamok: could not run \(command[0]).")
    return 1
  }
}
