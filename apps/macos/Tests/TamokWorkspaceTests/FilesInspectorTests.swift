import Foundation
@testable import TamokWorkspace
import Testing

/// Files Inspector git status propagation, gitignored dimming, symlink escape refusal,
/// entry caps, lazy directory loading, and bounded file preview (TAM-240).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct FilesInspectorTests {
  @Test func porcelainStatusMapsBadgesPropagatesFoldersAndTracksIgnored() {
    let records = [
      " M Sources/App/Main.swift",
      "?? Sources/App/NewFile.swift",
      "A  Sources/OnlyNew/Added.swift",
      " D Sources/Removed/Gone.swift",
      "R  Sources/Renamed.swift",
      "Sources/OldName.swift",
      "!! .build/",
      "!! node_modules/",
      "!! secret.env",
      "",
    ]
    let status = GitWorktreeStatus.parse(Data(records.joined(separator: "\0").utf8))

    #expect(status.badge(for: "Sources/App/Main.swift", isDirectory: false) == .modified)
    #expect(status.badge(for: "Sources/App/NewFile.swift", isDirectory: false) == .added)
    #expect(status.badge(for: "Sources/OnlyNew/Added.swift", isDirectory: false) == .added)
    #expect(status.badge(for: "Sources/Removed/Gone.swift", isDirectory: false) == .deleted)
    #expect(status.badge(for: "Sources/Renamed.swift", isDirectory: false) == .modified)
    // Rename source path is consumed and must not be treated as a separate status row.
    #expect(status.badge(for: "Sources/OldName.swift", isDirectory: false) == nil)

    // Folder propagation: Modified > Added > Deleted.
    #expect(status.badge(for: "Sources/App", isDirectory: true) == .modified)
    #expect(status.badge(for: "Sources", isDirectory: true) == .modified)
    #expect(status.badge(for: "Sources/OnlyNew", isDirectory: true) == .added)
    #expect(status.badge(for: "Sources/Removed", isDirectory: true) == .deleted)

    // Ignored items and their descendants dim cleanly.
    #expect(status.isIgnored(".build"))
    #expect(status.isIgnored(".build/debug/app"))
    #expect(status.isIgnored("node_modules"))
    #expect(status.isIgnored("secret.env"))
    #expect(!status.isIgnored("Sources/App/Main.swift"))
  }

  @Test func worktreeTreeEnforcesSortingSymlinkEscapeRefusalEntryCapsAndLazyLoad() async throws {
    let (base, repo) = try makeFixtureRepo()
    defer { try? FileManager.default.removeItem(at: base) }

    let tree = WorktreeFileTree()
    await tree.load(root: repo.path)

    #expect(tree.pages["Sources"] == nil)
    let rootEntries = try #require(tree.pages[""]?.entries)
    #expect(!rootEntries.contains { $0.name == ".git" })
    let firstFileIndex = try #require(rootEntries.firstIndex { !$0.isDirectory })
    #expect(rootEntries[..<firstFileIndex].allSatisfy { $0.isDirectory })
    #expect(rootEntries[firstFileIndex...].allSatisfy { !$0.isDirectory })

    let escapeDir = try #require(rootEntries.first { $0.name == "escape-dir" })
    #expect(escapeDir.escapesRoot && !escapeDir.canExpand)
    let escapeFile = try #require(rootEntries.first { $0.name == "escape-file" })
    #expect(escapeFile.escapesRoot && !escapeFile.canPreview)
    assertPreviewRefused("escape-file", root: repo.path)
    assertPreviewRefused("../outside/secret.txt", root: repo.path)

    #expect(tree.gitStatus.badge(for: "Sources", isDirectory: true) == .modified)
    #expect(tree.gitStatus.badge(for: "Removed.txt", isDirectory: false) == .deleted)
    #expect(rootEntries.contains { $0.name == "Removed.txt" && $0.isDeleted })
    #expect(tree.gitStatus.isIgnored(".build"))

    let sources = try #require(rootEntries.first { $0.name == "Sources" })
    await tree.toggleExpanded(sources)
    let sourceChildren = try #require(tree.pages["Sources"]?.entries)
    #expect(sourceChildren.map(\.name) == ["App.swift", "Extra.swift"])
    #expect(tree.gitStatus.badge(for: "Sources/App.swift", isDirectory: false) == .modified)
    #expect(tree.gitStatus.badge(for: "Sources/Extra.swift", isDirectory: false) == .added)

    let capped = WorktreeDirectoryReader.listSync(
      relativePath: "", root: repo.path, status: tree.gitStatus, maxEntries: 3
    )
    #expect(capped.entries.count == 3)
    #expect(capped.truncatedCount == rootEntries.count - 3)
  }

  private func makeFixtureRepo() throws -> (base: URL, repo: URL) {
    let base = FileManager.default.temporaryDirectory.appending(path: "tamok-files-\(UUID().uuidString)")
    let repo = base.appending(path: "repo")
    let outside = base.appending(path: "outside")
    try FileManager.default.createDirectory(at: repo.appending(path: "Sources"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: repo.appending(path: ".build"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

    try Data(".build/\n".utf8).write(to: repo.appending(path: ".gitignore"))
    try Data("let ok = 1\n".utf8).write(to: repo.appending(path: "Sources/App.swift"))
    try Data("to be deleted\n".utf8).write(to: repo.appending(path: "Removed.txt"))
    try Data("hello\n".utf8).write(to: repo.appending(path: "README.md"))
    try Data("outside secret\n".utf8).write(to: outside.appending(path: "secret.txt"))

    #expect(runGit(["init", "-q"], in: repo.path))
    #expect(runGit(["config", "user.email", "test@example.com"], in: repo.path))
    #expect(runGit(["config", "user.name", "Test"], in: repo.path))
    #expect(runGit(["add", ".gitignore", "Sources/App.swift", "Removed.txt", "README.md"], in: repo.path))
    #expect(runGit(["commit", "-q", "-m", "initial"], in: repo.path))

    try Data("let ok = 2\n".utf8).write(to: repo.appending(path: "Sources/App.swift"))
    try Data("brand new\n".utf8).write(to: repo.appending(path: "Sources/Extra.swift"))
    try FileManager.default.removeItem(at: repo.appending(path: "Removed.txt"))
    try Data("ignored".utf8).write(to: repo.appending(path: ".build/cache"))
    try FileManager.default.createSymbolicLink(
      atPath: repo.appending(path: "escape-file").path, withDestinationPath: outside.appending(path: "secret.txt").path
    )
    try FileManager.default.createSymbolicLink(
      atPath: repo.appending(path: "escape-dir").path, withDestinationPath: outside.path
    )
    return (base, repo)
  }

  private func assertPreviewRefused(_ relativePath: String, root: String) {
    if case .refused = WorktreeFilePreview.readSync(relativePath: relativePath, root: root) {
      return
    }
    Issue.record("\(relativePath) must be refused")
  }

  @Test func filePreviewCapsUTF8CleanlyStripsANSIAndDetectsBinary() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "tamok-preview-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // ANSI escape sequences stripped, multi-byte UTF-8 truncated cleanly without false binary classification.
    let utf8Text = "\u{1B}[32mHei\u{1B}[0m " + String(repeating: "ø", count: 40)
    try Data(utf8Text.utf8).write(to: dir.appending(path: "notes.txt"))
    let full = WorktreeFilePreview.readSync(relativePath: "notes.txt", root: dir.path, maxBytes: 1024)
    if case let .text(content, truncated, _) = full {
      #expect(!truncated)
      #expect(!content.contains("\u{1B}"))
      #expect(content.hasPrefix("Hei ø"))
    } else {
      Issue.record("expected text preview")
    }

    // Odd byte limit splitting a 2-byte 'ø' scalar must still preview as truncated UTF-8 text.
    let cut = WorktreeFilePreview.readSync(relativePath: "notes.txt", root: dir.path, maxBytes: 15)
    if case let .text(_, truncated, _) = cut {
      #expect(truncated)
    } else {
      Issue.record("truncating mid-scalar UTF-8 must remain text, got \(cut)")
    }

    // Binary file with NUL bytes is never decoded as garbled text.
    try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x0D, 0x0A]).write(to: dir.appending(path: "icon.png"))
    let binary = WorktreeFilePreview.readSync(relativePath: "icon.png", root: dir.path)
    #expect(binary == .binary(size: 7))
  }

  private func runGit(_ arguments: [String], in directory: String) -> Bool {
    LocalCommand.read(
      "/usr/bin/git",
      ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-C", directory]
        + arguments,
      timeout: .seconds(5)
    ) != nil
  }
}
