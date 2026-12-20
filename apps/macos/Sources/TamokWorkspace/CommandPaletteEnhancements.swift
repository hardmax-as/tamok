import AppKit
import Foundation
import TamokProtocol

/// Persists recently invoked Command Palette item IDs so frequent commands and tabs float to the top.
@MainActor
final class CommandPaletteRecency {
  static let shared = CommandPaletteRecency()
  static let storageKey = "workspace.commandPalette.recentIDs"
  static let maxEntries = 30

  private let defaults: UserDefaults
  private(set) var recentIDs: [String]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    recentIDs = defaults.stringArray(forKey: Self.storageKey) ?? []
  }

  func record(_ id: String) {
    recentIDs.removeAll { $0 == id }
    recentIDs.insert(id, at: 0)
    if recentIDs.count > Self.maxEntries {
      recentIDs.removeLast(recentIDs.count - Self.maxEntries)
    }
    defaults.set(recentIDs, forKey: Self.storageKey)
  }

  func rankMap() -> [String: Int] {
    var map: [String: Int] = [:]
    let count = recentIDs.count
    for (index, id) in recentIDs.enumerated() {
      map[id] = count - index
    }
    return map
  }
}

/// Parses `path:line` and PR `#123` quick-jump queries for the Command Palette (`⌘P`).
nonisolated enum CommandPaletteQueryParser {
  struct FileTarget: Equatable, Sendable {
    let queryPath: String
    let line: Int?
  }

  /// Parses `#123` or `pr 123` into a positive PR number.
  static func pullRequestNumber(from query: String) -> Int? {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("#"), let number = Int(trimmed.dropFirst()), number > 0 {
      return number
    }
    let lowered = trimmed.lowercased()
    if lowered.hasPrefix("pr "), let number = Int(lowered.dropFirst(3).trimmingCharacters(in: .whitespaces)),
       number > 0
    {
      return number
    }
    return nil
  }

  /// Parses `path:line` (e.g. `SplitTabBar.swift:42` or `src/app.ts:120`) or any file-like query containing
  /// `/` or a filename extension.
  static func fileTarget(from query: String) -> FileTarget? {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.contains(" ") else { return nil }
    if let colon = trimmed.lastIndex(of: ":"),
       let line = Int(trimmed[trimmed.index(after: colon)...]), line > 0
    {
      let pathPart = String(trimmed[..<colon])
      guard !pathPart.isEmpty else { return nil }
      return FileTarget(queryPath: pathPart, line: line)
    }
    if trimmed.contains("/") || trimmed.contains(".") {
      return FileTarget(queryPath: trimmed, line: nil)
    }
    return nil
  }
}

/// Generates dynamic PR `#123`, `path:line` file jumps, and `tamok.json` script actions for the Command Palette.
@MainActor
enum CommandPaletteDynamicItems {
  static func items(for query: String, workspace: Workspace) -> [CommandPaletteItem] {
    var dynamic: [CommandPaletteItem] = []
    dynamic.append(contentsOf: pullRequestItems(query: query, workspace: workspace))
    dynamic.append(contentsOf: fileItems(query: query, workspace: workspace))
    return dynamic
  }

  static func repoScriptItems(workspace: Workspace) -> [CommandPaletteItem] {
    guard let context = workspace.selectedWorktreeContext,
          let repoRoot = context.repository,
          let loaded = workspace.repoScripts.loadedConfig(for: repoRoot),
          loaded.config.hasAnyRunnableScript
    else { return [] }
    var items: [CommandPaletteItem] = []
    if let run = loaded.config.cleaned(loaded.config.run) {
      items.append(CommandPaletteItem(
        id: "script.run.\(repoRoot)", kind: .action, title: "Run Repo Script",
        subtitle: run, systemImage: "play.fill", shortcut: "⌘R",
        keywords: ["tamok.json", "run", "dev", "start"],
        perform: { workspace.repoScripts.request(.run, in: context.folder, repoRoot: repoRoot, workspace: workspace) }
      ))
      if workspace.repoScripts.canStopRun(in: context.folder, workspace: workspace) {
        items.append(CommandPaletteItem(
          id: "script.stop.\(repoRoot)", kind: .action, title: "Stop Repo Script",
          subtitle: "Send Ctrl-C to the active Run terminal", systemImage: "stop.fill", shortcut: "⌘.",
          keywords: ["tamok.json", "stop", "kill"],
          perform: { workspace.repoScripts.stopRun(in: context.folder, workspace: workspace) }
        ))
      }
    }
    if let setup = loaded.config.cleaned(loaded.config.setup) {
      items.append(CommandPaletteItem(
        id: "script.setup.\(repoRoot)", kind: .action, title: "Run Setup Script",
        subtitle: setup, systemImage: "wrench.and.screwdriver", shortcut: nil,
        keywords: ["tamok.json", "setup", "install"],
        perform: { workspace.repoScripts.request(.setup, in: context.folder, repoRoot: repoRoot, workspace: workspace) }
      ))
    }
    for script in loaded.config.namedScripts {
      items.append(CommandPaletteItem(
        id: "script.named.\(repoRoot).\(script.name)", kind: .action, title: "Script: \(script.name)",
        subtitle: script.command, systemImage: "terminal", shortcut: nil,
        keywords: ["tamok.json", "script", script.name.lowercased()],
        perform: {
          workspace.repoScripts.request(
            .named(script.name), in: context.folder, repoRoot: repoRoot, workspace: workspace
          )
        }
      ))
    }
    return items
  }

