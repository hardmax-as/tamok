#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import Testing

/// Tamok changes Tailscale Serve only through `serve-route`, and manages only the route it created itself (TAM-129).
/// Every command reads the live configuration again right before it acts.
@Suite(.timeLimit(.minutes(5)))
struct ServeRouteCommandTests {
  static let host = "m.t.ts.net"

  /// A Tailscale whose Serve configuration changes as `tailscale serve` would change it.
  final class FakeTailscale {
    /// HTTPS port → the full proxy target of its only `/` handler.
    var routes: [Int: String] = [:]
    var funnel: Set<Int> = []
    var unreadable = false
    var runs: [[String]] = []

    /// The same, held by a foreground `tailscale serve` session instead of the background configuration.
    var foreground: [Int: String] = [:]

    var json: String {
      guard !routes.isEmpty || !funnel.isEmpty || !foreground.isEmpty else { return "null" }
      let session = foreground.isEmpty ? "" : #","Foreground":{"session":\#(Self.layer(foreground, funnel: []))}"#
      return String(Self.layer(routes, funnel: funnel).dropLast()) + session + "}"
    }

    private static func layer(_ routes: [Int: String], funnel: Set<Int>) -> String {
      let tcp = routes.keys.map { #""\#($0)":{"HTTPS":true}"# }.joined(separator: ",")
      let web = routes.map { #""\#(host):\#($0.key)":{"Handlers":{"/":{"Proxy":"\#($0.value)"}}}"# }
        .joined(separator: ",")
      let funnels = funnel.map { #""\#(host):\#($0)":true"# }.joined(separator: ",")
      return #"{"TCP":{\#(tcp)},"Web":{\#(web)},"AllowFunnel":{\#(funnels)}}"#
    }

    var tailscale: Tailscale {
      Tailscale(
        read: { [self] arguments in
          switch arguments {
          case ["status", "--json", "--peers=false"]: Data(#"{"Self":{"DNSName":"\#(host)."}}"#.utf8)
          case ["serve", "status", "--json"]: unreadable ? nil : Data(json.utf8)
          default: nil
          }
        },
        run: { [self] arguments in
          runs.append(arguments)
          if arguments.count == 4, arguments[0 ... 1] == ["serve", "--bg"], arguments[2].hasPrefix("--https="),
             let port = Int(arguments[2].dropFirst(8))
          {
            routes[port] = arguments[3]
            return true
          }
          if arguments.count == 3, arguments[0] == "serve", arguments[2] == "off",
             let port = Int(arguments[1].dropFirst(8))
          {
            routes[port] = nil
            return true
          }
          return false
        }
      )
    }
  }

  private func route(_ port: Int, _ target: Int) -> ServeRoute {
    ServeRoute(host: Self.host, port: port, target: target)
  }

  @Test func publishCreatesARouteOnlyOnAFree8443AndRecordsIt() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let fake = FakeTailscale()
    let outcome = await ServeRouteCommand.publish(directory: temp.url, livePort: 50636, tailscale: fake.tailscale)
    #expect(outcome == .published(route(8443, 50636)))
    #expect(fake.runs == [["serve", "--bg", "--https=8443", "http://127.0.0.1:50636"]])
    #expect(ServeRouteFile.read(temp.url) == route(8443, 50636))
    #expect(SecureFile.permissions(of: ServeRouteFile.url(temp.url)) == 0o600)
  }

  /// Another service on 8443, Funnel on it, or an unreadable configuration: nothing runs and nothing is recorded.
  @Test func publishChangesNothingThatIsNotFreeOrTamoksOwn() async throws {
    let setups: [(FakeTailscale) -> Void] = [
      { $0.routes[8443] = "http://127.0.0.1:3000" },
      { $0.routes[8443] = "http://127.0.0.1:50636"
        $0.funnel = [8443]
      },
      { $0.unreadable = true },
    ]
    for setup in setups {
      let temp = try TempDirectory()
      defer { temp.cleanup() }
      let fake = FakeTailscale()
      setup(fake)
      let outcome = await ServeRouteCommand.publish(directory: temp.url, livePort: 50636, tailscale: fake.tailscale)
      guard case .refused = outcome else {
        Issue.record("expected a refusal, got \(outcome)")
        continue
      }
      #expect(fake.runs.isEmpty)
      #expect(ServeRouteFile.read(temp.url) == nil)
    }
  }

  /// A route a person made that reaches the host is fine for pairing, but it never becomes Tamok's: not after the
  /// host's port changes, and not on uninstall.
  @Test func aManuallyCreatedRouteIsNeverAdopted() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let fake = FakeTailscale()
    fake.routes[9443] = "http://127.0.0.1:50636"
    #expect(await ServeRouteCommand.publish(directory: temp.url, livePort: 50636, tailscale: fake.tailscale)
      == .reachable(route(9443, 50636)))
    #expect(ServeRouteFile.read(temp.url) == nil)
    guard case .refused = await ServeRouteCommand.remove(directory: temp.url, tailscale: fake.tailscale) else {
      Issue.record("removed a route Tamok did not create")
      return
    }
    // The host moves: Tamok leaves 9443 as the person made it and publishes on the free 8443 instead.
    #expect(await ServeRouteCommand.publish(directory: temp.url, livePort: 50700, tailscale: fake.tailscale)
      == .published(route(8443, 50700)))
    #expect(fake.routes[9443] == "http://127.0.0.1:50636")
    #expect(fake.runs == [["serve", "--bg", "--https=8443", "http://127.0.0.1:50700"]])
  }

