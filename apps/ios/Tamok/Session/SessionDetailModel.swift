import Foundation
import Observation
import TamokClient
import TamokProtocol

/// State and commands for one open session. Every write here runs only from a user's tap.
@Observable
final class SessionDetailModel {
  enum Mode: String, CaseIterable, Identifiable {
    case chat = "Chat"
    case terminal = "Terminal"
    /// The worktree's branch, files, diffs, PR and the commit box (TAM-23).
    case changes = "Changes"

    var id: String {
      rawValue
    }
  }

  #if DEBUG && canImport(SwiftTerm)
    let terminalTimingInput = TerminalTimingInput()
  #endif
  let sessionId: String
  let store: HostStore
  let client: (any HostClient)?

  var conversationChoice: CodexConversationRead?
  let readingPosition = SessionReadingPosition()
  var mode: Mode = .chat
  private(set) var terminalReviewID = UUID()

  func openLiveApprovalTerminal() {
    terminalReviewID = UUID()
    mode = .terminal
  }

  /// The Changes tab (TAM-23).
  let changes: ChangesModel
  /// Thumbnails of images the transcript names (TAM-25).
  let previews: FilePreviewCache
  /// The file whose preview sheet is open (TAM-25).
  var openFile: FileReference?
  var localPreview: FilePayload?

  /// Files attached in the composer, uploaded on Send (SessionDetailModel+Attachments.swift).
  var attachments: [PendingAttachment] = [] {
    didSet { saveComposerDraft() }
  }

  /// The subagent whose transcript is pushed, read-only.
  var openSubagent: SubagentRoute?
  /// The composer has the keyboard; the subagents section steps aside so the chat keeps its room.
  var composerFocused = false
  /// The user started inline dictation and it still runs; live typing streams it like typed text
  /// (SessionDetailModel+LiveTyping.swift).
  var voiceDictating = false
  var draft = "" {
    didSet { saveComposerDraft() }
  }

  var customDraft: (id: String, text: String)?
  /// Live typing (TAM-133, SessionDetailModel+LiveTyping.swift): the Settings switch, the foreground, the draft's
  /// tracker and the edit loop.
  var liveTypingEnabled = true
  private(set) var foregroundGeneration = UUID()
  var appIsActive = true {
    didSet {
      if oldValue, !appIsActive {
        foregroundGeneration = UUID()
        flushComposerDraft()
      } else if appIsActive, !oldValue {
        resumeReceiptLookups()
      }
    }
  }

  var liveDraft = LiveDraftTracker() {
    didSet { saveComposerDraft() }
  }

  @ObservationIgnored var liveSync: Task<Void, Never>?
  /// The pause between consecutive live edits; keystrokes typed meanwhile go out together.
  @ObservationIgnored var livePacing: Duration = .milliseconds(80)

  /// Follow the bottom of the chat (TAM-40): on when the session opens, after a send, or at the bottom.
  var follow = FollowBottom()
  /// The keys sheet (TAM-33).
  var keySheet: KeySheetTarget?
  /// Sticky Ctrl: the next letter tapped in the keys sheet is sent as Ctrl + letter.
  private(set) var ctrlLatched = false
  /// What the keys sheet sent last ("Sent ⌃R"), or nil.
  private(set) var lastSentKey: String?
  /// Set when the user tapped Deny; the confirmation step shows while it is non-nil.
  var denyCandidate: PermissionRequest?
  var denyMessage = ""
  var outbox: [OutgoingMessage] = []
  var deliveredIDs: Set<String> = []
  /// What Dismiss removed last, for Undo (SessionDetailModel+Outbox.swift).
  var dismissedMessage: DismissedMessage?
  /// Automatic receipt lookups (SessionDetailModel+Receipts.swift).
  @ObservationIgnored var receiptLookups = ReceiptLookups()
  var isSending = false
  /// Send now on a queued message (TAM-184, SessionDetailModel+SendNow.swift): the confirmation is showing, and the
  /// write is on its way.
  var confirmingSendNow = false
  var queueConfirmation: QueueConfirmation?
  var isSendingNow = false
  /// Lets a send finish after the user leaves the app (TAM-182). Tests pass a fake.
  @ObservationIgnored var backgroundTime: any BackgroundTime = SystemBackgroundTime()
  var isAnswering = false
  /// Set from SessionDetailModel+Attachments.swift too.
  var errorMessage: String?
  /// `liveTail` parses the screen once per snapshot, not on every render (SessionDetailModel+LiveCard.swift).
  @ObservationIgnored var liveTailCache: LiveTailCache?

