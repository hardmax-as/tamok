#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

struct PiStatusFixture {
  let directory: PiStatusDirectory
  let marker: URL
  let file: URL
  let writer: FileHandle

  init(_ temp: TempDirectory) throws {
    let path = try #require(FileAccessPolicy.realPath(temp.url.path))
    directory = PiStatusDirectory(path: path + "/status")
    let root = URL(fileURLWithPath: directory.path)
    if !FileManager.default.fileExists(atPath: root.path) {
      try FileManager.default.createDirectory(
        at: root,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
      )
      try FileManager.default.createSymbolicLink(
        at: root.appending(path: "index.ts"),
        withDestinationURL: temp.write("module.ts", "")
      )
    }
    marker = root.appending(path: "index.ts")
    file = root.appending(path: "live-\(getpid())-\(UUID().uuidString).json")
    let fd = PlatformC.open(file.path, O_CREAT | O_EXCL | O_RDWR, 0o600)
    writer = try FileHandle(fileDescriptor: #require(fd >= 0 ? fd : nil), closeOnDealloc: true)
  }

  func publish(_ run: String, prompt: String? = nil, session: String = "fixture-session", version: Int = 1) throws {
    var fields: [String: Any] = [
      "version": version, "pid": getpid(), "fd": writer.fileDescriptor, "run": run,
      "at": Int64(Date.now.timeIntervalSince1970 * 1000), "session": session,
    ]
    fields["prompt"] = prompt
    let data = try JSONSerialization.data(withJSONObject: fields)
    try writer.seek(toOffset: 0)
    try writer.write(contentsOf: data)
    try writer.truncate(atOffset: UInt64(data.count))
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PiStatusTests {
  @Test(.enabled(if: ExecutableLocator.find("node") != nil))
  func readsTheExtensionAcrossProcessesAndDropsItsAbandonedReport() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let profile = try #require(FileAccessPolicy.realPath(temp.url.path))
    let folder = temp.url.appending(path: "extensions/tamok-status")
    try FileManager.default.createDirectory(
      at: folder,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let host = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    try FileManager.default.createSymbolicLink(
      at: folder.appending(path: "index.ts"),
      withDestinationURL: host.appending(path: "pi/status.ts")
    )
    let node = Process(), input = Pipe()
    node.executableURL = try URL(fileURLWithPath: #require(ExecutableLocator.find("node")))
    node.arguments = [Fixture.url("synthetic/pi/status-child.mjs").path]
    node.environment = ["PI_CODING_AGENT_DIR": profile]
    node.standardInput = input
    try node.run()
    defer {
      try? input.fileHandleForWriting.close()
      node.waitUntilExit()
    }
    let status = PiStatusDirectory(path: profile + "/extensions/tamok-status")
    let deadline = ContinuousClock.now + .seconds(8)
    while status.reports()["fixture-session"]?.state != .needsYou(reason: .permission), node.isRunning,
          ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(status.reports()["fixture-session"]?.state == .needsYou(reason: .permission))
    try input.fileHandleForWriting.close()
    node.waitUntilExit()
    #expect(node.terminationStatus == 0)
    #expect(status.reports().isEmpty)
  }

  @Test func liveOnlyStateRequiresAnOpenWriterAndExplicitInstallation() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let fixture = try PiStatusFixture(temp)
    let source = PiSessionSource(directory: { nil }, status: { fixture.directory })
    func check(_ run: String, prompt: String? = nil, expect state: SessionState) async throws {
      try fixture.publish(run, prompt: prompt)
      let row = try #require(try await source.discover().first)
      #expect(row.state == state && row.statusSource == .hook && row.capabilities.isEmpty)
    }
    try await check("agent_start", expect: .working)
    try await check("agent_end", expect: .working)
    try await check("agent_settled", expect: .idle)
    try await check("agent_start", prompt: "confirm", expect: .needsYou(reason: .permission))
    try await check("agent_end", prompt: "input", expect: .needsYou(reason: .question))
    try fixture.publish("agent_start", prompt: "input", version: 2)
    #expect(try await source.discover().isEmpty)
    try fixture.publish("agent_start", prompt: "custom")
    #expect(try await source.discover().isEmpty)
    try fixture.writer.truncate(atOffset: 1025)
    #expect(try await source.discover().isEmpty)
    try fixture.publish("blocked")
    #expect(try await source.discover().isEmpty)
    try fixture.publish("agent_start", prompt: "select")
    let second = try PiStatusFixture(temp)
    try second.publish("agent_start")
    #expect(try await source.discover().isEmpty)
    try second.writer.close()
    #expect(try await source.discover().first?.state == .needsYou(reason: .question))
    try fixture.writer.close() // Crash leaves the file behind. Its old fd no longer owns this inode.
    #expect(try await source.discover().isEmpty)
    let restarted = try PiStatusFixture(temp)
    try restarted.publish("agent_start")
    #expect(try await source.discover().count == 1)
    try FileManager.default.removeItem(at: fixture.marker)
    #expect(try await source.discover().isEmpty)
  }
}
