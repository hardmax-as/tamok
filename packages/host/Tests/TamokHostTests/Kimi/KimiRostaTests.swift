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

/// In rosta an idle Kimi is matched by the resume command it reported (OSC 7577), which the keeper saved with its pid.
@Suite(.timeLimit(.minutes(5)))
struct KimiRostaTests {
  private func directory(_ temp: TempDirectory, pid: Int32, birth: UInt64) throws -> KeeperDirectory {
    let root = try #require(FileAccessPolicy.realPath(temp.url.path)) + "/rosta"
    let meta = "1 \(geteuid()) \(pid) \(birth) 1797840000 0 0 0 0 0 0"
    let fields = [meta, "/Users/dev/.kimi-code/bin/kimi", KimiWorld.folder, "/Users/dev", "kimi", "-r"]
    let file = try temp.write("rosta/r-1/resume.v1", (fields + [KimiWorld.session, ""]).joined(separator: "\0"))
    // A group-writable parent (Linux's usual umask) would rightly be refused.
    #expect(chmod(temp.url.path, 0o700) == 0)
    #expect(chmod(root, 0o700) == 0 && chmod(root + "/r-1", 0o700) == 0 && chmod(file.path, 0o600) == 0)
    return KeeperDirectory(path: root)
  }

  @Test func onlyTheLiveProcessThatReportedACommandCounts() throws {
    let facts = try #require(KernelProcess.facts(getpid()))
    let birth = facts.startSeconds * 1_000_000 + facts.startMicros
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let live = try directory(temp, pid: getpid(), birth: birth).liveResume("r-1")
    #expect(live?.pid == getpid() && live.flatMap { KimiParsers.resumedSession($0.argv) } == KimiWorld.session)
    #expect(try directory(temp, pid: getpid(), birth: birth + 1).liveResume("r-1") == nil, "a reused pid")
    #expect(try directory(temp, pid: KimiWorld.pid, birth: birth).liveResume("r-1") == nil, "an ended process")
    #expect(try directory(temp, pid: getpid(), birth: birth).liveResume("r-2") == nil)
  }

  @Test func anIdleKimiInRostaHasItsTitleAndChat() async throws {
    let world = try KimiWorld()
    let pid = KimiWorld.pid
    let runner = FakeCommandRunner { request in
      switch request.executable {
      case "/bin/ps": .ok("100 1 tamok-keeper\n101 100 -zsh\n\(pid) 101 kimi-code\n")
      case "/usr/sbin/lsof": .ok("p\(pid)\nn\(KimiWorld.folder)\n")
      default: nil
      }
    }
    let identity = KeeperIdentity(
      runner: runner,
      claude: ClaudeCodeEnricher(
        configuration: .init(baseDirectory: world.temp.url.appending(path: "claude"), claudeExecutable: nil),
        runner: runner
      ),
      codex: CodexEnricher(configuration: .init(baseDirectory: world.temp.url.appending(path: "codex"))),
      kimi: world.enricher(),
      worktrees: WorktreeResolver(runner: runner)
    )
    let record = try #require(KeeperResumeRecord(Data(
      "1 \(geteuid()) \(pid) 1 1797840000 0 0 0 0 0 0\0/bin/kimi\0/work/shop\0/home\0kimi\0-r\0\(KimiWorld.session)\0"
        .utf8
    )))
    let found = try #require(await identity.scan(keepers: ["r-1": 100]) { $0 == "r-1" ? record : nil }["r-1"])
    let row = SessionSummary(
      id: "r-1", title: "r-1", agent: "kimi-code", source: KeeperSource.sourceID, cwd: nil,
      state: .needsYou(reason: .question), statusSource: .programStatus, updatedAt: Date(), preview: nil
    ).withIdentity(found)
    #expect(row.agent == "kimi" && row.agentSessionID == KimiWorld.session && row.title == "Fix the login redirect")
    #expect(row.capabilities.contains(.readTranscript))
    #expect(row.state == .needsYou(reason: .question), "Kimi's own OSC 7501 report outranks its files")
    #expect(await identity.scan(keepers: ["r-1": 100])["r-1"]?.enrichment?.agentSessionID != nil, "remembered")
  }
}
