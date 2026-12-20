import Foundation
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SizeFrameTests {
  @Test func sizeFramesMatchTheWireFixture() throws {
    let url = GoldenFixtureTests.fixtures.appending(path: "client-size.v1.json")
    let epoch = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let pane = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    let owner = SizeOwner(epoch: epoch, pane: pane, claim: 1)
    let actions: [SizeAction] = [.take, .resize(columns: 83, rows: 26), .release]
    let expected = actions.enumerated().map { index, action in
      ClientFrame.sizeControl(requestId: String(index), sessionId: "keeper:one", owner: owner, action: action)
    }
    let fixture = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode([ClientFrame].self, from: fixture) == expected)
    #expect(try WireCoding.decoder()
      .decode([ClientFrame].self, from: WireCoding.encoder().encode(expected)) == expected)
    #expect(ServerFrame.sizeEpoch(epoch).seq == nil)
  }
}
