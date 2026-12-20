import Foundation
import Security
import TamokClient
@testable import TamokWorkspace
import Testing

struct DisposableWorkspaceKeychain {
  let id: String
  let directory: URL
  let keychain: SecKeychain
  var store: WorkspaceKeychain {
    WorkspaceKeychain(disposablePath: directory.appending(path: "hosts.keychain").path)
  }

  init() throws {
    id = UUID().uuidString
    directory = FileManager.default.temporaryDirectory.appending(path: id)
    try FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    var created: SecKeychain?
    let password = Array(UUID().uuidString.utf8)
    let path = directory.appending(path: "hosts.keychain").path
    let status = password.withUnsafeBytes {
      SecKeychainCreate(path, UInt32($0.count), $0.baseAddress, false, nil, &created)
    }
    guard status == errSecSuccess, let created else {
      try? FileManager.default.removeItem(at: directory)
      throw CredentialStoreError.keychain(status)
    }
    keychain = created
  }

  func remove() throws {
    UserDefaults(suiteName: "local.tamok.test." + id)?.removePersistentDomain(forName: "local.tamok.test." + id)
    let status = SecKeychainDelete(keychain)
    guard status == errSecSuccess else { throw CredentialStoreError.keychain(status) }
    try FileManager.default.removeItem(at: directory)
  }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceKeychainTests {
  @Test func saveReplaceDeleteAndRejectLockedKeychain() throws {
    let storage = try DisposableWorkspaceKeychain()
    defer { #expect(throws: Never.self) { try storage.remove() } }
    let store = storage.store
    let endpoint = try HostEndpoint(userInput: "http://127.0.0.1:1234")
    var record = HostRecord(
      id: HostRecord.newID(),
      endpoint: endpoint,
      deviceId: "fixture",
      token: UUID().uuidString,
      hostName: "North",
      pairedAt: .now
    )
    let other = try HostRecord(
      id: HostRecord.newID(),
      endpoint: HostEndpoint(userInput: "http://127.0.0.1:5678"),
      deviceId: "fixture",
      token: UUID().uuidString,
      hostName: "South",
      pairedAt: .now
    )
    try store.save(record)
    try store.save(other)
    record.token = UUID().uuidString
    try store.save(record)
    // Compare inside a Bool so a failure can never print a record or either secret.
    let loaded = try store.load()
    let matches = loaded.count == 2 && loaded.contains { $0.record == record } && loaded.contains { $0.record == other }
    #expect(matches)
    try store.delete(id: record.id)
    try store.delete(id: record.id)
    let surviving = try store.load().map(\.id)
    #expect(surviving == [other.id])
    try #require(SecKeychainLock(storage.keychain) == errSecSuccess)
    #expect(throws: CredentialStoreError.keychain(errSecInteractionNotAllowed)) { _ = try store.load() }
    #expect(throws: CredentialStoreError.keychain(errSecInteractionNotAllowed)) { try store.delete(id: other.id) }
  }
}

extension WorkspaceKeychainTests {
  @Test func disposableLaunchUsesItsOwnStores() async throws {
    let storage = try DisposableWorkspaceKeychain()
    defer { #expect(throws: Never.self) { try storage.remove() } }
    #if !TAMOK_KEYBOARD_FIXTURE || DEBUG
      try #require(ProcessInfo.processInfo.environment["TAMOK_EXPECT_OPTIMIZED_FIXTURE"] != "1")
    #endif
    let workspace = TamokWorkspaceApp.pairedWorkspace(disposableID: storage.id)
    let board = MacTerminalSurface.KeyboardGrid.pasteboard(disposableID: storage.id)
    #if DEBUG || TAMOK_KEYBOARD_FIXTURE
      defer { board?.releaseGlobally() }
      #expect(board?.name.rawValue == "local.tamok.test." + storage.id)
      let local = try #require(workspace.local)
      let home = LocalRepositories.resolvedPath(storage.directory.path)
      #expect(local.folder == home)
      #expect(local.agentDirectories == [home + "/.local/bin", "/usr/bin", "/bin"])
      await workspace.start(restoring: nil)
      #expect(workspace.canRemember)
      workspace.showPairedReaders()
      workspace.layout.newTab()
      let defaults = UserDefaults(suiteName: "local.tamok.test." + storage.id)
      let archive = defaults?.data(forKey: "workspace.pairedLayout.contexts")
      let saved = try #require(WorkspaceContexts.read(archive))
      #expect(saved.path == nil && saved.paired == workspace.layout)
      try #require(SecKeychainLock(storage.keychain) == errSecSuccess)
      let locked = TamokWorkspaceApp.pairedWorkspace(disposableID: storage.id)
      await locked.start(restoring: nil)
      #expect(!locked.canRemember)
    #else
      #expect(workspace.local == nil && !workspace.canRemember && board == nil)
    #endif
    let invalid = TamokWorkspaceApp.pairedWorkspace(disposableID: "invalid")
    #expect(invalid.local == nil && !invalid.canRemember)
    #expect(MacTerminalSurface.KeyboardGrid.pasteboard(disposableID: "invalid") == nil)
    #if TAMOK_KEYBOARD_FIXTURE
      let missing = TamokWorkspaceApp.pairedWorkspace(disposableID: nil)
      #expect(missing.local == nil && !missing.canRemember)
      #expect(MacTerminalSurface.KeyboardGrid.pasteboard(disposableID: nil) == nil)
    #endif
  }
}
