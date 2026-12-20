import Foundation
@testable import TamokHost
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TailscaleServeTests {
  /// Shape of `tailscale serve status --json` (example service on 443, Tamok on 8443).
  let status = Data("""
  {"TCP":{"443":{"HTTPS":true},"8443":{"HTTPS":true}},
   "Web":{"mac.tail.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:7777"}}},
          "mac.tail.ts.net:8443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:47800"}}}}}
  """.utf8)

  private func url(_ target: Int, _ json: Data) -> String? {
    ServeStatus(json: json)?.endpoint(host: "mac.tail.ts.net", target: target, recorded: nil)?.url
  }

  @Test func findsThePortThatProxiesToTheHost() {
    #expect(url(47800, status) == "https://mac.tail.ts.net:8443")
    #expect(ServeStatus(json: status)?.state(host: "mac.tail.ts.net", port: 443) == .proxies(7777))
    #expect(ServeStatus(json: status)?.state(host: "mac.tail.ts.net", port: 9443) == .free)
  }

  @Test func leavesPort443OutOfTheURL() {
    #expect(url(7777, status) == "https://mac.tail.ts.net")
  }

  @Test func nilWhenNothingProxiesToTheHostOrTheOutputIsUnreadable() {
    #expect(url(1234, status) == nil)
    #expect(url(47800, Data("{}".utf8)) == nil)
    #expect(ServeStatus(json: Data("null".utf8)) != nil)
    #expect(ServeStatus(json: Data("not json".utf8)) == nil)
    #expect(ServeStatus(json: Data(#"{"Foreground":[1]}"#.utf8)) == nil)
  }

  /// `pair` accepts exactly the routes Workspace's iPhone setup check accepts (TAM-129), so Ready always leads to a
  /// QR code: a foreground session's route too, and never one with Funnel on, without an HTTPS listener, or with
  /// another handler beside `/`.
  @Test func acceptsTheSameRoutesAsTheWorkspaceCheck() {
    func url(_ json: String) -> String? {
      ServeStatus(json: Data(json.utf8))?.endpoint(host: "m.t.ts.net", target: 50999, recorded: nil)?.url
    }
    let route = """
    {"TCP":{"8443":{"HTTPS":true}},"Web":{"m.t.ts.net:8443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:50999"}}}}}
    """
    #expect(url(route) == "https://m.t.ts.net:8443")
    #expect(url(#"{"Foreground":{"session":\#(route)}}"#) == "https://m.t.ts.net:8443")
    #expect(url(#"{"Foreground":{"session":\#(route)},"AllowFunnel":{"m.t.ts.net:8443":true}}"#) == nil)
    #expect(url(route.replacingOccurrences(of: #""HTTPS":true"#, with: #""HTTPS":1"#)) == nil)
    #expect(url(route.replacingOccurrences(of: #""HTTPS":true"#, with: #""HTTP":true"#)) == nil)
    #expect(url(route.replacingOccurrences(of: "127.0.0.1", with: "localhost")) == nil)
    #expect(url(route.replacingOccurrences(
      of: #""/":{"Proxy":"http://127.0.0.1:50999"}"#,
      with: #""/":{"Proxy":"http://127.0.0.1:50999"},"/v1":{"Proxy":"http://127.0.0.1:9000"}"#
    )) == nil)
    // The same endpoint in the top level and a foreground session is ambiguous, so it is no one's to use.
    #expect(url(String(route.dropLast()) + #","Foreground":{"s":\#(route)}}"#) == nil)
  }
}
