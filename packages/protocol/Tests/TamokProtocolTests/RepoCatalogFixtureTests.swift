import Foundation
@testable import TamokProtocol
import Testing

/// The repo catalog, the `readRepoLogo` request and its `repoLogo` answer (TAM-22). In their own file and
/// fixtures so other protocol additions do not touch them. Invented paths only.
@Suite(.timeLimit(.minutes(5)))
struct RepoCatalogFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

  static let catalog = ServerFrame.repos(RepoCatalog(
    repos: [
      RepoEntry(
        id: "/Users/example/dev/shop",
        name: "shop",
        kind: .git,
        worktrees: [
          WorktreeEntry(path: "/Users/example/dev/shop", branch: "main", isMain: true),
          WorktreeEntry(path: "/Users/example/.supacode/repos/shop/feat-auth", branch: "feat/auth", isMain: false),
          WorktreeEntry(path: "/Users/example/dev/shop/.claude/worktrees/agent-1", branch: nil, isMain: false),
        ],
        lastSeenAt: sampleDate.addingTimeInterval(-120),
        logo: RepoLogoInfo(hash: "9f86d081884c7d65", contentType: "image/png", byteCount: 68)
      ),
      // An idle repo: no agent now, seen last week; no logo, so the app draws a monogram.
      RepoEntry(
        id: "/Users/example/dev/marketing",
        name: "marketing",
        kind: .git,
        worktrees: [WorktreeEntry(path: "/Users/example/dev/marketing", branch: "main", isMain: true)],
        lastSeenAt: sampleDate.addingTimeInterval(-6 * 86400)
      ),
      RepoEntry(id: "/Users/example/Documents/Notes", name: "Notes", kind: .folder),
    ],
    asOf: sampleDate
  ))

  static let request = ClientFrame.readRepoLogo(requestId: "req-logo-1", repoId: "/Users/example/dev/shop")

  /// A 1×1 PNG.
  static let pixel = Data(
    base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYPj/HwADAgH/eL9LbgAAAABJRU5ErkJggg=="
  ) ?? Data()

  static let logo = ServerFrame.repoLogo(RepoLogo(
    repoId: "/Users/example/dev/shop", hash: "9f86d081884c7d65", contentType: "image/png", data: pixel
  ))

  @Test func catalogFrameMatchesGoldenFile() throws {
    try assertGolden(Self.catalog, file: "server-repos.v1.json")
    #expect(Self.catalog.seq == nil)
  }

  @Test func logoRequestAndAnswerMatchGoldenFiles() throws {
    try assertGolden(Self.request, file: "client-read-repo-logo.v1.json")
    try assertGolden(Self.logo, file: "server-repo-logo.v1.json")
    #expect(Self.logo.seq == nil)
    #expect(!Self.pixel.isEmpty)
  }

  @Test func installedAgentMarksAreOptionalAndUnsequenced() throws {
    var hello = Hello(deviceId: "device-123", lastSeq: nil)
    hello.wantsAgentMarks = true
    try assertGolden(ClientFrame.hello(hello), file: "client-hello-agent-marks.v1.json")
    let answer = ServerFrame.agentMarks(InstalledAgentMarks(claude: Self.pixel))
    try assertGolden(answer, file: "server-agent-marks.v1.json")
    #expect(answer.seq == nil)
  }

  @Test func installedAgentMarksRoundTripGeminiAndDecodeOlderPayloads() throws {
    let full = ServerFrame.agentMarks(InstalledAgentMarks(claude: Self.pixel, codex: Self.pixel, gemini: Self.pixel))
    let encoded = try WireCoding.wireEncoder().encode(full)
    #expect(try WireCoding.decoder().decode(ServerFrame.self, from: encoded) == full)
    let older = Data(#"{"claude":"\#(Self.pixel.base64EncodedString())"}"#.utf8)
    let decoded = try WireCoding.decoder().decode(InstalledAgentMarks.self, from: older)
    #expect(decoded == InstalledAgentMarks(claude: Self.pixel, codex: nil, gemini: nil))
  }

  /// Everything but id, name and kind may be absent, so a host that knows less still decodes.
  @Test func aMinimalEntryDecodes() throws {
    let json = Data(#"{"id":"/x","name":"x","kind":"git"}"#.utf8)
    let entry = try WireCoding.decoder().decode(RepoEntry.self, from: json)
    #expect(entry.worktrees == nil && entry.logo == nil && entry.lastSeenAt == nil)
  }

  /// A kind from a newer host decodes as `.unknown` instead of failing the whole catalog.
  @Test func anUnknownKindDecodes() throws {
    let json = Data(#"{"id":"/x","name":"x","kind":"jj"}"#.utf8)
    #expect(try WireCoding.decoder().decode(RepoEntry.self, from: json).kind == .unknown)
  }

  /// An older host cannot decode the request, but can still answer its request id (`notSupported`).
  @Test func anOlderHostCanAnswerTheRequestId() throws {
    let data = try WireCoding.wireEncoder().encode(Self.request)
    #expect(ClientFrame.requestId(inUndecodable: data) == "req-logo-1")
  }

  private func assertGolden<T: Codable & Equatable>(_ value: T, file: String) throws {
    let url = GoldenFixtureTests.fixtures.appending(path: file)
    let encoded = try WireCoding.encoder().encode(value)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    let golden = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode(T.self, from: golden) == value)
    #expect(encoded == golden, "Encoded frame differs from \(file); re-record only for a deliberate protocol change")
  }
}
