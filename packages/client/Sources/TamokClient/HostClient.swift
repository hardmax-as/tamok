import Foundation
import TamokProtocol

/// The commands the UI can issue, injected into views so tests can swap in a fake (docs/STACK.md).
/// Every write method is called only from an explicit user tap.
public protocol HostClient: AnyObject {
  func readApprovalEvidence(_ request: PermissionRequest, sessionId: String) async throws(ConnectionError)
    -> ReviewedApproval
  func readStartOptions(repoId: String, path: String) async throws(ConnectionError) -> StartOptions
  func startSession(_ request: StartSessionRequest) async throws(ConnectionError) -> StartSessionResult
  func startSession(_ request: StartSessionRequest, settings: StartSettings) async throws(ConnectionError)
    -> StartSessionResult
  func resumeKeeper(session: String, revision: String) async throws(ConnectionError) -> StartSessionResult
  func resumeSession(_ request: ResumeSessionRequest) async throws(ConnectionError) -> StartSessionResult
  func cancelResumeClaim(_ claimID: UUID) async throws(ConnectionError)
  func readCodexConversation(_ read: CodexConversationRead) async throws(ConnectionError) -> CodexConversationPage
  func readTerminalHistory(sessionId: String) async throws(ConnectionError) -> TerminalHistory?
  func readTerminalHistory(sessionId: String, before: TerminalHistoryCursor?) async throws(ConnectionError)
    -> TerminalHistory?
  func subscribe(sessionId: String) async
  func unsubscribe(sessionId: String) async
  func setModel(_ change: ModelChange, sessionId: String) async throws(ConnectionError)
  func broadcast(_ text: String, sessionId: String, revision: UUID, liveID: UUID) async throws(ConnectionError)
  func sendText(_ text: String, sessionId: String) async throws(ConnectionError)
  func sheetInput(
    _ input: TerminalSheetInput, sessionId: String, revision: UUID, liveID: UUID
  ) async throws(ConnectionError)
  func sendKey(_ key: TerminalKey, sessionId: String) async throws(ConnectionError)
  func answer(permissionId: String, decision: PermissionDecision, sessionId: String) async throws(ConnectionError)
  /// The stop button (TAM-17): Esc, wait until the agent stops (at most 5 s), then `text` and Enter.
  func interruptAndSend(_ text: String, sessionId: String) async throws(ConnectionError)
  /// Keys sheet → Paste (TAM-33): `text` without Enter.
  func paste(_ text: String, sessionId: String) async throws(ConnectionError)
  /// The same three writes with the shell instance the user saw (TAM-144), which a keeper session needs. Fakes that
  /// predate it fall back to the writes above.
  func sendKey(_ key: TerminalKey, sessionId: String, terminalInstance: UUID?) async throws(ConnectionError)
  func interruptAndSend(_ text: String, sessionId: String, terminalInstance: UUID?) async throws(ConnectionError)
  func paste(_ text: String, sessionId: String, terminalInstance: UUID?) async throws(ConnectionError)
  /// Send now on a queued message (TAM-184): asks the source to deliver the reviewed queue.
  func sendQueuedNow(sessionId: String, review: QueueReview, terminalInstance: UUID?) async throws(ConnectionError)
  /// Live typing (TAM-133): one edit of the composer's draft, typed into the terminal without Enter. Only while the
  /// user edits in that session's composer, in the foreground.
  func liveDraft(_ draft: LiveDraft, sessionId: String) async throws(ConnectionError)
  /// Send for a live draft: the host completes the input line and presses Enter. Only from the Send or Stop tap.
  func submitLiveDraft(_ draft: LiveDraft, typed: Bool, interrupt: Bool, sessionId: String)
    async throws(ConnectionError)
  /// Looks up an earlier write on this host without replaying it.
  func checkSendReceipt(originalId: String) async throws(ConnectionError)
  func sendText(_ text: String, sessionId: String, request: ComposerRequest)
    async throws(ConnectionError)
  func interruptAndSend(
    _ text: String, sessionId: String, terminalInstance: UUID?, request: ComposerRequest
  ) async throws(ConnectionError)
  func submitLiveDraft(
    _ draft: LiveDraft, typed: Bool, interrupt: Bool, sessionId: String, request: ComposerRequest
  ) async throws(ConnectionError)
  /// Pull to refresh: reconnect and ask for a full snapshot.
  func refresh() async
  /// Waits for a dropped connection to come back, for at most `HostConnection.attachmentReconnectWait`.
  func waitUntilLive() async -> Bool
  /// App returned to the foreground: reconnect without waiting for the backoff.
  func reconnect() async
  /// Scene became `.active`: pure `.inactive -> .active` blips keep live sockets; background returns probe
  /// sockets with in-flight uploads instead of dropping them.
  func ensureConnectedAfterForeground(fromBackground: Bool) async
  /// The APNs device token (hex) and the environment the build registered in; re-sent on every connect.
  func setPushToken(_ token: String, environment: PushEnvironment) async
  /// The session on screen, or nil; the host sends no push for it (TAM-20).
  func setViewing(sessionId: String?) async
  /// One test notification to this phone (Settings → Send test notification).
  func requestTestPush() async throws(ConnectionError)
  /// Asks for one subagent's transcript (TAM-47), read-only; it lands in `HostStore.subagentTranscripts`.
  func readSubagent(sessionId: String, subagentId: String) async throws(ConnectionError)
  /// "Load earlier messages" (TAM-179), read-only: the page lands in `HostStore.transcripts`.
  func loadEarlierTranscript(sessionId: String) async throws(ConnectionError)
  /// The Changes tab (TAM-23), read-only: lands in `HostStore.worktreeChanges` and `HostStore.fileDiffs`.
  func readChanges(sessionId: String) async throws(ConnectionError)
  func readDiff(sessionId: String, path: String) async throws(ConnectionError)
  /// The Changes tab's "Whole PR" view (TAM-54), read-only: lands in `HostStore.branchDiffs`.
  func readBranchDiff(sessionId: String) async throws(ConnectionError)
  /// The commit box: Commit and Push, each only from its own tap.
  func commit(sessionId: String, message: String, paths: [String], confirmDefaultBranch: Bool)
    async throws(ConnectionError)
  /// Commit with the version of each ticked file the user saw: the host refuses when one has changed since.
  func commit(sessionId: String, message: String, files: [CommitFile], confirmDefaultBranch: Bool)
    async throws(ConnectionError)
  func push(sessionId: String, confirmDefaultBranch: Bool) async throws(ConnectionError)
  /// One repo's logo (TAM-22), read-only: lands in `HostStore.repoLogos`.
  func readRepoLogo(repoId: String) async throws(ConnectionError)
  /// On-demand bounded scan of cataloged Git worktrees and disk usage on this host.
  func readWorktreeCleanup() async throws(ConnectionError) -> WorktreeCleanupReport
  /// Explicitly removes one cataloged non-main Git worktree after user confirmation.
  func removeWorktree(repositoryRoot: String, path: String, confirmDirty: Bool) async throws(ConnectionError)
  /// Host settings (TAM-50). The answers land in `HostStore.hostSettings` and `HostStore.hookPlan`.
  /// Asks for the host's settings and detected tools. A read.
  func readSettings() async throws(ConnectionError)
  /// Saves allow-listed settings on the host. Only from a tap.
  func updateSettings(_ changes: [SettingChange]) async throws(ConnectionError)
  /// A dry run of installing or removing Tamok's hooks. Writes nothing.
  func planHooks(_ action: HookPlan.Action) async throws(ConnectionError)
  /// Applies a dry run's plan: the second tap.
  func applyHooks(planId: String) async throws(ConnectionError)
  /// Restarts tamok-host's own service (never an agent). Only from a tap.
  func restartHost() async throws(ConnectionError)
  /// Unpairs a device from the host. Only from a tap.
  func revokeDevice(_ deviceId: String) async throws(ConnectionError)
  /// Read-only check of Njunis app, daemon capture hooks, and install state (TAM-152).
  func readNjunisInstallStatus() async throws(ConnectionError)
  /// Explicit user tap to verify, install (if absent), and connect Njunis on the host (TAM-152).
  func installNjunis() async throws(ConnectionError)
  /// Parks a session until `until`, or until unparked when nil, for every paired device (TAM-138); `unpark` shows it
  /// again, and `archive` parks a finished session from the sheet's tap. Never reaches the agent. HostClient+Parking.
  func park(sessionId: String, until: Date?) async throws(ConnectionError)
  func unpark(sessionId: String) async throws(ConnectionError)
  func archive(sessionId: String) async throws(ConnectionError)
  func rename(sessionId: String, title: String?) async throws(ConnectionError)
  func close(sessionId: String, force: Bool) async throws(ConnectionError)
  /// Uploads one attached file (TAM-25) and returns where the host stored it. Only from the Send tap. No progress
  /// callback: an async closure would take another isolation in the app module, so a fake would stop being the witness.
  func uploadAttachment(name: String, data: Data, sessionId: String) async throws(ConnectionError) -> StoredAttachment
  func uploadAttachment(
    name: String, data: Data, sessionId: String, progress: (@Sendable (Double) async -> Void)?
  ) async throws(ConnectionError) -> StoredAttachment
  /// The same with an ID the file keeps across attempts: an interrupted upload continues where the host has it.
  func uploadAttachment(
    name: String, data: Data, sessionId: String, uploadId: String, progress: (@Sendable (Double) async -> Void)?
  ) async throws(ConnectionError) -> StoredAttachment
  func hasAttachment(_ file: StoredAttachment) async throws(ConnectionError) -> Bool
  /// Copies an uploaded attachment into the session's folder at `path`, chosen in `folder` (HostClient+Repository).
  func storeAttachmentInRepository(
    storedName: String, path: String, target: RepositoryAttachmentTarget, operationId: String, sessionId: String
  ) async throws(ConnectionError) -> StoredAttachment
  /// Reads a file the transcript names (TAM-25), read-only: a thumbnail, or the whole file.
  func readFile(sessionId: String, path: String, thumbnailPixels: Int?) async throws(ConnectionError) -> FilePayload
}