  @ObservationIgnored let draftStore: ComposerDraftStore?
  @ObservationIgnored var deferDraftSave = false
  /// Coalesces per-keystroke `editDraft` disk writes off the typing hot path; send, close, background,
  /// attachments, outbox, and programmatic `draft` assignments persist synchronously.
  @ObservationIgnored var draftSaveDebounce: Duration = .milliseconds(250)
  @ObservationIgnored var pendingDraftSave: Task<Void, Never>?
  @ObservationIgnored var persistedSends: [OutgoingMessage] = []
  @ObservationIgnored var deliveryNow: () -> Date = Date.init
  var deliveredOrder: [String] = []
  @ObservationIgnored var draftLoadFailed = false

  /// Minimalist chat sync indicator state (SessionDetailModel+Transcript.swift).
  var showingUpToDate = false
  var manualSyncHold = false
  @ObservationIgnored var pendingUpToDate = false
  @ObservationIgnored var upToDateHold: Duration = .seconds(2)
  @ObservationIgnored var manualSyncFloor: Duration = .milliseconds(280)
  @ObservationIgnored var upToDateTask: Task<Void, Never>?
  @ObservationIgnored var manualSyncTask: Task<Void, Never>?
  @ObservationIgnored var lastSeenSyncRevision: UInt64 = 0

  init(sessionId: String, store: HostStore, client: (any HostClient)?, draftStore: ComposerDraftStore? = nil) {
    self.draftStore = draftStore
    self.sessionId = sessionId
    self.store = store
    self.client = client
    lastSeenSyncRevision = store.transcriptSyncedRevision(for: sessionId)
    changes = ChangesModel(sessionId: sessionId, store: store, client: client)
    previews = FilePreviewCache(sessionId: sessionId, client: client)
    restoreComposerDraft()
  }

  static var openDetails: [HostSessionKey: OpenDetail] = [:]

  var session: SessionSummary? {
    store.sessions[sessionId]
  }

  /// The session's subagents, running first (the host's order); empty when it has none.
  var subagents: [SubagentSummary] {
    session?.subagents ?? []
  }

  func open(_ subagent: SubagentSummary) {
    openSubagent = SubagentRoute(sessionId: sessionId, subagentId: subagent.id)
  }

  var screen: ScreenSnapshot? {
    store.screens[sessionId]
  }

  var isLive: Bool {
    store.connection.isLive
  }

  var capabilities: SessionCapabilities {
    session?.capabilities ?? []
  }

  /// The version to install before anything but Stop may be sent (`WriteGate`); nil while nothing is required.
  var requiredUpdate: AppVersion? {
    store.writeGate.requiredVersion
  }

  var showsQuickKeys: Bool {
    session?.isPermissionPending == false && capabilities.contains(.sendKeys)
  }

  var canCompose: Bool {
    session?.isPermissionPending == false && capabilities.contains(.sendText) && requiredUpdate == nil
  }

  var readOnlyHint: String {
    if let session {
      if session.source == "orca" {
        return "Answer in Orca."
      }
      if session.source == "hook", let hint = session.preview,
         ["Answer in Orca.", "Answer in the terminal."].contains(hint)
      {
        return hint
      }
    }
    return "This session doesn't accept text from the phone."
  }

  var canAnswer: Bool {
    capabilities.contains(.answerPermission) && isLive && !isAnswering && requiredUpdate == nil
  }

  /// Offer interrupt-and-send on a working agent when the draft permits it. While an update is required Stop sends
  /// Esc alone, so the draft and its files do not matter and stay.
  var canInterrupt: Bool {
    session?.state == .working && capabilities.contains(.sendKeys) && isLive && !isSending
      && (attachments.isEmpty || requiredUpdate != nil)
  }

