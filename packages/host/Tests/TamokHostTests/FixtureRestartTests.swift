import Foundation
@testable import TamokHost
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

private final class FixtureTestBundle: NSObject {}

@Suite(.timeLimit(.minutes(4)))
struct FixtureRestartTests {
  @Test func restartExitsWithTheSupervisorsStatusAndReusesThePort() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (first, log) = try start(in: directory, port: 0)
    defer {
      if first.isRunning {
        first.terminate()
      }
    }
    try await eventually(timeout: .seconds(90)) { try listeningPort(log) != nil }
    let announcedCode = try String(contentsOf: log, encoding: .utf8).contains("fixture pairing code:")
    #expect(!announcedCode)
    let port = try #require(try listeningPort(log))
    let base = try #require(URL(string: "http://127.0.0.1:\(port)"))
    let original = try await instance(at: base)
    var request = URLRequest(url: base.appending(path: "fixtures/restart"), timeoutInterval: 10)
    request.httpMethod = "POST"
    request.allHTTPHeaderFields = FixtureModeTests.bearer
    let (_, receipt) = try await URLSession.shared.data(for: request)
    #expect((receipt as? HTTPURLResponse)?.statusCode == 200)
    try await eventually(timeout: .seconds(15)) { !first.isRunning }
    try #require(first.terminationReason == .exit && first.terminationStatus == FixtureControl.restartExitCode)

    let (second, secondLog) = try start(in: directory, port: port)
    defer {
      if second.isRunning {
        second.terminate()
      }
    }
    try await eventually(timeout: .seconds(90)) { try listeningPort(secondLog) == port }
    #expect(try await instance(at: base) != original)
  }

  private func start(in directory: URL, port: Int) throws -> (Process, URL) {
    let log = directory.appending(path: "listen-\(port).log")
    try Data().write(to: log)
    let output = try FileHandle(forWritingTo: log)
    defer { try? output.close() }
    let child = Process()
    let bundleBase = Bundle(for: FixtureTestBundle.self).bundleURL
    let directBinary = bundleBase.appending(path: "tamok-host")
    child.executableURL = FileManager.default.isExecutableFile(atPath: directBinary.path)
      ? directBinary
      : bundleBase.deletingLastPathComponent().appending(path: "tamok-host")
    child.currentDirectoryURL = directory
    child.arguments = ["serve", "--fixtures", "--port", String(port)]
    child.environment = [
      "PATH": "/usr/bin:/bin",
      "TAMOK_DATA_DIR": directory.path,
      "TAMOK_FIXTURE_PAIRING_CODE": FixtureModeTests.code,
    ]
    child.standardError = output
    child.standardOutput = FileHandle.nullDevice
    try child.run()
    return (child, log)
  }

  private func listeningPort(_ log: URL) throws -> Int? {
    let text = try String(contentsOf: log, encoding: .utf8)
    return text.firstMatch(of: /listening on http:\/\/127\.0\.0\.1:(\d+) \(fixtures\)/).flatMap { Int($0.1) }
  }

  private func instance(at base: URL) async throws -> String {
    var request = URLRequest(
      url: base.appending(path: "fixtures/state"),
      cachePolicy: .reloadIgnoringLocalCacheData,
      timeoutInterval: 10
    )
    request.allHTTPHeaderFields = FixtureModeTests.bearer
    let (data, _) = try await URLSession.shared.data(for: request)
    return try JSONDecoder().decode(Instance.self, from: data).instance
  }

  private struct Instance: Decodable {
    var instance: String
  }
}
