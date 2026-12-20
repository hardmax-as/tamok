import Foundation
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PhoneSetupCheckTests {
  let key = "fixture.example.ts.net:8443"
  let target = "http://127.0.0.1:50999"

  private var status: [String: Any] {
    [
      "BackendState": "Running",
      "CertDomains": ["fixture.example.ts.net"],
      "CurrentTailnet": ["MagicDNSSuffix": "example.ts.net"],
      "Self": [
        "Online": true,
        "DNSName": "fixture.example.ts.net.",
        "TailscaleIPs": ["100.64.0.1", "fd7a:115c:a1e0::1"],
      ],
    ]
  }

  let host = "fixture.example.ts.net"

  private func route(_ port: Int, target: Int = 50999) -> ServeRoute {
    ServeRoute(host: host, port: port, target: target)
  }

  private func inspect(
    _ routes: Any, node: [String: Any]? = nil, recorded: ServeRoute? = nil
  ) throws -> PhoneSetupCheck {
    let state = try JSONSerialization.data(withJSONObject: node ?? status)
    let serve = try JSONSerialization.data(withJSONObject: routes, options: .fragmentsAllowed)
    return PhoneSetupCheck.inspect(port: 50999, recorded: recorded) { args in
      if args == ["status", "--json", "--peers=false"] {
        return state
      }
      if args == ["serve", "status", "--json"] {
        return serve
      }
      Issue.record("Unexpected Tailscale command")
      return nil
    }
  }

  @Test func matchesOnlyTheLocalNodeAndAnExclusivePrivateHTTPSHandler() throws {
    let web = [key: ["Handlers": ["/": ["Proxy": target]]]]
    let route: [String: Any] = ["TCP": ["8443": ["HTTPS": true]], "Web": web]
    #expect(try inspect(route) == .matching(self.route(8443)))
    #expect(try inspect(["TCP": ["8443": ["HTTPS": 1]], "Web": web]) == .conflict)
    let other = "fixture.example.ts.net:443"
    #expect(try inspect([
      "TCP": ["8443": ["HTTPS": true], "443": ["HTTPS": true]],
      "Web": [key: web[key], other: web[key]],
      "AllowFunnel": [other: true],
    ]) == .conflict)
    #expect(try inspect(["Foreground": ["session": route]]) == .matching(self.route(8443)))
    #expect(try inspect(["Foreground": ["session": route], "AllowFunnel": [key: true]]) == .conflict)
    #expect(try inspect(["TCP": ["8443": ["HTTP": true]], "Web": web]) == .conflict)
    #expect(try inspect(["TCP": ["8443": ["HTTPS": true]], "Web": [
      key: ["Handlers": ["/": ["Proxy": target], "/v1": ["Proxy": "http://127.0.0.1:9000"]]],
    ]]) == .conflict)
    #expect(try inspect(["TCP": ["8443": ["HTTPS": true]], "Web": [
      key: ["Handlers": ["/": ["Proxy": "http://127.0.0.1:49999"]]],
    ]]) == .conflict)
    #expect(try inspect(["TCP": ["9443": ["HTTPS": true]], "Web": [
      "fixture.example.ts.net:9443": ["Handlers": ["/": ["Proxy": target]]],
    ]]) == .matching(self.route(9443)))
  }

  @Test func distinguishesLoginPermissionAndMissingRoute() throws {
    #expect(try inspect(NSNull(), node: ["BackendState": "NeedsLogin", "Self": [:]]) == .login)
    #expect(try inspect(NSNull(), node: ["BackendState": "Stopped"]) == .offline)
    #expect(try inspect(NSNull()) == .missingRoute(host: host))
    var node = status
    node["CertDomains"] = []
    #expect(try inspect(NSNull(), node: node) == .approval)
    for (name, ip) in [("fixture.example.ts.net.attacker.net", "100.64.0.1"), ("fixture.example.ts.net", "192.0.2.1")] {
      node["Self"] = ["DNSName": name, "Online": true, "TailscaleIPs": [ip]]
      #expect(try inspect(NSNull(), node: node) == .invalidNode)
    }
  }

  private let commands = HostPairingCommands(
    helper: URL(filePath: "/Applications/W.app/h"), dataDirectory: URL(filePath: "/d"), tailscale: nil
  )

  /// Workspace never offers a command that could change a route Tamok did not create (TAM-129): another service on
  /// 8443, Funnel or an unreadable configuration is a conflict with no command.
  @Test func anotherServiceOn8443GetsNoCommand() throws {
    let unrelated: [String: Any] = [
      "TCP": ["8443": ["HTTPS": true]],
      "Web": [key: ["Handlers": ["/": ["Proxy": "http://127.0.0.1:3000"]]]],
    ]
    #expect(try inspect(unrelated) == .conflict)
    #expect(commands.next(after: .conflict) == nil)
    #expect(try inspect(["TCP": [:], "Web": [:], "AllowFunnel": [key: true]]) == .conflict)
    #expect(try inspect("not a config") == .conflict)
    // A free 8443 is the only place a new route is offered, through the host's checked command.
    #expect(commands.next(after: .missingRoute(host: host))?.command == "TAMOK_DATA_DIR='/d' '/Applications/W.app/h' "
      + "serve-route publish")
  }

  /// A route a person made that reaches the host is ready for pairing, but never Tamok's: with no record, a port change
  /// leaves it alone and offers a new route on 8443 instead, and nothing offers to remove it.
  @Test func aManuallyCreatedRouteIsReadyButNeverTamoks() throws {
    let manual: [String: Any] = ["TCP": ["9443": ["HTTPS": true]], "Web": [
      "fixture.example.ts.net:9443": ["Handlers": ["/": ["Proxy": target]]],
    ]]
    let accepted = try inspect(manual)
    #expect(accepted == .matching(route(9443)))
    #expect(commands.next(after: accepted)?.command
      == "TAMOK_DATA_DIR='/d' '/Applications/W.app/h' pair --url 'https://fixture.example.ts.net:9443'")
    // The host moved to another port: the manual route is someone else's, so only the free 8443 is offered.
    let moved = try inspect(["TCP": ["9443": ["HTTPS": true]], "Web": [
      "fixture.example.ts.net:9443": ["Handlers": ["/": ["Proxy": "http://127.0.0.1:49111"]]],
    ]])
    #expect(moved == .missingRoute(host: host))
  }

  /// Ready names the route `pair --url` checks: Tamok's own first, then the lowest port by number, and an unrelated
  /// route on 8443 does not hide a valid one on 9443 (the tester guide's workaround).
  @Test func theEndpointMatchesWhatPairChooses() throws {
    let both: [String: Any] = [
      "TCP": ["8443": ["HTTPS": true], "10000": ["HTTPS": true]],
      "Web": [
        key: ["Handlers": ["/": ["Proxy": target]]],
        "fixture.example.ts.net:10000": ["Handlers": ["/": ["Proxy": target]]],
      ],
    ]
    #expect(try inspect(both) == .matching(route(8443)))
    #expect(try inspect(both, recorded: route(10000)) == .matching(route(10000)))
    let workaround: [String: Any] = [
      "TCP": ["8443": ["HTTPS": true], "9443": ["HTTPS": true]],
      "Web": [
        key: ["Handlers": ["/": ["Proxy": "http://127.0.0.1:3000"]]],
        "fixture.example.ts.net:9443": ["Handlers": ["/": ["Proxy": target]]],
      ],
    ]
    #expect(try inspect(workaround) == .matching(route(9443)))
    // The host also reachable through Funnel elsewhere: a conflict, as `pair` finds no endpoint.
    var exposed = both
    exposed["AllowFunnel"] = ["fixture.example.ts.net:10000": true]
    #expect(try inspect(exposed) == .conflict)
  }

  /// After a port change, only the route the host recorded, still exactly as recorded, may be repointed; a route on
  /// that port that someone changed since is a conflict.
  @Test func onlyTheRecordedRouteIsRepointedAfterAPortChange() throws {
    let old = route(8443, target: 49111)
    let stale: [String: Any] = [
      "TCP": ["8443": ["HTTPS": true]],
      "Web": [key: ["Handlers": ["/": ["Proxy": "http://127.0.0.1:49111"]]]],
    ]
    #expect(try inspect(stale, recorded: old) == .staleRoute(old))
    #expect(try inspect(stale) == .conflict)
    #expect(try inspect(stale, recorded: route(8443, target: 40000)) == .conflict)
    var changed = stale
    changed["AllowFunnel"] = [key: true]
    #expect(try inspect(changed, recorded: old) == .conflict)
    #expect(commands.next(after: .staleRoute(old))?.command == commands.publish)
    // The recorded route held only by a foreground session is not repointed.
    #expect(try inspect(["Foreground": ["session": stale]], recorded: old) == .conflict)
  }

  @Test func removalIsOfferedOnlyForTheRecordedRouteExactlyAsRecorded() throws {
    func serve(_ object: [String: Any]) throws -> Data {
      try JSONSerialization.data(withJSONObject: object)
    }
    let recorded = route(8443)
    let intact: [String: Any] = ["TCP": ["8443": ["HTTPS": true]], "Web": [
      key: ["Handlers": ["/": ["Proxy": target]]],
    ]]
    #expect(try PhoneSetupCheck.isIntact(recorded, serveStatus: serve(intact)) == true)
    var repointed = intact
    repointed["Web"] = [key: ["Handlers": ["/": ["Proxy": "http://127.0.0.1:3000"]]]]
    #expect(try PhoneSetupCheck.isIntact(recorded, serveStatus: serve(repointed)) == false)
    #expect(try PhoneSetupCheck.isIntact(recorded, serveStatus: serve(["TCP": [:], "Web": [:]])) == false)
    #expect(PhoneSetupCheck.isIntact(recorded, serveStatus: Data("null".utf8)) == false)
    // Tamok publishes in the background: the same route held only by a foreground session is not its own.
    #expect(try PhoneSetupCheck.isIntact(recorded, serveStatus: serve(["Foreground": ["session": intact]])) == false)
    // Unreadable is neither, so the record is kept.
    #expect(PhoneSetupCheck.isIntact(recorded, serveStatus: nil) == nil)
    #expect(PhoneSetupCheck.isIntact(recorded, serveStatus: Data("not json".utf8)) == nil)
    #expect(commands.remove == "TAMOK_DATA_DIR='/d' '/Applications/W.app/h' serve-route remove")
  }

  /// Workspace reads only the record the host wrote when it created the route; a matching route never creates one.
  @Test func theRecordIsTheHostsFile() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "tamok-record-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(ServeRoute.recorded(in: directory) == nil)
    _ = try inspect(["TCP": ["9443": ["HTTPS": true]], "Web": [
      "fixture.example.ts.net:9443": ["Handlers": ["/": ["Proxy": target]]],
    ]])
    #expect(ServeRoute.recorded(in: directory) == nil)
    try Data(#"{"host":"fixture.example.ts.net","port":8443,"target":50999}"#.utf8)
      .write(to: directory.appending(path: "serve-route.json"))
    #expect(ServeRoute.recorded(in: directory) == route(8443))
    ServeRoute.retire(in: directory)
    #expect(ServeRoute.recorded(in: directory) == nil)
  }
}
