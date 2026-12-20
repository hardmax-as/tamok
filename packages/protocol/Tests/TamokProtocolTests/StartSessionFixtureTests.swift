import Foundation
@testable import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct StartSessionFixtureTests {
  static let start = StartSessionRequest(
    sourceId: "tmux", targetId: "/tmp/tmux-501/default",
    place: StartPlace(repoId: "/example/shop", path: "/example/shop", newBranch: "feat/cart"),
    agent: .claude, brief: "Review the cart.\nKeep $(touch /tmp/no) literal."
  )

  @Test func startAndResumeFrames() throws {
    try golden(ClientFrame.startSession(requestId: "start-1", request: Self.start), "client-start-session.v1.json")
    var resume = Self.start
    resume.place.newBranch = nil
    try golden(
      ClientFrame.resumeSession(requestId: "resume-1", request: ResumeSessionRequest(
        start: resume, conversationId: "2ce610f7-458d-4a55-bf0a-de85d0029fa5"
      )), "client-resume-session.v1.json"
    )
  }

  @Test func cancelOnlyTheReviewedResumeClaim() throws {
    let claim = try #require(UUID(uuidString: "2ce610f7-458d-4a55-bf0a-de85d0029fa5"))
    try golden(
      ClientFrame.cancelResumeClaim(requestId: "cancel-1", claimID: claim),
      "client-cancel-resume-claim.v1.json"
    )
    var refusal = WireError(code: .refused, message: "Already resuming.")
    refusal.resumeClaimToCancel = claim
    try golden(ServerFrame.writeResult(requestId: "retry", error: refusal), "server-resume-claim-timeout.v1.json")
  }

  @Test func keeperResumeSelectsAnExistingRevision() throws {
    try golden(ClientFrame.resumeKeeper(
      requestId: "tap", sessionId: "keeper:pane", revision: String(repeating: "a", count: 64)
    ), "client-resume-keeper.v1.json")
  }

  @Test func managedShellHasItsOwnRequestAndNoAgentArguments() throws {
    try golden(ClientFrame.startManagedShell(
      requestId: "shell", place: StartPlace(repoId: "/repo", path: "/worktree"), shell: "/bin/bash"
    ), "client-start-managed-shell.v1.json")
  }

  @Test func resultsAndOptions() throws {
    let result = ServerFrame.startResult(StartSessionResult(
      requestId: "start-1", sessionId: "tmux:default:%2", cwd: "/example/shop-worktrees/feat-cart"
    ))
    try golden(result, "server-start-result.v1.json")
    try golden(ServerFrame.startResult(StartSessionResult(
      requestId: "start-2", error: WireError(code: .notSupported, message: "This terminal cannot start agents.")
    )), "server-start-refused.v1.json")
    let options = ServerFrame.startOptions(StartOptions(
      requestId: "options-1", repoId: "/example/shop", path: "/example/shop",
      targets: [StartTarget(id: "/tmp/tmux-501/default", sourceId: "tmux", title: "tmux · default")],
      conversations: [RecentConversation(
        id: "2ce610f7-458d-4a55-bf0a-de85d0029fa5", agent: .claude,
        title: "Cart review", updatedAt: GoldenFixtureTests.sampleDate
      )]
    ))
    try golden(options, "server-start-options.v1.json")
    #expect(result.seq == nil && options.seq == nil)
  }

  @Test func configuredStartHasItsOwnTagAndAdvertisedChoices() throws {
    let frame = ClientFrame.startConfiguredSession(
      requestId: "configured", request: Self.start, settings: StartSettings(model: "opus", effort: "high")
    )
    try golden(frame, "client-start-configured-session.v1.json")
    let encoded = try WireCoding.wireEncoder().encode(frame)
    #expect(ClientFrame.requestId(inUndecodable: encoded) == "configured")
    enum LegacyStart: Codable { case startSession(requestId: String, request: StartSessionRequest) }
    #expect(throws: DecodingError.self) { try WireCoding.decoder().decode(LegacyStart.self, from: encoded) }
    try golden(ServerFrame.startOptions(StartOptions(
      requestId: "models", repoId: "/example/shop", path: "/example/shop", targets: [], conversations: [],
      launchModels: ["claude": [StartModelOption(name: "opus", efforts: ["high"])]]
    )), "server-start-model-options.v1.json")
  }

  @Test func openCodeCapabilityIsAdditive() throws {
    let options = StartOptions(
      requestId: "opencode", repoId: "/example/shop", path: "/example/shop",
      targets: [], conversations: [], supportsOpenCode: true
    )
    try golden(ServerFrame.startOptions(options), "server-start-opencode-options.v1.json")
    // The fields understood by the original start picker still decode independently.
    struct LegacyOptions: Decodable {
      let targets: [StartTarget]
      let conversations: [RecentConversation]
    }
    let bytes = try WireCoding.wireEncoder().encode(options)
    let legacy = try WireCoding.decoder().decode(LegacyOptions.self, from: bytes)
    #expect(legacy.targets == options.targets && legacy.conversations == options.conversations)
  }

  @Test func piCapabilityIsAdditive() throws {
    let options = StartOptions(
      requestId: "pi-1", repoId: "/example/shop", path: "/example/shop",
      targets: [], conversations: [
        RecentConversation(
          id: "2ce610f7-458d-4a55-bf0a-de85d0029fa5", agent: .pi,
          title: "Pi session", updatedAt: GoldenFixtureTests.sampleDate
        ),
      ],
      supportsPi: true
    )
    let encoded = try WireCoding.wireEncoder().encode(ServerFrame.startOptions(options))
    let decoded = try WireCoding.decoder().decode(ServerFrame.self, from: encoded)
    #expect(decoded == .startOptions(options))
    #expect(StartAgent.pi.briefArguments("Fix bug") == ["--", "Fix bug"])
    struct LegacyOptions: Decodable {
      let targets: [StartTarget]
      let conversations: [RecentConversation]
    }
    let raw = try WireCoding.wireEncoder().encode(options)
    let legacy = try WireCoding.decoder().decode(LegacyOptions.self, from: raw)
    #expect(legacy.conversations.count == 1 && legacy.conversations.first?.agent == .pi)
  }

  @Test func oldHostsCanReadRequestIds() throws {
    let frame = ClientFrame.startSession(requestId: "start-1", request: Self.start)
    let encoded = try WireCoding.wireEncoder().encode(frame)
    #expect(ClientFrame.requestId(inUndecodable: encoded) == "start-1")
  }

  private func golden<T: Codable & Equatable>(_ value: T, _ name: String) throws {
    let url = GoldenFixtureTests.fixtures.appending(path: name)
    let encoded = try WireCoding.encoder().encode(value)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    let recorded = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode(T.self, from: recorded) == value)
    #expect(encoded == recorded)
  }
}
