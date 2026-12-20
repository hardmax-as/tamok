import Foundation
import TamokProtocol

/// Read-only, bounded enumeration of agent conversation metadata. No contents are executed or logged.
public actor RecentConversations {
  public typealias OpenCodeSessionReader = @Sendable (String) async -> [RecentConversation]
  private let claude: URL
  private let codex: URL
  private let pi: @Sendable () -> PiSessionDirectory?
  private let opencode: OpenCodeSessionReader

  public init(
    claude: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude"),
    codex: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex")
  ) {
    self.claude = Self.archiveURL(claude)
    self.codex = Self.archiveURL(codex)
    pi = { PiSessionDirectory.configured() }
    opencode = Self.liveOpenCodeConversations
  }

  init(
    claude: URL,
    codex: URL,
    pi: @escaping @Sendable () -> PiSessionDirectory? = { nil },
    opencode: @escaping OpenCodeSessionReader = { _ in [] }
  ) {
    self.claude = Self.archiveURL(claude)
    self.codex = Self.archiveURL(codex)
    self.pi = pi
    self.opencode = opencode
  }

  private static func archiveURL(_ archive: URL) -> URL {
    // Match the file enumerator's physical home path while preserving the archive component for openat.
    let home = archive.deletingLastPathComponent()
    guard let path = FileAccessPolicy.realPath(home.path) else { return archive }
    return URL(filePath: path, directoryHint: .isDirectory).appending(path: archive.lastPathComponent)
  }

  public func list(path: String) async -> [RecentConversation] {
    let deadline = ContinuousClock.now + .seconds(2)
    var found: [RecentConversation] = []
    for (base, agent) in [
      (claude.appending(path: "projects"), StartAgent.claude),
      (codex.appending(path: "sessions"), .codex),
    ] {
      let home = base.deletingLastPathComponent().deletingLastPathComponent()
      for file in Self.files(base, deadline: deadline) {
        guard ContinuousClock.now < deadline else { break }
        // Foundation can return the symlink destination's URL even when enumerating through the archive.
        guard FileAccessPolicy.isInside(file.path, base.path) else { continue }
        let item = BoundedFile.open(beneath: home, file: file) { read($0, agent: agent, path: path) }
        if let item {
          found.append(item)
        }
      }
    }
    found.append(contentsOf: readPiConversations(path: path, deadline: deadline))
    await found.append(contentsOf: opencode(path))
    var seen: Set<String> = []
    return Array(found.sorted { $0.updatedAt > $1.updatedAt }.filter {
      seen.insert($0.agent.rawValue + ":" + $0.id).inserted
    }.prefix(WireLimits.maxRecentConversations))
  }

  static func files(
    _ root: URL,
    deadline: ContinuousClock.Instant? = nil,
    limit: Int = 256,
    accepting: (URL, Int) -> Bool = { _, _ in true }
  ) -> [URL] {
    guard let enumerator = FileManager.default.enumerator(
      at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey],
      options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else { return [] }
    var files: [(URL, Date)] = []
    var visits = 0
    while let file = enumerator.nextObject() as? URL, visits < 10000 {
      if let deadline, ContinuousClock.now >= deadline {
        break
      }
      visits += 1
      guard let values = try? file.resourceValues(forKeys: [
        .isRegularFileKey,
        .isSymbolicLinkKey,
        .contentModificationDateKey,
      ]) else { continue }
      if values.isSymbolicLink == true || file.lastPathComponent == "subagents" {
        enumerator.skipDescendants()
        continue
      }
      if values.isRegularFile == true, file.pathExtension == "jsonl", accepting(file, enumerator.level) {
        files.append((file, values.contentModificationDate ?? .distantPast))
      }
    }
    return files.sorted { $0.1 == $1.1 ? $0.0.path < $1.0.path : $0.1 > $1.1 }.prefix(limit).map(\.0)
  }

  private func read(_ file: BoundedFile.Opened, agent: StartAgent, path: String) -> RecentConversation? {
    guard let head = file.read(from: 0, count: 512 * 1024) else { return nil }
    let objects = JSONLines.objects(head, maxLineBytes: 512 * 1024)
    let meta: [String: Any]? = if agent == .codex {
      objects.first { $0["type"] as? String == "session_meta" }?["payload"] as? [String: Any]
    } else {
      objects.first { $0["cwd"] as? String == path && $0["sessionId"] is String }
    }
    guard let meta, meta["cwd"] as? String == path,
          let id = meta[agent == .claude ? "sessionId" : "id"] as? String, UUID(uuidString: id) != nil,
          (meta["source"] as? [String: Any])?["subagent"] == nil
    else { return nil }
    let tail = file.tail(maxBytes: 16 * 1024) ?? Data()
    let lines = JSONLines.objects(tail, maxLineBytes: 16 * 1024)
    let title = lines.reversed().compactMap { ($0["customTitle"] ?? $0["aiTitle"] ?? $0["title"]) as? String }.first
    let fallback = agent == .claude ? "Claude conversation" : "Codex conversation"
    let clean = (title ?? fallback).unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
    return RecentConversation(
      id: id,
      agent: agent,
      title: String(String.UnicodeScalarView(clean)).oneLine(limit: 120),
      updatedAt: file.stat.modified
    )
  }

  private func readPiConversations(path: String, deadline: ContinuousClock.Instant) -> [RecentConversation] {
    guard let directory = pi(), directory.exists else { return [] }
    var results: [RecentConversation] = []
    for file in directory.files(until: deadline) {
      guard ContinuousClock.now < deadline else { break }
      guard let opened = PiSessionFile(file),
            let head = opened.read(headerOnly: true, until: deadline),
            let header = PiHistory.Header.read(head),
            header.cwd == path,
            UUID(uuidString: header.id) != nil
      else { continue }
      let updatedAt = Date(timeIntervalSince1970: Double(opened.stamp.seconds))
      let fallback = "Pi conversation · \(header.id.prefix(8))"
      results.append(RecentConversation(
        id: header.id,
        agent: .pi,
        title: fallback,
        updatedAt: updatedAt
      ))
    }
    return results
  }

  private static func liveOpenCodeConversations(path: String) async -> [RecentConversation] {
    guard let service = OpenCodeService.current(),
          let bytes = try? await service.read("/api/session?limit=50&order=desc&archived=false"),
          let page = try? JSONDecoder().decode(OpenCodeRecords.Page<OpenCodeRecords.Session>.self, from: bytes)
    else { return [] }
    let target = FileAccessPolicy.realPath(path) ?? path
    return page.data.prefix(50).compactMap { session in
      guard OpenCodeRecords.validID(session.id, prefix: "ses"),
            !service.credentials.containsSecret(session.id) else { return nil }
      let sessionDir = FileAccessPolicy.realPath(session.location.directory) ?? session.location.directory
      guard sessionDir == target else { return nil }
      let rawTitle = session.title ?? "OpenCode conversation"
      let clean = service.credentials.redact(rawTitle).unicodeScalars
        .filter { $0.value >= 0x20 && $0.value != 0x7F }
      let updatedMs = max(session.time.updated, session.time.busy ?? 0, session.time.idle ?? 0)
      return RecentConversation(
        id: session.id,
        agent: .opencode,
        title: String(String.UnicodeScalarView(clean)).oneLine(limit: 120),
        updatedAt: Date(timeIntervalSince1970: Double(updatedMs) / 1000)
      )
    }
  }

  /// A regular file opened without following symlinks. `read(upToCount:)` also caps a concurrently growing file.
  static func readBytes(_ file: URL, limit: Int, tail: Bool) -> Data? {
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
    let offset = tail ? max(0, info.st_size - off_t(limit)) : 0
    do {
      try handle.seek(toOffset: UInt64(offset))
      guard var data = try handle.read(upToCount: limit) else { return nil }
      if offset > 0,
         let newline = data.firstIndex(of: 10)
      {
        data = Data(data.suffix(from: data.index(after: newline)))
      }
      return data
    } catch { return nil }
  }
}
