import Foundation

/// Pure parsers for Git porcelain status, name-status, numstat, and unified diffs.
nonisolated enum WorktreeDiffParser {
  struct NumstatEntry: Equatable, Sendable {
    let additions: Int?
    let deletions: Int?
    let isBinary: Bool
  }

  /// Parses `git status --porcelain=v1 -z --untracked-files=all`.
  static func parsePorcelainStatus(_ data: Data, maxRecords: Int = 5000) -> [WorktreeDiffFile] {
    let records = data.split(separator: 0, omittingEmptySubsequences: false)
    var files: [WorktreeDiffFile] = []
    var index = 0
    while index < records.count, files.count < maxRecords {
      let raw = records[index]
      index += 1
      guard raw.count >= 4 else { continue }
      let entry = WorktreeDiffScrubber.decodeUTF8Lossy(raw)
      let prefix = Array(entry.prefix(3))
      guard prefix.count == 3, prefix[2] == " " else { continue }
      let x = prefix[0]
      let y = prefix[1]
      var originalPath: String?
      if x == "R" || x == "C" || y == "R" || y == "C", index < records.count {
        originalPath = WorktreeDiffScrubber.decodeUTF8Lossy(records[index])
        index += 1
      }
      if x == "!", y == "!" {
        continue
      }
      var path = String(entry.dropFirst(3))
      while path.hasSuffix("/") {
        path.removeLast()
      }
      guard WorktreeDiffScrubber.isSafeRelativePath(path),
            let status = statusForPorcelain(index: x, worktree: y)
      else { continue }
      let safeOriginal = originalPath.flatMap { WorktreeDiffScrubber.isSafeRelativePath($0) ? $0 : nil }
      files.append(WorktreeDiffFile(
        path: path,
        displayPath: WorktreeDiffScrubber.scrubSingleLine(path),
        originalPath: safeOriginal,
        displayOriginalPath: safeOriginal.map { WorktreeDiffScrubber.scrubSingleLine($0) },
        status: status,
        additions: nil,
        deletions: nil,
        isStaged: x != " " && x != "?",
        isUnstaged: y != " ",
        isBinary: false
      ))
    }
    return files
  }

  /// Parses `git diff --name-status -z -M`.
  static func parseNameStatus(_ data: Data, maxRecords: Int = 5000) -> [WorktreeDiffFile] {
    let records = data.split(separator: 0, omittingEmptySubsequences: false)
      .map { WorktreeDiffScrubber.decodeUTF8Lossy($0) }
    var files: [WorktreeDiffFile] = []
    var index = 0
    while index + 1 < records.count, files.count < maxRecords {
      guard let letter = records[index].first else {
        index += 1
        continue
      }
      if letter == "R" || letter == "C", index + 2 < records.count {
        let oldPath = records[index + 1]
        let newPath = records[index + 2]
        index += 3
        guard WorktreeDiffScrubber.isSafeRelativePath(newPath) else { continue }
        let safeOld = WorktreeDiffScrubber.isSafeRelativePath(oldPath) ? oldPath : nil
        files.append(WorktreeDiffFile(
          path: newPath,
          displayPath: WorktreeDiffScrubber.scrubSingleLine(newPath),
          originalPath: safeOld,
          displayOriginalPath: safeOld.map { WorktreeDiffScrubber.scrubSingleLine($0) },
          status: letter == "R" ? .renamed : .added,
          additions: nil, deletions: nil, isStaged: false, isUnstaged: false, isBinary: false
        ))
      } else {
        let path = records[index + 1]
        index += 2
        guard WorktreeDiffScrubber.isSafeRelativePath(path) else { continue }
        files.append(WorktreeDiffFile(
          path: path,
          displayPath: WorktreeDiffScrubber.scrubSingleLine(path),
          originalPath: nil, displayOriginalPath: nil,
          status: statusForNameStatus(letter),
          additions: nil, deletions: nil, isStaged: false, isUnstaged: false, isBinary: false
        ))
      }
    }
    return files
  }

  /// Parses `git diff --numstat -z -M` into per-path addition/deletion counts and binary flags.
  static func parseNumstat(_ data: Data, maxRecords: Int = 5000) -> [String: NumstatEntry] {
    let records = data.split(separator: 0, omittingEmptySubsequences: false)
      .map { WorktreeDiffScrubber.decodeUTF8Lossy($0) }
    var result: [String: NumstatEntry] = [:]
    var index = 0
    while index < records.count, result.count < maxRecords {
      let fields = records[index].split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
      index += 1
      guard fields.count == 3 else { continue }
      var path = String(fields[2])
      if path.isEmpty, index + 1 < records.count {
        path = records[index + 1]
        index += 2
      }
      guard !path.isEmpty else { continue }
      if fields[0] == "-", fields[1] == "-" {
        result[path] = NumstatEntry(additions: nil, deletions: nil, isBinary: true)
      } else if let added = Int(fields[0]), let removed = Int(fields[1]) {
        result[path] = NumstatEntry(additions: added, deletions: removed, isBinary: false)
      }
    }
    return result
  }

  /// Parses unified diff text into scrubbed rows with accurate old/new line numbers and bounds.
  static func parseUnifiedDiff(
    _ text: String,
    limits: WorktreeDiffLimits = .default,
    wasByteTruncated: Bool = false
  ) -> WorktreeParsedDiff {
    var state = UnifiedParserState(limits: limits)
    let rawLines = text.split(separator: "\n", omittingEmptySubsequences: false)
    for (idx, raw) in rawLines.enumerated() {
      if idx == rawLines.count - 1, raw.isEmpty {
        break
      }
      if state.lines.count >= limits.maxDiffLines {
        state.lineTruncated = true
        break
      }
      let line = raw.hasSuffix("\r") ? raw.dropLast() : raw
      state.consume(line)
    }
    state.finalizePureRenameIfNeeded()
    let truncated = wasByteTruncated || state.lineTruncated
    let notice = truncationNotice(
      lineCount: state.lines.count,
      limits: limits,
      wasByteTruncated: wasByteTruncated,
      wasLineTruncated: state.lineTruncated
    )
    return WorktreeParsedDiff(
      lines: state.lines,
      truncated: truncated,
      truncationNotice: notice,
      isBinary: state.isBinary,
      isSymlink: state.isSymlink,
      symlinkTarget: state.symlinkTarget,
      oldSymlinkTarget: state.oldSymlinkTarget
    )
  }

  private static func truncationNotice(
    lineCount: Int, limits: WorktreeDiffLimits, wasByteTruncated: Bool, wasLineTruncated: Bool
  ) -> String? {
    if wasLineTruncated {
      return "Showing first \(lineCount) lines (capped at \(limits.maxDiffLines) lines)."
    }
    if wasByteTruncated {
      let bytes = WorkspaceLocale.fileBytes(Int64(limits.maxDiffBytes))
      return "Showing first \(lineCount) lines (capped at \(bytes))."
    }
    return nil
  }

  private static func statusForPorcelain(index x: Character, worktree y: Character) -> WorktreeDiffStatus? {
    if x == "?", y == "?" {
      return .untracked
    }
    if x == "R" || y == "R" {
      return .renamed
    }
    if x == "D" || y == "D" {
      return .deleted
    }
    if x == "A" || y == "A" || x == "C" || y == "C" {
      return .added
    }
    if x == "M" || y == "M" || x == "T" || y == "T" || x == "U" || y == "U" {
      return .modified
    }
    return nil
  }

  private static func statusForNameStatus(_ letter: Character) -> WorktreeDiffStatus {
    switch letter {
    case "A": .added
    case "D": .deleted
    case "R": .renamed
    default: .modified
    }
  }
}

