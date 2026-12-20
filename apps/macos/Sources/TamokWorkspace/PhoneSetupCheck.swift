import CoreFoundation
import Darwin
import Foundation

/// A private HTTPS route on this Mac's tailnet name: `https://<host>:<port>` with its only handler proxying to
/// `127.0.0.1:<target>`. The bundled host records the one route it created itself in `serve-route.json`, in this
/// shape; only that route is Tamok's (TAM-129).
nonisolated struct ServeRoute: Codable, Equatable, Sendable {
  var host: String
  var port: Int
  var target: Int

  var url: String {
    port == 443 ? "https://\(host)" : "https://\(host):\(port)"
  }

  /// The route the bundled host created with `serve-route publish`, or nil.
  static func recorded(in dataDirectory: URL) -> Self? {
    guard let data = try? Data(contentsOf: recordFile(dataDirectory)), data.count <= 4096 else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }

  /// Drops the record once Workspace sees the route changed or gone, as the host does: Tamok then treats that
  /// endpoint as someone else's until it creates a route there again itself.
  static func retire(in dataDirectory: URL) {
    try? FileManager.default.removeItem(at: recordFile(dataDirectory))
  }

  private static func recordFile(_ dataDirectory: URL) -> URL {
    dataDirectory.appending(path: "serve-route.json")
  }
}

