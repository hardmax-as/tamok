import CoreFoundation
import Foundation

/// A private HTTPS route on this Mac's tailnet name whose only handler, `/`, proxies to `127.0.0.1:<target>`.
public struct ServeRoute: Codable, Equatable, Sendable {
  public var host: String
  public var port: Int
  public var target: Int

  public init(host: String, port: Int, target: Int) {
    self.host = host
    self.port = port
    self.target = target
  }

  /// `https://<host>:<port>`, without the port for 443.
  public var url: String {
    port == 443 ? "https://\(host)" : "https://\(host):\(port)"
  }
}

/// `tailscale serve status --json`, read-only: the top-level configuration and each foreground session's
/// (`Foreground`). Shape verified 2026-11-28:
/// `{"TCP": {"8443": {"HTTPS": true}}, "Web": {"<name>:8443": {"Handlers": {"/": {"Proxy":
/// "http://127.0.0.1:47800"}}}}}`.
/// Workspace's iPhone setup check (`PhoneSetupCheck`) reads it by the same rules (TAM-129).
public struct ServeStatus {
  /// What one HTTPS endpoint on this Mac's name holds.
  public enum PortState: Equatable, Sendable {
    case free
    /// Exactly one private route whose only handler proxies to `127.0.0.1:<port>`.
    case proxies(Int)
    /// Anything else: another handler or listener, Funnel, the port in two layers, or an entry Tamok cannot read.
    case other
  }

  /// The HTTPS port a new route uses. 8443 leaves 443 to anything the user already serves.
  public static let newRoutePort = 8443

  private let layers: [[String: Any]]

  /// Nil when the output is not a configuration Tamok can read; `null` is an empty one.
  public init?(json: Data) {
    guard json.count <= 1024 * 1024,
          let value = try? JSONSerialization.jsonObject(with: json, options: .fragmentsAllowed) else { return nil }
    if value is NSNull {
      layers = []
      return
    }
    guard let root = value as? [String: Any] else { return nil }
    var layers = [root]
    if let raw = root["Foreground"] {
      guard let foreground = raw as? [String: [String: Any]] else { return nil }
      layers += foreground.keys.sorted().compactMap { foreground[$0] }
    }
    self.layers = layers
  }

  public func state(host: String, port: Int) -> PortState {
    let key = "\(host):\(port)"
    var found: Int?
    for layer in layers {
      guard let funnel = (layer["AllowFunnel"] ?? [:]) as? [String: Any],
            funnel[key] == nil || Self.boolean(funnel[key]) == false,
            let tcp = (layer["TCP"] ?? [:]) as? [String: Any],
            let web = (layer["Web"] ?? [:]) as? [String: Any] else { return .other }
      guard tcp[String(port)] != nil || web[key] != nil else { continue }
      guard found == nil,
            let listener = tcp[String(port)] as? [String: Any], listener.keys.sorted() == ["HTTPS"],
            Self.boolean(listener["HTTPS"]) == true,
            let handlers = (web[key] as? [String: Any])?["Handlers"] as? [String: Any], handlers.count == 1,
            let handler = handlers["/"] as? [String: Any], handler.count == 1,
            let target = (handler["Proxy"] as? String).flatMap(Self.loopbackPort)
      else { return .other }
      found = target
    }
    return found.map(PortState.proxies) ?? .free
  }

  /// Whether `route` is still exactly the route Tamok created: the endpoint proxies to its recorded target, with an
  /// HTTPS listener and Funnel off, and sits in the background configuration where `serve --bg` put it. Only then
  /// may `serve-route` repoint or remove it; a foreground session's route stays eligible for pairing only.
  public func holds(_ route: ServeRoute) -> Bool {
    let web = layers.first?["Web"] as? [String: Any]
    return web?["\(route.host):\(route.port)"] != nil
      && state(host: route.host, port: route.port) == .proxies(route.target)
  }

  /// Every private route on `host` that reaches `127.0.0.1:<target>`, lowest port first. None while the host is
  /// also reachable in a way Tamok does not accept (`exposes`).
  public func routes(host: String, target: Int) -> [ServeRoute] {
    let ports = ports(host: host)
    guard !exposes(host: host, target: target, ports: ports) else { return [] }
    return ports.filter { state(host: host, port: $0) == .proxies(target) }
      .map { ServeRoute(host: host, port: $0, target: target) }
  }

  /// The route for the iPhone: Tamok's own route when it reaches the host, otherwise the lowest port that does.
  /// Workspace chooses the same way and passes its choice to `pair --url`.
  public func endpoint(host: String, target: Int, recorded: ServeRoute?) -> ServeRoute? {
    let routes = routes(host: host, target: target)
    return routes.first { $0 == recorded } ?? routes.first
  }

  /// Whether an endpoint other than a clean private route also forwards to the host: Funnel on it, another listener
  /// mode, or extra handlers. Tamok then pairs and publishes nothing until that is fixed.
  public func exposes(host: String, target: Int) -> Bool {
    exposes(host: host, target: target, ports: ports(host: host))
  }

  private func exposes(host: String, target: Int, ports: [Int]) -> Bool {
    ports.contains { port in
      state(host: host, port: port) != .proxies(target) && layers.contains { layer in
        let handlers = ((layer["Web"] as? [String: Any])?["\(host):\(port)"] as? [String: Any])?["Handlers"]
        return (handlers as? [String: Any])?.values.contains {
          (($0 as? [String: Any])?["Proxy"] as? String).flatMap(Self.loopbackPort) == target
        } == true
      }
    }
  }