private nonisolated struct UnifiedParserState {
  let limits: WorktreeDiffLimits
  var lines: [WorktreeDiffLine] = []
  var oldLine = 0
  var newLine = 0
  var inHunk = false
  var isBinary = false
  var isSymlink = false
  var symlinkTarget: String?
  var oldSymlinkTarget: String?
  var renamedFrom: String?
  var lineTruncated = false

  mutating func finalizePureRenameIfNeeded() {
    guard lines.isEmpty, !isBinary, !isSymlink, let renamedFrom else { return }
    append(kind: .meta, text: "Renamed from \(renamedFrom) with no content changes.")
  }

  mutating func consume(_ line: Substring) {
    if line.hasPrefix("@@") {
      (oldLine, newLine) = Self.hunkStarts(line)
      inHunk = true
      append(kind: .hunk, text: WorktreeDiffScrubber.scrubDiffLine(String(line), limit: limits.maxLineCharacters))
      return
    }
    if inHunk {
      consumeHunkLine(line)
    } else {
      consumeHeaderLine(line)
    }
  }

  private mutating func consumeHeaderLine(_ line: Substring) {
    if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") {
      isBinary = true
    }
    if line.hasPrefix("rename from ") {
      renamedFrom = WorktreeDiffScrubber.scrubSingleLine(String(line.dropFirst("rename from ".count)))
    }
    if line == "new file mode 120000" || line == "deleted file mode 120000"
      || line == "old mode 120000" || line == "new mode 120000"
      || (line.hasPrefix("index ") && line.hasSuffix(" 120000"))
    {
      isSymlink = true
    }
  }

  private mutating func consumeHunkLine(_ line: Substring) {
    switch line.first {
    case "+":
      let scrubbed = WorktreeDiffScrubber.scrubDiffLine(String(line.dropFirst()), limit: limits.maxLineCharacters)
      if isSymlink, symlinkTarget == nil {
        symlinkTarget = WorktreeDiffScrubber.scrubSingleLine(scrubbed)
      }
      append(kind: .added, text: scrubbed, newLine: newLine)
      newLine += 1
    case "-":
      let scrubbed = WorktreeDiffScrubber.scrubDiffLine(String(line.dropFirst()), limit: limits.maxLineCharacters)
      if isSymlink, oldSymlinkTarget == nil {
        oldSymlinkTarget = WorktreeDiffScrubber.scrubSingleLine(scrubbed)
      }
      append(kind: .removed, text: scrubbed, oldLine: oldLine)
      oldLine += 1
    case " ":
      let scrubbed = WorktreeDiffScrubber.scrubDiffLine(String(line.dropFirst()), limit: limits.maxLineCharacters)
      append(kind: .context, text: scrubbed, oldLine: oldLine, newLine: newLine)
      oldLine += 1
      newLine += 1
    case "\\":
      append(kind: .meta, text: WorktreeDiffScrubber.scrubDiffLine(String(line), limit: limits.maxLineCharacters))
    default:
      inHunk = false
      consumeHeaderLine(line)
    }
  }

  private mutating func append(
    kind: WorktreeDiffLine.Kind, text: String, oldLine: Int? = nil, newLine: Int? = nil
  ) {
    lines.append(WorktreeDiffLine(id: lines.count, kind: kind, text: text, oldLine: oldLine, newLine: newLine))
  }

  private static func hunkStarts(_ line: Substring) -> (Int, Int) {
    var old = 1
    var new = 1
    for part in line.split(separator: " ").prefix(3) {
      let number = part.dropFirst().split(separator: ",").first.flatMap { Int($0) }
      if part.hasPrefix("-") {
        old = number ?? 1
      } else if part.hasPrefix("+") {
        new = number ?? 1
      }
    }
    return (old, new)
  }
}
