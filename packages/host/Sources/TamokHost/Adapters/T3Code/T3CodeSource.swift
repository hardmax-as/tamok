import Foundation
import TamokProtocol

/// T3 Code local thread observer (`~/.t3/userdata/statev2.sqlite` or `state.sqlite`).
///
/// T3 Code manages its own server/orchestrator threads without exposing a recipient-verified local terminal
/// write protocol for external hosts, so `T3CodeSource` operates strictly in **verified read-only observation mode**:
/// every write refuses cleanly with `SourceError.readOnly(Self.writeRefusal)`.
public actor T3CodeSource: SessionSource {
  public struct Configuration: Sendable {
    public var dataDirectory: URL?
    public var maxDatabaseBytes: Int

    public init(
      dataDirectory: URL? = T3CodeParsers.defaultDataDirectory(),
      maxDatabaseBytes: Int = ReadOnlySQLite.defaultMaxBytes
    ) {
      self.dataDirectory = dataDirectory
      self.maxDatabaseBytes = maxDatabaseBytes
    }
  }

  public static let writeRefusal =
    "T3 Code threads are read-only in Tamok. Reply in T3 Code to send messages to this thread."

  public nonisolated let id = "t3code"
  public nonisolated var writeRefusal: String? {
    Self.writeRefusal
  }

  private let configuration: Configuration
  private let runner: any CommandRunner
  private let worktrees: WorktreeResolver
  private let loader: (@Sendable () async throws -> T3CodeSnapshot?)?
  private var records: [String: (thread: T3CodeThread, messages: [T3CodeMessage])] = [:]

  public init(
    configuration: Configuration = .init(),
    runner: any CommandRunner = ProcessCommandRunner(),
    worktrees: WorktreeResolver = WorktreeResolver(runner: ProcessCommandRunner()),
    loader: (@Sendable () async throws -> T3CodeSnapshot?)? = nil
  ) {
    self.configuration = configuration
    self.runner = runner
    self.worktrees = worktrees
    self.loader = loader
  }

  public nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { $0.finish() }
  }

  public func discover() async throws -> [SessionSummary] {
    guard let snapshot = await loadSnapshot() else {
      records = [:]
      return []
    }
    var summaries: [SessionSummary] = []
    var fresh: [String: (thread: T3CodeThread, messages: [T3CodeMessage])] = [:]
    for thread in snapshot.threads {
      let wireID = "\(id):\(thread.id)"
      let messages = snapshot.messagesByThread[thread.id] ?? []
      let summary = await buildSummary(wireID: wireID, thread: thread, messages: messages)
      fresh[wireID] = (thread, messages)
      summaries.append(summary)
    }
    records = fresh
    return summaries
  }

  public func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    let record = try await record(for: sessionID)
    guard !record.messages.isEmpty else { throw SourceError.notSupported }
    return T3CodeParsers.transcriptEntries(from: record.messages, limit: limit)
  }

  public func screen(sessionID _: String) async throws -> ScreenSnapshot? {
    throw SourceError.notSupported
  }

  public func send(text _: String, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.writeRefusal)
  }

  public func paste(text _: String, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.writeRefusal)
  }

  public func send(key _: TerminalKey, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.writeRefusal)
  }

  public func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }
}

private extension T3CodeSource {
  func record(for sessionID: String) async throws -> (thread: T3CodeThread, messages: [T3CodeMessage]) {
    if let existing = records[sessionID] {
      return existing
    }
    guard sessionID.hasPrefix("\(id):") else { throw SourceError.unknownSession(sessionID) }
    _ = try await discover()
    guard let found = records[sessionID] else { throw SourceError.unknownSession(sessionID) }
    return found
  }

  func loadSnapshot() async -> T3CodeSnapshot? {
    if let loader {
      return try? await loader()
    }
    guard let dataDirectory = configuration.dataDirectory else { return nil }
    // Prefer V2 (`statev2.sqlite`) over legacy V1 (`state.sqlite`).
    for (filename, sql) in [
      ("statev2.sqlite", T3CodeParsers.threadsV2SQL),
      ("state.sqlite", T3CodeParsers.threadsV1SQL),
    ] {
      do {
        return try await readDatabase(beneath: dataDirectory, filename: filename, threadsSQL: sql)
      } catch ReadOnlySQLiteError.missing {
        continue
      } catch {
        DiscoveryCoverage.incomplete()
        return nil
      }
    }
    return nil
  }

  func readDatabase(beneath root: URL, filename: String, threadsSQL: String) async throws -> T3CodeSnapshot {
    let runner = runner
    return try await ReadOnlySQLite.withSnapshot(
      beneath: root,
      relativeComponents: [filename],
      maxBytes: configuration.maxDatabaseBytes
    ) { copyURL, hasWAL in
      let threadRows: [[String: String?]]
      do {
        threadRows = try await ReadOnlySQLite.queryRows(
          at: copyURL, hasWAL: hasWAL, sql: threadsSQL, limit: T3CodeParsers.maxThreads, runner: runner
        )
      } catch {
        // Fallback if V2 DB still stores legacy `projection_threads` table.
        guard threadsSQL != T3CodeParsers.threadsV1SQL else { throw error }
        threadRows = try await ReadOnlySQLite.queryRows(
          at: copyURL, hasWAL: hasWAL, sql: T3CodeParsers.threadsV1SQL,
          limit: T3CodeParsers.maxThreads, runner: runner
        )
      }
      let threads = try T3CodeParsers.parseThreadRows(threadRows)
      let messageRows = await (try? ReadOnlySQLite.queryRows(
        at: copyURL, hasWAL: hasWAL, sql: T3CodeParsers.messagesSQL, limit: 500, runner: runner
      )) ?? []
      let messages = (try? T3CodeParsers.parseMessageRows(messageRows)) ?? [:]
      return T3CodeSnapshot(threads: threads, messagesByThread: messages)
    }
  }

  func buildSummary(
    wireID: String,
    thread: T3CodeThread,
    messages: [T3CodeMessage]
  ) async -> SessionSummary {
    let cwd = thread.worktreePath ?? thread.projectPath
    let resolved: WorktreeResolver.Resolution? = if let cwd {
      await worktrees.resolve(cwd: cwd)
    } else {
      nil
    }
    let preview = thread.preview ?? messages.last?.text.oneLine(limit: WireLimits.maxPreviewCharacters)
    var summary = SessionSummary(
      id: wireID,
      title: thread.title.oneLine(limit: WireLimits.maxPreviewCharacters),
      agent: thread.provider ?? "t3code",
      agentSessionID: thread.id,
      source: id,
      cwd: cwd,
      state: T3CodeParsers.mapState(thread),
      statusSource: .stateFile,
      updatedAt: thread.updatedAt,
      repoRoot: resolved?.repoRoot ?? thread.projectPath,
      branch: resolved?.branch ?? thread.branch,
      capabilities: messages.isEmpty ? [] : [.readTranscript]
    )
    summary.inboxRow = preview.map { InboxRow(activityLine: ActivityLine.cap($0)) }
    return summary
  }
}