  private static func pullRequestItems(query: String, workspace: Workspace) -> [CommandPaletteItem] {
    guard let local = workspace.local else { return [] }
    let targetNumber = CommandPaletteQueryParser.pullRequestNumber(from: query)
    let wantsPRList = targetNumber != nil || query.trimmingCharacters(in: .whitespaces).hasPrefix("#")
    guard wantsPRList else { return [] }
    var results: [CommandPaletteItem] = []
    for repo in local.repos where repo.kind == .git {
      for tree in repo.worktrees ?? [] {
        let row = WorktreeRow(path: tree.path, branch: tree.branch, isDefault: tree.isMain, title: tree.branch ?? "")
        guard let badge = workspace.pullRequest(for: row, repository: repo.id) else { continue }
        if let targetNumber, badge.number != targetNumber {
          continue
        }
        let branchLabel = tree.branch ?? URL(filePath: tree.path).lastPathComponent
        results.append(CommandPaletteItem(
          id: "pr.\(repo.id).\(badge.number)",
          kind: .action,
          title: "PR #\(badge.number) · \(branchLabel)",
          subtitle: "\(repo.name) — open Pull Request Inspector",
          systemImage: "arrow.triangle.pull",
          shortcut: nil,
          keywords: ["#\(badge.number)", "pr", "\(badge.number)", branchLabel, repo.name],
          perform: {
            workspace.chooseFolder(tree.path)
            workspace.inspector.show(.pullRequest)
          }
        ))
      }
    }
    return results
  }

  private static func fileItems(query: String, workspace: Workspace) -> [CommandPaletteItem] {
    guard let target = CommandPaletteQueryParser.fileTarget(from: query),
          let root = workspace.existingFolder
    else { return [] }
    let matches = findRelativeFiles(matching: target.queryPath, under: root, limit: 8)
    return matches.map { relative in
      let suffix = target.line.map { ":\($0)" } ?? ""
      let fullPath = URL(filePath: root).appending(path: relative).path
      return CommandPaletteItem(
        id: "file.\(relative)\(suffix)",
        kind: .action,
        title: "\(URL(filePath: relative).lastPathComponent)\(suffix)",
        subtitle: relative,
        systemImage: "doc.text",
        shortcut: nil,
        keywords: [relative, target.queryPath, "file", "open"],
        perform: {
          if let line = target.line {
            openFile(at: fullPath, line: line, in: root, workspace: workspace)
          } else {
            workspace.inspector.show(.files)
            NSWorkspace.shared.open(URL(filePath: fullPath))
          }
        }
      )
    }
  }

  private static func findRelativeFiles(matching query: String, under root: String, limit: Int) -> [String] {
    let lowered = query.lowercased()
    let fm = FileManager.default
    let rootURL = URL(filePath: root, directoryHint: .isDirectory)
    guard let enumerator = fm.enumerator(
      at: rootURL,
      includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
      options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else { return [] }
    let skippedDirs: Set = [".git", ".build", "node_modules", "DerivedData", "dist", ".swiftpm"]
    var hits: [String] = []
    var inspected = 0
    while let url = enumerator.nextObject() as? URL, inspected < 4000 {
      inspected += 1
      let name = url.lastPathComponent
      if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
        if skippedDirs.contains(name) {
          enumerator.skipDescendants()
        }
        continue
      }
      let relative = url.path.hasPrefix(root + "/") ? String(url.path.dropFirst(root.count + 1)) : name
      if relative.lowercased().contains(lowered) {
        hits.append(relative)
        if hits.count >= limit {
          break
        }
      }
    }
    return hits
  }

  private static func openFile(at fullPath: String, line: Int, in root: String, workspace: Workspace) {
    if let app = workspace.preferredOpenInApp, app.id == "zed" || app.id == "cursor" || app.id == "vscode" {
      let binary = app.id == "zed" ? "zed" : (app.id == "cursor" ? "cursor" : "code")
      let escaped = fullPath.replacingOccurrences(of: "'", with: "'\\''")
      let script = app.id == "zed" ? "\(binary) '\(escaped)':\(line)" : "\(binary) --goto '\(escaped):\(line)'"
      workspace.newTerminal(in: root, script: script)
      return
    }
    NSWorkspace.shared.open(URL(filePath: fullPath))
  }
}
