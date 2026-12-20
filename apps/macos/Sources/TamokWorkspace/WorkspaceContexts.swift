import Foundation
import TamokClient

/// A nil path selects the paired readers. Paths survive even when a checkout is temporarily missing.
struct WorkspaceContexts: Codable {
  var folders: [String: WorkspaceLayout] = [:]
  var paired = WorkspaceLayout()
  var path: String? {
    didSet {
      if let oldValue, oldValue != path {
        leftAt[oldValue] = Date()
      }
      guard path != oldValue, !travelling else { return }
      back.append(oldValue)
      if back.count > Self.historyLimit {
        back.removeFirst()
      }
      forward.removeAll()
    }
  }

  /// Back and Forward (TAM-111): the places shown before and after this one, nearest last. A place is a folder's
  /// path, or nil for the paired readers. Memory only, never saved with the layouts.
  private(set) var back: [String?] = []
  private(set) var forward: [String?] = []
  private var travelling = false
  static let historyLimit = 50
  /// When each folder was last left (TAM-197). Its sidebar row counts later activity as unseen. Memory only.
  private(set) var leftAt: [String: Date] = [:]
  /// A folder not left since the Workspace started counts activity from then, so a launch lights no old dots.
  let startedAt = Date()

  /// Since when a folder's activity is unseen, or nil while the main area shows it.
  func seen(_ folder: String) -> Date? {
    folder == path ? nil : leftAt[folder] ?? startedAt
  }

  private enum CodingKeys: String, CodingKey {
    case folders, paired, path
  }

  /// Moves to the nearest earlier or later place that `usable` accepts, without recording the move. Places it
  /// skips are dropped. Returns false when there is none.
  mutating func travel(back towardsBack: Bool, usable: (String?) -> Bool) -> Bool {
    while let place = towardsBack ? back.popLast() : forward.popLast() {
      guard place != path, usable(place) else { continue }
      if towardsBack {
        forward.append(path)
      } else {
        back.append(path)
      }
      travelling = true
      path = place
      travelling = false
      return true
    }
    return false
  }

  var current: WorkspaceLayout {
    get {
      if let path {
        return folders[path] ?? .emptyFolder
      }
      return paired
    }
    set {
      if let path {
        folders[path] = newValue
      } else {
        paired = newValue
      }
    }
  }

  init() {}

  /// Layouts saved before each folder had its own: every local pane moves to its folder's
  /// layout, in its original split, and everything else stays with the paired readers.
  init(migrating old: WorkspaceLayout, local: LocalWorkspace?) {
    guard let local else { paired = old; return }
    let sessions = local.sessions
    func folder(_ pane: WorkspaceLayout.Pane) -> String? {
      guard let key = pane.key, key.hostId == LocalWorkspace.hostID else { return nil }
      return sessions.first { $0.id.uuidString == key.sessionId }?.folder
    }
    let paths = Set(old.panes.compactMap(folder))
    for place in paths {
      let kept = old.keeping { folder($0) == place }
      folders[place] = WorkspaceLayout(restoring: kept.splits, focus: kept.focus ?? 0, folder: true)
    }
    if let focused = old.focused, focused.key != nil {
      path = folder(focused)
    } else if let sibling = old.visible.first(where: { $0.key != nil }) {
      // An empty focused tab follows the session beside it.
      path = folder(sibling)
    } else {
      path = local.folder
    }
    let remaining = old.keeping { folder($0) == nil }
    paired = WorkspaceLayout(restoring: remaining.splits, focus: remaining.focus ?? 0, folder: false)
  }

  static func read(_ data: Data?) -> Self? {
    guard let data, let contexts = try? JSONDecoder().decode(Self.self, from: data),
          contexts.paired.isValid, contexts.folders.values.allSatisfy(\.isValid) else { return nil }
    return contexts
  }
}
