import Foundation
@testable import TamokWorkspace
import Testing

/// Worktrees → Previous Worktree, Next Worktree, Go to Worktree, Back and Forward (TAM-111).
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceNavigationTests {
  @Test func previousAndNextFollowTheSidebarAndStopAtEitherEnd() async throws {
    let setup = try await Setup()
    defer { setup.remove() }
    let workspace = setup.workspace
    let checkouts = workspace.sidebarCheckouts
    let paths = checkouts.map(\.path)
    // The repository's default checkout first, then its worktree, and the plain folder once.
    let main = try #require(paths.firstIndex(of: setup.fixture.main.path))
    #expect(paths.indices.contains(main + 1) && paths[main + 1] == setup.fixture.sibling.path)
    #expect(paths.filter { $0 == setup.plain.path }.count == 1 && Set(paths).count == paths.count)
    #expect(checkouts[main].title.hasSuffix(" · main") && checkouts[main + 1].title.hasSuffix(" · other"))

    // From the paired readers, Next starts at the first checkout and Previous at the last.
    #expect(workspace.folderContext == nil)
    workspace.selectCheckout(by: -1)
    #expect(workspace.folderContext == paths.last)
    workspace.showPairedReaders()
    workspace.selectCheckout(by: 1)
    #expect(workspace.folderContext == paths.first && !workspace.canSelectCheckout(by: -1))
    var visited = [workspace.folderContext]
    while workspace.canSelectCheckout(by: 1) {
      workspace.selectCheckout(by: 1)
      visited.append(workspace.folderContext)
    }
    #expect(visited == paths)
    workspace.selectCheckout(by: 1)
    #expect(workspace.folderContext == paths.last)
    workspace.selectCheckout(by: -1)
    #expect(workspace.folderContext == paths[paths.count - 2])
  }

  /// Navigation reads the places from `arrangedPlaces`, the order the sidebar draws, so it follows pins and moves,
  /// and any sections the sidebar later arranges its places into.
  @Test func nextWorktreeWalksThePlacesInTheSidebarsArrangedOrder() async throws {
    let setup = try await Setup()
    defer { setup.remove() }
    let workspace = setup.workspace
    let plain = setup.plain.path
    func placeOrder() -> [String] {
      var places: [String] = []
      for checkout in workspace.sidebarCheckouts {
        let place = workspace.local?.repository(forCheckout: checkout.path)?.id ?? checkout.path
        if places.last != place {
          places.append(place)
        }
      }
      return places
    }
    let arranged = { workspace.arrangedPlaces.pinned + workspace.arrangedPlaces.others }
    #expect(placeOrder() == arranged())

    workspace.togglePin(plain)
    #expect(workspace.arrangedPlaces.pinned == [plain] && placeOrder() == arranged() && arranged().first == plain)
    workspace.showPairedReaders()
    workspace.selectCheckout(by: 1)
    #expect(workspace.folderContext == plain)

    workspace.togglePin(plain)
    let offset = workspace.canMovePlace(plain, by: -1) ? -1 : 1
    let before = arranged()
    #expect(workspace.movePlace(plain, by: offset) && arranged() != before && placeOrder() == arranged())
  }

  @Test func backAndForwardRetraceThePlacesShownAndSkipMissingFolders() async throws {
    let setup = try await Setup()
    defer { setup.remove() }
    let workspace = setup.workspace
    let main = setup.fixture.main.path
    let sibling = setup.fixture.sibling.path
    #expect(!workspace.canNavigate(back: true) && !workspace.canNavigate(back: false))
    workspace.chooseFolder(main)
    workspace.chooseFolder(setup.plain.path)
    workspace.chooseFolder(sibling)
    workspace.chooseFolder(sibling)
    workspace.navigate(back: true)
    #expect(workspace.folderContext == setup.plain.path)
    workspace.navigate(back: false)
    #expect(workspace.folderContext == sibling && !workspace.canNavigate(back: false))

    // A folder that disappeared is skipped and dropped. The paired readers are a place too.
    try FileManager.default.removeItem(at: setup.plain)
    workspace.navigate(back: true)
    #expect(workspace.folderContext == main)
    workspace.navigate(back: true)
    #expect(workspace.folderContext == nil && !workspace.canNavigate(back: true))
    workspace.navigate(back: false)
    #expect(workspace.folderContext == main)
    workspace.navigate(back: false)
    #expect(workspace.folderContext == sibling)

    // Choosing a place after going back starts a new forward path.
    workspace.navigate(back: true)
    workspace.showPairedReaders()
    #expect(!workspace.canNavigate(back: false))
    workspace.navigate(back: true)
    #expect(workspace.folderContext == main)
  }

  @Test func menuShortcutsAndGoToWorktreeMoveBetweenCheckouts() async throws {
    let setup = try LocalWorktreeTests.Setup()
    defer { setup.remove() }
    let workspace = setup.workspace()
    await workspace.start(restoring: nil)
    await workspace.local?.refreshRepositories()
    let main = setup.fixture.main.path
    let sibling = setup.fixture.sibling.path
    workspace.chooseFolder(main)
    let ui = MenuFixture(workspace: workspace)
    let checkouts = workspace.sidebarCheckouts
    let start = try #require(checkouts.firstIndex { $0.path == main })
    try #require(checkouts.indices.contains(start + 1) && checkouts[start + 1].path == sibling)
    try #require(try ui.key("\u{F701}", code: 125, modifiers: [.command, .control]))
    #expect(workspace.folderContext == sibling)
    try #require(try ui.key("\u{F700}", code: 126, modifiers: [.command, .control]))
    #expect(workspace.folderContext == main)
    try #require(try ui.key("[", code: 33))
    #expect(workspace.folderContext == sibling)
    try #require(try ui.key("]", code: 30))
    #expect(workspace.folderContext == main)

    // Go to Worktree lists every checkout and ticks the one open in the main area.
    let menu = ui.openMenu()
    menu.update()
    let list = try #require(menu.item(withTitle: "Go to Worktree")?.submenu)
    list.update()
    #expect(list.items.map(\.title) == checkouts.map(\.title))
    #expect(list.items.filter { $0.state == .on }.map(\.title) == [checkouts[start].title])
    list.performActionForItem(at: start + 1)
    #expect(workspace.folderContext == sibling && workspace.local?.sessions.isEmpty == true)
  }

  @Test func historyIsBoundedAndNeverSaved() throws {
    var contexts = WorkspaceContexts()
    for index in 0 ... WorkspaceContexts.historyLimit + 5 {
      contexts.path = "/places/\(index)"
    }
    #expect(contexts.back.count == WorkspaceContexts.historyLimit)
    #expect(contexts.back.last == "/places/\(WorkspaceContexts.historyLimit + 4)")
    let data = try JSONEncoder().encode(contexts)
    let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
    #expect(Set(keys) == ["folders", "paired", "path"])
    let restored = try #require(WorkspaceContexts.read(data))
    #expect(restored.path == contexts.path && restored.back.isEmpty && restored.forward.isEmpty)
  }

  private struct Setup {
    let fixture: WorktreeFixture
    let plain: URL
    let workspace: Workspace
    private let domain = UUID().uuidString
    private let defaults: UserDefaults

    @MainActor
    init() async throws {
      let root = URL(filePath: "/private/tmp/t111-nav-" + domain)
      defaults = try #require(UserDefaults(suiteName: domain))
      fixture = try WorktreeFixture(root: root)
      plain = root.appending(path: "scratch folder")
      try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
      let shell = LocalShell(id: UUID(), folder: fixture.sibling.path)
      try defaults.set(JSONEncoder().encode([shell]), forKey: "local.sessions")
      let local = LocalWorkspace(
        defaults: defaults, home: root, environment: ["TAMOK_DATA_DIR": root.path, "HOME": root.path],
        zmxCandidates: []
      )
      local.rememberFolder(plain.path)
      await local.refresh()
      workspace = Workspace(local: local)
      try #require(local.repository(forCheckout: fixture.sibling.path)?.id == fixture.main.path)
    }

    func remove() {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: fixture.root)
    }
  }
}
