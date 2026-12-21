import Foundation

/// Size caps for untrusted session data (docs/CLAUDE.md, non-negotiable 3). The host truncates before
/// sending; the app never trusts these to be honoured and truncates again for display.
public enum WireLimits {
  public static let maxFrameBytes = 256 * 1024
  public static let maxTextCharacters = 16 * 1024
  public static let maxPreviewCharacters = 200
  public static let maxScreenBytes = 192 * 1024
  public static let maxComposerCharacters = 32 * 1024

  /// Truncates to `limit` characters, marking the cut with an ellipsis.
  public static func truncate(_ text: String, to limit: Int) -> String {
    text.count <= limit ? text : String(text.prefix(max(0, limit - 1))) + "…"
  }
}

// MARK: - Sessions

/// The host’s view of a session. The app uses the `needsYou` reason to select the appropriate card.
public enum SessionState: Codable, Equatable, Hashable, Sendable {
  case working
  case needsYou(reason: NeedsYouReason)
  case idle
  case done
  case failed
  case unknown

  public enum NeedsYouReason: String, Codable, Equatable, Hashable, Sendable {
    case permission
    case question
    case input
  }
}

/// Where a status came from, strongest first. Scraped states are shown as uncertain.
public enum StatusSource: String, Codable, Equatable, Hashable, Sendable {
  case hook
  case programStatus
  case stateFile
  case heuristic
}

/// What the app may offer for a session. Mirrors the adapter's capabilities on the host.
public struct SessionCapabilities: OptionSet, Codable, Hashable, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) {
    self.rawValue = rawValue
  }

  public static let resize = SessionCapabilities(rawValue: 1 << 5)
  public static let readTerminalHistory = SessionCapabilities(rawValue: 1 << 6)
  public static let readScreen = SessionCapabilities(rawValue: 1 << 0)
  public static let readTranscript = SessionCapabilities(rawValue: 1 << 1)
  public static let sendText = SessionCapabilities(rawValue: 1 << 2)
  public static let sendKeys = SessionCapabilities(rawValue: 1 << 3)
  public static let answerPermission = SessionCapabilities(rawValue: 1 << 4)
  /// Mirror drafts only for supported agent input lines on writable terminals (TAM-133, LiveDraft.swift).
  public static let liveDraft = SessionCapabilities(rawValue: 1 << 7)
  /// The host keeps parked and snoozed sessions (TAM-138, Parking.swift). Host-wide, not adapter-specific.
  public static let park = SessionCapabilities(rawValue: 1 << 16)
  /// Legacy path-only save capability. New hosts advertise the bound repositoryAttachmentTarget instead.
  public static let storeAttachmentInRepository = SessionCapabilities(rawValue: 1 << 18)
  /// Managed terminal (such as Tamok Rosta) that a paired client may explicitly close after confirmation.
  public static let closeSession = SessionCapabilities(rawValue: 1 << 22)
}

