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

@Suite(.timeLimit(.minutes(5)))
struct KeeperResumeTests {
  private let conversation = "2ce610f7-458d-4a55-bf0a-de85d0029fa5"

  private func fixture(
    _ dir: TempDirectory,
    rules: [KeeperResumeRule],
    executable: String = "/bin/echo",
    argv: [String]? = nil
  ) throws -> KeeperRecovery {
    let root = try URL(fileURLWithPath: #require(FileAccessPolicy.realPath(dir.url.path)))
    let pane = root.appending(path: "pane")
    try FileManager.default.createDirectory(at: pane, withIntermediateDirectories: true)
    #expect(chmod(root.path, 0o700) == 0)
    #expect(chmod(pane.path, 0o700) == 0)
    let canonicalExecutable = FileAccessPolicy.realPath(executable) ?? executable
    var cwd = stat(), exe = stat()
    #expect(stat(root.path, &cwd) == 0)
    #expect(stat(canonicalExecutable, &exe) == 0)
    let meta = "1 \(geteuid()) 2147483647 1 1795543200 \(cwd.st_dev) \(cwd.st_ino) \(exe.st_dev) \(exe.st_ino) 0 0"
    let fields = [meta, canonicalExecutable, root.path, pane.path] + (argv ?? ["echo", "resume", conversation]) + [""]
    let url = try dir.write("pane/resume.v1", fields.joined(separator: "\0"))
    #expect(chmod(url.path, 0o600) == 0)
    return KeeperRecovery(directory: KeeperDirectory(path: root.path), rules: rules, audit: AuditLog(directory: root))
  }

  @Test func noRuleWaitsForATapAndRejectsAnAutomaticStart() async throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let recovery = try fixture(dir, rules: [])
    let offer = try #require(recovery.offer("pane"))
    let revision = try #require(offer.row.keeperResume?.revision)
    #expect(!offer.automatic)
    await #expect(throws: WireError.self) {
      try await recovery.start(name: "pane", revision: revision, device: nil) { _, _ in
        Issue.record("Spawned without a rule"); return ""
      }
    }
    #expect(await recovery.audit.entries().isEmpty)
    let next = try await recovery.start(name: "pane", revision: revision, device: "paired") { record, automatic in
      #expect(!automatic)
      #expect(record.argv == ["echo", "resume", conversation])
      #expect(record.cwd == FileAccessPolicy.realPath(dir.url.path))
      return "new-pane"
    }
    #expect(next == "new-pane")
    #expect(recovery.offer("pane") == nil)
  }

  @Test func folderRuleRestartsOnceWithDurableAudit() async throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let rule = KeeperResumeRule(
      executable: "/bin/echo",
      arguments: ["resume", "{uuid}"],
      folder: FileAccessPolicy.realPath(dir.url.path)
    )
    let recovery = try fixture(dir, rules: [rule])
    let offer = try #require(recovery.offer("pane"))
    #expect(offer.automatic)
    let revision = try #require(offer.row.keeperResume?.revision)
    let result = try await recovery.start(name: "pane", revision: revision, device: nil) { record, automatic in
      #expect(automatic)
      #expect(record.argv.last == conversation)
      return "new-pane"
    }
    #expect(result == "new-pane")
    let entries = await recovery.audit.entries()
    #expect(entries.map(\.result) == ["requested", "ok"])
    #expect(entries.allSatisfy { $0.kind == .resumeSession && $0.detail == "rule" && $0.sessionId == "keeper:pane" })
  }

  @Test func failedResumeStaysClaimedAcrossRestart() async throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let rule = KeeperResumeRule(executable: "/bin/echo", arguments: ["resume", "{uuid}"])
    let recovery = try fixture(dir, rules: [rule])
    let revision = try #require(recovery.offer("pane")?.row.keeperResume?.revision)
    await #expect(throws: WireError.self) {
      try await recovery.start(name: "pane", revision: revision, device: nil) { _, _ in
        throw WireError(code: .adapterFailed, message: "Fixture launch failed.")
      }
    }
    let restarted = KeeperRecovery(directory: recovery.directory, rules: [rule], audit: recovery.audit)
    #expect(restarted.offer("pane")?.automatic == false)
    await #expect(throws: WireError.self) {
      try await restarted.start(name: "pane", revision: revision, device: nil) { _, _ in
        Issue.record("Retried failed resume"); return ""
      }
    }
    #expect(await recovery.audit.entries().map(\.result) == ["requested", WireErrorCode.adapterFailed.rawValue])
  }

  @Test func confirmedExecFailureLeavesOnlyAnExplicitRetry() async throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let rule = KeeperResumeRule(executable: "/bin/echo", arguments: ["resume", "{uuid}"])
    let recovery = try fixture(dir, rules: [rule])
    let revision = try #require(recovery.offer("pane")?.row.keeperResume?.revision)
    await #expect(throws: WireError.self) {
      try await recovery
        .start(name: "pane", revision: revision, device: nil) { _, _ in throw KeeperStart.resumeExecFailed }
    }
    let offer = try #require(recovery.offer("pane"))
    #expect(!offer.automatic)
    #expect(offer.row.keeperResume?.revision == revision)
    let next = try await recovery.start(name: "pane", revision: revision, device: "paired") { _, _ in "new-pane" }
    #expect(next == "new-pane")
  }

  @Test func aLiveKeeperLeaseAndMismatchedRulesPreventRecovery() throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let rules = [
      KeeperResumeRule(executable: "/bin/echo", arguments: ["resume", "{uuid}"], folder: "/other"),
      KeeperResumeRule(executable: "/bin/echo", arguments: ["run", "{uuid}"]),
    ]
    let recovery = try fixture(dir, rules: rules)
    #expect(recovery.offer("pane")?.automatic == false)
    let fd = open(dir.url.appending(path: "pane").path, O_RDONLY | O_DIRECTORY)
    #expect(fd >= 0)
    defer { close(fd) }
    #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
    #expect(recovery.offer("pane") == nil)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_RESUME_KEEPER"] != nil))
  func ruleStartsAFreshFixturePTYInTheRecordedFolder() async throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let binary = try #require(ProcessInfo.processInfo.environment["TAMOK_TEST_RESUME_KEEPER"])
    let marker = "resume marker"
    let rule = KeeperResumeRule(executable: "/usr/bin/touch", arguments: [marker])
    let recovery = try fixture(dir, rules: [rule], executable: "/usr/bin/touch", argv: ["touch", marker])
    let revision = try #require(recovery.offer("pane")?.row.keeperResume?.revision)
    let id = try await recovery.start(name: "pane", revision: revision, device: nil) { record, automatic in
      #expect(automatic)
      let new = dir.url.appending(path: "replacement")
      try SecureFile.ensureDirectory(new)
      let process = Process()
      process.executableURL = URL(fileURLWithPath: binary)
      process.currentDirectoryURL = new
      process.environment = ["TAMOK_KEEPER_RESUME_HOME": record.home]
      process.arguments = ["--resume", record.cwd, record.executable] + record.argv
      process.standardOutput = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      #expect(process.terminationStatus == 0)
      return "replacement"
    }
    #expect(id == "replacement")
    #expect(FileManager.default.fileExists(atPath: dir.url.appending(path: marker).path))
    #expect(await recovery.audit.entries().map(\.result) == ["requested", "ok"])
  }

  @Test func folderOnlyGrantsRequireALocalAgentAndItsUUIDResumeForm() throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    _ = try fixture(dir, rules: [])
    let record = try #require(KeeperResumeRecord(Data(contentsOf: dir.url.appending(path: "pane/resume.v1"))))
    let folder = KeeperResumeRule(folder: record.cwd)
    #expect(folder.allows(record) { $0 == .codex ? "/bin/echo" : nil })
    #expect(!folder.allows(record) { $0 == .claude ? "/bin/echo" : nil })
    #expect(!folder.allows(record) { _ in nil })
    #expect(!KeeperResumeRule().allows(record) { _ in "/bin/echo" })
  }

  @Test func hookFallbackChecksTheExactTranscriptFolderAndThread() throws {
    let dir = try TempDirectory()
    defer { dir.cleanup() }
    let home = try #require(FileAccessPolicy.realPath(dir.url.path))
    for (agent, cwd, id, file) in [
      (StartAgent.claude, "/Users/example/project-5", "de3acd34-ae7c-4abb-8f8d-c1e3b09e4e1c", "transcript"),
      (.codex, "/Users/example/project-2", "1fb93c88-8060-449d-82b0-ffdeb1ea1072", "rollout"),
    ] {
      let uuid = try #require(UUID(uuidString: id))
      let relative = agent == .codex ? ".codex/sessions/2026/12/04/rollout-2026-12-04-\(id).jsonl"
        : ".claude/projects/" + ClaudeParsers.projectSlug(cwd: cwd) + "/" + id + ".jsonl"
      _ = try dir.write(relative, Fixture.data("real/\(agent.rawValue)/\(file).jsonl"))
      let path = home + "/" + relative
      #expect(KeeperHookResume.transcriptMatches(agent: agent, home: home, cwd: cwd, session: uuid, path: path))
      #expect(!KeeperHookResume.transcriptMatches(agent: agent, home: home, cwd: "/other", session: uuid, path: path))
    }
  }

  @Test func agentResumeArgumentsUseOnlyTheSelectedUUID() throws {
    let id = try #require(UUID(uuidString: conversation))
    #expect(KeeperHookResume.arguments(agent: .claude, executable: "/fixture/claude", session: id)
      == ["/fixture/claude", "--resume", conversation])
    #expect(KeeperHookResume.arguments(agent: .codex, executable: "/fixture/codex", session: id)
      == ["/fixture/codex", "resume", conversation])
  }
}
