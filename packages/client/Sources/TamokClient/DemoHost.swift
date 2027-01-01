import Foundation
import TamokProtocol

/// A simulated tamok-host inside the app: first launch, App Review and the UI tests (`-TamokDemo YES`).
///
/// It holds five sessions across the inbox states, a transcript and a coloured VT screen per session,
/// a pending Claude permission and a multiple-choice question, and reacts to writes the way a real
/// agent would: Allow → working → done; a reply → the user entry, then a scripted assistant answer.
/// Nothing leaves the device.
public actor DemoHost {
  public static let columns = 80
  public static let rows = 24

  let stepDelay: Duration
  private let receiptDelay: Duration
  let liveInterval: Duration
  var liveTask: Task<Void, Never>?
  /// Lines each working session has printed since it started working (the live card).
  var liveLines: [String: [String]] = [:]
  var liveStep = 0
  /// The reply each working session is streaming (TAM-44), sent the way a host sends hook text.
  var liveReplies: [String: String] = [:]
  private let earnings: DemoEarnings
  private let earningsInterval: Duration
  var earningsTask: Task<Void, Never>?
  private var seq: UInt64 = 1
  var sessions: [String: SessionSummary]
  /// Original default titles remembered when a demo session is renamed, so clearing restores the default.
  var originalTitles: [String: String] = [:]
  /// The Changes tab's demo worktrees (DemoHost+Changes.swift), by session id.
  var worktrees: [String: DemoWorktree]
  /// Demo worktree storage items for remote Worktree Cleanup (DemoHost+WorktreeCleanup.swift).
  var cleanupWorktrees: [WorktreeCleanupItem]
  var transcripts: [String: [TranscriptEntry]]
  var subscribed: Set<String> = []
  /// Sessions whose next transcript subscription is answered with `transcriptUnavailable` (TAM-179, UI tests).
  var unavailableTranscripts: Set<String> = []
  /// Sessions with a long history whose subscription sends only the newest part (TAM-179, UI tests).
  var longTranscripts: Set<String> = []
  var queue: FrameQueue<ServerFrame>?
  private var entryCounter = 0
  /// Simulates the Mac dropping off the network (DemoHost+Drop.swift).
  let dropAfter: Duration?
  var dropTask: Task<Void, Never>?
  var dropped = false
  /// The demo Mac's settings and its one open hook plan (DemoHost+Settings.swift, TAM-50).
  var settings: HostSettings
  var plan: HookPlan?
  /// Attachments uploaded in this run by path, and unfinished uploads by upload id (DemoHost+Attachments.swift).
  var uploads: [String: DemoFiles.File] = [:]
  /// Finished repository saves by session, operation and destination, as a real host keeps them.
  var repositorySaves: Set<String> = []
  var partialUploads: [String: Data] = [:]
  /// Which simulated machine this is (TAM-55): the demo runs a laptop and a Mac mini side by side.
  public nonisolated let profile: DemoProfile

  public init(
    now: Date = Date(),
    stepDelay: Duration = .milliseconds(2500),
    receiptDelay: Duration? = nil,
    earningsInterval: Duration = .seconds(15),
    dropAfter: Duration? = nil,
    liveInterval: Duration = .milliseconds(1200),
    empty: Bool = false,
    profile: DemoProfile = .laptop
  ) {
    self.profile = profile
    self.stepDelay = stepDelay
    self.receiptDelay = receiptDelay ?? min(stepDelay, .milliseconds(350))
    self.liveInterval = liveInterval
    self.earningsInterval = earningsInterval
    self.dropAfter = dropAfter
    earnings = DemoEarnings(started: now)
    let script = profile == .macMini ? DemoScript.macMini(now: now) : DemoScript(now: now)
    // `empty`: a Mac with no agents running, for the empty inbox.
    sessions = empty ? [:] : Dictionary(uniqueKeysWithValues: script.sessions.map { row in
      var session = DemoHost.withTranscriptPages(row)
      session.keyboardRevision = session.acceptsSheetInput ? UUID() : nil
      return (session.id, session)
    })
    transcripts = script.transcripts
    worktrees = empty || profile == .macMini ? [:] : DemoScript.worktrees()
    cleanupWorktrees = empty ? [] : DemoHost.initialCleanupWorktrees(profile: profile, now: now)
    settings = DemoScript.hostSettings(at: now)
    settings.hostName = profile.hostName
  }

  /// A transport factory for `HostConnection`.
  public nonisolated func transportFactory() -> HostConnection.TransportFactory {
    { DemoTransport(host: self) }
  }

  func attach(_ queue: FrameQueue<ServerFrame>) throws(ConnectionError) {
    guard !dropped else {
      throw .transport("The demo Mac went offline")
    }
    self.queue = queue
    subscribed = []
    startEarnings()
    scheduleDrop()
    startLive()
  }

  /// Re-sends the earnings every `earningsInterval`, like a host polling Njunis while agents work.
  private func startEarnings() {
    guard earningsTask == nil else {
      return
    }
    let interval = earningsInterval
    earningsTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: interval)
        guard let self else {
          return
        }
        await emitEarnings()
      }
    }
  }

  /// Only the laptop has Njunis: the Mac mini sends no earnings.
  private func emitEarnings() async {
    guard profile == .laptop else { return }
    await emit(.earnings(earnings.value(at: Date())))
  }

  func detach(_ queue: FrameQueue<ServerFrame>) {
    if self.queue === queue {
      self.queue = nil
    }
  }

  static let noTestPush = WireError(code: .notSupported, message: "The demo host does not send notifications")

  // One case per client frame, like the host.
  // swiftlint:disable:next cyclomatic_complexity function_body_length
  func handle(_ frame: ClientFrame) async {
    switch frame {
    case .readStartOptions, .resumeKeeper, .startManagedShell, .startSession, .startConfiguredSession,
         .startPermissionSession, .resumeSession, .cancelResumeClaim:
      await handleStart(frame)
    case let .hello(hello):
      await handleHello(hello)
    case let .subscribe(sessionId, transcript, screen):
      await subscribe(sessionId: sessionId, transcript: transcript, screen: screen)
    case let .unsubscribe(sessionId):
      subscribed.remove(sessionId)
    case let .broadcastText(requestId, _, _, _):
      await refuse(requestId, message: "No offer")
    case let .sendText(requestId, sessionId, text, _):
      await handleText(requestId: requestId, sessionId: sessionId, text: text)
    case .sendKey, .sheetInput, .paste:
      await handleKeyboard(frame)
    case .readSendReceipt, .sendToPrompt, .interruptAndSend, .sendQueuedNow, .deliverReviewedQueue,
         .setModel, .scheduleModelSwitch, .cancelModelSwitch, .sizeControl, .liveDraft, .submitLiveDraft,
         .readTranscriptPage:
      await handleSessionView(frame)
    case let .answerPermission(requestId, sessionId, permissionId, decision):
      await handleAnswer(requestId: requestId, sessionId: sessionId, permissionId: permissionId, decision: decision)
    case .liveActivityToken, .registerPushToken, .registerPushRelay, .viewing:
      break
    case let .requestTestPush(requestId):
      await emit(.writeResult(requestId: requestId, error: Self.noTestPush))
    case let .readSubagent(requestId, sessionId, subagentId):
      await handleReadSubagent(requestId: requestId, sessionId: sessionId, subagentId: subagentId)
    case let .readApprovalPage(id, _, _, _, _), let .readTerminalHistory(id, _, _), let .readCodexConversation(id, _):
      await refuse(id, message: "History unavailable")
    case let .readPullRequest(requestId, sessionId):
      await handleReadPullRequest(requestId: requestId, sessionId: sessionId)
    case .readChanges, .readDiff, .readBranchDiff, .commit, .commitFiles, .push:
      await handleChanges(frame)
    case let .readRepoLogo(requestId, repoId):
      await handleReadRepoLogo(requestId: requestId, repoId: repoId)
    case let .listGroups(id), let .createGroup(id, _), let .renameGroup(id, _, _),
         let .setGroupTint(id, _, _), let .deleteGroup(id, _), let .reorderGroups(id, _),
         let .reorderGroupsIfCurrent(id, _, _), let .moveGroupMember(id, _, _):
      await refuse(id, message: "Groups unavailable")
    case .readLocalModels, .readSettings, .updateSettings, .planHooks, .applyHooks, .restartHost, .revokeDevice,
         .readNjunisInstallStatus, .installNjunis, .searchAgentSessions, .deleteAgentSearchIndex,
         .readWorktreeCleanup, .removeWorktree:
      await handleSettings(frame)
    case .uploadAttachment, .readFile, .saveRepositoryAttachment:
      await handleAttachments(frame)
    case .parkSession, .unparkSession, .archiveSession, .renameSession, .closeSession:
      await handleParking(frame)
    case let .ping(nonce):
      await emit(.pong(nonce: nonce))
    }
  }

  private func refuse(_ id: String, message: String) async {
    await emit(.writeResult(requestId: id, error: WireError(code: .notSupported, message: message)))
  }

  private func handleHello(_ hello: Hello) async {
    if hello.lastSeq != seq {
      await emit(.snapshot(seq: seq, sessions: Array(sessions.values)))
    }
    await emitEarnings()
    await emit(.hostStatus(DemoScript.hostStatus(profile, at: Date())))
    await emit(.todayStats(DemoScript.todayStats(profile, at: Date())))
    await emit(.usageLimits(DemoScript.usageLimits(profile, at: Date())))
    await emit(.repos(DemoScript.repoCatalog(profile, at: Date())))
  }

  // MARK: - Writes

  func handleText(requestId: String, sessionId: String, text: String) async {
    guard let session = sessions[sessionId] else {
      return await emit(.writeResult(requestId: requestId, error: WireError(code: .unknownSession, message: "gone")))
    }
    guard session.capabilities.contains(.sendText) else {
      return await emit(.writeResult(requestId: requestId, error: WireError(code: .notSupported, message: "no input")))
    }
    // Simulate the trip to the Mac before its receipt reaches the phone.
    try? await Task.sleep(for: receiptDelay)
    await emit(.writeResult(requestId: requestId, error: nil))
    await append(sessionId, .user, text)
    await update(sessionId) {
      $0.state = .working
      $0.pendingPermission = nil
      $0.preview = "Thinking…"
    }
    await later {
      await self.append(sessionId, .assistant, DemoScript.reply(to: text))
      await self.update(sessionId) {
        $0.state = .done
        $0.preview = "Done. Replied to your message."
      }
    }
  }

  private func handleAnswer(
    requestId: String,
    sessionId: String,
    permissionId: String,
    decision: PermissionDecision
  ) async {
    guard let permission = sessions[sessionId]?.pendingPermission, permission.id == permissionId else {
      let error = WireError(code: .stalePrompt, message: "prompt changed")
      return await emit(.writeResult(requestId: requestId, error: error))
    }
    await emit(.writeResult(requestId: requestId, error: nil))
    switch decision {
    case .allow:
      await allow(sessionId: sessionId, permission: permission)
    case let .deny(message):
      await append(sessionId, .system, "Denied \(permission.tool): \(message ?? "no reason given")")
      await update(sessionId) {
        $0.pendingPermission = nil
        $0.state = .needsYou(reason: .input)
        $0.preview = "Understood. What should I do instead?"
      }
      await append(sessionId, .assistant, "Understood, I won't do that. What should I do instead?")
    case let .answer(choice), let .customAnswer(choice):
      await append(sessionId, .user, choice)
      await update(sessionId) {
        $0.pendingPermission = nil
        $0.state = .working
        $0.preview = "Setting up \(choice)…"
      }
      await later {
        let reply = "Going with \(choice). I'll add the client, wire it in and add tests."
        await self.append(sessionId, .assistant, reply)
        await self.update(sessionId) {
          $0.state = .done
          $0.preview = "Added the \(choice) cache with tests."
        }
      }
    }
  }

  private func allow(sessionId: String, permission: PermissionRequest) async {
    await append(sessionId, .tool, permission.detail, tool: permission.tool)
    await update(sessionId) {
      $0.pendingPermission = nil
      $0.state = .working
      $0.preview = "Running \(permission.detail)"
      $0.inboxRow?.activityLine = "$ \(permission.detail)"
    }
    await later {
      let output = "Test Suites: 12 passed, 12 total\nTests:       48 passed, 48 total"
      await self.append(sessionId, .tool, output, tool: "Bash")
      await self.append(sessionId, .assistant, "All 48 tests pass. The redirect loop is fixed.")
      await self.update(sessionId) {
        $0.state = .done
        $0.preview = "All 48 tests pass. The redirect loop is fixed."
      }
    }
  }
}

