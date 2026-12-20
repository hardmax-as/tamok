import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Unit tests for iOS listening-port chips and `PortForwardSheet` helpers (`TAM-245`).
@Suite(.timeLimit(.minutes(5)))
struct PortForwardTests {
  @Test func portForwardEndpointsAndTailscaleUrlsFormatCorrectly() throws {
    let endpoint = try HostEndpoint(userInput: "https://studio.tailnet.ts.net")
    let record = HostRecord(
      id: "host-1",
      endpoint: endpoint,
      deviceId: "iphone-1",
      token: "pair-token",
      hostName: "Studio",
      pairedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
    let tunnel = PortForwardEndpoint(record: record)
    #expect(tunnel.hostId == "host-1")
    #expect(tunnel.hostName == "Studio")
    #expect(tunnel.tunnelURL.absoluteString == "wss://studio.tailnet.ts.net/v1/tunnels/tcp")

    let direct = ResourceText.directTailscaleURL(endpoint: endpoint, port: 3000)
    #expect(direct?.absoluteString == "http://studio.tailnet.ts.net:3000")
    #expect(ResourceText.directTailscaleURL(endpoint: endpoint, port: 0) == nil)
  }

  @Test func listeningPortValidationAndLoopbackRequestRulesHoldOnIOS() {
    let port = ListeningPort(port: 5173, host: "::1", processName: "vite", pid: 42)
    #expect(port.id == "::1:5173")
    #expect(port.targetLoopbackHost == "::1")
    #expect(PortForwardRequest(host: port.targetLoopbackHost, port: port.port).validated() != nil)
    #expect(PortForwardRequest(host: "192.168.1.50", port: 5173).validated() == nil)
  }
}
