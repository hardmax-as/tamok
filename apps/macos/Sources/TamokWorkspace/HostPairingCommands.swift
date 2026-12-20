import Foundation

/// The Terminal commands that publish and pair the bundled host until Workspace pairs it itself (TAM-129). The user
/// runs them; Workspace never changes Tailscale's configuration or creates a code on its own. Every command runs the
/// bundled host, which reads Serve again right before it acts: `serve-route publish` creates a route only on a free
/// endpoint and repoints only the route it created; `serve-route remove` removes only that route while it is exactly
/// as recorded; `pair --url` creates a code only while the route Workspace verified still reaches the host.
nonisolated struct HostPairingCommands: Equatable {
  struct Step: Equatable {
    let title: String
    let command: String
  }

  /// The bundled host with the login service's own data folder, so a `TAMOK_DATA_DIR` left in the user's shell
  /// cannot send the code or the record elsewhere, and with the Tailscale CLI `PhoneSetupCheck` found, if any.
  let host: String

  init(helper: URL, dataDirectory: URL, tailscale: String?) {
    let named = tailscale.map { "TAMOK_TAILSCALE_CLI=" + Self.quoted($0) + " " } ?? ""
    host = "TAMOK_DATA_DIR=" + Self.quoted(dataDirectory.path) + " " + named + Self.quoted(helper.path)
  }

  /// Creates Tamok's route on a free 8443, or points Tamok's own recorded route at the running host.
  var publish: String {
    host + " serve-route publish"
  }

  /// Removes the route Tamok created, only while it is exactly as recorded.
  var remove: String {
    host + " serve-route remove"
  }

  /// Creates a pairing code for `route`, only if it still reaches the running host.
  func pair(_ route: ServeRoute) -> String {
    host + " pair --url " + Self.quoted(route.url)
  }

  /// The one command to offer after a check, or nil. A conflict, or anything still missing, offers none.
  func next(after check: PhoneSetupCheck) -> Step? {
    switch check {
    case .missingRoute, .staleRoute: Step(title: "Serve command", command: publish)
    case let .matching(route): Step(title: "Pair command", command: pair(route))
    default: nil
    }
  }

  /// A POSIX shell word: single quotes, with each `'` closed, escaped and reopened.
  static func quoted(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
  }
}
