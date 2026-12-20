import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

extension HostHookAndAuthTests {
  @Test(arguments: ["enable external sharing", "keep external sharing disabled"])
  func aFinalEditHunkMustBeLoadedBeforeAllow(finalHunk: String) async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.addIdentifiedSession("abc123")
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()

    let body = try largeEdit(finalHunk: finalHunk)
    let held = Task {
      try await host.post("/hooks/claude/permission-request", body: body, headers: ["X-Tamok-Zmx-Session": "auth"])
    }
    let session = try await client.receive { frame in
      frame.updatedSession.flatMap { $0.pendingPermission?.tool == "MultiEdit" ? $0 : nil }
    }
    let request = try #require(session.pendingPermission)
    #expect(request.evidenceComplete == false)
    #expect(request.detail.utf8.count <= WireLimits.maxTextCharacters && !request.detail.contains(finalHunk))
    try await client.send(.answerPermission(
      requestId: "allow",
      sessionId: session.id,
      permissionId: request.id,
      decision: .allow
    ))
    let refusal = try #require(try await client.receive { $0.writeResult("allow") })
    #expect(refusal.code == .refused)
    #expect(await host.runtime.broker.owns(permissionID: request.id))
    let manifest = try #require(request.pages)
    let reviewedID = manifest.reviewedID(request.id)
    try await client.send(.answerPermission(
      requestId: "skipped",
      sessionId: session.id,
      permissionId: reviewedID,
      decision: .allow
    ))
    let skipped = try #require(try await client.receive { $0.writeResult("skipped") })
    #expect(skipped.code == .stalePrompt)
    try await client.readEvidence(request, in: session.id, manifest: manifest, finalHunk: finalHunk)
    try await client.send(.answerPermission(
      requestId: "reviewed",
      sessionId: session.id,
      permissionId: reviewedID,
      decision: .allow
    ))
    #expect(try await client.receive { $0.writeResult("reviewed") } == .some(nil))
    let (result, _) = try await held.value
    #expect(try JSONDecoder()
      .decode(JSONValue.self, from: result)["hookSpecificOutput"]?["decision"]?["behavior"] == .string("allow"))
  }

  @Test func loadingAllScreenEvidenceNeverAuthorizesAStandingChoice() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await settingsClient(host)
    defer { client.close() }
    let screen = try Fixture.text("synthetic/screens/codex-approval.txt")
      .replacingOccurrences(of: "cargo test -p core", with: String(repeating: "option ", count: 3000))
    let row = FixtureDemo.auth(source: "fixture", now: Date()).session
    await host.fixture.add(row, screen: screen)
    let card = try await client.receive { $0.updatedSession?.pendingPermission.flatMap { $0.pages == nil ? nil : $0 } }
    let manifest = try #require(card.pages)
    try await client.send(.readApprovalPage(
      requestId: "page", sessionId: "fixture:auth", permissionId: card.id, digest: manifest.digest, offset: 0
    ))
    let page: Data = try await client.receive {
      if case let .approvalPage("page", data) = $0 {
        return data
      }
      return nil
    }
    #expect(ApprovalEvidence(page) == manifest)
    #expect(try await client.receive { $0.writeResult("page") } == .some(nil))
    let standing = try #require(card.choices.first { $0.contains("don't ask again") })
    try await client.send(.answerPermission(
      requestId: "standing", sessionId: "fixture:auth", permissionId: manifest.reviewedID(card.id),
      decision: .answer(standing)
    ))
    let refusal = try #require(try await client.receive { $0.writeResult("standing") })
    #expect(refusal.code == .refused)
    #expect(await host.fixture.recordedInput.isEmpty)
  }

  @Test func terminalReturnCannotConfirmEitherAnIncompleteOrAReplacementDialog() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await settingsClient(host)
    defer { client.close() }
    let session = FixtureDemo.auth(source: "fixture", now: Date()).session
    let server = host.runtime.server
    let window = UUID(), connection = UUID()
    let selection = TerminalSelection(window: window, pane: UUID(), session: "fixture:auth", instance: UUID())
    await server.terminalOwners.open(device: "paired", connection: connection, window: window)
    await server.terminalOwners.observe(connection: connection, session: selection.session, enabled: true)
    let lease = try await server.terminalOwners.take(selection, device: "paired")
    let terminal = TerminalOwnerTests.Counter()
    let screen = try Fixture.text("synthetic/screens/codex-approval.txt")
    for command in ["clipped …", "replacement command"] {
      let display = screen.replacingOccurrences(of: "cargo test -p core", with: command)
      await host.fixture.add(session, screen: display)
      _ = try await client
        .receive { $0.updatedSession?.pendingPermission.flatMap { $0.summary.contains(command) ? $0 : nil } }
      try await client.send(.sendKey(requestId: "return", sessionId: "fixture:auth", key: .enter))
      let refusal = try #require(try await client.receive { $0.writeResult("return") })
      #expect(refusal.code == .refused && refusal.noSessionInput == true)
      await #expect(throws: WireError.self) {
        try await server.terminalTurn(
          lease,
          input: Data([13]),
          device: "paired",
          session: selection.session,
          terminal: terminal
        )
      }
      try await server.terminalTurn(
        lease,
        input: Data(),
        device: "paired",
        session: selection.session,
        terminal: terminal
      )
    }
    #expect(terminal.count.withLock { $0 } == 0)
    #expect(await host.fixture.recordedInput.isEmpty)
  }

  @Test func permissionStatusAloneBlocksAllRawInputAndAllowsInspection() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    var row = FixtureDemo.auth(source: "fixture", now: Date()).session
    row.state = .needsYou(reason: .permission)
    row.pendingPermission = nil
    row.terminalInstance = UUID()
    row.capabilities.formUnion([.readScreen, .sendText, .sendKeys, .liveDraft])
    await host.fixture.add(row)
    await host.runtime.registry.refreshAfterWrite(sourceID: "fixture")
    let (client, _) = try await settingsClient(host)
    defer { client.close() }
    let id = "fixture:auth"
    let summary = try #require(await host.runtime.registry.session(id))
    #expect(summary.isPermissionPending && summary.pendingPermission == nil)
    let instance = try #require(summary.terminalInstance)
    let draft = LiveDraft(id: UUID(), instance: instance, seq: 1, text: "1")
    let frames: [(String, ClientFrame)] = [
      ("return", .sendKey(requestId: "return", sessionId: id, key: .enter)),
      ("digit", .sendKey(requestId: "digit", sessionId: id, key: .one)),
      ("paste", .paste(requestId: "paste", sessionId: id, text: "1")),
      ("text", .sendText(requestId: "text", sessionId: id, text: "1")),
      ("edit", .liveDraft(requestId: "edit", sessionId: id, draft: draft)),
      ("submit", .submitLiveDraft(requestId: "submit", sessionId: id, draft: draft, typed: false, interrupt: false)),
    ]
    for (request, frame) in frames {
      try await client.send(frame)
      let error = try #require(try await client.receive { $0.writeResult(request) })
      #expect(error.code == .refused && error.noSessionInput == true)
    }

    let server = host.runtime.server
    let window = UUID(), connection = UUID()
    let selection = TerminalSelection(window: window, pane: UUID(), session: id, instance: instance)
    await server.terminalOwners.open(device: "paired", connection: connection, window: window)
    await server.terminalOwners.observe(connection: connection, session: id, enabled: true)
    let lease = try await server.terminalOwners.take(selection, device: "paired")
    let terminal = TerminalOwnerTests.Counter()
    await #expect(throws: WireError.self) {
      try await server.terminalTurn(lease, input: Data([13]), device: "paired", session: id, terminal: terminal)
    }
    try await server.terminalTurn(lease, input: Data(), device: "paired", session: id, terminal: terminal)
    #expect(terminal.count.withLock { $0 } == 0)
    #expect(await host.fixture.recordedInput.isEmpty)
  }

  @Test func aPermissionWaitPublishedAfterTheScreenReadStopsThePeerWrite() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let check = TerminalInputCheck(registry: registry, session: "fixture:auth")
    try await check.check(adapterReadsScreen: false)
    let terminal = TerminalOwnerTests.Counter()
    var row = FixtureDemo.auth(source: "fixture", now: Date()).session
    row.state = .needsYou(reason: .permission)
    await host.fixture.add(row)
    await registry.refreshAfterWrite(sourceID: "fixture")
    TerminalInputCheck.$current.withValue(check) {
      #expect(throws: TerminalInputCheck.unavailable) {
        try TerminalInputCheck.write(Data([13]), to: terminal)
      }
    }
    #expect(terminal.count.withLock { $0 } == 0)
  }

  @Test(arguments: [true, false])
  func incompleteHookTimeoutKeepsTerminalInputBlocked(hasScreenCard: Bool) async throws {
    let clock = LifecycleClock()
    let timeout = Duration.seconds(2)
    let host = try await TestHost.start(hookTimeout: timeout, clock: clock)
    defer { Task { await host.stop() } }
    let screen = hasScreenCard ? try Fixture.text("synthetic/screens/claude-permission-boxed.txt") : nil
    var row = FixtureDemo.auth(source: "fixture", now: Date()).session
    row.agentSessionID = "abc123"
    await host.fixture.add(row, screen: screen)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()

    let hook: JSONValue = .object([
      "session_id": .string("abc123"), "tool_name": .string("Bash"), "tool_input": .object([
        "command": .string(
          "npm test -- checkout.spec.ts" + String(repeating: " ", count: WireLimits.maxTextCharacters) +
            "&& npm publish"
        ),
      ]),
    ])
    let body = try JSONEncoder().encode(hook)
    let held = Task {
      try await host.post("/hooks/claude/permission-request", body: body, headers: ["X-Tamok-Zmx-Session": "auth"])
    }
    let pending = try await client.receive { frame in
      frame.updatedSession?.pendingPermission.flatMap { $0.tool == "Bash" ? $0 : nil }
    }
    #expect(pending.requiresMacReview)
    try await eventually { clock.sleepers(dueIn: timeout) == 1 }
    clock.advance(by: timeout)
    #expect(try await held.value.0.isEmpty)
    if !hasScreenCard {
      try await verifyCardlessTimeout(host: host, client: client, session: row)
      return
    }
    let card = try await client.receive { frame in
      frame.updatedSession?.pendingPermission.flatMap { $0.tool == ScreenDialog.toolName ? $0 : nil }
    }
    #expect(card.evidenceComplete == false && card.refusalChoice == card.choices.last)
    for choice in card.choices.dropLast() {
      let refusal = try #require(try await client.answerScreen(card, choice: choice))
      #expect(refusal.code == .refused)
    }
    #expect(await host.fixture.recordedInput.isEmpty)
    let decline = try #require(card.refusalChoice)
    #expect(try await client.answerScreen(card, choice: decline) == nil)
    #expect(await host.fixture.recordedInput.flatMap(\.terminal) == ["3"])
  }

  private func verifyCardlessTimeout(host: TestHost, client: WSClient, session: SessionSummary) async throws {
    var row = session
    // A fresh discovery timestamp on the same process does not resolve the native prompt.
    row.updatedAt = Date()
    await host.fixture.add(row)
    await host.runtime.registry.refreshAfterWrite(sourceID: "fixture")
    let refreshed = try #require(await host.runtime.registry.session("fixture:auth"))
    #expect(refreshed.isPermissionPending && refreshed.pendingPermission == nil)
    // Age out the hook while this native session is still discovered.
    let registry = host.runtime.registry
    let oldWait = HookSignal(agentSessionID: "abc123", state: .needsYou(reason: .permission), at: .distantPast)
    await registry.record(oldWait)
    try await client.send(.sendKey(requestId: "return", sessionId: refreshed.id, key: .enter))
    let refusal = try #require(try await client.receive { $0.writeResult("return") })
    #expect(refusal.code == .refused && refusal.noSessionInput == true)
    #expect(await host.fixture.recordedInput.isEmpty)
    await registry.record(HookSignal(agentSessionID: "abc123", state: .working, at: Date()))
    try await registry.requireUnpromptedInput(refreshed.id)
  }

  @Test func incompleteScreenDialogCanBeApprovedOnlyAfterLiveScreenSubscriptionAndNeverStanding() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await settingsClient(host)
    defer { client.close() }
    let clippedScreen = """
    Do you want to proceed?
    ❯ 1. Yes
      2. Yes, and don't ask again for this command
      3. No
    tab to amend · esc to cancel
    """
    let row = FixtureDemo.auth(source: "fixture", now: Date()).session
    await host.fixture.add(row, screen: clippedScreen)
    let card = try await client
      .receive { $0.updatedSession?.pendingPermission.flatMap { $0.isScreenDialog ? $0 : nil } }
    #expect(card.evidenceComplete == false && card.requiresMacReview)
    // Without live-terminal review, Chat cannot approve an incomplete screen dialog.
    let chatRefusal = try #require(try await client.answerScreen(card, choice: "Yes"))
    #expect(chatRefusal.code == .refused)
    // Sending /screen without subscribing to the live terminal screen is also refused.
    let unsubRefusal = try #require(try await client.answerScreen(card, choice: "Yes", reviewedLiveTerminal: true))
    #expect(unsubRefusal.code == .refused)
    // Subscribe to the live terminal screen: standing choice stays refused, single-use Yes succeeds.
    try await client.send(.subscribe(sessionId: "fixture:auth", transcript: false, screen: true))
    _ = try await client.receive { frame -> ScreenSnapshot? in
      if case let .screen(snapshot) = frame, snapshot.sessionId == "fixture:auth" {
        return snapshot
      }
      return nil
    }
    let standingRefusal = try #require(try await client.answerScreen(
      card,
      choice: "Yes, and don't ask again for this command",
      reviewedLiveTerminal: true
    ))
    #expect(standingRefusal.code == .refused)
    #expect(await host.fixture.recordedInput.isEmpty)
    #expect(try await client.answerScreen(card, choice: "Yes", reviewedLiveTerminal: true) == nil)
    #expect(await host.fixture.recordedInput.flatMap(\.terminal) == ["1"])
  }
}

