import Foundation
import TamokProtocol

/// OpenCode 2.x loopback service adapter: discovers sessions, reads transcripts, sends prompts/interrupts,
/// and answers verified pending permissions through `WriteGate` (docs/versions/2026-12-12-opencode-control.md).
actor OpenCodeSource: SessionSource {
  nonisolated let id = "opencode"
  nonisolated let writeRefusal: String? = nil
  typealias Reader = @Sendable (String) async throws -> Data
  typealias Writer = @Sendable (String, Data?) async throws -> Data
  struct Access: Sendable {
    let read: Reader
    let write: Writer?
    let credentials: OpenCodeCredentials?

    var capabilities: SessionCapabilities {
      write != nil ? [.readTranscript, .sendText, .sendKeys, .answerPermission] : [.readTranscript]
    }
  }

  let access: @Sendable () -> Access?
  private var nextLocation = 0
  private let now: @Sendable () -> ContinuousClock.Instant
  let changeSignal = ChangeSignal()
  /// Verified `(action, resources)` snapshots shown to the user, keyed by `sessionID` then `permissionID`.
  var pendingSnapshots: [String: [String: OpenCodeRecords.PermissionFingerprint]] = [:]
  /// Verified form snapshots shown to the user, keyed by `sessionID` then `formID`.
  var pendingForms: [String: [String: OpenCodeRecords.FormFingerprint]] = [:]

  init(
    now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
    read: @escaping Reader,
    write: Writer? = nil
  ) {
    access = { Access(read: read, write: write, credentials: nil) }
    self.now = now
  }

  init(service: @escaping @Sendable () -> OpenCodeService?) {
    access = {
      guard let current = service() else { return nil }
      return Access(
        read: { try await current.read($0) },
        write: { route, body in try await current.post(route, body: body) },
        credentials: current.credentials
      )
    }
    now = { .now }
  }

  static var probe: SourceProbe {
    let verified = SharedValue<OpenCodeService?>(nil)
    return SourceProbe(
      id: "opencode",
      name: "OpenCode server",
      isActive: {
        let service = OpenCodeService.current()
        let active = await service?.isAvailable() == true
        verified.set(active ? service : nil)
        return active
      },
      isInstalled: { ExecutableLocator.find("opencode") != nil },
      hint: "Open a session using the OpenCode 2 loopback service.",
      make: {
        OpenCodeSource(service: {
          guard let service = verified.value, OpenCodeService.current() == service else { return nil }
          return service
        })
      }
    )
  }

  nonisolated func changes() -> AsyncStream<Void> {
    changeSignal.stream()
  }

  func discover() async throws -> [SessionSummary] {
    guard let access = access() else { return [] }
    let valid = try await validSessions(access: access)
    let groups = Dictionary(grouping: valid, by: { $0.location.directory })
    var locations: Set<String> = []
    let directories = valid.map(\.location.directory).filter { locations.insert($0).inserted }
    guard !directories.isEmpty else { return [] }
    // Start each refresh where the preceding one ran out of time.
    let first = nextLocation % directories.count
    let ordered = Array(directories[first...] + directories[..<first])
    let deadline = now() + .seconds(4)
    var summaries: [SessionSummary] = []
    for start in stride(from: 0, to: ordered.count, by: 2) {
      let batch = ordered[start ..< min(start + 2, ordered.count)]
      guard start == 0 || now() < deadline else {
        summaries += ordered[start...].flatMap { directory in
          (groups[directory] ?? []).map {
            $0.summary(state: .unknown, credentials: access.credentials, capabilities: access.capabilities)
          }
        }
        break
      }
      nextLocation = (first + start + batch.count) % directories.count
      summaries += await discoverBatch(batch, groups: groups, access: access)
    }
    let liveIDs = Set(summaries.map(\.id))
    pendingSnapshots = pendingSnapshots.filter { liveIDs.contains($0.key) }
    pendingForms = pendingForms.filter { liveIDs.contains($0.key) }
    return summaries.sorted { $0.id < $1.id }
  }

  private func validSessions(access: Access) async throws -> [OpenCodeRecords.Session] {
    let bytes = try await access.read("/api/session?limit=50&order=desc&archived=false")
    let sessions = try JSONDecoder().decode(OpenCodeRecords.Page<OpenCodeRecords.Session>.self, from: bytes).data
    var seen: Set<String> = []
    return sessions.prefix(50).filter {
      OpenCodeRecords.validID($0.id, prefix: "ses") && access.credentials?.containsSecret($0.id) != true
        && seen.insert($0.id).inserted
    }
  }

  private struct LocationResult: Sendable {
    let rows: [SessionSummary]
    let permissions: [String: [String: OpenCodeRecords.PermissionFingerprint]]
    let forms: [String: [String: OpenCodeRecords.FormFingerprint]]
  }

  private func discoverBatch(
    _ batch: ArraySlice<String>,
    groups: [String: [OpenCodeRecords.Session]],
    access: Access
  ) async -> [SessionSummary] {
    var summaries: [SessionSummary] = []
    await withTaskGroup(of: LocationResult.self) { group in
      for directory in batch {
        let rows = groups[directory] ?? []
        group.addTask {
          await self.summariesForLocation(directory, sessions: rows, access: access)
        }
      }
      for await result in group {
        summaries += result.rows
        for (sid, map) in result.permissions {
          pendingSnapshots[sid] = map
        }
        for (sid, map) in result.forms {
          pendingForms[sid] = map
        }
      }
    }
    return summaries
  }

  private nonisolated func summariesForLocation(
    _ directory: String, sessions: [OpenCodeRecords.Session], access: Access
  ) async -> LocationResult {
    // Only echo the service's location to its own list endpoints. Never resolve it on the filesystem.
    guard directory.hasPrefix("/"), directory.utf8.count <= 4096,
          let encoded = directory.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
    else {
      return LocationResult(
        rows: sessions
          .map { $0.summary(state: .unknown, credentials: access.credentials, capabilities: access.capabilities) },
        permissions: [:],
        forms: [:]
      )
    }
    let query = "?location%5Bdirectory%5D=" + encoded
    async let permissions = pendingItems("/api/permission/request" + query, directory: directory, read: access.read)
    async let forms = pendingItems("/api/form" + query, directory: directory, read: access.read)
    let (asking, waiting) = await (permissions, forms)
    var collected = PendingSnapshots()
    let rows = sessions.map { session in
      summarize(session, asking: asking, waiting: waiting, access: access, snapshots: &collected)
    }
    return LocationResult(rows: rows, permissions: collected.permissions, forms: collected.forms)
  }

  private nonisolated func pendingItems(
    _ route: String, directory: String, read: Reader
  ) async -> [OpenCodeRecords.Pending]? {
    guard let data = try? await read(route),
          let list = try? JSONDecoder().decode(OpenCodeRecords.PendingList.self, from: data),
          list.location.directory == directory else { return nil }
    return list.data
  }

  func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    guard OpenCodeRecords.validID(sessionID, prefix: "ses") else { throw SourceError.unknownSession(sessionID) }
    let count = min(200, max(0, limit))
    guard count > 0 else { return [] }
    guard let access = access() else { throw SourceError.notSupported }
    let path = "/api/session/\(sessionID)/message?limit=\(min(50, max(16, count)))"
    var query = "&order=desc"
    var result: [TranscriptEntry] = []
    var seen: Set<String> = []
    var budget = WireLimits.maxFrameBytes / 2
    let encoder = WireCoding.wireEncoder()
    let deadline = ContinuousClock.now + .seconds(4)
    for _ in 0 ..< 8 {
      let bytes = try await access.read(path + query)
      let page = try JSONDecoder().decode(OpenCodeRecords.Page<OpenCodeRecords.Message>.self, from: bytes)
      guard !page.data.isEmpty else { break }
      for message in page.data.prefix(50) where seen.insert(message.id).inserted {
        for entry in try message.entries(credentials: access.credentials).reversed() {
          let size = try encoder.encode(entry).count + 1
          guard size <= budget else { return result.reversed() }
          budget -= size
          result.append(entry)
          if result.count == count {
            return result.reversed()
          }
        }
      }
      guard let cursor = page.cursor?.next, !cursor.isEmpty, cursor.utf8.count <= 2048,
            let escaped = cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
            query != "&cursor=" + escaped, ContinuousClock.now < deadline else { break }
      query = "&cursor=" + escaped
    }
    return result.reversed()
  }

  func screen(sessionID _: String) async throws -> ScreenSnapshot? {
    throw SourceError.notSupported
  }

  func createStartWorktree(repo _: RepoEntry, branch _: String) async throws -> String {
    throw SourceError.notSupported
  }
}
