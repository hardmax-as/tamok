import Foundation
import TamokProtocol

/// Watches the session list and sends a generic alert when a session moves INTO *needs you* or *failed*
/// (not on every update while it stays there), at most once per session per 10 minutes (a flapping status must not
/// buzz the phone repeatedly). With `pushDone` on
/// it also sends "<agent> is done" when a session goes from working to idle or done after at least 10 s of work.
/// Session-status alerts are muted while a connected client reports the session as open (`ClientFrame.viewing`,
/// TAM-20). CI failure/recovery alerts use a separate cooldown shared by sessions with the same PR (TAM-56).
/// With `pushPreview` (the default) each alert also carries the real title and body, sealed per device
/// (TAM-30, `PushPreviewText`); the visible alert stays generic.
///
/// When a session it alerted about ("needs you" / "failed", delivered straight through APNs) stops needing the
/// user or disappears, it sends a silent background push (`PushPayload.clearMessage`) so the phone removes that
/// stale alert. If the session needs the user again inside the cooldown, the alert comes back without a sound.
///
/// It subscribes after the registry's first discovery, so sessions that already need you when the host
/// starts do not all push at once. Logs carry the alert kind and HTTP statuses only: no session ids,
/// titles or tokens.
public actor PushNotifier {
  public static let minimumInterval: TimeInterval = 600
  /// A done push needs at least this much work first, so quick answers do not buzz the phone.
  public static let minimumWorkForDone: TimeInterval = 10
  /// At most one test push per device in this interval.
  public static let testInterval: TimeInterval = 30

  private var hostName: String
  let sender: PushSender
  var activityTask: Task<Void, Never>?
  var activityDirty = false
  var deliveredActivity: [String: LiveActivityCounts] = [:]
  private var pushDone: Bool
  private var pushPreview: Bool
  private var pushCI: Bool
  private var notificationPreferences: NotificationPreferences
  private var ciAlerts = CIAlerts()
  /// Off mutes every alert and test push without forgetting session states (TAM-50: push turned off from
  /// the phone takes effect at once; turning it back on needs no restart while this notifier exists).
  public private(set) var enabled = true
  private let isViewed: @Sendable (String) async -> Bool
  private let isPinned: @Sendable (String) async -> Bool
  private var onConsumeOneShotDone: (@Sendable (String) async -> Void)?
  let now: @Sendable () -> Date
  let log: @Sendable (String) -> Void
  /// The state each known session is in now.
  private(set) var current: [String: SessionState] = [:]
  /// When each session that is working now started working (as far as this host saw).
  private var workingSince: [String: Date] = [:]
  private var lastSent: [String: Date] = [:]
  /// Sessions whose "needs you" / "failed" alert APNs accepted and that have not been cleared since.
  var alerted: Set<String> = []
  /// Sessions cleared while their cooldown still runs: a new alert for them may come back, without a sound.
  var clearedInCooldown: Set<String> = []
  private var lastTest: [String: Date] = [:]
  private var task: Task<Void, Never>?
  private var subscription: (registry: SessionRegistry, id: UUID)?

  public init(
    hostName: String,
    sender: PushSender,
    pushDone: Bool = false,
    pushPreview: Bool = true,
    pushCI: Bool = true,
    notificationPreferences: NotificationPreferences = .default,
    isViewed: @escaping @Sendable (String) async -> Bool = { _ in false },
    isPinned: @escaping @Sendable (String) async -> Bool = { _ in false },
    onConsumeOneShotDone: (@Sendable (String) async -> Void)? = nil,
    now: @escaping @Sendable () -> Date = { Date() },
    log: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
  ) {
    self.hostName = hostName
    self.sender = sender
    self.pushDone = pushDone
    self.pushPreview = pushPreview
    self.pushCI = pushCI
    self.notificationPreferences = notificationPreferences.sanitized()
    self.isViewed = isViewed
    self.isPinned = isPinned
    self.onConsumeOneShotDone = onConsumeOneShotDone
    self.now = now
    self.log = log
  }

  /// Settings changed on the phone (TAM-50), applied to the next alert.
  public func configure(hostName: String, pushDone: Bool, pushPreview: Bool, enabled: Bool, pushCI: Bool = true) {
    self.hostName = hostName
    self.pushDone = pushDone
    self.pushPreview = pushPreview
    self.pushCI = pushCI
    self.enabled = enabled
    if enabled {
      scheduleActivityUpdate()
    }
  }

  var currentHostName: String {
    hostName
  }

  func lastSentWithinCooldown(_ sessionID: String) -> Bool {
    lastSent[sessionID].map { now().timeIntervalSince($0) < Self.minimumInterval } ?? false
  }

  /// Granular notification rules changed on the phone (TAM-255), applied to the next alert.
  public func setNotificationPreferences(_ preferences: NotificationPreferences) {
    notificationPreferences = preferences.sanitized()
  }

  /// Subscribes to the registry. Call after `SessionRegistry.start()`.
  public func start(registry: SessionRegistry) async {
    guard task == nil else { return }
    let connection = await registry.connect(lastSeq: nil)
    subscription = (registry, connection.id)
    for frame in connection.initial {
      await handle(frame)
    }
    let stream = connection.stream
    task = Task { [weak self] in
      for await frame in stream {
        await self?.handle(frame)
      }
    }
  }

  public func stop() async {
    activityTask?.cancel()
    activityTask = nil
    task?.cancel()
    task = nil
    if let subscription {
      await subscription.registry.disconnect(subscription.id)
    }
    subscription = nil
  }

  /// Handles every frame of `frames` in order (tests feed a fake registry stream here).
  public func run(_ frames: AsyncStream<ServerFrame>) async {
    for await frame in frames {
      await handle(frame)
    }
  }

  /// Returns the alert kind it sent for this frame, if any.
  @discardableResult
  func handle(_ frame: ServerFrame) async -> PushPayload.Kind? {
    switch frame {
    case let .snapshot(_, sessions):
      // A (re)snapshot is the baseline, never a transition. Work already under way counts from now.
      let time = now()
      for session in sessions {
        _ = ciAlerts.observe(session, at: time, enabled: false)
      }
      current = Dictionary(sessions.map { ($0.id, $0.state) }, uniquingKeysWith: { $1 })
      scheduleActivityUpdate()
      for id in alerted where current[id].flatMap(PushPayload.Kind.init) == nil {
        await clearDelivered(id)
      }
      workingSince = current.filter { $0.value == .working }.mapValues { _ in time }
      return nil
    case let .sessionRemoved(_, id):
      current.removeValue(forKey: id)
      scheduleActivityUpdate()
      workingSince.removeValue(forKey: id)
      if alerted.contains(id) {
        await clearDelivered(id)
      }
      await consumeOneShotIfArmed(sessionID: id)
      return nil
    case let .sessionUpdated(_, session):
      return await handleSessionUpdated(session)
    default:
      return nil
    }
  }

  private func handleSessionUpdated(_ session: SessionSummary) async -> PushPayload.Kind? {
    let time = now()
    await observeCI(session, at: time)
    let previous = current[session.id]
    current[session.id] = session.state
    if previous != session.state {
      scheduleActivityUpdate()
    }
    let workedFor = workingSince[session.id].map { time.timeIntervalSince($0) }
    let donePolicy = NotificationPolicyEvaluator.doneTransitionPolicy(
      for: session,
      pushDone: pushDone,
      preferences: notificationPreferences
    )
    let kind = Self.transition(
      from: previous, to: session.state, workedFor: workedFor,
      pushDone: donePolicy.enabled, minimumWork: donePolicy.minimumWork
    )
    if session.state == .working {
      if previous != .working {
        workingSince[session.id] = time
      }
    } else {
      workingSince.removeValue(forKey: session.id)
    }
    if alerted.contains(session.id), PushPayload.Kind(session.state) == nil {
      await clearDelivered(session.id)
    }
    guard let kind else { return nil }
    let sent = await alert(kind, session: session, workedFor: workedFor, bypassCooldown: donePolicy.consumesOneShot)
    if kind == .done, donePolicy.consumesOneShot {
      await consumeOneShotIfArmed(sessionID: session.id)
    }
    return sent
  }

  private func observeCI(_ session: SessionSummary, at time: Date) async {
    guard let alert = ciAlerts.observe(session, at: time, enabled: enabled && pushCI) else { return }
    let event: NotificationEvent = alert.badge.checks == .failing ? .ciFailed : .ciRecovered
    guard let decision = await evaluate(event: event, session: session) else { return }
    let message = alert.message(hostName: hostName, preview: pushPreview).applying(decision)
    _ = await sender.broadcast(message, collapseID: "ci-" + PushReference.forSession(alert.identity))
  }

  /// The push a state change deserves, if any. `previous` is nil for a session seen for the first time.
  static func transition(
    from previous: SessionState?,
    to next: SessionState,
    workedFor: TimeInterval?,
    pushDone: Bool,
    minimumWork: TimeInterval = minimumWorkForDone
  ) -> PushPayload.Kind? {
    let before = previous.flatMap(PushPayload.Kind.init)
    if let after = PushPayload.Kind(next) {
      return after == before ? nil : after
    }
    if pushDone, previous == .working, next == .idle || next == .done, let workedFor, workedFor >= minimumWork {
      return .done
    }
    return nil
  }

  private func evaluate(event: NotificationEvent, session: SessionSummary) async -> NotificationDeliveryDecision? {
    await NotificationPolicyEvaluator.evaluate(
      event: event,
      session: session,
      isPinned: isPinned(session.id),
      preferences: notificationPreferences
    )
  }

  private func alert(
    _ kind: PushPayload.Kind, session: SessionSummary, workedFor: TimeInterval?, bypassCooldown: Bool = false
  ) async -> PushPayload.Kind? {
    let time = now()
    lastSent = lastSent.filter { time.timeIntervalSince($0.value) < Self.minimumInterval }
    clearedInCooldown = clearedInCooldown.filter { lastSent[$0] != nil }
    let comesBack = lastSent[session.id] != nil && clearedInCooldown.contains(session.id)
    let event: NotificationEvent = switch kind {
    case .needsYou: .needsYou
    case .failed: .failed
    case .done: .done(workedFor: workedFor)
    }
    guard enabled, bypassCooldown || lastSent[session.id] == nil || comesBack,
          let decision = await evaluate(event: event, session: session),
          let raw = PushPayload.alertMessage(
            kind: kind,
            agent: session.agent,
            hostName: hostName,
            sessionID: session.id,
            preview: pushPreview ? PushPreviewText.content(kind: kind, session: session, hostName: hostName) : nil,
            action: PushActionBinding(session)
          )
    else { return nil }
    if await isViewed(session.id) {
      log("push (\(kind.label)): skipped, the session is being viewed")
      return nil
    }
    var message = raw.applying(decision)
    if comesBack {
      // Back inside the cooldown after a clear: the alert returns to the list, but must not buzz again.
      clearedInCooldown.remove(session.id)
      message = message.quiet()
    } else {
      lastSent[session.id] = time
    }
    let results = await sender.broadcast(message, collapseID: session.id)
    if !results.isEmpty {
      log("push (\(kind.label)): " + results.map(\.summary)
        .joined(separator: ", "))
    }
    if kind != .done, results.contains(where: { !$0.viaRelay && $0.delivery == .delivered }) {
      alerted.insert(session.id)
    }
    return kind
  }

  // Sends one generic test alert to one device (Settings → Send test notification), at most once per
  // `testInterval` per device. Returns the error for the client's `writeResult`, or nil when APNs
  // accepted it.
}