/// A diagnostic for the current local host. A matching proxy alone is insufficient to offer a pairing code.
nonisolated enum PhoneSetupCheck: Equatable, Sendable {
  case missing, unavailable, login, offline, invalidNode, approval
  /// Nothing reaches this host yet, and port 8443 on `host` is free: the host's `serve-route publish` may create a
  /// route.
  case missingRoute(host: String)
  /// The route the host created is exactly as recorded but points at the host's previous port.
  case staleRoute(ServeRoute)
  /// Another route, Funnel, or an unreadable configuration: Workspace offers no command that could change it.
  case conflict
  /// A route reaches this host. It may be Tamok's or one a person made; either is fine for pairing.
  case matching(ServeRoute)

  /// The HTTPS port a new route uses. 8443 leaves 443 to anything the user already serves.
  static let newRoutePort = 8443

  var message: String {
    switch self {
    case .missing: "Install Tailscale on this Mac and your iPhone, then sign in on both."
    case .unavailable: "Open Tailscale on this Mac, then check again."
    case .login: "Sign in to Tailscale on this Mac. Use the same tailnet on your iPhone."
    case .offline: "Connect this Mac to its tailnet, then check again."
    case .invalidNode: "Check this Mac’s MagicDNS name and Tailscale addresses."
    case .approval: "Ask the tailnet administrator to enable HTTPS certificates for this Mac."
    case let .missingRoute(host):
      "https://\(host):\(Self.newRoutePort) is free. Click Publish on Tailscale & Show QR (or run the Serve command "
        + "below) to expose this host on your tailnet."
    case let .staleRoute(route):
      "The route Tamok created, \(route.url), still points at the host's previous port \(route.target). Click Publish "
        + "on Tailscale & Show QR (or run the Serve command below) to update it."
    case .conflict:
      "Port \(Self.newRoutePort) on this Mac's tailnet name is used by another Serve route, Funnel is on for it, or "
        + "the Serve configuration could not be read. Tamok never changes a route it did not create. Free that port, "
        + "or publish the host on another HTTPS port with tailscale serve yourself, then check again."
    case let .matching(route):
      "Ready: \(route.url) reaches this host. Click Show Pairing QR Code (or run the pair command below) and scan it "
        + "with Tamok on your iPhone."
    }
  }

  /// The Tailscale CLI on this Mac: the app's own binary (it acts as the CLI with `TAILSCALE_BE_CLI=1`) or a
  /// separately installed `tailscale`.
  static func tailscaleCLI() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let candidates = [
      "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
      home.appending(path: "Applications/Tailscale.app/Contents/MacOS/Tailscale").path,
      "/opt/homebrew/bin/tailscale",
      "/usr/local/bin/tailscale",
    ]
    return candidates.first(where: FileManager.default.isExecutableFile(atPath:))
  }

  @concurrent static func inspect(port: Int, recorded: ServeRoute?) async -> Self {
    let home = FileManager.default.homeDirectoryForCurrentUser
    guard let cli = tailscaleCLI() else { return .missing }
    return inspect(port: port, recorded: recorded) { args in
      LocalCommand.read(cli, args, environment: [
        "HOME": home.path, "PATH": "/usr/bin:/bin", "TAILSCALE_BE_CLI": "1",
      ])
    }
  }

  private struct Backend: Decodable { let BackendState: String }

  static func inspect(port: Int, recorded: ServeRoute? = nil, read: ([String]) -> Data?) -> Self {
    guard let bytes = read(["status", "--json", "--peers=false"]), bytes.count <= 262_144,
          let backend = try? JSONDecoder().decode(Backend.self, from: bytes) else { return .unavailable }
    if backend.BackendState == "NeedsLogin" {
      return .login
    }
    guard backend.BackendState == "Running" else { return .offline }
    guard let state = try? JSONDecoder().decode(MacTailnetStatus.self, from: bytes), let node = state.node else {
      return .invalidNode
    }
    guard node.Online else { return .offline }
    let name = node.DNSName.lowercased().removingTrailingDot
    guard let suffix = state.CurrentTailnet?.MagicDNSSuffix.lowercased().removingTrailingDot,
          suffix.hasSuffix(".ts.net"), name.hasSuffix("." + suffix),
          !name.dropLast(suffix.count + 1).contains("."), validDNS(name),
          !node.TailscaleIPs.isEmpty, node.TailscaleIPs.allSatisfy(isTailnetIP) else { return .invalidNode }
    guard state.CertDomains?.contains(where: { $0.lowercased().removingTrailingDot == name }) == true
    else { return .approval }
    guard (1 ... 65535).contains(port), let routes = read(["serve", "status", "--json"]),
          routes.count <= 262_144,
          let value = try? JSONSerialization.jsonObject(with: routes, options: .fragmentsAllowed)
    else { return .conflict }
    if value is NSNull {
      return .missingRoute(host: name)
    }
    guard let config = value as? [String: Any] else { return .conflict }
    return route(config, name: name, port: port, recorded: recorded)
  }

  private static func validDNS(_ name: String) -> Bool {
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-".utf8)
    return name.utf8.count <= 253 && name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
      (1 ... 63).contains($0.utf8.count) && $0.first != "-" && $0.last != "-" && $0.utf8.allSatisfy(allowed.contains)
    }
  }

  private static func isTailnetIP(_ text: String) -> Bool {
    var v4 = in_addr()
    if inet_pton(AF_INET, text, &v4) == 1 {
      return UInt32(bigEndian: v4.s_addr) >> 22 == 0x191
    }
    var v6 = in6_addr()
    return inet_pton(AF_INET6, text, &v6) == 1 && withUnsafeBytes(of: &v6) {
      $0.starts(with: [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0])
    }
  }

  /// The same rules as the host's `ServeStatus`: any route that reaches the host is ready, Tamok's own first and
  /// then the lowest port; Tamok's recorded route, exactly as recorded, may be repointed; otherwise only a free 8443
  /// gets a command.
  private static func route(_ config: [String: Any], name: String, port: Int, recorded: ServeRoute?) -> Self {
    guard let layers = layers(config), let ports = webPorts(layers, name: name),
          !exposes(port, ports: ports, layers: layers, name: name) else { return .conflict }
    let routes = ports.sorted().filter { state(of: $0, layers: layers, name: name) == .proxies(port) }
      .map { ServeRoute(host: name, port: $0, target: port) }
    if let route = routes.first(where: { $0 == recorded }) ?? routes.first {
      return .matching(route)
    }
    if let recorded, recorded.host == name, holds(recorded, layers: layers) {
      return .staleRoute(recorded)
    }
    return state(of: newRoutePort, layers: layers, name: name) == .free ? .missingRoute(host: name) : .conflict
  }

  private static func layers(_ config: [String: Any]) -> [[String: Any]]? {
    var layers = [config]
    if let raw = config["Foreground"] {
      guard let foreground = raw as? [String: [String: Any]] else { return nil }
      layers += foreground.keys.sorted().compactMap { foreground[$0] }
    }
    return layers
  }

  /// Whether an endpoint other than a clean private route also forwards to the host: Funnel on it, another listener
  /// mode, or extra handlers. The host's `pair` and `serve-route` refuse it too.
  private static func exposes(_ target: Int, ports: Set<Int>, layers: [[String: Any]], name: String) -> Bool {
    ports.contains { port in
      state(of: port, layers: layers, name: name) != .proxies(target) && layers.contains { layer in
        let handlers = ((layer["Web"] as? [String: Any])?[name + ":" + String(port)] as? [String: Any])?["Handlers"]
        return (handlers as? [String: Any])?.values.contains {
          (($0 as? [String: Any])?["Proxy"] as? String).flatMap(loopbackPort) == target
        } == true
      }
    }
  }

  /// The ports of every Web endpoint on `name`, or nil for a configuration Tamok cannot read.
  private static func webPorts(_ layers: [[String: Any]], name: String) -> Set<Int>? {
    let prefix = name + ":"
    var ports = Set<Int>()
    for layer in layers {
      guard let web = (layer["Web"] ?? [:]) as? [String: Any] else { return nil }
      for key in web.keys where key.hasPrefix(prefix) {
        let text = key.dropFirst(prefix.count)
        guard let port = Int(text), String(port) == text, (1 ... 65535).contains(port) else { return nil }
        ports.insert(port)
      }
    }
    return ports
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
  }

  /// Whether the recorded route is still exactly as the host created it, or nil when Serve cannot be read. A route
  /// found changed or gone retires the record. Workspace shows the removal command only for an intact route, and the
  /// command checks again.
  @concurrent static func checkRecorded(_ route: ServeRoute, dataDirectory: URL) async -> Bool? {
    let home = FileManager.default.homeDirectoryForCurrentUser
    guard let cli = tailscaleCLI() else { return nil }
    let serve = LocalCommand.read(cli, ["serve", "status", "--json"], environment: [
      "HOME": home.path, "PATH": "/usr/bin:/bin", "TAILSCALE_BE_CLI": "1",
    ])
    let intact = isIntact(route, serveStatus: serve)
    if intact == false {
      ServeRoute.retire(in: dataDirectory)
    }
    return intact
  }

  /// Whether `route` is exactly as the host created it: its only handler proxies to its recorded target, with an
  /// HTTPS listener and Funnel off, in the background configuration where `serve --bg` put it. Nil when the
  /// configuration cannot be read.
  static func isIntact(_ route: ServeRoute, serveStatus: Data?) -> Bool? {
    guard let serveStatus, serveStatus.count <= 262_144,
          let value = try? JSONSerialization.jsonObject(with: serveStatus, options: .fragmentsAllowed)
    else { return nil }
    if value is NSNull {
      return false
    }
    guard let config = value as? [String: Any], let layers = layers(config) else { return nil }
    return holds(route, layers: layers)
  }

  private static func holds(_ route: ServeRoute, layers: [[String: Any]]) -> Bool {
    (layers.first?["Web"] as? [String: Any])?[route.host + ":" + String(route.port)] != nil
      && state(of: route.port, layers: layers, name: route.host) == .proxies(route.target)
  }

  private enum PortState: Equatable { case free, proxies(Int), other }

  private static func state(of port: Int, layers: [[String: Any]], name: String) -> PortState {
    let key = name + ":" + String(port)
    var found: Int?
    for layer in layers {
      guard let funnel = (layer["AllowFunnel"] ?? [:]) as? [String: Any],
            funnel[key] == nil || boolean(funnel[key]) == false,
            let tcp = (layer["TCP"] ?? [:]) as? [String: Any],
            let web = (layer["Web"] ?? [:]) as? [String: Any] else { return .other }
      guard tcp[String(port)] != nil || web[key] != nil else { continue }
      guard found == nil, let listener = tcp[String(port)] as? [String: Any], listener.keys.sorted() == ["HTTPS"],
            boolean(listener["HTTPS"]) == true,
            let handlers = (web[key] as? [String: Any])?["Handlers"] as? [String: Any], handlers.count == 1,
            let handler = handlers["/"] as? [String: Any], handler.count == 1,
            let target = (handler["Proxy"] as? String).flatMap(loopbackPort)
      else { return .other }
      found = target
    }
    return found.map(PortState.proxies) ?? .free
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
}

private nonisolated extension String {
  var removingTrailingDot: String {
    hasSuffix(".") ? String(dropLast()) : self
  }
}

private nonisolated struct MacTailnetStatus: Decodable {
  struct Node: Decodable {
    let DNSName: String
    let TailscaleIPs: [String]
    let Online: Bool
  }

  struct Tailnet: Decodable { let MagicDNSSuffix: String }

  let CurrentTailnet: Tailnet?
  let CertDomains: [String]?
  let node: Node?

  enum CodingKeys: String, CodingKey {
    case CurrentTailnet, CertDomains
    case node = "Self"
  }
}
