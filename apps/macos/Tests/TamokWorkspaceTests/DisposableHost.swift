import Darwin
import Foundation
import TamokClient
@testable import TamokWorkspace

/// Only this test's child announces its bound port. Its startup output (including its code)
/// stays in a private pipe and is never included in a test failure.
final class DisposableHost {
  enum Failure: Error { case startup, readiness(fixtures: Bool, restart: Bool, running: Bool), control, recordedInput }
  private(set) var code = ""
  let directory: URL
  private let binary: URL
  private var child: Process?
  private var port = 0
  private let session = WorkspaceNetwork.makeSession()

  var processID: pid_t? {
    child?.processIdentifier
  }

  var address: String {
    "http://127.0.0.1:\(port)"
  }

  init(binary: URL, name: String) throws {
    self.binary = binary
    directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
    )
    let config = try JSONEncoder().encode(["hostName": name])
    try config.write(to: directory.appending(path: "config.json"))
  }

  private var environment: [String: String] {
    [
      "PATH": "/usr/bin:/bin", "HOME": directory.path, "TAMOK_DATA_DIR": directory.path,
      "TAMOK_FIXTURE_PREVIEW_KEYCHAIN": directory.appending(path: "unavailable.keychain").path,
    ]
  }

  func start(
    keepers: URL? = nil,
    sizeDevice: String? = nil,
    prepareShell: Bool = false,
    zmx: URL? = nil,
    terminalDevice: String? = nil
  ) async throws {
    let process = Process()
    process.executableURL = binary
    process.arguments = ["serve", "--port", String(port)] + (keepers == nil && zmx == nil ? ["--fixtures"] : [])
    process.environment = environment
    if let zmx {
      process.environment?["ZMX_DIR"] = zmx.path
      process.environment?["TAMOK_ZMX_ONLY"] = "1"
    }
    process.environment?["TAMOK_TERMINAL_DEVICES"] = terminalDevice
    process.environment?["TAMOK_KEEPER_ONLY_DIRECTORY"] = keepers?.path
    process.environment?["TAMOK_KEEPER_SIZE_DEVICES"] = sizeDevice
    if prepareShell {
      process.environment?["TAMOK_KEEPER_MANAGED_SEND"] = "1"
    }
    process.currentDirectoryURL = directory
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    let output = ProcessLaunch.pipe()
    process.standardError = output
    try process.run()
    child = process

    try await readStartup(process, output: output, fixtures: keepers == nil && zmx == nil)
  }

  private func readStartup(_ process: Process, output: Pipe, fixtures: Bool) async throws {
    let fd = output.fileHandleForReading.fileDescriptor
    guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.startup }
    let deadline = ContinuousClock.now.advanced(by: .seconds(45))
    let listening = if fixtures {
      /listening on http:\/\/127\.0\.0\.1:([0-9]+) \(fixtures\)/
    } else {
      /listening on http:\/\/127\.0\.0\.1:([0-9]+)\n/
    }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while process.isRunning, ContinuousClock.now < deadline, data.count < 65536 {
      let count = read(fd, &buffer, buffer.count)
      if count > 0 {
        data.append(contentsOf: buffer.prefix(count))
        if let line = String(bytes: data, encoding: .utf8),
           let match = line.firstMatch(of: listening),
           let bound = Int(match.1), bound > 0, port == 0 || port == bound
        {
          if fixtures {
            guard let pairing = line.firstMatch(of: #/fixture pairing code: ([A-Za-z0-9]+) /#) else { continue }
            code = String(pairing.1)
          }
          port = bound
          return
        }
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw Failure.readiness(fixtures: fixtures, restart: port != 0, running: process.isRunning)
  }

  /// The regular keeper-only host uses one fresh CLI pairing code per device.
  func pairingCode() throws -> String {
    let text = try command(["pair"])
    guard let match = text.firstMatch(of: #/Pairing code: ([A-Za-z0-9]{4}-[A-Za-z0-9]{4}) /#) else {
      throw Failure.control
    }
    return String(match.1)
  }

  func pairedReader(_ store: HostStore) async throws -> HostConnection {
    let endpoint = try HostEndpoint(userInput: address)
    let device = try await PairingClient().pair(endpoint: endpoint, code: pairingCode(), deviceName: "Phone reader")
    let reader = HostConnection(store: store, deviceId: device.deviceId) {
      WebSocketTransport(endpoint: endpoint, token: device.token)
    }
    await reader.start()
    return reader
  }

  func pairedIDs() throws -> [String] {
    try command(["devices", "list"]).split(separator: "\n").compactMap { line in
      guard line.contains("  paired "), let id = line.split(separator: " ").first else { return nil }
      return String(id)
    }
  }

  private func command(_ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = binary
    process.arguments = arguments
    process.environment = environment
    process.currentDirectoryURL = directory
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let output = ProcessLaunch.pipe()
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0, data.count <= 65536, let text = String(data: data, encoding: .utf8) else {
      throw Failure.control
    }
    return text
  }

  /// A host that ignores TERM (TAM-169) gets KILL after ten seconds. Waiting forever blocked the main actor and
  /// with it every other test in the run.
  func stop() {
    if let child, child.isRunning {
      child.terminate()
      let deadline = Date.now.addingTimeInterval(10)
      while child.isRunning, Date.now < deadline {
        Thread.sleep(forTimeInterval: 0.05)
      }
      if child.isRunning {
        let note = "DisposableHost: pid \(child.processIdentifier) ignored TERM, sent KILL\n"
        FileHandle.standardError.write(Data(note.utf8))
        kill(child.processIdentifier, SIGKILL)
      }
      child.waitUntilExit()
    }
    child = nil
  }

  func remove() throws {
    stop()
    session.invalidateAndCancel()
    try FileManager.default.removeItem(at: directory)
  }

  func setAuthState(_ state: String) async throws {
    _ = try await control("sessions/state", body: ["sessionId": "fixture:auth", "state": state])
  }

  func assertNoWrites(revokedDevice: String? = nil) async throws {
    let data = try await control("state")
    // Inspect only metadata. Never render terminal input or audit entries in test output.
    guard let state = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let writes = state["writes"] as? [Any], writes.isEmpty,
          let audit = state["audit"] as? [[String: Any]] else { throw Failure.recordedInput }
    if let revokedDevice {
      // The revocation's intent ("requested") comes before its outcome.
      guard audit.compactMap({ $0["result"] as? String }) == ["requested", "ok"], audit.allSatisfy({
        $0["kind"] as? String == "revokeDevice" && $0["detail"] as? String == revokedDevice
          && $0["deviceId"] as? String == revokedDevice && $0["byteCount"] as? Int == 0
      }) else { throw Failure.recordedInput }
    } else if !audit.isEmpty {
      throw Failure.recordedInput
    }
  }

  private func control(_ path: String, body: [String: String]? = nil) async throws -> Data {
    guard child?.isRunning == true, let url = URL(string: address + "/fixtures/" + path) else { throw Failure.control }
    var request = URLRequest(url: url, timeoutInterval: 5)
    request.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization")
    if let body {
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONEncoder().encode(body)
    }
    let (data, response) = try await session.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.control }
    return data
  }
}
