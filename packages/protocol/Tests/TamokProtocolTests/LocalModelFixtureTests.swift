import Foundation
@testable import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct LocalModelFixtureTests {
  @Test func inventoryLimitsKeepDistinctDisplayableNames() {
    let named = (0 ..< LocalModelServer.maxModels).map { LocalModelServer.Model("model-\($0)", state: .available) }
    let invalid: [LocalModelServer.Model] = [
      .init("", state: .loaded), .init("two\nlines", state: .loaded),
      .init(String(repeating: "ø", count: 97), state: .loaded),
    ]
    let server = LocalModelServer(provider: .ollama, models: invalid + named + named + [.init("extra", state: .loaded)])
    #expect(server.models == named)
    #expect(server.truncated)
  }

  @Test func panelNegotiationAndInventory() throws {
    var status = HostStatus(hostName: "Mac", power: nil, asOf: GoldenFixtureTests.sampleDate)
    #expect(status.localModelsVersion == nil)
    status.localModelsVersion = 1
    try GoldenFixture.assert(ServerFrame.hostStatus(status), file: "server-local-models-support.v1.json")
    try GoldenFixture.assert(ClientFrame.readLocalModels(requestId: "models-1"), file: "client-local-models.v1.json")
    let frame = ServerFrame.localModels([
      LocalModelServer(provider: .ollama, models: [
        .init(
          "example:3b",
          state: .loaded,
          sizeBytes: 3_200_000_000,
          vramBytes: 2_900_000_000,
          expiresAt: GoldenFixtureTests.sampleDate
        ),
      ]),
      LocalModelServer(provider: .lmStudio, models: [.init("example-7b", state: .available)]),
    ])
    try GoldenFixture.assert(frame, file: "server-local-models.v1.json")
    #expect(frame.seq == nil)
  }
}