extension PushNotifier {
  /// Installs the persistence callback that disarms a one-shot Done ping after it fires or the session closes.
  public func setOnConsumeOneShotDone(_ handler: (@Sendable (String) async -> Void)?) {
    onConsumeOneShotDone = handler
  }

  func consumeOneShotIfArmed(sessionID: String) async {
    let hadMatch = notificationPreferences.notifyOnceDoneSessionIds.contains {
      NotificationPreferences.matchesSessionIdentifier($0, sessionId: sessionID)
    }
    guard hadMatch else { return }
    notificationPreferences.notifyOnceDoneSessionIds.removeAll {
      NotificationPreferences.matchesSessionIdentifier($0, sessionId: sessionID)
    }
    await onConsumeOneShotDone?(sessionID)
  }

  public func sendTest(toDevice deviceID: String) async -> WireError? {
    guard enabled else {
      return WireError(
        code: .notSupported,
        message: "Push is off on this host. Turn it on in Settings → Notifications."
      )
    }
    let time = now()
    lastTest = lastTest.filter { time.timeIntervalSince($0.value) < Self.testInterval }
    guard lastTest[deviceID] == nil else {
      return WireError(
        code: .rateLimited,
        message: "At most one test notification per \(Int(Self.testInterval)) seconds"
      )
    }
    guard let message = PushPayload.testMessage(hostName: hostName, preview: pushPreview) else {
      return WireError(code: .adapterFailed, message: "The test notification could not be built")
    }
    lastTest[deviceID] = time
    guard let result = await sender.send(message, toDevice: deviceID) else {
      // Nothing went to Apple, so this attempt does not count against the limit.
      lastTest.removeValue(forKey: deviceID)
      return WireError(code: .notSupported, message: "This phone has not registered for notifications yet")
    }
    log("push (test): \(result.summary)")
    return Self.testError(result)
  }

  /// What the phone shows for a test push that did not go through.
  static func testError(_ result: PushResult) -> WireError? {
    switch (result.delivery, result.viaRelay) {
    case (.delivered, _):
      return nil
    case (.tokenRejected, false):
      return WireError(
        code: .adapterFailed,
        message: "Apple rejected this phone's push token. Reopen Tamok to register again."
      )
    case (.tokenRejected, true):
      return WireError(
        code: .adapterFailed,
        message: "The push relay no longer knows this phone. Reopen Tamok to register again."
      )
    case (.noCredentials, _):
      let environment = result.environment.rawValue
      return WireError(code: .notSupported, message: "The host has no APNs key for \(environment) builds")
    case let (.failed(status, reason), true) where status == 401 && reason == "clock-skew":
      return WireError(code: .adapterFailed, message: "The push relay refused this Mac's clock. Check its time.")
    case (.failed, true):
      return WireError(code: .adapterFailed, message: "The push relay answered \(result.delivery.summary)")
    case (.failed, false):
      return WireError(code: .adapterFailed, message: "Apple answered \(result.delivery.summary)")
    }
  }
}
