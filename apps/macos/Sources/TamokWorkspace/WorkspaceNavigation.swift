import Foundation

/// A checkout or plain folder as the sidebar lists it, for moving between them from the menu (TAM-111).
struct SidebarCheckout: Equatable, Identifiable {
  let path: String
  let title: String

  var id: String {
    path
  }
}

extension Workspace {
  /// Every checkout and plain folder in sidebar order: the places in `arrangedPlaces` order, which is the order the
  /// sidebar draws them in, and a repository's checkouts in the order its rows show them, including rows inside a
  /// collapsed repository or branch group. Keep both on `arrangedPlaces` so menu navigation never disagrees with
  /// what the sidebar shows.
  var sidebarCheckouts: [SidebarCheckout] {
    guard let local else { return [] }
    let arranged = arrangedPlaces
    var seen = Set<String>()
    return (arranged.pinned + arranged.others).flatMap { place -> [SidebarCheckout] in
      let repo = local.repos.first { $0.id == place }
      let name = repo?.name ?? URL(filePath: place).lastPathComponent
      guard let repo, repo.kind == .git, let trees = repo.worktrees, !trees.isEmpty else {
        return [SidebarCheckout(path: place, title: name)]
      }
      return WorktreeGrouping.groups(trees).flatMap(\.rows).map { row in
        SidebarCheckout(path: row.path, title: name + " · " + (row.branch ?? row.folderName))
      }
    }
    .filter { seen.insert($0.path).inserted }
  }

  /// Previous and Next Worktree stop at either end. From the paired readers, Next starts at the first checkout and
  /// Previous at the last.
  func canSelectCheckout(by offset: Int) -> Bool {
    neighbourCheckout(by: offset) != nil
  }

  func selectCheckout(by offset: Int) {
    guard let path = neighbourCheckout(by: offset) else { return }
    chooseFolder(path)
  }

  private func neighbourCheckout(by offset: Int) -> String? {
    let paths = sidebarCheckouts.map(\.path)
    guard let path = folderContext, let index = paths.firstIndex(of: path) else {
      return offset > 0 ? paths.first : paths.last
    }
    return paths.indices.contains(index + offset) ? paths[index + offset] : nil
  }
}