// MARK: - Output

extension DemoHost {
  func removeDemoSession(_ sessionId: String) async {
    guard sessions.removeValue(forKey: sessionId) != nil else { return }
    seq += 1
    await emit(.sessionRemoved(seq: seq, id: sessionId))
  }

  func emit(_ frame: ServerFrame) async {
    await queue?.push(frame.withCompactPullRequests)
  }

  /// `touch`: whether the change counts as session activity. Parking does not (DemoHost+Parking.swift).
  func update(_ sessionId: String, touch: Bool = true, _ change: (inout SessionSummary) -> Void) async {
    guard var session = sessions[sessionId] else {
      return
    }
    let old = session
    if touch {
      session.queueReview = nil
    }
    change(&session)
    if !session.acceptsSheetInput {
      session.keyboardRevision = nil
    } else if old.keyboardRevision == nil || old.terminalInstance != session.terminalInstance
      || old.agentSessionID != session.agentSessionID
    {
      session.keyboardRevision = UUID()
    }
    if touch {
      session.updatedAt = Date()
      session = DemoScript.withRow(session, at: session.updatedAt)
    }
    sessions[sessionId] = session
    if session.state != .working {
      liveLines[sessionId] = nil
      await endStreaming(sessionId)
    }
    seq += 1
    await emit(.sessionUpdated(seq: seq, session: session))
    if subscribed.contains(sessionId), let snapshot = screenSnapshot(sessionId) {
      await emit(.screen(snapshot))
    }
  }

  func append(_ sessionId: String, _ role: TranscriptEntry.Role, _ text: String, tool: String? = nil) async {
    entryCounter += 1
    let entry = TranscriptEntry(
      id: "\(sessionId)-live-\(entryCounter)", role: role, text: text, toolName: tool, timestamp: Date()
    )
    transcripts[sessionId, default: []].append(entry)
    if subscribed.contains(sessionId) {
      await emit(.transcript(
        sessionId: sessionId,
        entries: [DemoFiles.withSizes(entry, uploads: uploads)],
        replace: false
      ))
    }
  }
}

/// One connection to the `DemoHost`.
public actor DemoTransport: HostTransport {
  private let host: DemoHost
  private let queue = FrameQueue<ServerFrame>()

  public init(host: DemoHost) {
    self.host = host
  }

  public func connect() async throws(ConnectionError) {
    try await host.attach(queue)
  }

  public func send(_ frame: ClientFrame) async throws(ConnectionError) {
    await host.handle(frame)
  }

  public func receive() async throws(ConnectionError) -> ServerFrame {
    guard let frame = await queue.next() else {
      throw .closed
    }
    return frame
  }

  public func close() async {
    await queue.close()
    await host.detach(queue)
  }
}