  /// An approval is never hidden (TAM-54): Chat shows the full approval card; Terminal and Changes show the
  /// compact banner with the same Allow and Deny.
  var showsApprovalBanner: Bool {
    mode != .chat && session?.pendingPermission != nil
  }

  /// The banner's way to the full card: the question's choices, or the whole command, live in Chat.
  func openApprovalInChat() {
    follow.resume()
    mode = .chat
  }

  /// The live card (TAM-16): the chat view of a working session whose screen the host shares.
  var showsLiveCard: Bool {
    mode == .chat && session?.state == .working && capabilities.contains(.readScreen)
  }

  var composerPlaceholder: String {
    "Reply to \(AgentStyle.name(for: session?.agent ?? ""))…"
  }

  // MARK: - Subscriptions

  func appear() async {
    lastSeenSyncRevision = store.transcriptSyncedRevision(for: sessionId)
    if session?.capabilities.contains(.readTranscript) != false {
      store.beginTranscriptSync(sessionId)
    }
    await client?.subscribe(sessionId: sessionId)
  }

  func disappear() async {
    cancelSyncTimers()
    await client?.unsubscribe(sessionId: sessionId)
  }

  func dismissError() {
    errorMessage = nil
  }
}

// MARK: - Writes

extension SessionDetailModel {
  func send() async {
    guard canSend else { return }
    await sendFromComposer(interrupt: false)
  }

  func stop() async {
    guard canInterrupt else { return }
    guard canCompose, let text = outgoingText, text.count <= WireLimits.maxComposerCharacters else {
      await sendKey(.escape)
      return
    }
    await sendFromComposer(interrupt: true)
  }

  func sendKey(_ key: TerminalKey, to target: KeySheetTarget? = nil) async {
    if let target, !acceptsKeys(to: target) {
      return
    }
    guard showsQuickKeys, let client else {
      return
    }
    do {
      // The shell the user saw when tapping: a keeper session takes keys only for that one (TAM-144).
      #if DEBUG && canImport(SwiftTerm)
        terminalTimingInput.experiment?.keyDispatched(key)
      #endif
      if let target {
        try await target.send(.key(key), using: client)
      } else {
        try await client.sendKey(key, sessionId: sessionId, terminalInstance: session?.terminalInstance)
      }
      errorMessage = nil
      lastSentKey = "Sent \(KeyLabels.title(for: key))"
    } catch {
      errorMessage = error.message
    }
  }

  func openKeys() {
    ctrlLatched = false
    lastSentKey = nil
    keySheet = currentKeyTarget
  }

  func toggleCtrl() {
    ctrlLatched.toggle()
  }

  /// A letter in the keys sheet while Ctrl is latched: sends Ctrl + letter once, then releases Ctrl.
  func sendControl(_ letter: Character, to target: KeySheetTarget? = nil) async {
    if let target, !acceptsKeys(to: target) {
      return
    }
    guard ctrlLatched, let key = TerminalKey.control(letter) else {
      return
    }
    ctrlLatched = false
    await sendKey(key, to: target)
  }

  /// Keys sheet → Paste: the clipboard's text, pasted without Enter. `strings` come from `PasteButton`.
  func paste(_ strings: [String], to target: KeySheetTarget? = nil) async {
    if let target, !acceptsKeys(to: target) || ctrlLatched {
      return
    }
    let text = strings.joined(separator: "\n")
    // Paste sits in the keys sheet; a keeper session takes it through its keyboard grant (TAM-144).
    guard canCompose || showsQuickKeys, !text.isEmpty, text.count <= WireLimits.maxComposerCharacters, let client
    else {
      return
    }
    do {
      if let target {
        try await target.send(.paste(text), using: client)
      } else {
        try await client.paste(text, sessionId: sessionId, terminalInstance: session?.terminalInstance)
      }
      errorMessage = nil
      lastSentKey = "Pasted \(text.count) characters"
    } catch {
      errorMessage = error.message
    }
  }
}