private extension WSClient {
  func readEvidence(
    _ request: PermissionRequest,
    in sessionID: String,
    manifest: ApprovalEvidence,
    finalHunk: String
  ) async throws {
    var bytes = Data()
    while bytes.count < manifest.byteCount {
      let id = UUID().uuidString
      try await send(.readApprovalPage(
        requestId: id,
        sessionId: sessionID,
        permissionId: request.id,
        digest: manifest.digest,
        offset: bytes.count
      ))
      let page: Data = try await receive { frame in
        if case let .approvalPage(reply, data) = frame, reply == id {
          return data
        }
        return nil
      }
      bytes.append(page)
      #expect(try await receive { $0.writeResult(id) } == .some(nil))
      if bytes.count < manifest.byteCount {
        try await send(.answerPermission(
          requestId: "partial",
          sessionId: sessionID,
          permissionId: manifest.reviewedID(request.id),
          decision: .allow
        ))
        let refused = try #require(try await receive { $0.writeResult("partial") })
        #expect(refused.code == .stalePrompt)
      }
    }
    #expect(bytes.count > ApprovalEvidence.pageBytes && ApprovalEvidence(bytes) == manifest)
    #expect(String(data: bytes, encoding: .utf8)?.contains("+ " + finalHunk) == true)
  }

  func answerScreen(
    _ card: PermissionRequest,
    choice: String,
    reviewedLiveTerminal: Bool = false
  ) async throws -> WireError? {
    let requestId = UUID().uuidString
    try await send(.answerPermission(
      requestId: requestId,
      sessionId: "fixture:auth",
      permissionId: reviewedLiveTerminal ? card.liveTerminalReviewedID : card.id,
      decision: .answer(choice)
    ))
    return try await receive { $0.writeResult(requestId) }
  }
}

private func largeEdit(finalHunk: String) throws -> Data {
  let prefix = String(repeating: "unchanged line\n", count: 1200)
  let hook: JSONValue = .object([
    "session_id": .string("abc123"), "tool_name": .string("MultiEdit"), "tool_input": .object([
      "file_path": .string("settings.txt"), "edits": .array([
        .object(["old_string": .string("placeholder"), "new_string": .string(prefix)]),
        .object(["old_string": .string("keep sharing off"), "new_string": .string(finalHunk)]),
      ]),
    ]),
  ])
  return try JSONEncoder().encode(hook)
}