/// Defaults for clients that do not take part in push or the session view's newer writes (test fakes,
/// previews).
public extension HostClient {
  func readCodexConversation(_: CodexConversationRead) async throws(ConnectionError) -> CodexConversationPage {
    throw .server(WireError(code: .notSupported, message: "Conversation unavailable"))
  }

  func readTerminalHistory(
    sessionId: String,
    before: TerminalHistoryCursor?
  ) async throws(ConnectionError) -> TerminalHistory? {
    guard before == nil else { throw .server(WireError(code: .notSupported, message: "History paging unavailable")) }
    return try await readTerminalHistory(sessionId: sessionId)
  }

  func readTerminalHistory(sessionId _: String) async throws(ConnectionError) -> TerminalHistory? {
    throw .server(WireError(code: .notSupported, message: "History unavailable"))
  }

  func readStartOptions(repoId _: String, path _: String) async throws(ConnectionError) -> StartOptions {
    throw .notConnected
  }

  func startSession(_: StartSessionRequest) async throws(ConnectionError) -> StartSessionResult {
    throw .notConnected
  }

  func startSession(
    _: StartSessionRequest,
    settings _: StartSettings
  ) async throws(ConnectionError) -> StartSessionResult {
    throw .server(WireError(code: .notSupported, message: "This host cannot start with model settings."))
  }

