import Foundation
import TamokProtocol

/// `git status --porcelain=v2 --branch -z --untracked-files=all` → branch and changed files (TAM-23).
/// Format verified with git 2.54 (docs/versions/2026-11-28-git-status-porcelain-v2.md). Untrusted input:
/// at most `maxRecords` records are read, paths are capped, unknown records are skipped.
enum GitStatusParser {
  static let maxRecords = 20000

  struct Status: Equatable {
    var head: String?
    var upstream: String?
    var ahead: Int?
    var behind: Int?
    /// No commit yet (`# branch.oid (initial)`).
    var unborn = false
    var files: [ChangedFile] = []
  }

  static func parse(_ data: Data) -> Status {
    var status = Status()
    let records = data.split(separator: 0, omittingEmptySubsequences: true)
    var index = 0
    var read = 0
    while index < records.count, read < maxRecords {
      let record = lossyUTF8(Data(records[index]))
      index += 1
      read += 1
      if record.hasPrefix("# ") {
        header(record, into: &status)
      } else if record.hasPrefix("2 ") {
        // 2 XY sub mH mI mW hH hI Xscore path, then origPath as the next record
        let original = index < records.count ? lossyUTF8(Data(records[index])) : nil
        index += 1
        let fields = record.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
        if fields.count == 10 {
          var entry = file(xy: fields[1], path: String(fields[9]))
          entry.originalPath = original.map { capped($0) }
          status.files.append(entry)
        }
      } else if let entry = entry(record) {
        status.files.append(entry)
      }
    }
    status.files.sort { $0.path < $1.path }
    return status
  }

  /// Ordinary ("1"), unmerged ("u") and untracked ("?") records.
  private static func entry(_ record: String) -> ChangedFile? {
    switch record.first {
    case "1":
      // 1 XY sub mH mI mW hH hI path
      let fields = record.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
      return fields.count == 9 ? file(xy: fields[1], path: String(fields[8])) : nil
    case "u":
      // u XY sub m1 m2 m3 mW h1 h2 h3 path
      let fields = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
      return fields.count == 11 ? ChangedFile(path: capped(String(fields[10])), status: .conflicted) : nil
    case "?":
      return record.count > 2 ? ChangedFile(path: capped(String(record.dropFirst(2))), status: .untracked) : nil
    default:
      return nil
    }
  }

  private static func header(_ record: String, into status: inout Status) {
    let parts = record.dropFirst(2).split(separator: " ", maxSplits: 1)
    guard parts.count == 2 else { return }
    let value = String(parts[1])
    switch parts[0] {
    case "branch.oid":
      status.unborn = value == "(initial)"
    case "branch.head":
      status.head = value == "(detached)" ? nil : capped(value)
    case "branch.upstream":
      status.upstream = capped(value)
    case "branch.ab":
      let numbers = value.split(separator: " ")
      if numbers.count == 2 {
        status.ahead = Int(numbers[0].dropFirst())
        status.behind = Int(numbers[1].dropFirst())
      }
    default:
      break
    }
  }

  /// X is the index, Y the work tree; "." means unchanged.
  private static func file(xy: Substring, path: String) -> ChangedFile {
    let letters = Array(xy)
    let index = letters.first ?? "."
    let tree = letters.count > 1 ? letters[1] : "."
    let kind: ChangedFile.Status = if index == "R" || tree == "R" {
      .renamed
    } else if index == "C" || tree == "C" {
      .copied
    } else if index == "D" || tree == "D" {
      .deleted
    } else if index == "A" || tree == "A" {
      .added
    } else if index == "T" || tree == "T" {
      .typeChanged
    } else if index == "M" || tree == "M" {
      .modified
    } else {
      .unknown
    }
    return ChangedFile(path: capped(path), status: kind, staged: index != ".")
  }

  static func capped(_ path: String) -> String {
    String(path.prefix(WireLimits.maxPathCharacters))
  }

  /// `git diff HEAD --numstat -z -M` → lines added and removed per path. Binary files ("-\t-") are left out.
  /// Renames come as "a\td\t" followed by the old and the new path as two records; they count for the new path.
  static func numstat(_ data: Data) -> [String: (Int, Int)] {
    var counts: [String: (Int, Int)] = [:]
    let records = data.split(separator: 0, omittingEmptySubsequences: false).map { lossyUTF8(Data($0)) }
    var index = 0
    while index < records.count, counts.count < maxRecords {
      let fields = records[index].split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
      index += 1
      guard fields.count == 3 else { continue }
      var path = String(fields[2])
      if path.isEmpty, index + 1 < records.count {
        path = records[index + 1]
        index += 2
      }
      if let added = Int(fields[0]), let removed = Int(fields[1]) {
        counts[capped(path)] = (added, removed)
      }
    }
    return counts
  }
}