  /// The ports of the Web endpoints on `host`, lowest first.
  private func ports(host: String) -> [Int] {
    let prefix = host + ":"
    var ports = Set<Int>()
    for layer in layers {
      for key in (layer["Web"] as? [String: Any] ?? [:]).keys where key.hasPrefix(prefix) {
        let text = key.dropFirst(prefix.count)
        if let port = Int(text), String(port) == text, (1 ... 65535).contains(port) {
          ports.insert(port)
        }
      }
    }
    return ports.sorted()
  }

  /// `http://127.0.0.1:<port>`, with or without a final `/`.
  private static func loopbackPort(_ proxy: String) -> Int? {
    let prefix = "http://127.0.0.1:"
    guard proxy.hasPrefix(prefix) else { return nil }
    var text = proxy.dropFirst(prefix.count)
    if text.hasSuffix("/") {
      text = text.dropLast()
    }
    guard let port = Int(text), String(port) == text, (1 ... 65535).contains(port) else { return nil }
    return port
  }

  /// A JSON boolean, not a number that happens to bridge to one.
  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
  }
}

/// The Serve route the host created itself with `serve-route publish`, in `serve-route.json` in its data directory
/// (TAM-129). Only this route is Tamok's: `serve-route` repoints or removes it while it is still exactly as
/// recorded, and never touches a route a person or another service made, even one that reaches the host. As soon as
/// Tamok sees the route changed or gone, the record is dropped: Tamok then treats that endpoint as someone else's
/// until it creates a route there again itself.
enum ServeRouteFile {
  static func url(_ directory: URL) -> URL {
    directory.appendingPathComponent("serve-route.json")
  }

  static func read(_ directory: URL) -> ServeRoute? {
    guard let data = try? Data(contentsOf: url(directory)), data.count <= 4096 else { return nil }
    return try? JSONDecoder().decode(ServeRoute.self, from: data)
  }

  static func write(_ route: ServeRoute, to directory: URL) throws {
    try SecureFile.write(JSONEncoder().encode(route), to: url(directory))
  }

  static func remove(_ directory: URL) {
    try? FileManager.default.removeItem(at: url(directory))
  }
}

/// How the host runs the Tailscale CLI: `tailscale` from PATH, or the executable named by `TAMOK_TAILSCALE_CLI`
/// (TAM-129). The Mac app's own binary, which Workspace finds and passes, acts as the CLI with `TAILSCALE_BE_CLI=1`.
struct TailscaleCLI: Equatable {
  let executable: String
  let prefix: [String]

  init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    if let path = environment["TAMOK_TAILSCALE_CLI"], path.hasPrefix("/") {
      executable = path
      prefix = []
    } else {
      executable = "/usr/bin/env"
      prefix = ["tailscale"]
    }
  }

  /// How long one command may run. `tailscale` answers from the local daemon in well under a second, but `serve`
  /// can wait for HTTPS to be enabled in the admin console, and a stuck daemon would otherwise hold the command.
  static let timeout = Duration.seconds(30)

  func request(_ arguments: [String]) -> CommandRequest {
    CommandRequest(
      executable, prefix + arguments, timeout: Self.timeout, maxOutputBytes: 8 << 20,
      environment: prefix.isEmpty ? ["TAILSCALE_BE_CLI": "1"] : [:]
    )
  }

  /// Standard output of a command that exited 0 within `timeout`, or nil. Standard error is discarded.
  func read(_ arguments: [String]) async -> Data? {
    guard let result = try? await ProcessCommandRunner().run(request(arguments)), result.status == 0 else { return nil }
    return result.stdout
  }
}

/// What `serve-route` and `pair` need from Tailscale. Tests replace the CLI.
struct Tailscale {
  var read: ([String]) async -> Data?
  var run: ([String]) async -> Bool

  init(read: @escaping ([String]) async -> Data?, run: @escaping ([String]) async -> Bool) {
    self.read = read
    self.run = run
  }

  init(cli: TailscaleCLI) {
    read = cli.read
    run = { await cli.read($0) != nil }
  }

  /// The live Serve configuration, read again for every decision.
  func serveStatus() async -> ServeStatus? {
    await read(["serve", "status", "--json"]).flatMap(ServeStatus.init(json:))
  }

  /// This Mac's MagicDNS name from `tailscale status --json`, or nil.
  func dnsName() async -> String? {
    guard let data = await read(["status", "--json", "--peers=false"]),
          let status = try? JSONDecoder().decode(TailscaleStatus.self, from: data.prefix(8 * 1024 * 1024)),
          let name = status.selfNode?.dnsName?.lowercased(), !name.isEmpty else { return nil }
    return name.hasSuffix(".") ? String(name.dropLast()) : name
  }
}

/// The two fields Tamok reads from `tailscale status --json`.
private struct TailscaleNode: Decodable {
  let dnsName: String?
  enum CodingKeys: String, CodingKey {
    case dnsName = "DNSName"
  }
}

private struct TailscaleStatus: Decodable {
  let selfNode: TailscaleNode?
  enum CodingKeys: String, CodingKey {
    case selfNode = "Self"
  }
}