  func resumeKeeper(session _: String, revision _: String) async throws(ConnectionError) -> StartSessionResult {
    throw .notConnected
  }

  func setModel(_: ModelChange, sessionId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func ensureConnectedAfterForeground(fromBackground: Bool) async {
    if fromBackground {
      await reconnect()
    }
  }

  func setPushToken(_: String, environment _: PushEnvironment) async {}
  func setViewing(sessionId _: String?) async {}
  func requestTestPush() async throws(ConnectionError) {
    throw .notConnected
  }

  /// Fakes that predate the session view's writes refuse them.
  func interruptAndSend(_: String, sessionId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func liveDraft(_: LiveDraft, sessionId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func submitLiveDraft(_: LiveDraft, typed _: Bool, interrupt _: Bool, sessionId _: String)
    async throws(ConnectionError)
  {
    throw .notConnected
  }

  func readSubagent(sessionId _: String, subagentId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func readChanges(sessionId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func readDiff(sessionId _: String, path _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func readBranchDiff(sessionId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func push(sessionId _: String, confirmDefaultBranch _: Bool) async throws(ConnectionError) {
    throw .notConnected
  }

  func readRepoLogo(repoId _: String) async throws(ConnectionError) {
    throw .notConnected
  }

  func uploadAttachment(name _: String, data _: Data, sessionId _: String) async throws(ConnectionError)
    -> StoredAttachment
  {
    throw .notConnected
  }

  func uploadAttachment(
    name: String, data: Data, sessionId: String, progress _: (@Sendable (Double) async -> Void)?
  ) async throws(ConnectionError) -> StoredAttachment {
    try await uploadAttachment(name: name, data: data, sessionId: sessionId)
  }

  func uploadAttachment(
    name: String, data: Data, sessionId: String, uploadId _: String, progress: (@Sendable (Double) async -> Void)?
  ) async throws(ConnectionError) -> StoredAttachment {
    try await uploadAttachment(name: name, data: data, sessionId: sessionId, progress: progress)
  }

  func waitUntilLive() async -> Bool {
    true
  }

  func hasAttachment(_: StoredAttachment) async throws(ConnectionError) -> Bool {
    true
  }

  func readFile(sessionId _: String, path _: String, thumbnailPixels _: Int?) async throws(ConnectionError)
    -> FilePayload
  {
    throw .notConnected
  }
}

/// A `HostClient` backed by a `HostConnection` (real host or demo transport).
public final class ConnectionHostClient: HostClient {
  public func readStartOptions(repoId: String, path: String) async throws(ConnectionError) -> StartOptions {
    try await connection.readStartOptions(repoId: repoId, path: path)
  }

  public func startSession(_ request: StartSessionRequest) async throws(ConnectionError) -> StartSessionResult {
    try await connection.startSession(request)
  }

  public func startSession(_ request: StartSessionRequest, settings: StartSettings) async throws(ConnectionError)
    -> StartSessionResult
  {
    try await connection.startSession(request, settings: settings)
  }

  public func resumeKeeper(session: String, revision: String) async throws(ConnectionError) -> StartSessionResult {
    try await connection.resumeKeeper(session: session, revision: revision)
  }

  public let connection: HostConnection

  public init(connection: HostConnection) {
    self.connection = connection
  }

  public func readCodexConversation(_ read: CodexConversationRead) async throws(ConnectionError)
    -> CodexConversationPage
  {
    try await connection.readCodexConversation(read)
  }

  public func readTerminalHistory(
    sessionId: String,
    before: TerminalHistoryCursor?
  ) async throws(ConnectionError) -> TerminalHistory? {
    try await connection.readTerminalHistory(sessionId: sessionId, before: before)
  }

  public func readTerminalHistory(sessionId: String) async throws(ConnectionError) -> TerminalHistory? {
    try await connection.readTerminalHistory(sessionId: sessionId)
  }

  public func setModel(_ change: ModelChange, sessionId: String) async throws(ConnectionError) {
    try await connection.setModel(change, sessionId: sessionId)
  }

  public func answer(
    permissionId: String,
    decision: PermissionDecision,
    sessionId: String
  ) async throws(ConnectionError) {
    try await connection.answer(permissionId: permissionId, decision: decision, sessionId: sessionId)
  }

  public func refresh() async {
    await connection.reconnectNow(forceSnapshot: true)
    _ = await connection.waitUntilLive(timeout: .seconds(5))
  }

  public func reconnect() async {
    await connection.reconnectNow()
  }

  public func ensureConnectedAfterForeground(fromBackground: Bool) async {
    await connection.ensureConnectedAfterForeground(fromBackground: fromBackground)
  }

  public func setPushToken(_ token: String, environment: PushEnvironment) async {
    await connection.setPushToken(token, environment: environment)
  }

  public func setViewing(sessionId: String?) async {
    await connection.setViewing(sessionId)
  }

  public func requestTestPush() async throws(ConnectionError) {
    try await connection.requestTestPush()
  }

  public func readSubagent(sessionId: String, subagentId: String) async throws(ConnectionError) {
    try await connection.readSubagent(sessionId: sessionId, subagentId: subagentId)
  }

  public func readChanges(sessionId: String) async throws(ConnectionError) {
    try await connection.readChanges(sessionId: sessionId)
  }

  public func readDiff(sessionId: String, path: String) async throws(ConnectionError) {
    try await connection.readDiff(sessionId: sessionId, path: path)
  }

  public func readBranchDiff(sessionId: String) async throws(ConnectionError) {
    try await connection.readBranchDiff(sessionId: sessionId)
  }

  public func push(sessionId: String, confirmDefaultBranch: Bool) async throws(ConnectionError) {
    try await connection.push(sessionId: sessionId, confirmDefaultBranch: confirmDefaultBranch)
  }

  public func readRepoLogo(repoId: String) async throws(ConnectionError) {
    try await connection.readRepoLogo(repoId: repoId)
  }

  public func uploadAttachment(name: String, data: Data, sessionId: String) async throws(ConnectionError)
    -> StoredAttachment
  {
    try await connection.uploadAttachment(name: name, data: data, sessionId: sessionId)
  }

  public func uploadAttachment(
    name: String, data: Data, sessionId: String, progress: (@Sendable (Double) async -> Void)?
  ) async throws(ConnectionError) -> StoredAttachment {
    try await connection.uploadAttachment(name: name, data: data, sessionId: sessionId, progress: progress)
  }

  public func uploadAttachment(
    name: String, data: Data, sessionId: String, uploadId: String, progress: (@Sendable (Double) async -> Void)?
  ) async throws(ConnectionError) -> StoredAttachment {
    try await connection.uploadAttachment(
      name: name, data: data, sessionId: sessionId, uploadId: uploadId, progress: progress
    )
  }

  public func waitUntilLive() async -> Bool {
    await connection.waitUntilLive(timeout: HostConnection.attachmentReconnectWait)
  }

  public func hasAttachment(_ file: StoredAttachment) async throws(ConnectionError) -> Bool {
    try await connection.hasAttachment(file)
  }

  public func readFile(sessionId: String, path: String, thumbnailPixels: Int?) async throws(ConnectionError)
    -> FilePayload
  {
    try await connection.readFile(sessionId: sessionId, path: path, thumbnailPixels: thumbnailPixels)
  }
}
