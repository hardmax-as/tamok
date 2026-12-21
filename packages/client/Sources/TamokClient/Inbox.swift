import CoreGraphics
import Foundation
import Observation
import TamokProtocol

/// Inbox ordering from docs/PLAN.md phase 1: Needs you → Failed → Working → Done → Idle → Unknown,
/// most recently active first within a group (the host's last activity, else `updatedAt`).
public nonisolated enum InboxOrder {
  public static func rank(_ state: SessionState) -> Int {
    switch state {
    case .needsYou: 0
    case .failed: 1
    case .working: 2
    case .done: 3
    case .idle: 4
    case .unknown: 5
    }
  }

  public static func sorted(_ sessions: [SessionSummary]) -> [SessionSummary] {
    sessions.sorted { lhs, rhs in
      let (left, right) = (rank(lhs.state), rank(rhs.state))
      if left != right {
        return left < right
      }
      let (leftTime, rightTime) = (ActivityTimeFormat.lastActivity(of: lhs), ActivityTimeFormat.lastActivity(of: rhs))
      if leftTime != rightTime {
        return leftTime > rightTime
      }
      return lhs.id < rhs.id
    }
  }
}

/// Everything the app knows about one host, kept in sync by applying server frames.
///
/// Session frames are applied in sequence order; frames at or below `lastSeq` are replay duplicates.
/// Transcript and screen frames belong to subscriptions and are applied as they come.
/// All session text is untrusted: it is capped here again (`WireLimits`) whatever the host promised.
@Observable
public final class HostStore {
  /// Maximum transcript entries kept per session; older ones are dropped.
  public static let maxTranscriptEntries = 500

  public private(set) var sessions: [String: SessionSummary] = [:]
  public private(set) var lastSeq: UInt64?
  public internal(set) var transcripts: [String: [TranscriptEntry]] = [:]
  /// Loading, loaded or unavailable per transcript, and when its last frame came (TAM-179, TranscriptBook.swift).
  public internal(set) var transcriptBook = TranscriptBook()
  public private(set) var screens: [String: ScreenSnapshot] = [:]
  /// The agent's reply while it streams (TAM-44), by session; absent when nothing streams.
  public private(set) var streamingTexts: [String: StreamingText] = [:]
  /// Subagent transcripts (TAM-47), by `subagentKey`; each `subagentTranscript` frame replaces one.
  public internal(set) var subagentTranscripts: [String: [TranscriptEntry]] = [:]
  /// The Changes tab (TAM-23): the latest `changes` per session and the latest diff per session and path.
  public internal(set) var worktreeChanges: [String: WorktreeChanges] = [:]
  public internal(set) var fileDiffs: [String: FileDiff] = [:]
  /// The "Whole PR" view (TAM-54): the latest `branchDiff` per session.
  public internal(set) var branchDiffs: [String: BranchDiff] = [:]
  public private(set) var pendingWrites: [String: PendingWrite] = [:]
  public private(set) var sizeEpoch: UUID?
  public private(set) var liveID: UUID?
  public private(set) var connection: ConnectionState = .idle
  /// Whether an attempt runs right now, or when the next one starts.
  public internal(set) var attempt: ConnectionAttempt = .none
  /// When the last frame from the host arrived ("last updated").
  public private(set) var lastUpdated: Date?
  /// The last unsolicited error frame from the host.
  public private(set) var lastServerError: WireError?
  /// The latest earnings from the host's Njunis integration; nil until a frame arrives (the card
  /// stays hidden). `earningsReceivedAt` is this device's clock, the base for the live ticker.
  public private(set) var earnings: Earnings?
  public private(set) var unsupportedEarningsVersion: Int?
  public private(set) var earningsReceivedAt: Date?
  /// The host's current name and power (TAM-21); nil from hosts that do not send it.
  public private(set) var hostStatus: HostStatus?
  public internal(set) var localModels: [LocalModelServer]?
  /// Today's agent figures (TAM-49); nil until the host sends them. `todayStatsReceivedAt` is this device's
  /// clock, the base for counting agent time up between frames (`TodayStatsSanitizer.agentSeconds`).
  public private(set) var todayStats: TodayStats?
  public private(set) var todayStatsReceivedAt: Date?
  /// Claude Code and Codex usage limits (TAM-45); nil until the host sends them.
  public private(set) var usageLimits: UsageLimits?
  /// The last ping/pong round trip on the live connection.
  public private(set) var latency: Duration?
  public private(set) var linkQuality: HostLinkQuality = .unknown
  /// Repositories and folders, idle ones too (TAM-22); nil until the host sends them (HostStore+Repos.swift).
  public internal(set) var repoCatalog: RepoCatalog?
  /// The host's inbox groups (TAM-186), when this connection asked for them; each `groups` frame replaces it.
  public internal(set) var groups: InboxGroups?
  /// Decoded once per handshake, scoped to this Mac.
  public private(set) var agentMarks: [AgentIdentity.Mark: CGImage] = [:]
  public let inboxGroups = HostGroupModel()
  /// CPU and memory per session (TAM-137), only from a connection that asked. Not observed itself: each session's
  /// entry is.
  public let resources = SessionResourceBoard()
  /// Logos by repo id, each the image its catalog entry announced.
  public internal(set) var repoLogos: [String: RepoLogo] = [:]
  /// Logo hashes already asked for, so each image is requested once.
  var requestedLogos: Set<String> = []
  public internal(set) var hostSettings: HostSettings?
  public internal(set) var hookPlan: HookPlan?
  public internal(set) var njunisInstallProgress: NjunisInstallProgress?
  /// Answers to uploads and file reads (TAM-25) by request id, taken once by the request that waits for them.
  /// Not observed: they carry file bytes, which the UI reads from the request's result instead.
  @ObservationIgnored var fileReplies: [String: ServerFrame] = [:]
  @ObservationIgnored var startReplies: [String: ServerFrame] = [:]
  @ObservationIgnored var pullRequestReplies: [String: ServerFrame] = [:]
  @ObservationIgnored var worktreeCleanupReplies: [String: WorktreeCleanupReport] = [:]

