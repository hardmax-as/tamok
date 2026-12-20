#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct HookProgramOutputTests {
  @Test func installedEventsEmitRootRecordsWithoutPayloadText() {
    for agent in [StartAgent.claude, .codex] {
      let app = agent == .claude ? "claude-code" : "codex"
      let cases = [
        ("PreToolUse", "", "working"), ("PostToolUse", "", "working"),
        ("PermissionRequest", "", "blocked:kind=permission"),
        ("PreToolUse", "AskUserQuestion", "blocked:kind=question"), ("Stop", "", "done"),
      ]
      for (event, tool, state) in cases {
        let actual = HookProgramOutput.status(agent: agent, event: event, payload: ["tool_name": tool, "msg": "\u{7}"])
        #expect(actual == Data("\u{1B}]7501;state=\(state):app=\(app)\u{1B}\\".utf8))
      }
    }
    #expect(HookProgramOutput.status(agent: .claude, event: "Notification", payload: [:]) == nil)
  }

  @Test func signedResumeUsesOwnerFolderAndFixedArguments() throws {
    let id = UUID().uuidString.lowercased()
    let cwd = "/tmp/fixture with spaces"
    let token = "dummy-token-replace-me"
    var env = ["HOME": "/fixture", "TAMOK_KEEPER_INITIAL_HOME": "/fixture", "OSC7577_TOKEN": token]
    let payload = ["session_id": id, "cwd": cwd, "argv": "ignored"]
    func report(_ agent: StartAgent, event: String = "SessionStart") -> Data? {
      HookProgramOutput.resume(
        owner: .init(agent: agent, executable: "/fixture/" + agent.rawValue, pid: 123),
        event: event, payload: payload, environment: env
      )
    }
    for agent in [StartAgent.claude, .codex] {
      let frame = try #require(report(agent).flatMap { String(data: $0, encoding: .utf8) })
      #expect(frame.hasPrefix("\u{1B}]7577;pid=123:time=") && frame.hasSuffix("\u{1B}\\"))
      let parts = String(frame.dropFirst(7).dropLast(2)).components(separatedBy: ":mac=")
      try #require(parts.count == 2)
      let hash = SHA256.hash(data: Data((parts[0] + ":" + token).utf8))
      #expect(parts[1] == hash.map { String(format: "%02x", $0) }.joined())
      let args = ["/fixture/" + agent.rawValue, agent == .claude ? "--resume" : "resume", id]
      let argv = args.map { Data($0.utf8).base64EncodedString() }.joined(separator: ",")
      #expect(parts[0].hasSuffix(":argv=" + argv + ":cwd=" + Data(cwd.utf8).base64EncodedString()))
      #expect(!frame.contains(token))
      #expect(report(agent, event: "Stop") == nil)
    }
    env["CODEX_HOME"] = "/alternate"
    #expect(report(.codex) == nil)
    for token in [nil, "", "too-short", String(repeating: "!", count: 32), String(repeating: "a", count: 65)] {
      env["OSC7577_TOKEN"] = token
      #expect(report(.claude) == nil)
    }
  }

  @Test func forwarderWritesOnlyOnExplicitOptIn() async throws {
    let directory = try TempDirectory()
    defer { directory.cleanup() }
    for setting in [nil, "0", "true", "1"] {
      let env = setting.map { ["TAMOK_HOOK_PROGRAM_STATUS": $0] } ?? [:]
      let body = Data(#"{"hook_event_name":"Stop"}"#.utf8)
      let request = try #require(HookForwarder.request(
        agent: "codex", arguments: ["Stop", "--socket", directory.url.appending(path: "absent").path],
        stdin: body, environment: env
      ))
      let output = Mutex(Data())
      await HookForwarder.deliver(request, agent: "codex", event: "Stop", environment: env) { agent, event, data, _ in
        #expect(agent == "codex" && event == "Stop" && data == body)
        output.withLock { $0.append(contentsOf: [1]) }
      } reply: { #expect($0.isEmpty) }
      #expect(output.withLock { $0.count } == (setting == "1" ? 1 : 0))
    }
  }

  @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")), arguments: [false, true])
  func detachedHookWritesOnlyToForegroundTerminalOutput(full: Bool) throws {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appending(path: "Fixtures/hook-program-terminal.py")
    process.arguments = [script.path, full ? "full" : "empty"]
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    defer { try? input.fileHandleForWriting.close() }
    let reader = output.fileHandleForReading
    let line = try #require(String(data: reader.availableData, encoding: .utf8))
    let owner = try #require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)))
    func send(_ body: String) {
      HookProgramOutput.publish("codex", "Stop", Data(body.utf8), [:]) {
        .init(agent: $0, executable: "/fixture/codex", pid: owner)
      }
    }
    let frame = try #require(HookProgramOutput.status(agent: .codex, event: "Stop", payload: [:]))
    let start = ContinuousClock.now
    send(#"{"hook_event_name":"Stop","parent_thread_id":"child"}"#)
    send(#"{"hook_event_name":"SessionStart"}"#)
    send(#"{"hook_event_name":"Stop","session_id":"fixture"}"#)
    #expect(ContinuousClock.now - start < .seconds(1))
    try input.fileHandleForWriting.write(contentsOf: Data("!".utf8))
    let outputBytes = try reader.readToEnd() ?? Data()
    #expect(outputBytes == (full ? Data() : frame))
    process.waitUntilExit()
    #expect(process.terminationStatus == 0, "fixture received terminal input")
  }
}
