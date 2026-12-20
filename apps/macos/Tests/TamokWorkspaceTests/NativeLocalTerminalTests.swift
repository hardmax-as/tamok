import AppKit
import ApplicationServices
import TamokClient
@testable import TamokWorkspace
import Testing

extension NativeRestoreTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_ALLOW_FOREGROUND_TESTS"] == "1" &&
      ProcessInfo.processInfo.environment["TAMOK_TEST_LOCAL_BUNDLE"] != nil))
  func installedLocalWorkspaceFocusesAndReopensThePhoneSession() async throws {
    guard AXIsProcessTrusted() else { throw Failure(step: "Accessibility unavailable") }
    let env = ProcessInfo.processInfo.environment
    let bundle = try URL(filePath: #require(env["TAMOK_TEST_LOCAL_BUNDLE"])).standardizedFileURL
    let binary = try URL(filePath: #require(env["TAMOK_TEST_LOCAL_ZMX_HOST"]))
    let storage = try DisposableWorkspaceKeychain()
    defer { try? storage.remove() }
    let repo = storage.directory.appending(path: "development/test-repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    let folder = URL(fileURLWithPath: LocalRepositories.resolvedPath(repo.path))
    try #require(LocalCommand.read("/usr/bin/git", ["-C", folder.path, "init", "-b", "main"]) != nil)
    let sockets = URL(fileURLWithPath: "/tmp/t107-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(
      at: sockets,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: sockets) }
    let host = try DisposableHost(binary: binary, name: "Local GUI")
    defer { try? host.remove() }
    try await host.start(zmx: sockets)
    let store = HostStore()
    let reader = try await host.pairedReader(store)
    let pairings = try host.pairedIDs()
    let _: Bool = try await wait("already paired phone") { store.connection.isLive ? true : nil }
    let service = [
      "ZMX_DIR": sockets.path,
      "ZDOTDIR": storage.directory.path,
      "HOME": storage.directory.path,
      "TAMOK_DATA_DIR": host.directory.path,
    ]
    defer { cleanLocalShells(environment: service) }
    let openBundle = {
      let app = try await self.launch(bundle, storage.id, home: storage.directory, environment: service)
      app.activate()
      let _: Bool = try await self.wait("disposable workspace is active") { app.isActive ? true : nil }
      return app
    }
    try await verifyLocalReopen(openBundle: openBundle, folder: folder, reader: reader, store: store)
    #expect(try host.pairedIDs() == pairings)
    await reader.stop()
  }

  func cleanLocalShells(environment: [String: String]) {
    // Only names from this test's mode-0700 namespace are eligible for cleanup.
    guard let backend = LocalZmx.resolve(
            home: FileManager.default.homeDirectoryForCurrentUser,
            environment: environment
          ),
          let bytes = LocalCommand.read(backend.executable, ["ls", "--short"], environment: environment),
          let names = String(bytes: bytes, encoding: .utf8) else { return }
    for name in names.split(separator: "\n") where name.hasPrefix("tamok-") {
      _ = LocalCommand.read(backend.executable, ["kill", "--force", String(name)], environment: environment)
    }
  }

  private func verifyLocalReopen(
    openBundle: () async throws -> NSRunningApplication, folder: URL, reader: HostConnection, store: HostStore
  ) async throws {
    func withWindow(_ check: (NSRunningApplication) async throws -> String) async throws -> String {
      let app = try await openBundle()
      do {
        let proof = try await check(app)
        try await quit(app)
        return proof
      } catch {
        if !app.isTerminated {
          app.forceTerminate()
        }
        throw error
      }
    }
    let first = try await withWindow { app in
      let ui = AXUIElementCreateApplication(app.processIdentifier)
      try await click("local.folder." + folder.path, in: ui)
      #expect(store.sessions.isEmpty)
      try await click("local.newTerminal", in: ui)
      let proof = try await typeLocalWitness(app, directory: folder, file: "first")
      let id: String = try await wait("phone discovers the local PTY") {
        store.sessions.keys.first { $0.hasPrefix("zmx:tamok-") }
      }
      await reader.subscribe(sessionId: id)
      let _: Bool = try await wait("phone reads terminal output") {
        store.screens[id]?.vt.contains("TAMOK-GUI-READY") == true ? true : nil
      }
      return proof
    }
    // The restored tab reattaches without Resume Terminal and takes the keyboard.
    let second = try await withWindow { reopened in
      try await typeLocalWitness(reopened, directory: folder, file: "second")
    }
    #expect(first == second)
  }

  func typeLocalWitness(_ app: NSRunningApplication, directory: URL, file: String) async throws -> String {
    let root = AXUIElementCreateApplication(app.processIdentifier)
    let _: Bool = try await wait("terminal has keyboard focus") {
      guard let focused = attribute(root, "AXFocusedUIElement"),
            CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
      let element = unsafeDowncast(focused, to: AXUIElement.self)
      return text(element, "AXIdentifier") == "local.terminal" ? true : nil
    }
    let command = "printf '%s\\n' \"$$\" \"$PWD\" > \(file); echo TAMOK-GUI-READY"
    for unit in command.utf16 {
      postLocalKey(to: app, code: 0, unit: unit)
    }
    postLocalKey(to: app, code: 36, unit: nil)
    let proof: String = try await wait("shell recorded PID and cwd") {
      guard let proof = try? String(contentsOf: directory.appending(path: file), encoding: .utf8),
            proof.split(separator: "\n").count == 2 else { return nil }
      return proof
    }
    #expect(proof.split(separator: "\n").last.map(String.init) == directory.path)
    return proof
  }

  private func postLocalKey(to app: NSRunningApplication, code: CGKeyCode, unit: UInt16?) {
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
      event?.flags = []
      if let unit {
        event?.keyboardSetUnicodeString(stringLength: 1, unicodeString: [unit])
      }
      event?.postToPid(app.processIdentifier)
    }
  }
}
