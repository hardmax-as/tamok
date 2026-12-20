import Foundation

/// A local file a transcript entry names (TAM-25): a Markdown image link, an absolute or `~/` path, or a path
/// relative to the session's worktree, with an extension the chat can preview. Only the path is taken from the
/// text; the host decides whether it may be read, and nothing found here is opened or followed on the phone.
public nonisolated struct FileReference: Equatable, Hashable, Sendable, Identifiable {
  public enum Kind: Equatable, Hashable, Sendable {
    case image
    case document
  }

  public var path: String
  public var kind: Kind

  public var id: String {
    path
  }

  /// The last path component, for chips.
  public var name: String {
    if path.hasPrefix("image:") {
      return "Tool image"
    }
    return path.split(separator: "/").last.map(String.init) ?? path
  }

  public init(path: String, kind: Kind) {
    self.path = path
    self.kind = kind
  }
}

public nonisolated enum FileReferences {
  public static let maxPerEntry = 4
  static let imageExtensions = ["png", "jpg", "jpeg", "gif", "webp", "heic"]
  static let documentExtensions = ["pdf", "md", "markdown", "txt", "log", "json", "csv", "yaml", "yml"]

  private static let extensions = (imageExtensions + documentExtensions).joined(separator: "|")
  private static let segment = #"\.?[\p{L}\p{N}_@+\-](?:[\p{L}\p{N}_.@+\-]|\\ )*"#
  /// `![alt](path)`; links with a scheme are skipped below.
  private static let markdownImage = try? NSRegularExpression(pattern: #"!\[[^\]\n]{0,200}\]\(([^)\s]{1,1024})\)"#)
  /// Quoted or backtick-wrapped paths (`"..."`, `'...'`, `` `...` ``), which may contain spaces and Unicode.
  private static let quotedPath = try? NSRegularExpression(
    pattern: #"(?:"((?:~/|/)[^"\n]{1,1024}\.(?:\#(extensions)))""#
      + #"|'((?:~/|/)[^'\n]{1,1024}\.(?:\#(extensions)))'"#
      + #"|`((?:~/|/|\./|\.\./)?[^`\n]{1,1024}\.(?:\#(extensions)))`)"#,
    options: [.caseInsensitive]
  )
  /// `/abs/path.png`, `~/x/y.md`, `docs/a.png`, `Søknad/rapport.pdf`; not inside URLs or longer words.
  private static let plainPath = try? NSRegularExpression(
    pattern: #"(?<![\p{L}\p{N}_.~/:\-])((?:~/|/|\./|\.\./)?"#
      + #"(?:\#(segment)/){0,40}\#(segment)\.(?:\#(extensions)))(?![\p{L}\p{N}_/\-])"#,
    options: [.caseInsensitive]
  )

  /// The previewable files `text` names, in order of appearance, without duplicates, at most `maxPerEntry`.
  public static func scan(_ text: String) -> [FileReference] {
    let text = String(text.prefix(WireLimits.maxTextCharacters))
    let range = NSRange(text.startIndex..., in: text)
    var found: [(Int, String)] = []
    var quoted: [NSRange] = []
    for match in quotedPath?.matches(in: text, range: range) ?? [] {
      let capture = (1 ... 3).lazy
        .map { match.range(at: $0) }
        .first { $0.location != NSNotFound }
      if let capture, let raw = Range(capture, in: text).map({ String(text[$0]) }), !raw.contains("://") {
        let cleaned = unescapeSpaces(raw)
        found.append((match.range.location, cleaned))
        quoted.append(match.range)
      }
    }
    for match in markdownImage?.matches(in: text, range: range) ?? [] {
      if let path = Range(match.range(at: 1), in: text).map({ String(text[$0]) }), !path.contains(":") {
        found.append((match.range.location, path))
      }
    }
    // A plain match inside a quoted or backtick-wrapped path is a piece of it, not a path of its own.
    for match in plainPath?.matches(in: text, range: range) ?? []
      where !quoted.contains(where: { NSIntersectionRange($0, match.range).length > 0 })
    {
      if let raw = Range(match.range(at: 1), in: text).map({ String(text[$0]) }) {
        found.append((match.range.location, unescapeSpaces(raw)))
      }
    }
    var seen = Set<String>()
    var references: [FileReference] = []
    for (_, path) in found.sorted(by: { $0.0 < $1.0 }) where seen.insert(path).inserted {
      guard let kind = kind(of: path) else { continue }
      references.append(FileReference(path: path, kind: kind))
      if references.count == maxPerEntry {
        break
      }
    }
    return references
  }

  private static func unescapeSpaces(_ path: String) -> String {
    path.replacingOccurrences(of: "\\ ", with: " ")
  }

  public static func kind(of path: String) -> FileReference.Kind? {
    let ext = (path as NSString).pathExtension.lowercased()
    if imageExtensions.contains(ext) {
      return .image
    }
    return documentExtensions.contains(ext) ? .document : nil
  }
}

public extension FileReferences {
  /// The composer appends one quoted or unquoted path per line. Consume only that trailing run.
  static func sentAttachments(in text: String) -> (caption: String, files: [FileReference]) {
    var lines = text.components(separatedBy: "\n")
    while lines.last?.isEmpty == true {
      lines.removeLast()
    }
    var files: [FileReference] = []
    while let line = lines.last, files.count < WireLimits.maxAttachmentsPerMessage {
      let path = line.hasPrefix("\"") && line.hasSuffix("\"") ? String(line.dropFirst().dropLast()) : line
      let parts = path.split(separator: "/")
      guard path.hasPrefix("/") || path.hasPrefix("~/"), parts.count >= 3,
            parts[parts.count - 3] == "attachments",
            path.contains("/Tamok/attachments/") || parts.last?.firstMatch(of: /^\d{8}-\d{6}-/) != nil else { break }
      files.append(FileReference(path: path, kind: kind(of: path) ?? .document))
      lines.removeLast()
    }
    return (files.isEmpty ? text : lines.joined(separator: "\n"), files.reversed())
  }

  static func references(in entry: TranscriptEntry) -> [FileReference] {
    let sent = entry.role == .user ? sentAttachments(in: entry.text) : (caption: entry.text, files: [])
    var seen = Set<String>()
    let output = entry.toolResult?.output.map(scan) ?? []
    let inputs = entry.toolFilePaths?.map { FileReference(path: $0, kind: kind(of: $0) ?? .document) }
    return (sent.files + (inputs ?? scan(sent.caption)) + output).filter { seen.insert($0.path).inserted }
  }
}
