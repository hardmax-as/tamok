import Foundation
import TamokProtocol

/// Paths injected as `TAMOK_WORKTREE_PATH` and `TAMOK_ROOT_PATH` when launching a local terminal (TAM-278).
struct TerminalEnvironmentPaths: Equatable, Sendable {
  let worktreePath: String
  let rootPath: String
}

/// Dynamic terminal theme sync and non-destructive sidebar place removal (`LocalWorkspace` & `Workspace`).
extension LocalWorkspace {
  func terminalEnvironmentPaths(for folderPath: String) -> TerminalEnvironmentPaths {
    let resolvedFolder = LocalRepositories.resolvedPath(folderPath)
    let matchingRepo = repos.first { repo in
      guard repo.kind == .git else { return false }
      if repo.id == folderPath || LocalRepositories.resolvedPath(repo.id) == resolvedFolder {
        return true
      }
      return repo.worktrees?.contains {
        $0.path == folderPath || LocalRepositories.resolvedPath($0.path) == resolvedFolder
      } == true
    }
    return TerminalEnvironmentPaths(
      worktreePath: folderPath,
      rootPath: matchingRepo?.id ?? folderPath
    )
  }

  func applyTerminalEnvironment(_ env: inout [String: String], for folderPath: String) {
    let paths = terminalEnvironmentPaths(for: folderPath)
    env["TAMOK_WORKTREE_PATH"] = paths.worktreePath
    env["TAMOK_ROOT_PATH"] = paths.rootPath
  }

  func select(_ path: String) {
    folder = path
    defaults.set(path, forKey: "local.selection")
    message = nil
  }

  func listsPlace(_ path: String) -> Bool {
    guard !isHiddenPlace(path) else { return false }
    let resolved = LocalRepositories.resolvedPath(path)
    return repos.contains { repo in
      repo.id == path || LocalRepositories.resolvedPath(repo.id) == resolved
        || repo.worktrees?.contains {
          $0.path == path || LocalRepositories.resolvedPath($0.path) == resolved
        } == true
    }
  }

  func rememberFolder(_ path: String) {
    let resolved = LocalRepositories.resolvedPath(path)
    if hiddenPlaces.remove(resolved) != nil || hiddenPlaces.remove(path) != nil {
      defaults.set(hiddenPlaces.sorted(), forKey: Self.hiddenFoldersKey)
    }
    if !added.contains(where: { $0 == path || LocalRepositories.resolvedPath($0) == resolved }) {
      added.append(path)
    }
    defaults.set(added, forKey: "local.folders")
  }

  func applyActiveTheme(to terminal: LocalTerminal) {
    terminal.applyTerminalPreferences(terminalPreferences)
    terminal.applyTerminalTheme(
      TerminalThemePalette.palette(for: terminalBackdrop),
      minimumContrastRatio: terminalContrast.ratio,
      reduceTransparency: terminalReduceTransparency,
      fontSize: terminalFontSize,
      fontFamily: terminalPreferences.fontFamily,
      cursorStyle: terminalPreferences.swiftTermCursorStyle
    )
  }

  func applyTerminalTheme(
    backdrop: WorkspaceBackdrop,
    contrast: TerminalContrastLevel,
    reduceTransparency: Bool,
    fontSize: CGFloat? = nil,
    preferences: TerminalPreferencesSnapshot? = nil
  ) {
    terminalBackdrop = backdrop
    terminalContrast = contrast
    terminalReduceTransparency = reduceTransparency
    if let fontSize {
      terminalFontSize = WorkspaceAppearanceStore.clampedTerminalFontSize(fontSize)
    }
    if let preferences {
      terminalPreferences = preferences
    }
    let palette = TerminalThemePalette.palette(for: backdrop)
    for terminal in attachments.values {
      terminal.applyTerminalPreferences(terminalPreferences)
      terminal.applyTerminalTheme(
        palette,
        minimumContrastRatio: contrast.ratio,
        reduceTransparency: reduceTransparency,
        fontSize: terminalFontSize,
        fontFamily: terminalPreferences.fontFamily,
        cursorStyle: terminalPreferences.swiftTermCursorStyle
      )
    }
  }

  func isHiddenPlace(_ path: String) -> Bool {
    guard !hiddenPlaces.isEmpty else { return false }
    if hiddenPlaces.contains(path) {
      return true
    }
    return hiddenPlaces.contains(LocalRepositories.resolvedPath(path))
  }

  func pruneHiddenWorktrees(in discovered: [RepoEntry]) {
    guard !hiddenPlaces.isEmpty else { return }
    let visiblePaths = Set(discovered.flatMap { repo -> [String] in
      let all = [repo.id] + (repo.worktrees ?? []).map(\.path)
      return all + all.map(LocalRepositories.resolvedPath)
    })
    let remaining = hiddenPlaces.subtracting(visiblePaths)
    if remaining != hiddenPlaces {
      hiddenPlaces = remaining
      defaults.set(hiddenPlaces.sorted(), forKey: Self.hiddenFoldersKey)
    }
  }

  /// Removes a repository or folder from the sidebar only. Never deletes files or worktrees on disk,
  /// and never terminates running terminal processes.
  @discardableResult
  func removePlace(_ path: String) -> Set<String> {
    let resolved = LocalRepositories.resolvedPath(path)
    let matchingRepo = repos.first {
      $0.id == path || LocalRepositories.resolvedPath($0.id) == resolved
    }
    var affected: Set<String> = [path, resolved]
    if let matchingRepo {
      affected.insert(matchingRepo.id)
      affected.insert(LocalRepositories.resolvedPath(matchingRepo.id))
      for tree in matchingRepo.worktrees ?? [] {
        affected.insert(tree.path)
        affected.insert(LocalRepositories.resolvedPath(tree.path))
      }
    }
    added.removeAll { entry in
      entry == path || LocalRepositories.resolvedPath(entry) == resolved || affected.contains(entry)
    }
    defaults.set(added, forKey: "local.folders")
    for hidden in affected {
      hiddenPlaces.insert(LocalRepositories.resolvedPath(hidden))
    }
    defaults.set(hiddenPlaces.sorted(), forKey: Self.hiddenFoldersKey)
    places.update { order in
      order.remove(path)
      order.remove(resolved)
      if let repoID = matchingRepo?.id {
        order.remove(repoID)
      }
    }
    return affected
  }
}

extension Workspace {
  /// Non-destructively removes a repository or folder from the sidebar, cleans up pins/order/group
  /// membership, refreshes the catalog, and falls back to another visible place if it was active.
  func removePlace(_ path: String) async {
    guard let local else { return }
    let affected = local.removePlace(path)
    if group(of: path) != nil {
      try? await moveToGroup(path, group: nil)
    }
    await local.refreshRepositories()
    let activeMatches = folderContext.map { current in
      affected.contains(current) || affected.contains(LocalRepositories.resolvedPath(current))
    } ?? false
    if activeMatches || affected.contains(local.folder) {
      let visible = arrangedPlaces.pinned + arrangedPlaces.others
      if let nextPlace = visible.first {
        let nextRepo = local.repos.first { $0.id == nextPlace }
        let target = nextRepo?.worktrees?.first?.path ?? nextPlace
        chooseFolder(target)
      } else {
        showPairedReaders()
      }
    }
  }
}
