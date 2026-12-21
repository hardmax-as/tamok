import Foundation

/// `tamok-host serve-route publish|remove` (TAM-129): the only way Tamok changes Tailscale Serve. Each run reads the
/// live configuration again right before it acts, so a command copied earlier cannot overwrite a route that changed
/// since. Tamok creates a route only on a free endpoint, records it with its exact port and target, and later
/// repoints or removes only that recorded route while it is still exactly as recorded. Any other route, including
/// one a person made that reaches the host, belongs to someone else and is left alone.
enum ServeRouteCommand {
  enum Outcome: Equatable {
    /// A route already reaches the host; nothing changed.
    case reachable(ServeRoute)
    case published(ServeRoute)
    case removed(ServeRoute)
    /// Nothing changed, for the reason given.
    case refused(String)

    var message: String {
      switch self {
      case let .reachable(route): "\(route.url) already reaches this host. Nothing changed."
      case let .published(route): "Published this host at \(route.url) (tailnet only, Funnel off)."
      case let .removed(route): "Removed Tamok's Serve route \(route.url)."
      case let .refused(reason): reason
      }
    }
  }

  static let unreadable = "Could not read this Mac's Tailscale Serve configuration, so Tamok changed nothing. Open "
    + "Tailscale, sign in, and try again."

  /// Publishes the host's live port: Tamok's recorded route, if intact, is pointed at it; otherwise a new route is
  /// created on 8443, only if that endpoint is free.
  static func publish(directory: URL, livePort: Int, tailscale: Tailscale) async -> Outcome {
    guard let host = await tailscale.dnsName() else {
      return .refused("Tailscale is not running or not signed in on this Mac, so Tamok changed nothing.")
    }
    guard let status = await tailscale.serveStatus() else { return .refused(unreadable) }
    var recorded = ServeRouteFile.read(directory)
    if let route = recorded, route.host != host || !status.holds(route) {
      // Changed or gone since Tamok created it: no longer Tamok's.
      ServeRouteFile.remove(directory)
      recorded = nil
    }
    if let route = status.endpoint(host: host, target: livePort, recorded: recorded) {
      return .reachable(route)
    }
    guard !status.exposes(host: host, target: livePort) else {
      return .refused(
        "This host is also published with Funnel or another Serve setting Tamok does not accept, so Tamok changed "
          + "nothing. Check `tailscale serve status` and turn that off first."
      )
    }
    let port: Int
    if let recorded {
      port = recorded.port
    } else if status.state(host: host, port: ServeStatus.newRoutePort) == .free {
      port = ServeStatus.newRoutePort
    } else {
      return .refused(
        "https://\(host):\(ServeStatus.newRoutePort) is used by another Serve route or Funnel, so Tamok changed "
          + "nothing. Tamok never changes a route it did not create. Free that port, or publish the host on "
          + "another HTTPS port yourself with tailscale serve, pointing at 127.0.0.1:\(livePort)."
      )
    }
    let served = await tailscale.run(["serve", "--bg", "--https=\(port)", "http://127.0.0.1:\(livePort)"])
    let route = ServeRoute(host: host, port: port, target: livePort)
    // `serve` can save the route and still fail or run past `TailscaleCLI.timeout`. The endpoint was free or Tamok's
    // a moment ago, so a route there exactly as asked is the one this run made: record it rather than orphan it.
    guard await tailscale.serveStatus()?.holds(route) == true else {
      return .refused(served
        ? "\(route.url) did not appear as expected. Check `tailscale serve status`; Tamok recorded nothing."
        : "tailscale serve failed. Check `tailscale serve status`; Tamok recorded nothing.")
    }
    do { try ServeRouteFile.write(route, to: directory) } catch {
      return .refused("Published \(route.url), but could not record it as Tamok's: \(error).")
    }
    return .published(route)
  }