/// One agent session as listed in the app's inbox.
public struct SessionSummary: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var title: String
  public var agent: String
  /// Native agent thread id, when the adapter can link this terminal to its hooks.
  public var agentSessionID: String?
  /// Identifies one live terminal incarnation. A replacement session requires a new explicit claim.
  public var terminalInstance: UUID?
  public var keeperResume: KeeperResumeOffer?
  /// A read-only conversation picker on a terminal whose current Codex thread is unresolved.
  public var codexConversationScope: UUID?
  public var source: String
  public var cwd: String?
  public var state: SessionState
  public var statusSource: StatusSource
  public var updatedAt: Date
  /// Main repository root when `cwd` is inside a git worktree, else nil.
  public var repoRoot: String?
  /// Host-observed identity for saving an attachment from the composer.
  public var repositoryAttachmentTarget: RepositoryAttachmentTarget?
  public var branch: String?
  /// Last line of output or transcript, capped at `WireLimits.maxPreviewCharacters`.
  public var preview: String?
  public var capabilities: SessionCapabilities
  /// Set while the agent waits on a permission prompt or question the app can answer natively.
  public var pendingPermission: PermissionRequest?
  /// Opaque, host-issued revision for a recipient that supports compare-and-send.
  public var broadcastRevision: UUID?
  /// Present only while the source can compare and deliver the complete queue for this turn.
  public var queueReview: QueueReview?
  /// Issued for one input recipient, withdrawn when a permission prompt appears.
  public var keyboardRevision: UUID?
  /// Last activity, live activity line and PR badge for the inbox row (InboxRow.swift). Nil from older hosts.
  public var inboxRow: InboxRow?
  /// Helper agents the session's agent started (Subagents.swift, TAM-47). Nil from older hosts and when none.
  public var subagents: [SubagentSummary]?
  /// Last observed model and effort (TAM-59); absent from older hosts.
  public var model: SessionModel?
  /// Set while the user has parked or snoozed this session (TAM-138, Parking.swift); nil otherwise.
  public var parking: SessionParking?
  /// Live parent session id when started as a nested worker (`tamok start --parent`, TAM-246). Nil from older hosts.
  public var parentSessionId: String?
  /// Hook-tracked subagents at work (Subagents.swift); `state` stays the main agent's. Nil when none or older host.
  public var activeSubagentCount: Int?

  public init(
    id: String,
    title: String,
    agent: String,
    agentSessionID: String? = nil,
    source: String,
    cwd: String?,
    state: SessionState,
    statusSource: StatusSource,
    updatedAt: Date,
    repoRoot: String? = nil,
    branch: String? = nil,
    preview: String? = nil,
    capabilities: SessionCapabilities = [],
    pendingPermission: PermissionRequest? = nil,
    parentSessionId: String? = nil
  ) {
    self.id = id
    self.title = title
    self.agent = agent
    self.agentSessionID = agentSessionID
    self.source = source
    self.cwd = cwd
    self.state = state
    self.statusSource = statusSource
    self.updatedAt = updatedAt
    self.repoRoot = repoRoot
    self.branch = branch
    self.preview = preview
    self.capabilities = capabilities
    self.pendingPermission = pendingPermission
    self.parentSessionId = parentSessionId
  }
}

// MARK: - Transcript and screen

/// The visible terminal screen as VT text (what `zmx history --vt --screen` prints), rendered by the
/// app at the host's columns. Never used to resize the user's PTY.
public struct ScreenSnapshot: Codable, Equatable, Sendable {
  public var sessionId: String
  public var columns: Int?
  public var rows: Int?
  public var vt: String
  public var capturedAt: Date

  public init(sessionId: String, columns: Int?, rows: Int?, vt: String, capturedAt: Date) {
    self.sessionId = sessionId
    self.columns = columns
    self.rows = rows
    self.vt = vt
    self.capturedAt = capturedAt
  }
}

// MARK: - Client → host