  /// The route `publish` created is repointed after a port change and removed on uninstall, while still exactly as
  /// recorded. Once someone changes it, it is theirs.
  @Test func tamoksOwnRouteIsRepointedAndRemovedOnlyWhileExactlyAsRecorded() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let fake = FakeTailscale()
    let tailscale = fake.tailscale
    _ = await ServeRouteCommand.publish(directory: temp.url, livePort: 50636, tailscale: tailscale)
    #expect(await ServeRouteCommand.publish(directory: temp.url, livePort: 50700, tailscale: tailscale)
      == .published(route(8443, 50700)))
    #expect(ServeRouteFile.read(temp.url) == route(8443, 50700))
    #expect(await ServeRouteCommand.remove(directory: temp.url, tailscale: tailscale) == .removed(route(8443, 50700)))
    #expect(fake.runs.last == ["serve", "--https=8443", "off"])
    #expect(fake.routes.isEmpty)
    #expect(ServeRouteFile.read(temp.url) == nil)

    // Recreated, then changed by someone else between the check and the copied command.
    _ = await ServeRouteCommand.publish(directory: temp.url, livePort: 50636, tailscale: tailscale)
    fake.routes[8443] = "http://127.0.0.1:3000"
    let runs = fake.runs.count
    guard case .refused = await ServeRouteCommand.remove(directory: temp.url, tailscale: tailscale),
          case .refused = await ServeRouteCommand.publish(directory: temp.url, livePort: 50700, tailscale: tailscale)
    else {
      Issue.record("changed a route someone else took over")
      return
    }
    #expect(fake.runs.count == runs)
    #expect(fake.routes[8443] == "http://127.0.0.1:3000")
    // Seeing the change dropped the record, so a manual route later put back exactly as Tamok had it stays theirs:
    // neither removal nor a repoint after a port change touches it.
    #expect(ServeRouteFile.read(temp.url) == nil)
    fake.routes[8443] = "http://127.0.0.1:50636"
    guard case .refused = await ServeRouteCommand.remove(directory: temp.url, tailscale: tailscale),
          case .refused = await ServeRouteCommand.publish(directory: temp.url, livePort: 50700, tailscale: tailscale)
    else {
      Issue.record("acted on a manual replacement of Tamok's route")
      return
    }
    #expect(fake.runs.count == runs)
    #expect(fake.routes[8443] == "http://127.0.0.1:50636")
  }

  /// Tamok publishes in the background, so a matching route held only by a foreground session is not its own: it may
  /// be used for pairing, but is never repointed or removed, and seeing it retires the record.
  @Test func aForegroundRouteIsNeverTamoksToChange() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let fake = FakeTailscale()
    let tailscale = fake.tailscale
    _ = await ServeRouteCommand.publish(directory: temp.url, livePort: 50636, tailscale: tailscale)
    fake.routes = [:]
    fake.foreground = [8443: "http://127.0.0.1:50636"]
    let runs = fake.runs.count
    #expect(await ServeRouteCommand.publish(directory: temp.url, livePort: 50636, tailscale: tailscale)
      == .reachable(route(8443, 50636)))
    #expect(ServeRouteFile.read(temp.url) == nil)
    try ServeRouteFile.write(route(8443, 50636), to: temp.url)
    guard case .refused = await ServeRouteCommand.remove(directory: temp.url, tailscale: tailscale),
          case .refused = await ServeRouteCommand.publish(directory: temp.url, livePort: 50700, tailscale: tailscale)
    else {
      Issue.record("changed a foreground session's route")
      return
    }
    #expect(fake.runs.count == runs)
    #expect(ServeRouteFile.read(temp.url) == nil)
  }

  /// Workspace and `pair` choose the same endpoint: Tamok's own route first, then the lowest port by number, and an
  /// unrelated route on 8443 does not hide a valid one elsewhere.
  @Test func theEndpointIsChosenByPortNumberAndTamoksRouteWins() throws {
    let fake = FakeTailscale()
    fake.routes = [8443: "http://127.0.0.1:50636", 10000: "http://127.0.0.1:50636"]
    var status = try #require(ServeStatus(json: Data(fake.json.utf8)))
    #expect(status.endpoint(host: Self.host, target: 50636, recorded: nil) == route(8443, 50636))
    #expect(status.endpoint(host: Self.host, target: 50636, recorded: route(10000, 50636)) == route(10000, 50636))
    fake.routes = [8443: "http://127.0.0.1:3000", 9443: "http://127.0.0.1:50636"]
    status = try #require(ServeStatus(json: Data(fake.json.utf8)))
    #expect(status.endpoint(host: Self.host, target: 50636, recorded: nil) == route(9443, 50636))
    // The host also reachable through Funnel elsewhere: no endpoint, as Workspace reports a conflict.
    fake.routes = [443: "http://127.0.0.1:50636", 8443: "http://127.0.0.1:50636"]
    fake.funnel = [443]
    status = try #require(ServeStatus(json: Data(fake.json.utf8)))
    #expect(status.endpoint(host: Self.host, target: 50636, recorded: nil) == nil)
    #expect(status.exposes(host: Self.host, target: 50636))
  }

  /// `pair --url` reads Serve again and creates no code unless that exact route still reaches the running host.
  @Test func pairWithAURLCreatesNoCodeOnceTheRouteChanged() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let data = temp.url.appending(path: "Host")
    try SecureFile.write(Data(#"{"hostName":"Test"}"#.utf8), to: data.appending(path: "config.json"))
    try HostPortRecord.write(port: 50636, directory: data)
    let serve = temp.url.appending(path: "serve.json")
    let status = temp.url.appending(path: "status.json")
    try Data(#"{"Self":{"DNSName":"\#(Self.host)."}}"#.utf8).write(to: status)
    let cli = temp.url.appending(path: "tailscale")
    try Data("""
    #!/bin/sh
    case "$1 $2" in
      "status --json") cat '\(status.path)' ;;
      "serve status") cat '\(serve.path)' ;;
      *) exit 1 ;;
    esac
    """.utf8).write(to: cli)
    chmod(cli.path, 0o755)
    let environment = ["TAMOK_DATA_DIR": data.path, "TAMOK_TAILSCALE_CLI": cli.path]
    let codes = data.appending(path: "pairing-codes.json")
    let fake = FakeTailscale()
    fake.routes[9443] = "http://127.0.0.1:50636"
    try Data(fake.json.utf8).write(to: serve)

    #expect(try await TamokCommandLine.pair(url: "https://\(Self.host):9443", environment: environment) == 0)
    let issued = try Data(contentsOf: codes)
    // The route goes offline and another service takes 8443 before the copied command runs.
    fake.routes = [8443: "http://127.0.0.1:3000"]
    try Data(fake.json.utf8).write(to: serve)
    #expect(try await TamokCommandLine.pair(url: "https://\(Self.host):9443", environment: environment) == 1)
    try Data("not json".utf8).write(to: serve)
    #expect(try await TamokCommandLine.pair(url: "https://\(Self.host):9443", environment: environment) == 1)
    #expect(try Data(contentsOf: codes) == issued)
  }

  /// A copied `pair --url` after the host stopped creates no code, even when the route still proxies to the port in
  /// config.json that a plain `pair` would fall back to.
  @Test func pairWithAURLRefusesWhileTheHostIsStopped() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let data = temp.url.appending(path: "Host")
    try SecureFile.write(Data(#"{"hostName":"Test","port":50636}"#.utf8), to: data.appending(path: "config.json"))
    let exited = Process()
    exited.executableURL = URL(filePath: "/usr/bin/true")
    try exited.run()
    exited.waitUntilExit()
    try HostPortRecord.write(port: 50636, pid: exited.processIdentifier, directory: data)
    #expect(HostPortRecord.live(directory: data) == nil)
    let fake = FakeTailscale()
    fake.routes[9443] = "http://127.0.0.1:50636"
    let cli = try fakeCLI(in: temp, serve: fake.json)
    let environment = ["TAMOK_DATA_DIR": data.path, "TAMOK_TAILSCALE_CLI": cli.path]
    #expect(try await TamokCommandLine.pair(url: "https://\(Self.host):9443", environment: environment) == 1)
    #expect(!FileManager.default.fileExists(atPath: data.appending(path: "pairing-codes.json").path))
  }

  /// A Tailscale CLI script that answers `status --json` and `serve status --json` from files.
  private func fakeCLI(in temp: TempDirectory, serve json: String) throws -> URL {
    let serve = temp.url.appending(path: "serve.json")
    let status = temp.url.appending(path: "status.json")
    try Data(json.utf8).write(to: serve)
    try Data(#"{"Self":{"DNSName":"\#(Self.host)."}}"#.utf8).write(to: status)
    let cli = temp.url.appending(path: "tailscale")
    try Data("""
    #!/bin/sh
    case "$1 $2" in
      "status --json") cat '\(status.path)' ;;
      "serve status") cat '\(serve.path)' ;;
      *) exit 1 ;;
    esac
    """.utf8).write(to: cli)
    chmod(cli.path, 0o755)
    return cli
  }

  @Test func parsesTheNewCommands() throws {
    let url = "https://m.t.ts.net:9443"
    #expect(try TamokCommandLine.parse(["pair", "--url", url]) == .pair(url: url))
    #expect(try TamokCommandLine.parse(["serve-route", "publish"]) == .serveRoute("publish"))
    #expect(try TamokCommandLine.parse(["serve-route", "remove"]) == .serveRoute("remove"))
    #expect(throws: TamokCommandLine.ParseError.self) { try TamokCommandLine.parse(["pair", "--url", "http://x"]) }
    #expect(throws: TamokCommandLine.ParseError.self) { try TamokCommandLine.parse(["serve-route", "reset"]) }
    #expect(throws: TamokCommandLine.ParseError.self) { try TamokCommandLine.parse(["serve-route", "--url", url]) }
  }
}

extension ServeRouteCommandTests {
  /// `tailscale serve` that saves the route but then fails or runs past `TailscaleCLI.timeout`: the route it made is
  /// still recorded as Tamok's, so a later publish or remove can repoint or remove it.
  @Test func aRouteSavedByAServeThatFailedIsStillRecorded() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let fake = FakeTailscale()
    let real = fake.tailscale
    let failing = Tailscale(read: real.read, run: { arguments in
      _ = await real.run(arguments)
      return false
    })
    #expect(await ServeRouteCommand.publish(directory: temp.url, livePort: 50636, tailscale: failing)
      == .published(ServeRoute(host: Self.host, port: 8443, target: 50636)))
    #expect(ServeRouteFile.read(temp.url) == ServeRoute(host: Self.host, port: 8443, target: 50636))

    // A serve that failed without saving anything still records nothing.
    try FileManager.default.removeItem(at: ServeRouteFile.url(temp.url))
    fake.routes = [:]
    let refusing = Tailscale(read: real.read, run: { _ in false })
    guard case let .refused(reason) = await ServeRouteCommand.publish(
      directory: temp.url, livePort: 50636, tailscale: refusing
    ) else {
      Issue.record("recorded a route that was never saved")
      return
    }
    #expect(reason.hasPrefix("tailscale serve failed"))
    #expect(ServeRouteFile.read(temp.url) == nil)
  }
}