  public init() {}

  public var inbox: [SessionSummary] {
    InboxOrder.sorted(Array(sessions.values))
  }

  public func transcript(for sessionId: String) -> [TranscriptEntry] {
    transcripts[sessionId] ?? []
  }

  public func pendingWrites(for sessionId: String) -> [PendingWrite] {
    pendingWrites.values.filter { $0.sessionId == sessionId }.sorted { $0.startedAt < $1.startedAt }
  }

  /// Applies a frame from the host.
  public func apply(_ frame: ServerFrame, at now: Date = Date()) {
    recordUpdateTime(for: frame, at: now)
    switch frame {
    case .startOptions, .startResult:
      keepStartReply(frame)
    case .snapshot, .sessionUpdated, .sessionRemoved:
      applySessionFrame(frame)
    case .transcript, .screen, .streamingText, .transcriptUnavailable, .transcriptPage:
      applySubscriptionFrame(frame, at: now)
    case let .writeResult(requestId, _):
      pendingWrites[requestId] = nil
    case let .error(error):
      lastServerError = error
    case .pong, .pushKey, .pushRoute, .agentSearch, .approvalPage, .terminalHistory, .codexConversation:
      // `pushKey` is a secret for the Keychain (`HostConnection`'s `onPushKey`), never observable state.
      break
    case .subagentTranscript, .changes, .fileDiff, .branchDiff, .attachmentStored, .fileContent, .pullRequestDetails,
         .worktreeCleanup:
      applyReply(frame)
    case .earnings, .earningsUnsupported, .hostStatus, .todayStats, .usageLimits, .sizeEpoch, .agentMarks,
         .sessionResources:
      applySideFrame(frame, at: now)
    case .repos, .repoLogo, .groups:
      applyRepoFrame(frame)
    case .localModels, .settings, .hookPlan, .njunisInstallProgress:
      applySettingsFrame(frame)
    }
  }

  /// The frames of a session subscription: transcript, screen and the streaming reply (TAM-44).
  private func applySubscriptionFrame(_ frame: ServerFrame, at now: Date) {
    switch frame {
    case let .transcript(sessionId, entries, replace):
      applyTranscript(sessionId: sessionId, entries: entries, replace: replace)
      transcriptBook.received(sessionId, replace: replace, at: now)
    case let .transcriptUnavailable(value):
      transcriptBook.unavailable(value)
    case let .transcriptPage(page):
      applyTranscriptPage(page)
    case let .screen(snapshot):
      var copy = snapshot
      copy.vt = Self.cappedScreen(snapshot.vt)
      screens[snapshot.sessionId] = copy
    case let .streamingText(value):
      // Capped again by the init, whatever the host sent; an empty text clears it.
      streamingTexts[value.sessionId] = value.text.isEmpty ? nil : StreamingText(
        sessionId: value.sessionId, text: value.text, source: value.source, complete: value.complete,
        truncated: value.truncated, updatedAt: value.updatedAt
      )
    default:
      return
    }
  }

