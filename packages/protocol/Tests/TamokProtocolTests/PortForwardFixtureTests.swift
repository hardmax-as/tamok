import Foundation
@testable import TamokProtocol
import Testing

/// Golden fixtures and loopback validation rules for listening ports and `/v1/tunnels/tcp` (`TAM-245`).
@Suite(.timeLimit(.minutes(5)))
struct PortForwardFixtureTests {
  @Test func requestAndReplyMatchGoldenFixtures() throws {
    let request = PortForwardRequest(host: "127.0.0.1", port: 3000, sessionId: "zmx:web-dev")
    try GoldenFixture.assert(request, file: "port-forward-request.v1.json")

    let reply = PortForwardReply(ok: true, targetHost: "127.0.0.1", targetPort: 3000)
    try GoldenFixture.assert(reply, file: "port-forward-reply.v1.json")
  }

  @Test func portForwardRequestAcceptsOnlyLoopbackHostsAndValidPorts() {
    #expect(PortForwardRequest(host: "127.0.0.1", port: 3000, sessionId: "zmx:s1").validated() != nil)
    #expect(PortForwardRequest(host: "::1", port: 5173).validated() != nil)
    #expect(PortForwardRequest(host: "127.0.0.1", port: 1).validated() != nil)
    #expect(PortForwardRequest(host: "127.0.0.1", port: 65535).validated() != nil)

    // Non-loopback targets, hostnames, wildcards, and metadata IPs are strictly refused.
    let refusedHosts = [
      "0.0.0.0", "*", "::", "localhost", "192.168.1.10", "10.0.0.1",
      "169.254.169.254", "100.64.0.1", "example.com", "::ffff:127.0.0.1", "",
    ]
    for host in refusedHosts {
      #expect(PortForwardRequest(host: host, port: 3000).validated() == nil, "must refuse host \(host)")
    }

    // Invalid ports and control characters in sessionId are refused.
    for port in [-1, 0, 65536, 99999] {
      #expect(PortForwardRequest(host: "127.0.0.1", port: port).validated() == nil)
    }
    #expect(PortForwardRequest(host: "127.0.0.1", port: 3000, sessionId: "bad\nid").validated() == nil)
    #expect(PortForwardRequest(host: "127.0.0.1", port: 3000, sessionId: "   ").validated() == nil)
    let longID = String(repeating: "a", count: PortForwardLimits.maxSessionIDCharacters + 1)
    #expect(PortForwardRequest(host: "127.0.0.1", port: 3000, sessionId: longID).validated() == nil)
  }

  @Test func listeningPortSanitizesDeduplicatesSortsAndCapsAtSixteen() {
    // Rejects invalid ports and non-loopback/non-wildcard hosts.
    #expect(ListeningPort(port: 0, host: "127.0.0.1").sanitized == nil)
    #expect(ListeningPort(port: 70000, host: "127.0.0.1").sanitized == nil)
    #expect(ListeningPort(port: 3000, host: "192.168.1.5").sanitized == nil)
    #expect(ListeningPort(port: 3000, host: "169.254.169.254").sanitized == nil)

    // Normalizes [::1], strips control chars from processName, drops non-positive PIDs.
    let clean = ListeningPort(port: 5173, host: "[::1]", processName: "vite\u{1B}[31m\n", pid: -2).sanitized
    #expect(clean == ListeningPort(port: 5173, host: "::1", processName: "vite[31m", pid: nil))
    #expect(clean?.targetLoopbackHost == "::1")

    // Deduplicates wildcard + explicit loopback for same port, preferring explicit loopback, and caps to 16.
    var raw: [ListeningPort] = [
      ListeningPort(port: 3000, host: "*", processName: nil, pid: 10),
      ListeningPort(port: 3000, host: "127.0.0.1", processName: "node", pid: 10),
    ]
    for port in 4000 ..< 4025 {
      raw.append(ListeningPort(port: port, host: "127.0.0.1", processName: "srv-\(port)", pid: Int32(port)))
    }
    let list = ListeningPort.sanitizedList(raw)
    #expect(list.count == ListeningPort.maxPortsPerSession)
    #expect(list.first == ListeningPort(port: 3000, host: "127.0.0.1", processName: "node", pid: 10))
    #expect(list.map(\.port) == list.map(\.port).sorted())
  }
}