/// The host returns one `writeResult` per write, using the client's `requestId` for idempotency.
public enum ClientFrame: Codable, Equatable, Sendable {
  /// Start options and recent conversations are reads; starts and resumes require an explicit tap.
  case readStartOptions(requestId: String, repoId: String, path: String)
  case resumeKeeper(requestId: String, sessionId: String, revision: String)
  case startManagedShell(requestId: String, place: StartPlace, shell: String)
  case startSession(requestId: String, request: StartSessionRequest)
  case startConfiguredSession(requestId: String, request: StartSessionRequest, settings: StartSettings)
  case cancelResumeClaim(requestId: String, claimID: UUID)
  /// A start with a permission mode (`settings.permission`), with or without model and effort. A host from before
  /// permission modes does not know this frame and refuses it. It would read `startConfiguredSession` and drop the
  /// mode, so a phone that kept a mode across a host rollback never starts with the agent's default permissions.
  case startPermissionSession(requestId: String, request: StartSessionRequest, settings: StartSettings)
  case resumeSession(requestId: String, request: ResumeSessionRequest)
  /// Size request IDs are increasing UInt64 decimal strings within the live connection epoch.
  case sizeControl(requestId: String, sessionId: String, owner: SizeOwner, action: SizeAction)
  case hello(Hello)
  case subscribe(sessionId: String, transcript: Bool, screen: Bool)
  case unsubscribe(sessionId: String)
  /// A one-shot read when the session advertises retained terminal output.
  case readCodexConversation(requestId: String, read: CodexConversationRead)
  case searchAgentSessions(requestId: String, query: String, scope: AgentSearchScope)
  case deleteAgentSearchIndex(requestId: String)
  case readApprovalPage(requestId: String, sessionId: String, permissionId: String, digest: String, offset: Int)
  case readTerminalHistory(requestId: String, sessionId: String, before: TerminalHistoryCursor? = nil)
  case sendText(requestId: String, sessionId: String, text: String, recipient: TextRecipient? = nil)
  /// Dedicated tag so hosts without conditional writes cannot treat it as ordinary text.
  /// Deferred composer delivery. Only the owner of the captured prompt revision may submit the text.
  case sendToPrompt(requestId: String, sessionId: String, revision: UUID, text: String)
  /// Read-only lookup of the paired device's original write. An unknown receipt never authorizes a resend.
  case readSendReceipt(requestId: String, originalId: String)
  case broadcastText(requestId: String, sessionId: String, revision: UUID, text: String)
  /// `terminalInstance`: the shell the client shows. Keeper sessions need it and the device's grant (TAM-144).
  case sheetInput(requestId: String, sessionId: String, revision: UUID, input: TerminalSheetInput)
  case sendKey(requestId: String, sessionId: String, key: TerminalKey, terminalInstance: UUID? = nil)
  /// Stop (TAM-17): Esc while working, wait up to 5 s, paste `text`, Enter. One `writeResult`; each write audited.
  case interruptAndSend(
    requestId: String, sessionId: String, text: String, terminalInstance: UUID? = nil, recipient: TextRecipient? = nil
  )
  /// Send now (TAM-184, SendQueuedNow.swift): the agent's send-now key for what waits in its queue. Sends no text.
  case sendQueuedNow(requestId: String, sessionId: String, terminalInstance: UUID? = nil)
  /// A distinct frame keeps a host that knows only the old unbound key chord from executing it.
  case deliverReviewedQueue(requestId: String, sessionId: String, terminalInstance: UUID?, review: QueueReview)
  /// Keys sheet → Paste (TAM-33): `text` as a bracketed paste, without Enter.
  case paste(requestId: String, sessionId: String, text: String, terminalInstance: UUID? = nil)
  case answerPermission(requestId: String, sessionId: String, permissionId: String, decision: PermissionDecision)
  case registerPushToken(token: String, environment: PushEnvironment)
  case liveActivityToken(token: String, environment: PushEnvironment, active: Bool)
  /// Relay mode (TAM-147, PushRelay.swift): the device's relay registration for this host, sent instead of
  /// `registerPushToken` when the host's `pushRoute` says `relay`. Answered like it, with `pushKey`.
  case registerPushRelay(PushRelayRegistration)
  /// The session this client shows on screen now, or nil (inbox, another screen, app in the background).
  /// The host sends no push for a session a connected client is viewing (TAM-20). Not a write.
  /// Workspace sends only focusedTerminal and renews its short lease while the window has focus.
  case viewing(sessionId: String?, focusedTerminal: String? = nil)
  /// One generic test push to this device only (Settings → Send test notification). Rate-limited and
  /// audited by the host; answered with exactly one `writeResult`.
  case requestTestPush(requestId: String)
  /// One subagent's transcript, read-only (TAM-47, Subagents.swift). Not a write: never rate-limited or
  /// audited, but answered like one: `subagentTranscript`, then exactly one `writeResult` for `requestId`.
  /// An older host answers `writeResult` with `notSupported`.
  case readSubagent(requestId: String, sessionId: String, subagentId: String)
  case readTranscriptPage(requestId: String, sessionId: String, before: String?) // "Load earlier", TAM-179
  /// The Changes tab (TAM-23, Changes.swift): the session's worktree, read-only. Answered like
  /// `readSubagent`: `changes`, then one `writeResult`. Not a write: never rate-limited or audited.
  case readChanges(requestId: String, sessionId: String)
  /// The row's PR sheet: reads the existing cache, without running a command. Only advertised by new hosts.
  case readPullRequest(requestId: String, sessionId: String)
  /// One changed file's diff, read-only: `fileDiff`, then one `writeResult`; `path` must be listed in `changes`.
  case readDiff(requestId: String, sessionId: String, path: String)
  /// Commit box → Commit: `git commit` of exactly `paths` (each listed as changed) with `message`. A write:
  /// rate-limited, audited, one `writeResult`, after a fresh `changes`. Refused while the worktree has
  /// conflicts, and on the default branch unless `confirmDefaultBranch` (the app's second confirmation).
  case commit(requestId: String, sessionId: String, message: String, paths: [String], confirmDefaultBranch: Bool)
  /// Commit box → Commit with the version of each ticked file the user saw (`ChangedFile.version`). The host commits
  /// the files only while the work tree still holds those versions and refuses the whole commit otherwise; the rest is
  /// as `commit`. Sent only to a host whose changes carry versions.
  case commitFiles(
    requestId: String, sessionId: String, message: String, files: [CommitFile], confirmDefaultBranch: Bool
  )
  /// Commit box → Push: `git push` of the branch to its upstream (or a new one), never forced. Rules as `commit`.
  case push(requestId: String, sessionId: String, confirmDefaultBranch: Bool)
  /// One repo's logo (TAM-22, Repos.swift): `repoLogo`, then one `writeResult`. A read, never audited.
  case readRepoLogo(requestId: String, repoId: String)
  /// On-demand Git worktree storage scan (`worktreeCleanup` + `writeResult`) and confirmed removal (`writeResult`).
  case readWorktreeCleanup(requestId: String)
  case removeWorktree(requestId: String, repositoryRoot: String, path: String, confirmDirty: Bool)
  /// Available after a v1 groups snapshot. Listing returns the latest snapshot followed by a writeResult.
  case listGroups(requestId: String)
  case createGroup(requestId: String, group: InboxGroupDefinition)
  case renameGroup(requestId: String, groupId: UUID, name: String)
  case setGroupTint(requestId: String, groupId: UUID, tint: InboxGroupTint?)
  case deleteGroup(requestId: String, groupId: UUID)
  case reorderGroups(requestId: String, groupIds: [UUID])
  case reorderGroupsIfCurrent(requestId: String, previous: [UUID], groupIds: [UUID])
  /// A nil target removes the explicit assignment.
  case moveGroupMember(requestId: String, member: InboxGroupMember, groupId: UUID?)
  /// A paired client requests a sample while its Local models panel is visible.
  case readLocalModels(requestId: String)
  // Host settings from the phone (TAM-50): see HostSettings.swift. Each gets exactly one `writeResult`.
  case readSettings(requestId: String)
  case updateSettings(requestId: String, changes: [SettingChange])
  case planHooks(requestId: String, action: HookPlan.Action)
  case applyHooks(requestId: String, planId: String)
  case restartHost(requestId: String)
  case revokeDevice(requestId: String, deviceId: String)
  /// Read-only check of Njunis app, daemon `/healthz` capture status, and install progress (TAM-152).
  case readNjunisInstallStatus(requestId: String)
  /// Explicit user tap to verify, install (if absent), open `njunis://setup-capture`, and connect Njunis (TAM-152).
  case installNjunis(requestId: String)
  /// Hide a session from every paired device's inbox until `until`, or until unparked when nil (TAM-138).
  /// Never stops or types into the agent. One `writeResult`.
  case parkSession(requestId: String, sessionId: String, until: Date?)
  case unparkSession(requestId: String, sessionId: String)
  /// Archive a finished session: park it until unparked, for every paired device. Like `parkSession`, but the host
  /// refuses when the session works or needs the user by the time it handles the request. Never stops or closes the
  /// terminal: a client cannot end a terminal, because no check made before ending it can rule out a job the shell
  /// starts in between. Audited, one `writeResult`.
  case archiveSession(requestId: String, sessionId: String)
  /// Set or clear a custom display title for a session across every paired device. Nil or blank resets to the
  /// host's automatic title. Never writes into the session or touches the agent. Audited, one `writeResult`.
  case renameSession(requestId: String, sessionId: String, title: String?)
  /// Close a managed terminal session (such as Tamok Rosta) after explicit confirmation in a client.
  /// When `force` is false, the host refuses if the session is currently working or waiting on the user.
  /// Audited, one `writeResult`.
  case closeSession(requestId: String, sessionId: String, force: Bool)
  /// Changes tab → Whole PR (TAM-54): the branch against its PR's base, read-only: `branchDiff`, one `writeResult`.
  case readBranchDiff(requestId: String, sessionId: String)
  // Attachments and file previews (TAM-25, Attachments.swift). Each gets exactly one `writeResult`.
  case uploadAttachment(requestId: String, sessionId: String, chunk: AttachmentChunk)
  case readFile(requestId: String, sessionId: String, request: FileReadRequest)
  /// Copies an attachment this session uploaded (`StoredAttachment.name`) into the session's folder at `path`,
  /// relative to that folder, after the user chose it in the composer and saw the path. `folder` is the session's
  /// folder (`SessionSummary.cwd`) when the user chose: the host refuses when the session is in another folder now.
  /// Only inside the git work tree that holds the folder; never through a symbolic link, never over a file.
  /// `operationId` stays the same for one attached file across retries: a save the host already finished for it is
  /// answered with that first result, so a retry after a lost reply does not collide with its own file.
  /// Answered with `attachmentStored` (the new absolute path), audited, one `writeResult`.
  case saveRepositoryAttachment(
    requestId: String, sessionId: String, storedName: String, path: String, target: RepositoryAttachmentTarget,
    operationId: String
  )
  case setModel(requestId: String, sessionId: String, change: ModelChange)
  /// Live typing (TAM-133, LiveDraft.swift): one edit of the composer's draft, typed into the terminal's input
  /// line without Enter while the user edits. Sent only for a session with `.liveDraft`, only while its composer
  /// has focus in the foreground. Has its own rate limit, is audited without the text, one `writeResult`.
  case liveDraft(requestId: String, sessionId: String, draft: LiveDraft)
  /// Send for a live draft: the host makes the input line hold `draft.text` after any text that was already
  /// there, then presses Enter (after Esc when `interrupt`, as `interruptAndSend`). `typed` says the host
  /// confirmed typing part of this draft; a host that no longer knows such a draft refuses instead of pasting it
  /// a second time. A write like `sendText`: rate-limited, audited, one `writeResult`.
  case submitLiveDraft(
    requestId: String, sessionId: String, draft: LiveDraft, typed: Bool, interrupt: Bool,
    recipient: TextRecipient? = nil
  )
  case ping(nonce: UInt64)
}