  /// Frames beside the session list: earnings, host status, today's figures and usage limits.
  private func applySideFrame(_ frame: ServerFrame, at now: Date) {
    switch frame {
    case let .agentMarks(marks): agentMarks = marks.images
    case let .sizeEpoch(epoch): sizeEpoch = epoch
    case .earnings, .earningsUnsupported:
      applyEarnings(frame, at: now)
    case let .hostStatus(value):
      hostStatus = Self.sanitized(value)
    case let .todayStats(value):
      if let value = TodayStatsSanitizer.sanitized(value) {
        todayStats = value
        todayStatsReceivedAt = now
      }
    case let .usageLimits(value):
      usageLimits = UsageLimitsSanitizer.sanitized(value)
    case let .sessionResources(sample):
      resources.apply(sample)
    default:
      return
    }
  }

  private func applyEarnings(_ frame: ServerFrame, at now: Date) {
    if case let .earningsUnsupported(version) = frame {
      earnings = nil
      unsupportedEarningsVersion = version
      earningsReceivedAt = now
    } else if case let .earnings(value) = frame, let value = EarningsSanitizer.sanitized(value) {
      unsupportedEarningsVersion = nil
      earnings = value
      earningsReceivedAt = now
    }
  }

  func setLinkQuality(_ quality: HostLinkQuality) {
    linkQuality = quality
  }

  public func setLatency(_ value: Duration?) {
    latency = value
  }

  /// Caps the host's name and drops an impossible battery level; the pill trusts nothing from the wire.
  static func sanitized(_ status: HostStatus) -> HostStatus {
    var copy = status
    copy.hostName = String(status.hostName.prefix(64))
    if let percent = status.power?.batteryPercent, !(0 ... 100).contains(percent) {
      copy.power?.batteryPercent = nil
    }
    return copy
  }

  public func setConnection(_ state: ConnectionState, attempt: ConnectionAttempt = .none, liveID: UUID? = nil) {
    if state.isLive, self.liveID != liveID {
      inboxGroups.receive(InboxGroups(), liveID: nil); requestedLogos.removeAll()
    }
    self.liveID = state.isLive ? liveID : nil
    if !state.isLive {
      inboxGroups.disconnected(); sizeEpoch = nil; agentMarks.removeAll()
      resources.clear(); requestedLogos.removeAll()
      localModels = nil; hostStatus?.localModelsVersion = nil
    }
    connection = state
    self.attempt = attempt
  }

  public func beginWrite(_ write: PendingWrite) {
    pendingWrites[write.id] = write
  }

  public func endWrite(id: String) {
    pendingWrites[id] = nil
  }

  /// Forgets everything (unpairing or switching host).
  public func reset() {
    inboxGroups.receive(InboxGroups(), liveID: nil)
    sessions = [:]
    lastSeq = nil
    transcripts = [:]
    transcriptBook = TranscriptBook()
    screens = [:]
    streamingTexts = [:]
    subagentTranscripts = [:]
    worktreeChanges = [:]
    fileDiffs = [:]
    branchDiffs = [:]
    pendingWrites = [:]
    setConnection(.idle)
    lastUpdated = nil
    lastServerError = nil
    earnings = nil
    unsupportedEarningsVersion = nil
    earningsReceivedAt = nil
    hostStatus = nil
    todayStats = nil
    todayStatsReceivedAt = nil
    usageLimits = nil
    latency = nil
    repoCatalog = nil
    groups = nil
    repoLogos = [:]
    requestedLogos = []
    resetSettingsState()
    pullRequestReplies = [:]; worktreeCleanupReplies = [:]
  }
}

extension HostStore {
  private func recordUpdateTime(for frame: ServerFrame, at now: Date) {
    switch frame {
    case .pong, .sessionResources: break
    default: lastUpdated = now
    }
  }

