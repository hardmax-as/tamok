import Foundation
import TamokProtocol

/// What a connection remembers for push: the APNs token and the session on screen (both re-sent on every connect),
/// and how the host sends pushes on this connection (TAM-147). The route comes from the host's first frame: a relay
/// host announces `pushRoute` first, any other first frame means direct. Until then no token is sent, so a relay host
/// never sees it.
struct PushState {
  /// Resolves this phone's relay registration for the host's route; the app talks to the relay here.
  var onRoute: PushRouteHandler?
  var token: (token: String, environment: PushEnvironment)?
  var viewing: String?
  var activity: ClientFrame?
  var route: PushRoute?
}

/// Push registration and the session on screen. Both are remembered and re-sent by the handshake on
/// every connect, so the host always knows where to push and which session not to push for.
public extension HostConnection {
  /// Asks the host for one test notification to this phone (Settings). Not a session write, but it
  /// uses the same request/response path: one `writeResult`, or a timeout.
  func requestTestPush() async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.requestTestPush(requestId: id), id: id, pending: nil)
  }

  /// Remembers the APNs token and sends it now (if connected) and after every reconnect.
  func setPushToken(_ token: String, environment: PushEnvironment) async {
    if let current = push.token, current.token == token, current.environment == environment {
      return
    }
    push.token = (token, environment)
    // Direct hosts get the token, relay hosts a refreshed relay registration (TAM-147).
    await sendPushRegistration()
  }

  func setActivityToken(_ token: String, environment: PushEnvironment, active: Bool) async {
    push.activity = .liveActivityToken(token: token, environment: environment, active: active)
    await sendActivityRegistration()
  }

  private func sendActivityRegistration() async {
    guard push.route?.mode == .direct, let activity = push.activity else { return }
    await sendIfConnected(activity)
  }

  /// Reports a fresh Workspace observation on the socket that supplied the session. Reconnect needs new focus.
  func reportDesktopFocus(_ sessionID: String?, liveID: UUID) async {
    guard self.liveID == liveID else { return }
    await sendIfConnected(.viewing(sessionId: nil, focusedTerminal: sessionID))
  }

  /// Tells the host which session is on screen (nil: none, or the app is in the background), so it
  /// sends no push for it (TAM-20). Re-sent after every reconnect.
  func setViewing(_ sessionId: String?) async {
    guard push.viewing != sessionId else {
      return
    }
    push.viewing = sessionId
    await sendIfConnected(.viewing(sessionId: sessionId))
  }

  /// The host's first frame on each connection says how it pushes (TAM-147): `pushRoute` from a relay host, anything
  /// else means direct. A later `pushRoute` replaces it.
  func learnPushRoute(from frame: ServerFrame) async {
    if case let .pushRoute(route) = frame {
      push.route = route
      await sendActivityRegistration()
      await sendPushRegistration()
    } else if push.route == nil {
      push.route = .direct
      await sendActivityRegistration()
      await sendPushRegistration()
    }
  }

  /// Sends this phone's push registration for the host's route (TAM-147): the APNs token to a direct host, at once;
  /// a relay registration to a relay host, once `onPushRoute` has it (it may talk to the relay, so it runs beside the
  /// receive loop). The direct route also reaches `onPushRoute`, so the app can delete a relay registration the host
  /// no longer uses. Nothing before the route is known or without a token.
  func sendPushRegistration() async {
    guard let route = push.route, let pushToken = push.token else { return }
    let handler = push.onRoute
    let current = generation
    switch route.mode {
    case .direct:
      await sendIfConnected(.registerPushToken(token: pushToken.token, environment: pushToken.environment))
      if let handler {
        Task { _ = await handler(route, pushToken.token, pushToken.environment) }
      }
    case .relay:
      guard let handler else { return }
      Task {
        guard let registration = await handler(route, pushToken.token, pushToken.environment) else { return }
        await self.sendRelayRegistration(registration, generation: current)
      }
    }
  }

  private func sendRelayRegistration(_ registration: PushRelayRegistration, generation current: Int) async {
    guard current == generation, push.route?.mode == .relay else { return }
    await sendIfConnected(.registerPushRelay(registration))
  }
}
