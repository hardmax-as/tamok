import AppKit
import ApplicationServices
import TamokClient
@testable import TamokWorkspace
import Testing

extension NativeRestoreTests {
  struct Pairings: Decodable {
    let port: UInt16
    let codes: [String]
  }

  @Test(.reservedDesktop, .enabled(if: ProcessInfo.processInfo.environment["TAMOK_UPGRADE_SHELL"] != nil))
  func reopenManagedShellAcrossAppVersions() async throws {
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { throw Failure(step: "AX or event access") }
    let env = ProcessInfo.processInfo.environment
    guard let oldPath = env["TAMOK_OLD_APP"], let newPath = env["TAMOK_NEW_APP"],
          let driver = env["TAMOK_UPGRADE_SHELL"], let receipt = env["TAMOK_UPGRADE_RECEIPT"]
    else {
      throw Failure(step: "missing upgrade fixture paths")
    }
    let old = URL(filePath: oldPath).standardizedFileURL
    let new = URL(filePath: newPath).standardizedFileURL
    let storage = try DisposableWorkspaceKeychain()
    defer { #expect(throws: Never.self) { try storage.remove() } }
    let root = URL(filePath: "/private/tmp").appending(path: "tam93-" + storage.id)
    try FileManager.default.createDirectory(
      at: root,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let worker = Process()
    worker.executableURL = URL(filePath: "/usr/bin/python3")
    worker.arguments = [driver]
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
    // The worker closed its private pipe before publishing ready. Never render the reply.
    let data = pipe.fileHandleForReading.readData(ofLength: 512)
    guard let pairings = try? JSONDecoder().decode(Pairings.self, from: data),
          pairings.port > 0, pairings.codes.count == 2 else { throw Failure(step: "private pairing handshake") }
    let target = Target(id: storage.id, root: root, address: "http://127.0.0.1:\(pairings.port)")
    let remember = env["TAMOK_UPGRADE_REMEMBER"] == "1"
    let first = try await openOlder(old, target, code: pairings.codes[0], remember: remember)
    try Data().write(to: root.appending(path: "offline"))
    try await marker("advanced", in: root, worker: worker)
    let second = try await openNewer(new, target, code: pairings.codes[1], remember: remember)
    try #require(first != second)
    try Data().write(to: root.appending(path: "read"))
    let _: Bool = try await wait("shell witnesses") { worker.isRunning ? nil : true }
    try #require(worker.terminationStatus == 0)
    try Data("passed\n".utf8).write(to: URL(filePath: receipt), options: .withoutOverwriting)
  }

  struct Target {
    let id: String
    let root: URL
    let address: String
  }

  private func openOlder(_ bundle: URL, _ target: Target, code: String, remember: Bool) async throws -> pid_t {
    let first = try await launch(bundle, target.id, home: target.root)
    defer {
      if !first.isTerminated {
        first.forceTerminate()
      }
    }
    let left = AXUIElementCreateApplication(first.processIdentifier)
    try await pair(address: target.address, code: code, mode: remember ? .remember : .legacy, in: left)
    try await select("Upgrade", session: "demo", in: left)
    try await screen(in: left, containing: "./workload")
    try Data().write(to: target.root.appending(path: "go"))
    try await liveScreen(in: left)
    try await quit(first)
    return first.processIdentifier
  }

  private func openNewer(_ bundle: URL, _ target: Target, code: String, remember: Bool) async throws -> pid_t {
    let second = try await launch(bundle, target.id, home: target.root)
    defer {
      if !second.isTerminated {
        second.forceTerminate()
      }
    }
    let right = AXUIElementCreateApplication(second.processIdentifier)
    if !remember {
      let _: Bool = try await wait("new app starts without a paired host") {
        elements(right).contains { element in
          text(element, "AXIdentifier") == "local.newTerminal" ||
            ["AXValue", "AXTitle", "AXDescription"].contains { text(element, $0) == "No hosts added" }
        } ? true : nil
      }
      try await pair(address: target.address, code: code, mode: .temporary, in: right)
      try await select("Upgrade", session: "demo", in: right)
    }
    let proof = try String(contentsOf: target.root.appending(path: "advanced"), encoding: .utf8)
    guard let gapRecord = Int(proof), (0 ..< 199).contains(gapRecord) else { throw Failure(step: "gap record") }
    try await liveScreen(in: right, record: gapRecord)
    try Data().write(to: target.root.appending(path: "online"))
    let reference = target.root.appending(path: "final.vt")
    let _: Bool = try await wait("verified observer grid") {
      FileManager.default.fileExists(atPath: reference.path) ? true : nil
    }
    let expected = try VTSanitizer.plainText(String(contentsOf: reference, encoding: .utf8))
    guard expected.contains("000"), expected.contains("199"), expected.contains("COMPLETE") else {
      throw Failure(step: "numbered reference screen")
    }
    let _: Bool = try await wait("complete native screen equals verified keeper preview") {
      elements(right).contains { text($0, "AXValue") == expected } ? true : nil
    }
    try await quit(second)
    return second.processIdentifier
  }

  func marker(_ name: String, in root: URL, worker: Process) async throws {
    let alive: Bool = try await wait(name) {
      if !worker.isRunning {
        return false
      }
      return FileManager.default.fileExists(atPath: root.appending(path: name).path) ? true : nil
    }
    guard alive else { throw Failure(step: "shell worker exited before " + name) }
  }

  private func liveScreen(in root: AXUIElement, record: Int = 0) async throws {
    let number = String(format: "%03d", record)
    let _: Bool = try await wait("in-progress numbered output in native reader") {
      elements(root).contains {
        let value = text($0, "AXValue")
        return value.contains("START") && value.contains(number) && !value.contains("COMPLETE")
      } ? true : nil
    }
  }

  func screen(in root: AXUIElement, containing marker: String) async throws {
    let _: Bool = try await wait("native reader " + marker) {
      elements(root).contains { text($0, "AXValue").contains(marker) } ? true : nil
    }
  }
}
