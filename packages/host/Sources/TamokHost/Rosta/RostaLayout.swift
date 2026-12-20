#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Split direction for Rosta CLI pane layouts (`--horizontal` = side by side, `--vertical` = stacked).
enum RostaSplitAxis: String, Codable, Equatable, Sendable {
  case horizontal
  case vertical
}

/// One leaf pane stored inside a persistent Rosta layout.
struct RostaLayoutPane: Codable, Equatable, Sendable {
  let session: String
  let cwd: String?
  let shell: String?
  let command: [String]
  let labels: [String: String]

  init(
    session: String,
    cwd: String? = nil,
    shell: String? = nil,
    command: [String] = [],
    labels: [String: String] = [:]
  ) {
    self.session = session
    self.cwd = cwd
    self.shell = shell
    self.command = command
    self.labels = labels
  }
}

/// Recursive binary split tree for persistent Rosta pane layouts.
indirect enum RostaLayoutNode: Codable, Equatable, Sendable {
  case pane(RostaLayoutPane)
  case split(axis: RostaSplitAxis, ratio: Double, first: RostaLayoutNode, second: RostaLayoutNode)

  struct Rect: Equatable, Sendable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
  }

  /// Flattens panes left-to-right / top-to-bottom.
  var panes: [RostaLayoutPane] {
    switch self {
    case let .pane(pane): [pane]
    case let .split(_, _, first, second): first.panes + second.panes
    }
  }

  /// Builds a balanced split tree from one or more panes along `axis`.
  static func balanced(axis: RostaSplitAxis, panes: [RostaLayoutPane]) -> RostaLayoutNode? {
    guard !panes.isEmpty else { return nil }
    if panes.count == 1 {
      return .pane(panes[0])
    }
    let mid = panes.count / 2
    guard let left = balanced(axis: axis, panes: Array(panes[..<mid])),
          let right = balanced(axis: axis, panes: Array(panes[mid...]))
    else { return nil }
    let ratio = Double(mid) / Double(panes.count)
    return .split(axis: axis, ratio: ratio, first: left, second: right)
  }

  /// Computes non-overlapping cell rectangles leaving a 1-cell border divider between siblings.
  func layout(in rect: Rect) -> [(pane: RostaLayoutPane, rect: Rect)] {
    switch self {
    case let .pane(pane):
      return [(pane, rect)]
    case let .split(axis, rawRatio, first, second):
      let ratio = min(0.85, max(0.15, rawRatio))
      switch axis {
      case .horizontal:
        let usable = max(2, rect.width - 1)
        let firstW = max(1, min(usable - 1, Int((Double(usable) * ratio).rounded())))
        let secondW = max(1, usable - firstW)
        let r1 = Rect(x: rect.x, y: rect.y, width: firstW, height: rect.height)
        let r2 = Rect(x: rect.x + firstW + 1, y: rect.y, width: secondW, height: rect.height)
        return first.layout(in: r1) + second.layout(in: r2)
      case .vertical:
        let usable = max(2, rect.height - 1)
        let firstH = max(1, min(usable - 1, Int((Double(usable) * ratio).rounded())))
        let secondH = max(1, usable - firstH)
        let r1 = Rect(x: rect.x, y: rect.y, width: rect.width, height: firstH)
        let r2 = Rect(x: rect.x, y: rect.y + firstH + 1, width: rect.width, height: secondH)
        return first.layout(in: r1) + second.layout(in: r2)
      }
    }
  }
}

/// On-disk JSON representation of a saved Rosta layout (`<sessionsDir>/.layouts/<name>.json`).
struct RostaLayoutDocument: Codable, Equatable, Sendable {
  let version: Int
  let name: String
  let savedAt: Date
  let root: RostaLayoutNode

  init(version: Int = 1, name: String, savedAt: Date = Date(), root: RostaLayoutNode) {
    self.version = version
    self.name = name
    self.savedAt = savedAt
    self.root = root
  }
}

/// Private, atomic, symlink-refusing persistence for Rosta CLI layouts.
enum RostaLayoutStore {
  static let maxLayoutBytes = 128 * 1024
  static let maxPanes = 16

  static func validateName(_ name: String) throws {
    guard !name.isEmpty, name.count <= 64,
          name.unicodeScalars.allSatisfy({
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
          })
    else {
      throw RostaError("Invalid layout name '\(name)'. Use 1–64 letters, digits, '-' or '_'.")
    }
  }

  static func layoutsDirectory(in sessionsDirectory: String) -> String {
    URL(fileURLWithPath: sessionsDirectory, isDirectory: true)
      .appendingPathComponent(".layouts", isDirectory: true).path
  }

  static func filePath(name: String, in sessionsDirectory: String) throws -> String {
    try validateName(name)
    return URL(fileURLWithPath: layoutsDirectory(in: sessionsDirectory), isDirectory: true)
      .appendingPathComponent("\(name).json").path
  }

  static func save(_ document: RostaLayoutDocument, in sessionsDirectory: String) throws {
    try validateName(document.name)
    guard (1 ... maxPanes).contains(document.root.panes.count) else {
      throw RostaError("A layout must contain between 1 and \(maxPanes) panes.")
    }
    let dir = layoutsDirectory(in: sessionsDirectory)
    try RostaCreate.ensurePrivateDirectory(sessionsDirectory)
    try RostaCreate.ensurePrivateDirectory(dir)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(document)
    guard data.count <= maxLayoutBytes else { throw RostaError("Layout exceeds size limit.") }
    try RostaMetadata.writePrivateFile(data, in: dir, file: "\(document.name).json")
  }

