import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// View-model and eligibility tests for cross-host session handoff on iPhone.
@Suite(.timeLimit(.minutes(5)))
struct SessionHandoffViewModelTests {
  private func defaults() -> UserDefaults {
    UserDefaults(suiteName: "tamok-handoff-\(UUID().uuidString)") ?? .standard
  }

  private func reply(_ name: String, device: String) -> PairResponse {
    PairResponse(deviceId: device, token: "token-\(device)", hostName: name, pushKey: nil)
  }

  @Test func requiresAtLeastTwoPairedHostsAndExcludesSourceHost() throws {
    let records = InMemoryHostRecordStore()
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(),
      hostStore: records,
      defaults: defaults()
    )

    try model.addPairing(
      endpoint: HostEndpoint(userInput: "mac.example.ts.net"),
      reply: reply("MacBook Pro", device: "dev-1"),
      now: Date(timeIntervalSince1970: 1)
    )
    let firstId = try #require(model.hosts.first?.id)
    #expect(!model.canHandOff(from: firstId))
    #expect(model.handoffDestinations(excluding: firstId).isEmpty)

    try model.addPairing(
      endpoint: HostEndpoint(userInput: "linux.example.ts.net"),
      reply: reply("Linux Box", device: "dev-2"),
      now: Date(timeIntervalSince1970: 2)
    )
    let secondId = try #require(model.hosts.last?.id)
    #expect(model.canHandOff(from: firstId))
    #expect(model.canHandOff(from: secondId))
    #expect(model.handoffDestinations(excluding: firstId).map(\.id) == [secondId])

    model.hosts[1].store.apply(.repos(RepoCatalog(
      repos: [RepoEntry(id: "/home/dev/tamok", name: "tamok", kind: .git)],
      asOf: Date(timeIntervalSince1970: 10)
    )))
    let session = SessionSummary(
      id: "zmx:s1",
      title: "Handoff test",
      agent: "claude",
      source: "zmx",
      cwd: "/Users/dev/tamok",
      state: .idle,
      statusSource: .hook,
      updatedAt: Date(timeIntervalSince1970: 10),
      repoRoot: "/Users/dev/tamok",
      branch: "feat/handoff"
    )
    let coordinator = try #require(model.makeHandoffCoordinator(hostId: firstId, session: session))
    #expect(coordinator.selectedDestinationId == secondId)
    #expect(coordinator.targetRepoPath == "/home/dev/tamok")
    #expect(coordinator.source.sourceHostId == firstId)
  }
}
