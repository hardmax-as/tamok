import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

final class FakeHostClient: HostClient {
  enum Call: Equatable {
    case subscribe(String)
    case unsubscribe(String)
    case text(String, String)
    case key(TerminalKey, String)
    case answer(String, PermissionDecision, String)
    case interrupt(String, String)
    case paste(String, String)
    case receipt(String)
    case refresh
    case reconnect
    case readSubagent(String, String)
    case upload(String, Int, String)
    /// Save in the repository: path, folder and operation id.
    case store(String, String, String)
    /// Live typing (TAM-133).
    case live(LiveDraft, String)
    case submitLive(LiveDraft, typed: Bool, interrupt: Bool, String)
    /// Send now on a queued message (TAM-184).
    case sendNow(String)
    case setModel(ModelChange, String)
  }

  private(set) var calls: [Call] = []
  /// The shell instance each key, Stop and Paste carried (TAM-144).
  private(set) var instances: [UUID?] = []
  var nextError: ConnectionError?
  /// Answers for live edits, in order; an edit without one succeeds.
  var liveErrors: [ConnectionError] = []
  var beforeTextReceipt: ((String) -> Void)?
  /// Runs while an upload is in flight, before its answer (TAM-182).
  var beforeUpload: ((String) -> Void)?
  private(set) var uploadedBytes: [Data] = []
  /// The request ID each composer send carried (TAM-182).
  private(set) var requestIds: [String] = []

  var receiptKnown = false
  /// Runs while a receipt lookup is in flight, before its answer.
  var beforeReceipt: (() -> Void)?

  func checkSendReceipt(originalId: String) async throws(ConnectionError) {
    calls.append(.receipt(originalId))
    beforeReceipt?()
    try failIfNeeded()
    if !receiptKnown {
      throw .server(WireError(code: .adapterFailed, message: "Unknown"))
    }
  }

  /// The conversation each text was bound to; nil for one sent while the app stayed in front.
  private(set) var recipients: [TextRecipient?] = []

  func sendText(
    _ text: String, sessionId: String, request: ComposerRequest
  ) async throws(ConnectionError) {
    recipients.append(request.recipient)
    requestIds.append(request.id)
    try await sendText(text, sessionId: sessionId)
  }

  /// Paths the host deleted since it stored them.
  var deletedFiles: Set<String> = []
  private(set) var fileChecks: [String] = []

  /// Errors for the file checks, in order.
  var fileCheckErrors: [ConnectionError] = []

  func hasAttachment(_ file: StoredAttachment) async throws(ConnectionError) -> Bool {
    fileChecks.append(file.path)
    if !fileCheckErrors.isEmpty {
      throw fileCheckErrors.removeFirst()
    }
    return !deletedFiles.contains(file.path)
  }

  /// Runs when a send waits for a dropped connection.
  var whileWaiting: (() -> Void)?

  func waitUntilLive() async -> Bool {
    whileWaiting?()
    return true
  }

  func subscribe(sessionId: String) async {
    calls.append(.subscribe(sessionId))
  }

  func unsubscribe(sessionId: String) async {
    calls.append(.unsubscribe(sessionId))
  }

  func sendText(_ text: String, sessionId: String) async throws(ConnectionError) {
    calls.append(.text(text, sessionId))
    beforeTextReceipt?(text)
    try failIfNeeded()
  }

  func interruptAndSend(
    _ text: String, sessionId: String, terminalInstance: UUID?, request: ComposerRequest
  ) async throws(ConnectionError) {
    recipients.append(request.recipient)
    requestIds.append(request.id)
    try await interruptAndSend(text, sessionId: sessionId, terminalInstance: terminalInstance)
  }

  func submitLiveDraft(
    _ draft: LiveDraft, typed: Bool, interrupt: Bool, sessionId: String, request: ComposerRequest
  ) async throws(ConnectionError) {
    recipients.append(request.recipient)
    requestIds.append(request.id)
    beforeTextReceipt?(draft.text)
    try await submitLiveDraft(draft, typed: typed, interrupt: interrupt, sessionId: sessionId)
  }

  func sheetInput(
    _ input: TerminalSheetInput, sessionId: String, revision _: UUID, liveID _: UUID
  ) async throws(ConnectionError) {
    switch input {
    case let .key(key): try await sendKey(key, sessionId: sessionId)
    case let .paste(text): try await paste(text, sessionId: sessionId)
    }
  }

  func sendKey(_ key: TerminalKey, sessionId: String, terminalInstance: UUID?) async throws(ConnectionError) {
    instances.append(terminalInstance)
    try await sendKey(key, sessionId: sessionId)
  }