  static func load(name: String, in sessionsDirectory: String) throws -> RostaLayoutDocument {
    try validateName(name)
    let path = try filePath(name: name, in: sessionsDirectory)
    let data = try readPrivateFile(path, maxBytes: maxLayoutBytes)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let doc = try? decoder.decode(RostaLayoutDocument.self, from: data) else {
      throw RostaError("Layout '\(name)' is unreadable or corrupted.")
    }
    return doc
  }

  static func list(in sessionsDirectory: String) throws -> [RostaLayoutDocument] {
    let dir = layoutsDirectory(in: sessionsDirectory)
    guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
    var docs: [RostaLayoutDocument] = []
    for entry in entries.sorted() where entry.hasSuffix(".json") {
      let name = String(entry.dropLast(5))
      if let doc = try? load(name: name, in: sessionsDirectory) {
        docs.append(doc)
      }
    }
    return docs.sorted { $0.name < $1.name }
  }

  static func remove(name: String, in sessionsDirectory: String) throws {
    let path = try filePath(name: name, in: sessionsDirectory)
    var info = stat()
    guard lstat(path, &info) == 0 else {
      throw RostaError("Layout '\(name)' not found.")
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
      throw RostaError("Refusing to remove non-regular layout file '\(name)'.")
    }
    guard unlink(path) == 0 else {
      throw RostaError("Could not remove layout '\(name)'.")
    }
  }

  private static func readPrivateFile(_ path: String, maxBytes: Int) throws -> Data {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw RostaError("Layout file not found.") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid() else {
      throw RostaError("Layout file has invalid type or ownership.")
    }
    guard let data = try handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else {
      throw RostaError("Layout file exceeds size limit.")
    }
    return data
  }
}

/// Parsed subcommands for `rosta layout` and `rosta split`.
extension RostaCommandLine {
  enum LayoutSubcommand: Equatable {
    case save(name: String, axis: RostaSplitAxis, sessions: [String])
    case restore(name: String, attach: Bool)
    case list(json: Bool)
    case show(name: String)
    case remove(name: String)
  }

  struct SplitOptions: Equatable {
    let axis: RostaSplitAxis
    let sessions: [String]
    let layoutName: String?
    let saveAs: String?
  }

  static func parseLayoutCommand(_ args: [String]) throws -> ParsedCommand {
    guard let sub = args.first else {
      throw UsageError(message: "layout requires save|restore|ls|show|rm.")
    }
    let rest = Array(args.dropFirst())
    switch sub {
    case "save":
      return try parseLayoutSave(rest)
    case "restore":
      return try parseLayoutRestore(rest)
    case "ls", "list":
      guard rest.isEmpty || rest == ["--json"] else {
        throw UsageError(message: "layout ls accepts only optional --json.")
      }
      return .layout(.list(json: rest == ["--json"]))
    case "show":
      guard rest.count == 1 else { throw UsageError(message: "layout show requires <name>.") }
      return .layout(.show(name: rest[0]))
    case "rm", "remove", "delete":
      guard rest.count == 1 else { throw UsageError(message: "layout rm requires <name>.") }
      return .layout(.remove(name: rest[0]))
    default:
      throw UsageError(message: "unknown layout subcommand '\(sub)'.")
    }
  }

  private static func parseLayoutSave(_ args: [String]) throws -> ParsedCommand {
    var axis: RostaSplitAxis = .horizontal
    var positional: [String] = []
    for arg in args {
      if arg == "--horizontal" || arg == "-H" {
        axis = .horizontal
      } else if arg == "--vertical" || arg == "-V" {
        axis = .vertical
      } else if arg.hasPrefix("-") {
        throw UsageError(message: "unknown option for layout save: '\(arg)'.")
      } else {
        positional.append(arg)
      }
    }
    guard let name = positional.first else {
      throw UsageError(message: "layout save requires <name> [session...].")
    }
    return .layout(.save(name: name, axis: axis, sessions: Array(positional.dropFirst())))
  }

  private static func parseLayoutRestore(_ args: [String]) throws -> ParsedCommand {
    var attach = false
    var name: String?
    for arg in args {
      if arg == "--attach" || arg == "-a" {
        attach = true
      } else if arg.hasPrefix("-") {
        throw UsageError(message: "unknown option for layout restore: '\(arg)'.")
      } else if name == nil {
        name = arg
      } else {
        throw UsageError(message: "unexpected argument for layout restore: '\(arg)'.")
      }
    }
    guard let name else { throw UsageError(message: "layout restore requires <name> [--attach].") }
    return .layout(.restore(name: name, attach: attach))
  }

  static func parseSplitCommand(_ args: [String]) throws -> ParsedCommand {
    var axis: RostaSplitAxis = .horizontal
    var layoutName: String?
    var saveAs: String?
    var sessions: [String] = []
    var i = 0
    while i < args.count {
      let arg = args[i]
      if arg == "--horizontal" || arg == "-H" {
        axis = .horizontal
      } else if arg == "--vertical" || arg == "-V" {
        axis = .vertical
      } else if arg == "--layout" || arg == "-l" {
        guard i + 1 < args.count else { throw UsageError(message: "--layout requires <name>.") }
        layoutName = args[i + 1]
        i += 2
        continue
      } else if arg == "--save" {
        guard i + 1 < args.count else { throw UsageError(message: "--save requires <name>.") }
        saveAs = args[i + 1]
        i += 2
        continue
      } else if arg.hasPrefix("-") {
        throw UsageError(message: "unknown option for split: '\(arg)'.")
      } else {
        sessions.append(arg)
      }
      i += 1
    }
    guard layoutName != nil || sessions.count >= 2 else {
      throw UsageError(message: "split requires --layout <name> or at least two <session> names.")
    }
    return .split(SplitOptions(axis: axis, sessions: sessions, layoutName: layoutName, saveAs: saveAs))
  }
}