// MARK: - Host → client

/// Frames from the host. Session frames carry the host's monotonic sequence number; per-subscription
/// frames (transcript, screen) and replies do not, because they are re-sent on resubscribe.
public enum ServerFrame: Codable, Equatable, Sendable {
  case sizeEpoch(UUID)
  case startOptions(StartOptions)
  case startResult(StartSessionResult)
  case snapshot(seq: UInt64, sessions: [SessionSummary])
  case sessionUpdated(seq: UInt64, session: SessionSummary)
  case sessionRemoved(seq: UInt64, id: String)
  case transcript(sessionId: String, entries: [TranscriptEntry], replace: Bool)
  case agentSearch(requestId: String, page: AgentSearchPage)
  case approvalPage(requestId: String, bytes: Data)
  case terminalHistory(requestId: String, sessionId: String, page: TerminalHistory?)
  case screen(ScreenSnapshot)
  case writeResult(requestId: String, error: WireError?)
  case error(WireError)
  case pong(nonce: UInt64)
  /// Money earned, from an optional integration (Njunis). Sent after the snapshot and whenever it
  /// changes; never sent by a host without the integration. Added in v1 without a version bump: older
  /// apps cannot decode it and skip it as an unknown frame (`HostTransport.receive`).
  case earnings(Earnings)
  case earningsUnsupported(apiVersion: Int)
  /// The host's name and power for the connection pill (HostStatus.swift). Older apps skip it as unknown.
  case hostStatus(HostStatus)
  /// This device's push preview key (TAM-30), sent to the device that registered a push token, after
  /// every `registerPushToken`. Added in v1 without a version bump; older apps skip it as unknown.
  case pushKey(PushPreviewKey)
  /// How this host sends this device's pushes (TAM-147, PushRelay.swift), sent right after `hello` and before any
  /// session frame. Added in v1 without a version bump; older apps skip it as unknown and send their token.
  case pushRoute(PushRoute)
  /// The answer to `ClientFrame.readSubagent` (TAM-47). Added in v1 without a version bump; only the asker gets it.
  case codexConversation(requestId: String, page: CodexConversationPage)
  case subagentTranscript(SubagentTranscript)
  /// The day's agent figures (TAM-49, TodayStats.swift). Added in v1 without a version bump; older apps skip it.
  case todayStats(TodayStats)
  /// Plan usage limits per agent and window (TAM-45, UsageLimits.swift). Same compatibility rule.
  case usageLimits(UsageLimits)
  /// The answer to `ClientFrame.readChanges`, and sent after each commit and push (TAM-23). Added in v1
  /// without a version bump; only an app that asked receives it.
  case changes(WorktreeChanges)
  /// Full cached PR details, only to the device that asked; followed by one writeResult.
  case pullRequestDetails(requestId: String, sessionId: String, badge: PullRequestBadge?)
  /// The answer to `ClientFrame.readDiff` (TAM-23).
  case fileDiff(FileDiff)
  /// Repositories and folders, idle ones too (TAM-22, Repos.swift). Older apps skip it as unknown.
  case repos(RepoCatalog)
  /// The answer to `ClientFrame.readRepoLogo` (TAM-22).
  case repoLogo(RepoLogo)
  /// The answer to `ClientFrame.readWorktreeCleanup`: bounded Git worktree storage snapshot, only to the asker.
  case worktreeCleanup(requestId: String, report: WorktreeCleanupReport)
  case agentMarks(InstalledAgentMarks)
  /// Full replacement layout for this host, independent of session sequence numbers.
  case groups(InboxGroups)
  /// Inventories on this Mac, sent only to the client requesting them.
  case localModels([LocalModelServer])
  /// Settings and the hook dry run (TAM-50, HostSettings.swift), only to the device that asked. Same rule.
  case settings(HostSettings)
  case hookPlan(HookPlan)
  /// Progress and status for verified Njunis installation and capture setup (TAM-152). Older apps skip it.
  case njunisInstallProgress(NjunisInstallProgress)
  /// The answer to `ClientFrame.readBranchDiff` (TAM-54); only an app that asked receives it.
  case branchDiff(BranchDiff)
  /// Answers to `uploadAttachment` (its last chunk) and `readFile` (TAM-25), only to the device that asked.
  case attachmentStored(StoredAttachment)
  case fileContent(FileContent)
  case streamingText(StreamingText) // The reply while it streams (TAM-44, StreamingText.swift).
  case sessionResources(SessionResources) // Per-session CPU and memory, only when asked (TAM-137).
  case transcriptPage(TranscriptPage) // Older entries for "Load earlier" (TAM-179, TranscriptPage.swift).
  case transcriptUnavailable(TranscriptUnavailable) // Why no transcript can be sent now (TAM-179). Older apps skip it.
}
