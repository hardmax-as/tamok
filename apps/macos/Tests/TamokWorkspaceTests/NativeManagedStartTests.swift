import AppKit
import ApplicationServices
import TamokClient
@testable import TamokWorkspace
import Testing

extension NativeRestoreTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_START_DRIVER"] != nil))
  func startAndReopenManagedShell() async throws {
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { throw Failure(step: "AX or event access") }
    let env = ProcessInfo.processInfo.environment
    let bundle = try URL(filePath: #require(env["TAMOK_TEST_WORKSPACE"])).standardizedFileURL
    let storage = try DisposableWorkspaceKeychain()
    defer { #expect(throws: Never.self) { try storage.remove() } }
    let root = URL(filePath: "/private/tmp").appending(path: "tam97-" + storage.id.prefix(12))
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let worker = Process()
    worker.executableURL = URL(filePath: "/usr/bin/python3")
    worker.arguments = try [#require(env["TAMOK_TEST_START_DRIVER"])]
    worker.currentDirectoryURL = root
    let pipe = ProcessLaunch.pipe()
    worker.standardOutput = pipe
    try worker.run()
    defer {
      if worker.isRunning {
        worker.terminate()
      }
      worker.waitUntilExit()
    }
    try await marker("ready", in: root, worker: worker)
    guard let reply = try? JSONDecoder().decode(Pairings.self, from: pipe.fileHandleForReading.readData(ofLength: 512)),
          reply.codes.count == 2 else { throw Failure(step: "private handshake") }
    let target = Target(id: storage.id, root: root, address: "http://127.0.0.1:\(reply.port)")
    try await checkReaders(bundle, target: target, codes: reply.codes, worker: worker)
  }

  private func checkReaders(_ bundle: URL, target: Target, codes: [String], worker: Process) async throws {
    let endpoint = try HostEndpoint(userInput: target.address)
    let network = WorkspaceNetwork.makeSession()
    defer { network.invalidateAndCancel() }
    let phone = try await PairingClient(session: network).pair(
      endpoint: endpoint,
      code: codes[1],
      deviceName: "Phone observer"
    )
    let store = HostStore()
    let observer = HostConnection(store: store, deviceId: phone.deviceId) {
      WorkspaceTransport(endpoint: endpoint, token: phone.token, session: network)
    }
    await observer.start()
    do {
      let (id, pane) = try await confirmShell(
        bundle,
        target: target,
        code: codes[0],
        worker: worker,
        store: store
      )
      await observer.subscribe(sessionId: id)
      let _: Bool = try await wait("phone reader") { store.screens[id]?.vt.contains("rosta$") == true ? true : nil }
      try Data().write(to: target.root.appending(path: "quit"))
      try await marker("restarted", in: target.root, worker: worker)
      try await verifyReopened(bundle, target: target, session: id, pane: pane)
      try Data().write(to: target.root.appending(path: "reopened"))
      try await marker("exited", in: target.root, worker: worker)
      let _: Bool = try await wait("observer removes only exited shell") {
        store.sessions.count == 1 && store.sessions["keeper:idle"] != nil ? true : nil
      }
      try Data().write(to: target.root.appending(path: "observed"))
      let _: Bool = try await wait("driver verified exit") { worker.isRunning ? nil : true }
      try #require(worker.terminationStatus == 0)
    } catch {
      await observer.stop()
      throw error
    }
    await observer.stop()
  }

  private func confirmShell(
    _ bundle: URL, target: Target, code: String, worker: Process, store: HostStore
  ) async throws -> (String, String) {
    let first = try await launch(bundle, target.id, home: target.root)
    defer {
      if !first.isTerminated {
        first.forceTerminate()
      }
    }
    let ui = AXUIElementCreateApplication(first.processIdentifier)
    try await pair(address: target.address, code: code, mode: .remember, in: ui)
    try await chooseWorktree(target.root, in: ui)
    try await click("Cancel", in: ui)
    try Data().write(to: target.root.appending(path: "cancelled"))
    try await marker("cancel-ok", in: target.root, worker: worker)
    try await chooseWorktree(target.root, in: ui)
    try await click("shell.confirm", in: ui)
    try await screen(in: ui, containing: "rosta$")
    let id = try await wait("phone sees exactly two shells") {
      store.sessions.count == 2 ? store.sessions.keys.first { $0.hasPrefix("keeper:s-") } : nil
    }
    let pane = try await shellHeading(id, in: ui)
    try await quit(first)
    return (id, pane)
  }

  private func verifyReopened(_ bundle: URL, target: Target, session id: String, pane: String) async throws {
    let second = try await launch(bundle, target.id, home: target.root)
    defer {
      if !second.isTerminated {
        second.forceTerminate()
      }
    }
    let restored = AXUIElementCreateApplication(second.processIdentifier)
    try await screen(in: restored, containing: "rosta$")
    let reopenedPane = try await shellHeading(id, in: restored)
    try #require(pane == reopenedPane)
    try await quit(second)
  }

  private func chooseWorktree(_ root: URL, in ui: AXUIElement) async throws {
    try await click("workspace.newShell", in: ui)
    try await click("shell.directory." + root.appending(path: "chosen worktree").path, in: ui)
    _ = try await control("shell.confirm", in: ui)
    let _: Bool = try await wait("shell and backend preview") {
      let values = Set(elements(ui).map { text($0, "AXValue") })
      return values.contains("/bin/bash") && values.contains("rosta") ? true : nil
    }
  }

  private func shellHeading(_ id: String, in ui: AXUIElement) async throws -> String {
    try await wait("selected shell pane") {
      let name = String(id.dropFirst("keeper:".count))
      return elements(ui).first {
        text($0, "AXIdentifier").hasPrefix("reader.tab.") &&
          (text($0, "AXTitle") + text($0, "AXDescription")).contains(name)
      }.map { text($0, "AXIdentifier") }
    }
  }
}