  func interruptAndSend(_ text: String, sessionId: String, terminalInstance: UUID?) async throws(ConnectionError) {
    instances.append(terminalInstance)
    try await interruptAndSend(text, sessionId: sessionId)
  }

  func paste(_ text: String, sessionId: String, terminalInstance: UUID?) async throws(ConnectionError) {
    instances.append(terminalInstance)
    try await paste(text, sessionId: sessionId)
  }

  func sendKey(_ key: TerminalKey, sessionId: String) async throws(ConnectionError) {
    calls.append(.key(key, sessionId))
    try failIfNeeded()
  }

  func answer(permissionId: String, decision: PermissionDecision, sessionId: String) async throws(ConnectionError) {
    calls.append(.answer(permissionId, decision, sessionId))
    try failIfNeeded()
  }

  func interruptAndSend(_ text: String, sessionId: String) async throws(ConnectionError) {
    calls.append(.interrupt(text, sessionId))
    try failIfNeeded()
  }

  func paste(_ text: String, sessionId: String) async throws(ConnectionError) {
    calls.append(.paste(text, sessionId))
    try failIfNeeded()
  }

  func setModel(_ change: ModelChange, sessionId: String) async throws(ConnectionError) {
    calls.append(.setModel(change, sessionId))
    try failIfNeeded()
  }

  func sendQueuedNow(sessionId: String, review _: QueueReview, terminalInstance: UUID?) async throws(ConnectionError) {
    instances.append(terminalInstance)
    calls.append(.sendNow(sessionId))
    try failIfNeeded()
  }

  func liveDraft(_ draft: LiveDraft, sessionId: String) async throws(ConnectionError) {
    calls.append(.live(draft, sessionId))
    if !liveErrors.isEmpty {
      throw liveErrors.removeFirst()
    }
  }

  func submitLiveDraft(
    _ draft: LiveDraft, typed: Bool, interrupt: Bool, sessionId: String
  ) async throws(ConnectionError) {
    calls.append(.submitLive(draft, typed: typed, interrupt: interrupt, sessionId))
    try failIfNeeded()
  }

  func refresh() async {
    calls.append(.refresh)
  }

  func reconnect() async {
    calls.append(.reconnect)
  }

  func readSubagent(sessionId: String, subagentId: String) async throws(ConnectionError) {
    calls.append(.readSubagent(sessionId, subagentId))
    try failIfNeeded()
  }

  /// Attachments (TAM-25): records the upload and answers with a path under a fake attachments folder.
  func uploadAttachment(name: String, data: Data, sessionId: String) async throws(ConnectionError)
    -> StoredAttachment
  {
    calls.append(.upload(name, data.count, sessionId))
    uploadedBytes.append(data)
    beforeUpload?(name)
    try failIfNeeded()
    return StoredAttachment(
      requestId: "r", sessionId: sessionId, uploadId: "u", name: name, path: "/host/attachments/\(name)",
      byteCount: data.count, kind: .image, contentType: "image/jpeg"
    )
  }

  /// Answers for repository saves, in order; a save without one succeeds.
  var storeErrors: [ConnectionError] = []

  func storeAttachmentInRepository(
    storedName _: String, path: String, target: RepositoryAttachmentTarget, operationId: String, sessionId: String
  ) async throws(ConnectionError) -> StoredAttachment {
    calls.append(.store(path, target.folder, operationId))
    if !storeErrors.isEmpty {
      throw storeErrors.removeFirst()
    }
    return StoredAttachment(
      requestId: "r", sessionId: sessionId, uploadId: "u", name: (path as NSString).lastPathComponent,
      path: target.folder + "/" + path, byteCount: 1, kind: .image, contentType: "image/png"
    )
  }

