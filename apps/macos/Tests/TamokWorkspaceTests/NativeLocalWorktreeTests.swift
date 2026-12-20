import AppKit
import ApplicationServices
@testable import TamokWorkspace
import Testing

extension NativeRestoreTests {
  @Test(.reservedDesktop, .enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_LOCAL_BUNDLE"] != nil))
  func installedWorkspaceCreatesAndSelectsLocalWorktree() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["TAMOK_TEST_LOCAL_BUNDLE"])
    let bundle = URL(filePath: path).standardizedFileURL
    let storage = try DisposableWorkspaceKeychain()
    defer { try? storage.remove() }
    let home = URL(filePath: LocalRepositories.resolvedPath(storage.directory.path))
    let fixture = try WorktreeFixture(root: home)
    let sockets = try socketDirectory(id: storage.id)
    defer { try? FileManager.default.removeItem(at: sockets) }
    let environment = ["HOME": home.path, "ZDOTDIR": home.path, "ZMX_DIR": sockets.path, "TAMOK_DATA_DIR": home.path]
    let backend = LocalZmx.resolve(home: home, environment: environment)
    let inventory = try WorktreeSessionInventory(backend, sockets: sockets, environment: environment)
    defer { cleanLocalShells(environment: environment) }
    func openFixture() async throws -> NSRunningApplication {
      let app = try await launch(bundle, storage.id, home: home, environment: environment)
      app.activate()
      return app
    }
    let first = try await openFixture()
    defer {
      if !first.isTerminated {
        first.terminate()
      }
    }
    let ui = AXUIElementCreateApplication(first.processIdentifier)
    try await submitWorktreeSheets(fixture, in: ui, inventory: inventory)
    let tree = fixture.sibling.deletingLastPathComponent().appending(path: "topic-native")
    let _: Bool = try await wait("new terminal destination after creation") {
      elements(ui).contains { text($0, "AXValue") == tree.path }
        && !elements(ui).contains { text($0, "AXIdentifier") == "worktree.branch" } ? true : nil
    }
    #expect(try fixture.git(["symbolic-ref", "HEAD"], in: tree) == "refs/heads/topic/native")
    let mainHead = try fixture.git(["rev-parse", "HEAD"])
    #expect(try fixture.git(["rev-parse", "HEAD"], in: tree) == mainHead)
    try #require(try inventory.names().isEmpty, "Confirmation must leave zero live sessions.")
    try await quit(first)
    let created = try fixture.inventory()
    let second = try await openFixture()
    defer {
      if !second.isTerminated {
        second.terminate()
      }
    }
    let reopened = AXUIElementCreateApplication(second.processIdentifier)
    let _: Bool = try await wait("restored folder in the terminal pane") {
      elements(reopened).contains { text($0, "AXValue") == tree.path } ? true : nil
    }
    #expect(try fixture.inventory() == created)
    try await verifyExplicitTerminal(second, in: tree, inventory: inventory)
    try fixture.checkOriginals()
    try await quit(second)
  }

  private func verifyExplicitTerminal(
    _ app: NSRunningApplication, in tree: URL, inventory: WorktreeSessionInventory
  ) async throws {
    try #require(try inventory.names().isEmpty, "Restoration must leave zero live sessions.")
    try await click("local.newTerminal", in: AXUIElementCreateApplication(app.processIdentifier))
    let session: Substring = try await wait("one explicitly started fixture shell") {
      let names = try inventory.names()
      guard let name = names.first else { return nil }
      try #require(names.count == 1 && name.hasPrefix("tamok-"))
      return name
    }
    _ = try await typeLocalWitness(app, directory: tree, file: "proof")
    #expect(try inventory.names() == [session])
  }

  private func socketDirectory(id: String) throws -> URL {
    let sockets = URL(filePath: "/private/tmp/t108-" + String(id.prefix(8)))
    try FileManager.default.createDirectory(
      at: sockets,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    return sockets
  }

  private func submitWorktreeSheets(
    _ fixture: WorktreeFixture, in ui: AXUIElement, inventory: WorktreeSessionInventory
  ) async throws {
    try await click("local.folder." + fixture.main.path, in: ui)
    let baseline = try fixture.inventory()
    try #require(try inventory.names().isEmpty, "Selecting the repository must leave zero live sessions.")
    for branch in ["cancel-me", "other", "sibling", "topic/native"] {
      try await click("local.newWorktree", in: ui)
      try await fill("worktree.branch", value: branch, in: ui)
      let destination = fixture.sibling.deletingLastPathComponent()
        .appending(component: branch.replacingOccurrences(of: "/", with: "-"))
      let head = try fixture.git(["rev-parse", "HEAD"])
      let _: Bool = try await wait("complete worktree preview") {
        let values = elements(ui).map { text($0, "AXValue") }
        return [head, fixture.main.path, destination.path].allSatisfy(values.contains) ? true : nil
      }
      try #require(try inventory.names().isEmpty, "Previewing the worktree must leave zero live sessions.")
      if branch != "cancel-me" {
        try await click("worktree.create", in: ui)
      }
      if branch == "topic/native" {
        break
      }
      if branch != "cancel-me" {
        let _: Bool = try await wait("collision in the worktree sheet") {
          elements(ui).contains { text($0, "AXValue").contains("already exists") } ? true : nil
        }
      }
      try await click("Cancel", in: ui)
      #expect(try fixture.inventory() == baseline)
      try #require(try inventory.names().isEmpty, "Cancelling the preview for \(branch) must leave zero live sessions.")
    }
  }
}
