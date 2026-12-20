import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// The repo catalog (TAM-22): parsers, the logo finder's safety checks, and one build from throwaway session
/// files and a throwaway repository. Never reads the real `~/.claude`, `~/.codex` or SupaCode.
@Suite(.timeLimit(.minutes(5)))
struct RepoCatalogTests {
  @Test func worktreePorcelainKeepsTheMainCheckoutFirstAndDropsPrunableOnes() {
    let porcelain = """
    worktree /dev/shop
    HEAD 1111111111111111111111111111111111111111
    branch refs/heads/main

    worktree /dev/shop/.claude/worktrees/agent-1
    HEAD 2222222222222222222222222222222222222222
    detached

    worktree /Users/x/.supacode/repos/shop/feat-auth
    HEAD 3333333333333333333333333333333333333333
    branch refs/heads/feat/auth

    worktree /gone
    HEAD 4444444444444444444444444444444444444444
    branch refs/heads/old
    prunable gitdir file points to non-existent location

    """
    let list = RepoCatalogParsers.worktrees(porcelain: porcelain)
    #expect(list == [
      WorktreeEntry(path: "/dev/shop", branch: "main", isMain: true),
      WorktreeEntry(path: "/dev/shop/.claude/worktrees/agent-1", branch: nil, isMain: false),
      WorktreeEntry(path: "/Users/x/.supacode/repos/shop/feat-auth", branch: "feat/auth", isMain: false),
    ])
  }

  @Test func worktreesAreCapped() {
    let porcelain = (0 ..< 80).map { "worktree /w/\($0)\nbranch refs/heads/b\($0)\n" }.joined(separator: "\n")
    #expect(RepoCatalogParsers.worktrees(porcelain: porcelain).count == WireLimits.maxWorktreesPerRepo)
  }

  @Test func claudeCwdComesFromTheFirstLineThatHasOne() {
    let head = Data("""
    {"type":"permission-mode","permissionMode":"default"}
    {"type":"user","cwd":"/dev/shop/.claude/worktrees/agent-1","message":{"role":"user","content":"hi"}}
    {"type":"assistant","cwd":"/elsewhere"}
    """.utf8)
    #expect(RepoCatalogParsers.claudeCwd(head: head) == "/dev/shop/.claude/worktrees/agent-1")
    #expect(RepoCatalogParsers.claudeCwd(head: Data(#"{"cwd":"relative/path"}"#.utf8)) == nil)
  }

  @Test func supacodeRepoListIsPercentDecoded() {
    let output = """
    %2FUsers%2Fdemo%2Fdev%2Fshop%2F
    %2FUsers%2Fdemo%2FLibrary%2FMobile%20Documents%2Fcom~apple~CloudDocs%2FDocuments%2FS%C3%B8knad%2F
    not-a-path
    """
    #expect(RepoCatalogParsers.supacodeRepos(output) == [
      "/Users/demo/dev/shop",
      "/Users/demo/Library/Mobile Documents/com~apple~CloudDocs/Documents/Søknad",
    ])
  }

  @Test func temporaryDirectoriesHomeAndRootAreNeverEntryPoints() {
    let home = "/Users/demo"
    let excluded = [
      "/",
      "/Users/demo",
      "/Users/demo/",
      "/tmp",
      "/private/tmp/claude-501/x/scratchpad",
      "/var/folders/a",
    ]
    for path in excluded {
      #expect(RepoCatalogParsers.isExcluded(path, home: home), "\(path)")
    }
    #expect(!RepoCatalogParsers.isExcluded("/Users/demo/dev/shop", home: home))
    #expect(RepoCatalogParsers.isHidden("/Users/demo/.cache/reviews/run-1"))
    #expect(!RepoCatalogParsers.isHidden("/Users/demo/Library/Mobile Documents/com~apple~CloudDocs/Notes"))
  }

  // MARK: - Logos

  @Test func theLogoFinderTakesTheFirstSmallImageAndHashesIt() throws {
    let root = try Self.directory()
    defer { try? FileManager.default.removeItem(atPath: root) }
    try Self.write(root, "public/apple-touch-icon.png", Self.png)
    try Self.write(root, "logo.png", Self.png + Data([1]))
    let found = try #require(RepoLogoFinder.find(root: root))
    #expect(found.path == "public/apple-touch-icon.png")
    #expect(found.info.contentType == "image/png" && found.info.byteCount == Self.png.count)
    #expect(found.info.hash == RepoLogoFinder.hash(Self.png) && found.info.hash.count == 16)
  }

  @Test func theLogoFinderLooksOneLevelIntoApps() throws {
    let root = try Self.directory()
    defer { try? FileManager.default.removeItem(atPath: root) }
    try Self.write(root, "apps/ios/App/Assets.xcassets/AppIcon.appiconset/icon-1024.png", Self.jpeg)
    let found = try #require(RepoLogoFinder.find(root: root))
    #expect(found.path == "apps/ios/App/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
    #expect(found.info.contentType == "image/jpeg")
  }

  /// A synthetic monorepo: icons only under `apps/<app>/public` and `apps/<app>/assets`.
  @Test func theLogoFinderReadsWebAndMobileAppFoldersOfAMonorepo() throws {
    let root = try Self.directory()
    defer { try? FileManager.default.removeItem(atPath: root) }
    try FileManager.default.createDirectory(atPath: root + "/apps/api/src", withIntermediateDirectories: true)
    try Self.write(root, "apps/web/public/apple-touch-icon-180.png", Self.png)
    try Self.write(root, "apps/web/public/favicon.svg", Data("<svg/>".utf8))
    #expect(RepoLogoFinder.find(root: root)?.path == "apps/web/public/apple-touch-icon-180.png")
    try Self.write(root, "apps/mobile/assets/icon.png", Self.png + Data([2]))
    #expect(RepoLogoFinder.find(root: root)?.path == "apps/mobile/assets/icon.png")
  }

  @Test func theLogoFinderRefusesSymlinksOutOfTheRepoOversizeFilesAndNonImages() throws {
    let root = try Self.directory()
    let outside = try Self.directory()
    defer {
      try? FileManager.default.removeItem(atPath: root)
      try? FileManager.default.removeItem(atPath: outside)
    }
    try Self.write(outside, "secret.png", Self.png)
    try FileManager.default.createSymbolicLink(atPath: root + "/logo.png", withDestinationPath: outside + "/secret.png")
    try Self.write(root, "icon.png", Data("<svg onload=alert(1)>".utf8))
    try Self.write(root, "favicon.png", Self.png + Data(count: WireLimits.maxRepoLogoBytes))
    #expect(RepoLogoFinder.find(root: root) == nil)
    let escape = "../\((outside as NSString).lastPathComponent)/secret.png"
    #expect(RepoLogoFinder.read(root: root, relative: escape) == nil)
  }

  // MARK: - One build

  @Test func aBuildMapsSessionFilesAndSupacodeToReposWorktreesAndFolders() async throws {
    let repo = try await ThrowawayRepo.make(branch: "main", withOrigin: false)
    defer { repo.delete() }
    let linked = repo.base.appendingPathComponent("linked").path
    try await repo.git(["worktree", "add", "-q", "-b", "feat/x", linked])
    try Data(Self.png).write(to: URL(fileURLWithPath: repo.root + "/apple-touch-icon.png"))
    let folder = repo.base.appendingPathComponent("Notes").path
    let idle = repo.base.appendingPathComponent("idle").path
    let now = Date()
    let home = repo.base.appendingPathComponent("home")
    try Self.writeSessionFiles(home: home.path, linked: linked, idle: idle, folder: folder, now: now)
    // SupaCode lists the idle folder (so it is kept although its transcript is old) and a deleted one.
    let supacodeOutput = [idle, repo.base.appendingPathComponent("deleted").path]
      .map { ($0 + "/").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
      .joined(separator: "\n")
    let runner = SupacodeStubRunner(output: supacodeOutput)
    let reader = RepoCatalogReader(
      configuration: .init(
        claudeDirectory: home.appending(path: ".claude"),
        codexDirectory: home.appending(path: ".codex"),
        supacodePath: "/stub/supacode",
        isSupacodeRunning: { true },
        home: home.path,
        temporaryPrefixes: []
      ),
      runner: runner
    )
    let reading = await reader.read(now: now)
    let repos = reading.catalog.repos
    let real = { (path: String) in URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    let git = try #require(repos.first { real($0.id) == real(repo.root) })
    #expect(git.kind == .git && git.name == "repo")
    #expect(git.worktrees?.map(\.isMain) == [true, false])
    #expect(git.worktrees?.last?.branch == "feat/x")
    #expect(git.logo?.hash == RepoLogoFinder.hash(Self.png))
    #expect(reading.logoPaths[git.id] == "apple-touch-icon.png")

    let notes = try #require(repos.first { real($0.id) == real(folder) })
    #expect(notes.kind == .folder && notes.worktrees == nil && notes.lastSeenAt != nil)
    let idleEntry = try #require(repos.first { real($0.id) == real(idle) })
    #expect(idleEntry.lastSeenAt == nil, "the old transcript is outside the window; SupaCode alone keeps it")
    #expect(repos.count == 3, "the deleted SupaCode folder is left out")
    #expect(repos.first.map { real($0.id) } != real(idle), "places seen recently come first")
    #expect(runner.ranOnlyReadOnlyCommands)
    #expect(runner.ranGitWithItsOwnEnvironment)
    #expect(runner.invokedSupacode)
  }

  @Test func supacodeCliIsNeverInvokedWhenSupacodeIsNotRunning() async throws {
    let root = try Self.directory()
    defer { try? FileManager.default.removeItem(atPath: root) }
    let runner = SupacodeStubRunner(output: "%2FUsers%2Fdemo%2Fdev%2Fshop%2F\n")
    let reader = RepoCatalogReader(
      configuration: .init(
        claudeDirectory: URL(fileURLWithPath: root).appending(path: ".claude"),
        codexDirectory: URL(fileURLWithPath: root).appending(path: ".codex"),
        supacodePath: "/stub/supacode",
        isSupacodeRunning: { false },
        home: root,
        temporaryPrefixes: []
      ),
      runner: runner
    )
    let reading = await reader.read(now: Date())
    #expect(reading.catalog.repos.isEmpty)
    #expect(!runner.invokedSupacode)
  }

  // MARK: - Source

  @Test func theSourceFansOutChangesOnlyAndChecksTheLogoHashOnEveryRead() async {
    let logo = LockedData(Self.png)
    let source = RepoCatalogSource(readLogo: { _, _ in logo.value }, read: { now in
      RepoCatalogReading(
        catalog: RepoCatalog(
          repos: [RepoEntry(id: "/r", name: "r", kind: .git, logo: RepoLogoFinder.info(for: Self.png))], asOf: now
        ),
        logoPaths: ["/r": "logo.png"]
      )
    })
    let subscription = await source.subscribe()
    await source.poll()
    await source.poll()
    var iterator = subscription.stream.makeAsyncIterator()
    #expect(await iterator.next()?.repos.map(\.id) == ["/r"])
    #expect(await source.logo(repoId: "/r")?.data == Self.png)
    #expect(await source.logo(repoId: "/other") == nil)
    logo.value = Self.jpeg
    #expect(await source.logo(repoId: "/r") == nil, "a changed file waits for the next catalog")
    await source.stop()
  }

  // MARK: - Helpers

  /// A recent Claude Code transcript in `linked`, an old one in `idle` (outside the window) and a Codex rollout in
  /// the plain folder `folder`.
  static func writeSessionFiles(home: String, linked: String, idle: String, folder: String, now: Date) throws {
    for path in [folder, idle] {
      try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }
    try write(home, ".claude/projects/-linked/s1.jsonl", Data(#"{"type":"user","cwd":"\#(linked)"}"#.utf8))
    try write(home, ".claude/projects/-old/s2.jsonl", Data(#"{"type":"user","cwd":"\#(idle)"}"#.utf8))
    try FileManager.default.setAttributes(
      [.modificationDate: now.addingTimeInterval(-90 * 86400)], ofItemAtPath: home + "/.claude/projects/-old/s2.jsonl"
    )
    let day = now.formatted(.iso8601.year().month().day().dateSeparator(.dash)).replacingOccurrences(of: "-", with: "/")
    let meta = #"{"type":"session_meta","payload":{"id":"t1","cwd":"\#(folder)","timestamp":"2026-11-28T10:00:00Z"}}"#
    try write(home, ".codex/sessions/\(day)/rollout-2026-11-28T10-00-00-t1.jsonl", Data(meta.utf8))
  }

  static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
  static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 16])

  static func directory() throws -> String {
    let path = "/tmp/tamok-repo-tests-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
  }

  static func write(_ root: String, _ relative: String, _ data: Data) throws {
    let url = URL(fileURLWithPath: root).appending(path: relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
  }
}

/// Real git for the throwaway repository; a canned answer for `supacode repo list`.
private final class SupacodeStubRunner: CommandRunner {
  let output: String
  private let log = LockedData(Data())
  private let gitEnvironments = Mutex<[[String: String]?]>([])
  private let real = ProcessCommandRunner()

  init(output: String) {
    self.output = output
  }

  func run(_ request: CommandRequest) async throws -> CommandResult {
    log.append(request.arguments.prefix(4).joined(separator: " ") + "\n")
    if request.executable == "/stub/supacode" {
      return request.arguments.prefix(2) == ["repo", "list"] ? .ok(output) : CommandResult(status: 1, stdout: Data())
    }
    gitEnvironments.withLock { $0.append(request.inheritsEnvironment ? nil : request.environment) }
    return try await real.run(request)
  }

  /// Every git call got the allow-listed environment instead of the host's, so `GIT_DIR` and the like set
  /// where the host started cannot redirect it.
  var ranGitWithItsOwnEnvironment: Bool {
    let expected = GitEnvironment.make(["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"])
    let seen = gitEnvironments.withLock { $0 }
    return !seen.isEmpty && seen.allSatisfy { $0 == expected }
  }

  /// Only `rev-parse`, `worktree list` and `repo list` ran: nothing that writes.
  var ranOnlyReadOnlyCommands: Bool {
    lossyUTF8(log.value).split(separator: "\n").allSatisfy { line in
      line.contains("rev-parse") || line.contains("worktree list") || line.hasPrefix("repo list")
    }
  }

  var invokedSupacode: Bool {
    lossyUTF8(log.value).split(separator: "\n").contains { $0.hasPrefix("repo list") }
  }
}

/// A tiny lock-protected box for test closures.
final class LockedData: Sendable {
  private let storage: Mutex<Data>
  init(_ value: Data) {
    storage = Mutex(value)
  }

  var value: Data {
    get { storage.withLock { $0 } }
    set { storage.withLock { $0 = newValue } }
  }

  func append(_ text: String) {
    storage.withLock { $0.append(Data(text.utf8)) }
  }
}
