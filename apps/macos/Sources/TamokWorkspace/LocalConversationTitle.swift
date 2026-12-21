import Darwin
import Foundation
import TamokClient

nonisolated enum LocalConversationTitle {
  static func fallbackLabel(for agent: AgentIdentity.Mark) -> String? {
    switch agent {
    case .claude: "Claude"
    case .codex: "Codex"
    case .gemini: "Gemini"
    case .opencode: "OpenCode"
    case .pi: "Pi"
    case .kimi: "Kimi"
    case .shell, .other: nil
    }
  }

  static func clean(_ value: String?) -> String? {
    guard let value, value.utf8.count <= 4096,
          !value.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ||
              $0.properties.generalCategory == .format
          }) else { return nil }
    let text = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    let generic = Set([
      "terminal",
      "claude",
      "claude code",
      "codex",
      "openai codex",
      "codex cli",
      "gemini",
      "gemini cli",
      "antigravity",
      "antigravity cli",
      "agy",
      "opencode",
      "opencode cli",
      "pi",
      "pi coding agent",
      "pi cli",
      "kimi",
      "kimi code",
      "kimi code cli",
      "new session",
      "new conversation",
      "new thread",
      "new tab",
      "new chat",
      "untitled",
      "claude code cli",
      "openai codex cli",
      "idle",
      "working",
      "thinking",
      "bash",
      "zsh",
      "fish",
    ])
    guard !words.isEmpty, !generic.contains(words), UUID(uuidString: text) == nil, !text.hasPrefix("/"),
          !text.hasPrefix("~/") else { return nil }
    return String(text.prefix(120))
  }

  static func terminal(_ value: String, directory: String?) -> String? {
    var candidate = value
    if let directory {
      let suffix = " | " + directory
      if candidate.hasSuffix(suffix) {
        candidate.removeLast(suffix.count)
      }
      if candidate == directory {
        return nil
      }
    }
    return clean(candidate)
  }

  private struct ClaudeSession: Decodable {
    let pid: Int32
    let sessionId: UUID
    let startedAt: Double
    let cwd: String
    let name: String?
    let kind: String?
  }

  /// Only a regular file, with a cap on both I/O and JSON input. Never follow a terminal-provided path.
  private static func read(_ url: URL, tail: Bool = false, head: Bool = false, maxBytes: Int? = nil) -> Data? {
    let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else { return nil }
    let limit = maxBytes ?? (tail ? 256 * 1024 : 64 * 1024)
    let offset: off_t = head ? 0 : max(0, info.st_size - off_t(limit))
    guard tail || head || offset == 0 else { return nil }
    let readLength = min(limit, Int(info.st_size - offset))
    guard readLength > 0 else { return nil }
    var data = Data(count: readLength)
    let size = data.count
    let count = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, size, offset) }
    guard count == size else { return nil }
    if tail, offset > 0 {
      guard let newline = data.firstIndex(of: 10) else { return nil }
      data.removeSubrange(...newline)
    } else if head, info.st_size > off_t(limit), let newline = data.lastIndex(of: 10) {
      data.removeSubrange(newline...)
    }
    return data
  }

  @concurrent static func metadata(
    for job: LocalTitleProcess,
    home: URL,
    environment: [String: String]
  ) async -> String? {
    if job.agent == .claude || ["claude", "node"].contains(job.executable),
       let title = claudeMetadata(for: job, home: home, environment: environment)
    {
      return title
    }
    if job.agent == .gemini {
      return geminiMetadata(for: job, home: home)
    }
    return nil
  }

  private static func claudeMetadata(
    for job: LocalTitleProcess,
    home: URL,
    environment: [String: String]
  ) -> String? {
    let base = environment["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0) } ?? home.appending(path: ".claude")
    guard let data = read(base.appending(path: "sessions/\(job.pid).json")),
          let session = try? JSONDecoder().decode(ClaudeSession.self, from: data),
          session.pid == job.pid, session.kind == nil || session.kind == "interactive",
          session.startedAt / 1000 >= job.started - 0.001, session.startedAt / 1000 <= Date().timeIntervalSince1970
    else { return nil }
    let slug = session.cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
    let id = session.sessionId.uuidString.lowercased()
    let transcript = base.appending(path: "projects").appending(component: String(slug))
      .appending(path: id + ".jsonl")
    return read(transcript, tail: true).flatMap { claudeTitle(in: $0, id: session.sessionId) }
      ?? read(transcript, head: true, maxBytes: 64 * 1024).flatMap { claudeTitle(in: $0, id: session.sessionId) }
      ?? clean(session.name)
  }

  private static func geminiMetadata(for job: LocalTitleProcess, home: URL) -> String? {
    let base = home.appending(path: ".gemini/antigravity-cli")
    let openID = LocalCommand.read(
      "/usr/sbin/lsof", ["-nP", "-a", "-p", "\(job.pid)", "-d", "0-2147483647", "-F0pftan"]
    ).flatMap { geminiOpenConversationID(in: $0, baseDirectory: base) }
    guard let conversationID = openID ?? job.resumedGeminiID,
          let data = read(base.appending(path: "cache/conversation_metadata.json"), maxBytes: 2 * 1024 * 1024)
    else { return nil }
    return geminiTitle(for: conversationID, metadata: data)
  }

  private struct GeminiOpenScan {
    let prefixes: [String]
    var writable = false
    var fileType = ""
    var presence: Set<String> = []
    var fallback: Set<String> = []

    mutating func consume(tag: UInt8, value: String) {
      switch tag {
      case UInt8(ascii: "f"):
        writable = false
        fileType = ""
      case UInt8(ascii: "a"):
        writable = value == "u" || value == "w"
      case UInt8(ascii: "t"):
        fileType = value
      case UInt8(ascii: "n"):
        guard let prefix = prefixes.first(where: { value.hasPrefix($0) }) else { return }
        let relative = value.dropFirst(prefix.count)
        if let lockID = LocalConversationTitle.geminiPresenceLockID(relative, writable: writable, fileType: fileType) {
          presence.insert(lockID)
        } else if let id = LocalConversationTitle.geminiFallbackID(relative, writable: writable, fileType: fileType) {
          fallback.insert(id)
        }
      default:
        break
      }
    }
  }

  /// Extracts a single unambiguous Antigravity conversation UUID held open by the process (`presence/<uuid>.lock`,
  /// falling back to `conversations/<uuid>.db` or `brain/<uuid>`).
  static func geminiOpenConversationID(in lsofOutput: Data, baseDirectory: URL) -> String? {
    var scan = GeminiOpenScan(prefixes: geminiBasePrefixes(for: baseDirectory))
    for rawField in lsofOutput.split(separator: 0) {
      let field = rawField.drop(while: { $0 == 10 })
      guard let tag = field.first, let value = String(bytes: field.dropFirst(), encoding: .utf8) else { continue }
      scan.consume(tag: tag, value: value)
    }
    if scan.presence.count == 1 {
      return scan.presence.first
    }
    return scan.presence.isEmpty && scan.fallback.count == 1 ? scan.fallback.first : nil
  }

  private static func geminiBasePrefixes(for directory: URL) -> [String] {
    let raw = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"
    let resolved = directory.resolvingSymlinksInPath().path
    let canonical = resolved.hasSuffix("/") ? resolved : resolved + "/"
    return raw == canonical ? [raw] : [raw, canonical]
  }

  private static func geminiPresenceLockID(_ relative: Substring, writable: Bool, fileType: String) -> String? {
    guard writable, fileType == "REG", relative.hasPrefix("presence/"), relative.hasSuffix(".lock") else { return nil }
    let name = relative.dropFirst("presence/".count).dropLast(".lock".count)
    guard !name.contains("/"), let uuid = UUID(uuidString: String(name)) else { return nil }
    return uuid.uuidString.lowercased()
  }

  private static func geminiFallbackID(_ relative: Substring, writable: Bool, fileType: String) -> String? {
    if writable, fileType == "REG", relative.hasPrefix("conversations/"), relative.hasSuffix(".db") {
      let name = relative.dropFirst("conversations/".count).dropLast(".db".count)
      if !name.contains("/"), let uuid = UUID(uuidString: String(name)) {
        return uuid.uuidString.lowercased()
      }
    }
    if relative.hasPrefix("brain/") {
      let component = relative.dropFirst("brain/".count).split(separator: "/", maxSplits: 1).first.map(String.init)
      if let component, let uuid = UUID(uuidString: component) {
        return uuid.uuidString.lowercased()
      }
    }
    return nil
  }

  static func geminiTitle(for conversationID: String, metadata data: Data) -> String? {
    let target = conversationID.lowercased()
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let conversations = root["conversations"] as? [String: Any] else { return nil }
    for (key, value) in conversations where key.lowercased() == target {
      guard let entry = value as? [String: Any],
            let summary = entry["summary"] as? [String: Any] else { return nil }
      return clean(summary["Title"] as? String)
    }
    return nil
  }

  static func claudeTitle(in tail: Data, id: UUID) -> String? {
    var custom: String?
    var generated: String?
    for line in tail.split(separator: 10) where line.range(of: Data("-title\"".utf8)) != nil {
      guard let row = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
            (row["sessionId"] as? String).flatMap(UUID.init(uuidString:)) == id else { continue }
      if row["type"] as? String == "custom-title" {
        custom = clean(row["customTitle"] as? String)
      }
      if row["type"] as? String == "ai-title" {
        generated = clean(row["aiTitle"] as? String)
      }
    }
    return custom ?? generated
  }
}