  private func applySessionFrame(_ frame: ServerFrame) {
    switch frame {
    case let .snapshot(seq, list):
      let capped = list.map(Self.capped)
      let previous = sessions
      sessions = Dictionary(capped.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
      transcripts = transcripts.filter { sessions[$0.key] != nil }
      screens = screens.filter { id, _ in
        sessions[id] != nil && previous[id]?.terminalInstance == sessions[id]?.terminalInstance
      }
      streamingTexts = streamingTexts.filter { sessions[$0.key] != nil }
      dropSubagentTranscripts { self.sessions[$0] == nil }
      dropChanges { self.sessions[$0] == nil }
      lastSeq = seq
    case let .sessionUpdated(seq, session) where isNew(seq):
      if sessions[session.id]?.terminalInstance != session.terminalInstance {
        screens[session.id] = nil
      }
      sessions[session.id] = Self.capped(session)
      lastSeq = seq
    case let .sessionRemoved(seq, id) where isNew(seq):
      sessions[id] = nil
      transcripts[id] = nil
      transcriptBook.remove(id)
      screens[id] = nil
      streamingTexts[id] = nil
      dropSubagentTranscripts { $0 == id }
      dropChanges { $0 == id }
      lastSeq = seq
    default:
      return
    }
  }

  /// Keeps the newest `WireLimits.maxScreenBytes` of a VT screen. Every character is at least one
  /// UTF-8 byte, so dropping the excess byte count in characters always fits.
  static func cappedScreen(_ vt: String) -> String {
    let excess = vt.utf8.count - WireLimits.maxScreenBytes
    guard excess > 0 else { return vt }
    return String(vt.dropFirst(excess))
  }

  private func isNew(_ seq: UInt64) -> Bool {
    guard let lastSeq else { return true }
    return seq > lastSeq
  }

  func applyPartialTranscript(_ id: String, entries: [TranscriptEntry], replace: Bool, at now: Date) {
    applyTranscript(sessionId: id, entries: entries, replace: replace)
    transcriptBook.partial(id, at: now)
    lastUpdated = now
  }

  private func applyTranscript(sessionId: String, entries: [TranscriptEntry], replace: Bool) {
    let incoming = entries.map { entry in
      var copy = entry
      copy.text = WireLimits.truncate(entry.text, to: WireLimits.maxTextCharacters)
      return copy
    }
    var list = replace ? pagedHistory(sessionId, before: incoming.first?.id) : (transcripts[sessionId] ?? [])
    var index = Dictionary(list.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    for entry in incoming {
      if let existing = index[entry.id] {
        list[existing] = entry
      } else {
        index[entry.id] = list.count
        list.append(entry)
      }
    }
    let cap = transcriptBook.isPaged(sessionId) ? Self.maxPagedTranscriptEntries : Self.maxTranscriptEntries
    if list.count > cap {
      list.removeFirst(list.count - cap)
    }
    transcripts[sessionId] = list
  }

  static func capped(_ session: SessionSummary) -> SessionSummary {
    var copy = session.subagents == nil ? session : session.withSubagents(session.subagents)
    copy.title = WireLimits.truncate(session.title, to: WireLimits.maxPreviewCharacters)
    copy.preview = session.preview.map { WireLimits.truncate($0, to: WireLimits.maxPreviewCharacters) }
    if let line = session.inboxRow?.activityLine {
      copy.inboxRow?.activityLine = WireLimits.truncate(line, to: WireLimits.maxActivityCharacters)
    }
    if var permission = session.pendingPermission {
      permission.summary = WireLimits.truncate(permission.summary, to: WireLimits.maxPreviewCharacters)
      permission.detail = WireLimits.truncate(permission.detail, to: WireLimits.maxTextCharacters)
      permission.choices = permission.choices.prefix(9).map {
        WireLimits.truncate($0, to: WireLimits.maxPreviewCharacters)
      }
      if let question = permission.question {
        let total = question.header.count + question.text.count + question.descriptions.reduce(0) { $0 + $1.count }
        if question.descriptions.count != permission.choices.count || total > WireLimits.maxTextCharacters {
          permission.question = nil
        }
      }
      if permission != session.pendingPermission {
        permission.evidenceComplete = false
        permission.pages = nil
      }
      copy.pendingPermission = permission
    }
    return copy
  }
}