  /// Removes the recorded route, only while it is exactly as recorded.
  static func remove(directory: URL, tailscale: Tailscale) async -> Outcome {
    guard let route = ServeRouteFile.read(directory) else {
      return .refused("Tamok has not created a Serve route on this Mac, so it removed nothing.")
    }
    guard let status = await tailscale.serveStatus() else { return .refused(unreadable) }
    if status.state(host: route.host, port: route.port) == .free {
      ServeRouteFile.remove(directory)
      return .removed(route)
    }
    guard status.holds(route) else {
      // Someone changed it: it is theirs now, also for any later run.
      ServeRouteFile.remove(directory)
      return .refused(
        "\(route.url) is no longer the route Tamok created, so Tamok leaves it alone and no longer treats it as its "
          + "own. Remove it the way it was made."
      )
    }
    // `--https=<port> off` drops that endpoint, which holds only Tamok's single handler.
    guard await tailscale.run(["serve", "--https=\(route.port)", "off"]),
          await tailscale.serveStatus()?.state(host: route.host, port: route.port) == .free
    else { return .refused("tailscale serve could not remove \(route.url). Check `tailscale serve status`.") }
    ServeRouteFile.remove(directory)
    return .removed(route)
  }
}

extension TamokCommandLine {
  /// `pair [--url URL]`. With `--url` (Workspace passes the endpoint its check verified), the host must be running
  /// and the route, read again, must still reach it before a code is created; otherwise nothing is created. Without it,
  /// the endpoint is
  /// chosen as Workspace chooses it.
  static func pair(url requested: String?, environment: [String: String]) async throws -> Int32 {
    let config = try HostConfig.load(environment: environment)
    try SecureFile.ensureDirectory(config.dataDirectory)
    // The running host's port: the bundled login service listens on a port of its own choosing.
    let live = HostPortRecord.live(directory: config.dataDirectory)
    if requested != nil, live == nil {
      printError("The host is not running, so no pairing code was created. In Tamok Workspace, open Local Host "
        + "Setup, enable the host, and choose Check iPhone Setup again.")
      return 1
    }
    let port = live ?? config.port
    let tailscale = Tailscale(cli: TailscaleCLI(environment: environment))
    let host = await tailscale.dnsName()
    let status = await tailscale.serveStatus()
    let routes = host.flatMap { host in status?.routes(host: host, target: port) } ?? []
    let route: ServeRoute?
    if let requested {
      guard let match = routes.first(where: { $0.url == requested }) else {
        printError("\(requested) no longer reaches this host, so no pairing code was created. In Tamok Workspace, "
          + "open Local Host Setup and choose Check iPhone Setup again.")
        return 1
      }
      route = match
    } else {
      let recorded = ServeRouteFile.read(config.dataDirectory)
      route = host.flatMap { status?.endpoint(host: $0, target: port, recorded: recorded) }
    }
    let (code, expiresAt) = try await DeviceStore(directory: config.dataDirectory).createPairingCode()
    let shown = code.prefix(4) + "-" + code.suffix(4)
    print("Pairing code: \(shown)  (one use, expires \(expiresAt.formatted(date: .omitted, time: .shortened)))")
    if let route {
      print("Host URL:     \(route.url)")
      printPairingQR(host: route.url, code: code)
      return 0
    }
    print("Host URL:     http://127.0.0.1:\(port)  (this Mac only)")
    let me = Bundle.main.executableURL?.path ?? "tamok-host"
    print("To reach this host from your iPhone, publish it on your tailnet once with Tamok's checked command:")
    print("  TAMOK_DATA_DIR=\(shellQuoted(config.dataDirectory.path)) \(shellQuoted(me)) serve-route publish")
    return 0
  }

  static func serveRoute(_ action: String, environment: [String: String]) async throws -> Int32 {
    let config = try HostConfig.load(environment: environment)
    let tailscale = Tailscale(cli: TailscaleCLI(environment: environment))
    let outcome: ServeRouteCommand.Outcome
    if action == "publish" {
      guard let port = HostPortRecord.live(directory: config.dataDirectory) else {
        printError("The host is not running, so Tamok changed nothing. Enable it in Local Host Setup first.")
        return 1
      }
      outcome = await ServeRouteCommand.publish(directory: config.dataDirectory, livePort: port, tailscale: tailscale)
    } else {
      outcome = await ServeRouteCommand.remove(directory: config.dataDirectory, tailscale: tailscale)
    }
    if case .refused = outcome {
      printError(outcome.message)
      return 1
    }
    print(outcome.message)
    return 0
  }

  /// A POSIX shell word: single quotes, with each `'` closed, escaped and reopened.
  static func shellQuoted(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
  }
}