  private func failIfNeeded() throws(ConnectionError) {
    if let error = nextError {
      nextError = nil
      throw error
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct SessionDetailModelTests {
  static let permission = PermissionRequest(
    id: "p1", kind: .toolUse, tool: "Bash", summary: "Run tests", detail: "npm test", evidenceComplete: true,
    askedAt: Date()
  )
  static let question = PermissionRequest(
    id: "q1", kind: .question, tool: "AskUserQuestion", summary: "Which?", detail: "Which one?",
    choices: ["A", "B"], evidenceComplete: true, askedAt: Date()
  )

  func make(
    capabilities: SessionCapabilities = [.sendText, .sendKeys, .answerPermission, .readTranscript],
    permission: PermissionRequest? = permission,
    state: SessionState? = nil,
    live: Bool = true,
    draftStore: ComposerDraftStore? = nil
  ) -> (SessionDetailModel, FakeHostClient) {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [
      SessionSummary(
        id: "s1", title: "Session", agent: "claude", source: "zmx", cwd: nil,
        state: state ?? (permission == nil ? .idle : .needsYou(reason: .permission)), statusSource: .hook,
        updatedAt: Date(),
        capabilities: capabilities, pendingPermission: permission
      ),
    ]))
    store.setConnection(live ? .live : .reconnecting(since: Date(), attempt: 1))
    let client = FakeHostClient()
    return (SessionDetailModel(sessionId: "s1", store: store, client: client, draftStore: draftStore), client)
  }

  @Test func sendsExactlyWhatWasTypedThenClearsTheDraft() async {
    let (model, client) = make(permission: nil)
    model.draft = "  fix it\nplease  "
    #expect(model.outgoingText == "  fix it\nplease  ")
    await model.send()
    #expect(client.calls == [.text("  fix it\nplease  ", "s1")])
    #expect(model.draft.isEmpty)
    #expect(model.transcript.map(\.text) == ["  fix it\nplease  "])
  }

  @Test func cannotSendBlankTextOrWhileOfflineOrWithoutCapability() async {
    let (blank, blankClient) = make(permission: nil)
    blank.draft = "  \n "
    #expect(!blank.canSend)
    await blank.send()
    #expect(blankClient.calls.isEmpty)

    let (offline, _) = make(permission: nil, live: false)
    offline.draft = "hi"
    #expect(!offline.canSend)

    let (readOnly, _) = make(capabilities: [.readTranscript], permission: nil)
    readOnly.draft = "hi"
    #expect(!readOnly.canCompose)
    #expect(!readOnly.canSend)
    #expect(!readOnly.showsQuickKeys)
  }

  @Test(arguments: ["Answer in Orca.", "Answer in the terminal."])
  func unmatchedApprovalShowsWhereToAnswer(_ hint: String) throws {
    let (model, _) = make(capabilities: [], permission: nil)
    var session = try #require(model.session)
    session.source = "hook"
    session.preview = hint
    model.store.apply(.sessionUpdated(seq: 2, session: session))
    #expect(model.readOnlyHint == hint)
    #expect(!model.canAnswer && !model.canCompose)
  }

  @Test func failedSendKeepsTheTextInItsBubbleAndExplains() async {
    let (model, client) = make(permission: nil)
    client.nextError = .notConnected
    model.draft = "important"
    await model.send()
    #expect(model.outbox.first?.draft == "important" && model.outbox.first?.canRetry == true)
    #expect(model.undecidedMessage?.receiptRefusal == ConnectionError.notConnected.message)
    #expect(model.draft.isEmpty && model.errorMessage == nil, "the bubble is the one place that says so")
  }

  @Test func aPendingQuestionKeepsTheDraftAndRejectsComposerInput() async {
    let (model, client) = make(permission: Self.question)
    model.draft = "A draft for later"
    model.editDraft("Ordinary input")
    await model.send()
    #expect(model.draft == "A draft for later" && !model.canCompose && client.calls.isEmpty)
  }

  @Test func aRefusedAnswerKeepsItsDraftUntilTheRequestChanges() async throws {
    var request = Self.question
    request.question = .init(header: "Plan", text: "When?", descriptions: ["Now", "Later"])
    let (model, client) = make(permission: request)
    let draft = " tomorrow "
    model.setQuestionDraft(draft, for: request.id)
    client.nextError = .server(WireError(code: .refused, message: "Not delivered"))
    await model.submitCustomAnswer(draft, for: request)
    #expect(client.calls == [.answer(request.id, .customAnswer(draft), "s1")])
    #expect(model.questionDraft(for: request.id) == draft)
    var row = try #require(model.session)
    request.id = "replacement"
    row.pendingPermission = request
    model.store.apply(.sessionUpdated(seq: 2, session: row))
    #expect(model.questionDraft(for: request.id).isEmpty)
  }

  @Test func quickKeysGoToTheSession() async {
    let (model, client) = make(permission: nil)
    await model.sendKey(.escape)
    #expect(client.calls == [.key(.escape, "s1")])
  }

  @Test func subscribesOnAppearAndUnsubscribesOnDisappear() async {
    let (model, client) = make()
    await model.appear()
    await model.disappear()
    #expect(client.calls == [.subscribe("s1"), .unsubscribe("s1")])
  }
}
