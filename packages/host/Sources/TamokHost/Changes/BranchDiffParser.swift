import Foundation
import TamokProtocol

/// The "Whole PR" view's parsing (TAM-54): `git diff --name-status -z -M` → files, one patch → its files'
/// sections, and the check a pull request's base branch name passes before git sees it. Untrusted input:
/// at most `GitStatusParser.maxRecords` records, paths capped.
enum BranchDiffParser {
  /// `M\0path\0`, `A`, `D`, `T`, `U`, `X`, and `R<score>\0old\0new\0` / `C<score>\0old\0new\0`.
  static func nameStatus(_ data: Data) -> [ChangedFile] {
    let records = data.split(separator: 0, omittingEmptySubsequences: false).map { lossyUTF8(Data($0)) }
    var files: [ChangedFile] = []
    var index = 0
    while index + 1 < records.count, files.count < GitStatusParser.maxRecords {
      let code = records[index]
      guard let letter = code.first else {
        index += 1
        continue
      }
      if letter == "R" || letter == "C", index + 2 < records.count {
        files.append(ChangedFile(
          path: GitStatusParser.capped(records[index + 2]),
          originalPath: GitStatusParser.capped(records[index + 1]),
          status: letter == "R" ? .renamed : .copied
        ))
        index += 3
      } else {
        files.append(ChangedFile(path: GitStatusParser.capped(records[index + 1]), status: status(letter)))
        index += 2
      }
    }
    return files.filter { !$0.path.isEmpty }
  }

  private static func status(_ letter: Character) -> ChangedFile.Status {
    switch letter {
    case "M": .modified
    case "A": .added
    case "D": .deleted
    case "T": .typeChanged
    case "U": .conflicted
    default: .unknown
    }
  }

  /// One patch → one text per file, split at the `diff --git ` headers. Lines inside a hunk always start with
  /// "+", "-", " " or "\", so a header can only be a real one.
  static func sections(_ patch: String) -> [String] {
    var sections: [String] = []
    var current: [Substring] = []
    for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
      if line.hasPrefix("diff --git "), !current.isEmpty {
        sections.append(current.joined(separator: "\n"))
        current = []
      }
      if !line.isEmpty || !current.isEmpty {
        current.append(line)
      }
    }
    if current.contains(where: { !$0.isEmpty }) {
      sections.append(current.joined(separator: "\n"))
    }
    return sections
  }

  /// A branch name from `gh` (the pull request's base) is used only when it is a plain name: no option, no
  /// range or revision syntax, no control characters. Anything else falls back to the default branch.
  static func isPlainBranchName(_ name: String) -> Bool {
    guard !name.isEmpty, name.count <= 255, !name.hasPrefix("-"), !name.hasPrefix("/"), !name.hasSuffix("/"),
          !name.hasSuffix(".lock"), !name.contains(".."), !name.contains("@{"), !name.contains("//")
    else { return false }
    let forbidden = Set(" ~^:?*[\\")
    return !name.unicodeScalars.contains { $0.value < 0x21 || $0.value == 0x7F }
      && !name.contains(where: forbidden.contains)
  }
}
