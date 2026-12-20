import AppKit
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceBroadcastTests {
  @Test func selectionAndConfirmationUseOnlyReviewedBroadcastFrames() async throws {
    let server = BroadcastWireFixture()
    let workspace = try await server.workspace()
    let host = try #require(workspace.hosts.first)
    defer { Task { await host.setConnected(false) } }
    let offers = WorkspaceBroadcast.offers(in: workspace)
    #expect(offers.map(\.id.sessionId) == ["one", "two"])
    let draft = WorkspaceBroadcast()
    for offer in offers {
      draft.select(offer, selected: true)
    }
    draft.select(offers[0], selected: false)
    #expect(draft.selected(from: offers) == [offers[1]])
    draft.select(offers[0], selected: true)
    draft.text = "Status?\nPlease verify."
    await draft.confirm(in: workspace, active: { true })
    #expect(server.writes.isEmpty)
    draft.compose(in: workspace)
    #expect(draft.recipients == offers)
    #expect(server.writes.isEmpty)
    await draft.confirm(in: workspace, active: { false })
    #expect(server.writes.isEmpty)
    server.onBroadcast = {
      #expect(draft.delivery[offers[0].id] == .sending)
      #expect(draft.delivery[offers[1].id] == .queued)
    }
    await draft.confirm(in: workspace, active: { true })
    await draft.confirm(in: workspace, active: { true })
    #expect(server.writes.count == 2)
    for (frame, row) in zip(server.writes, offers) {
      guard case let .broadcastText(_, id, revision, text) = frame else {
        Issue.record("Expected a broadcast frame")
        continue
      }
      #expect(id == row.id.sessionId && revision == row.revision && text == draft.text)
    }
    #expect(draft.delivery[offers[0].id] == .sent)
    #expect(draft.delivery[offers[1].id] == .failed("This agent refused the message."))
  }

  @Test func cancelAndLossOfForegroundDiscardUnsentRecipients() async throws {
    let server = BroadcastWireFixture()
    let workspace = try await server.workspace()
    let host = try #require(workspace.hosts.first)
    defer { Task { await host.setConnected(false) } }
    let offers = WorkspaceBroadcast.offers(in: workspace)
    let cancelled = WorkspaceBroadcast()
    cancelled.select(offers[0], selected: true)
    cancelled.compose(in: workspace)
    cancelled.text = "  "
    #expect(!cancelled.canSend)
    cancelled.text = "Continue"
    cancelled.dismiss()
    await cancelled.confirm(in: workspace, active: { true })
    #expect(server.writes.isEmpty)

    let draft = WorkspaceBroadcast()
    for offer in offers {
      draft.select(offer, selected: true)
    }
    draft.compose(in: workspace)
    draft.text = "Status?"
    server.onBroadcast = { draft.stopPending() }
    await draft.confirm(in: workspace, active: { true })
    #expect(server.writes.count == 1)
    #expect(draft.delivery[offers[0].id] == .sent)
    #expect(draft.delivery[offers[1].id] == .failed("Workspace left the foreground."))
  }

  @Test func changedOfferAndReconnectedHostCannotReceiveReviewedText() async throws {
    let server = BroadcastWireFixture()
    let workspace = try await server.workspace()
    let host = try #require(workspace.hosts.first)
    defer { Task { await host.setConnected(false) } }
    let offers = WorkspaceBroadcast.offers(in: workspace)
    let row = try #require(offers.first)
    for reconnect in [false, true] {
      let draft = WorkspaceBroadcast()
      draft.select(row, selected: true)
      draft.compose(in: workspace)
      draft.text = "Continue"
      if reconnect {
        await host.setConnected(false)
        await host.setConnected(true)
        try await server.waitForOffers(in: workspace)
      } else {
        var session = try #require(host.store.sessions[row.id.sessionId])
        session.state = .needsYou(reason: .permission)
        host.store.apply(.sessionUpdated(seq: 2, session: session))
      }
      await draft.confirm(in: workspace, active: { true })
      #expect(draft.delivery[row.id] == .failed("Session changed or disconnected."))
      #expect(server.writes.isEmpty)
      host.store.apply(.snapshot(seq: 3, sessions: server.sessions))
    }
  }

  @Test func accessibleComposerConfirmSendsOnlyTheCheckedSession() async throws {
    let server = BroadcastWireFixture()
    let workspace = try await server.workspace()
    let host = try #require(workspace.hosts.first)
    defer { Task { await host.setConnected(false) } }
    let row = try #require(WorkspaceBroadcast.offers(in: workspace).first)
    let draft = WorkspaceBroadcast()
    let ui = MenuFixture(workspace: workspace, accessible: true)
    defer { ui.window.contentView = nil; ui.window.close() }
    let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    let previous = NSApp.accessibilityAttributeValue(enhanced) as? Bool ?? false
    NSApp.accessibilitySetValue(true, forAttribute: enhanced)
    defer { NSApp.accessibilitySetValue(previous, forAttribute: enhanced) }
    var opened = false
    ui.window.contentView = NSHostingView(rootView: BroadcastSelection(
      workspace: workspace, draft: draft, close: {}, showComposer: { opened = true }
    ).environment(\.accessibilityEnabled, true))
    try await ui.eventually {
      ui.element("broadcast.select." + row.id.text)?.accessibilityPerformPress?() == true
    }
    #expect(draft.selected(from: WorkspaceBroadcast.offers(in: workspace)) == [row])
    #expect(ui.element("broadcast.select.this-host/shell") == nil)
    #expect(server.writes.isEmpty)
    // Host the sheet offscreen too. Exercise the production confirmation control without activating a desktop window.
    try await ui.eventually { ui.element("broadcast.compose")?.accessibilityPerformPress?() == true }
    #expect(opened && draft.recipients == [row])
    draft.text = "Status?"
    ui.window.contentView = NSHostingView(rootView: BroadcastComposer(
      workspace: workspace,
      draft: draft,
      active: { true }
    )
    .environment(\.accessibilityEnabled, true))
    #expect(server.writes.isEmpty)
    try await ui.eventually { ui.element("broadcast.confirm")?.accessibilityPerformPress?() == true }
    try await ui.eventually { draft.phase == .finished }
    #expect(draft.delivery == [row.id: .sent] && server.writes.count == 1)
    try await checkSpokenResult(row, in: ui)
  }

  private func checkSpokenResult(_ row: WorkspaceBroadcastRecipient, in ui: MenuFixture) async throws {
    // AppKit exposes static text through AXValue and a labelled container through AXLabel.
    let expected = "\(row.title), \(row.address), Sent"
    var observed = Set<String>()
    let deadline = ContinuousClock.now + Readiness.deadline
    while ContinuousClock.now < deadline {
      if ui.element({ node in
        guard node.accessibilityIdentifier?() == "broadcast.recipient." + row.id.text,
              let element = node as? NSObject else { return false }
        for attribute in ["accessibilityLabel", "accessibilityValue"]
          where element.responds(to: NSSelectorFromString(attribute))
        {
          if let value = element.value(forKey: attribute) as? String {
            observed.insert(value)
            if value == expected {
              return true
            }
          }
        }
        return false
      }) != nil {
        return
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("Expected the recipient and its delivery result in VoiceOver. Observed \(observed).")
  }
}

private final class BroadcastWireFixture {
  let sessions: [SessionSummary] = ["one", "two", "shell"].map { id in
    var row = SessionSummary(
      id: id, title: id, agent: id == "shell" ? "shell" : "codex", source: "fixture", cwd: nil,
      state: .idle, statusSource: .hook, updatedAt: Date(), capabilities: [.sendText]
    )
    if id != "shell" {
      row.broadcastRevision = UUID()
    }
    return row
  }

  var writes: [ClientFrame] = []
  var onBroadcast: (() -> Void)?

  func workspace() async throws -> Workspace {
    let records = try OneRecord(endpoint: HostEndpoint(userInput: "http://127.0.0.1"))
    let workspace = Workspace(makeTransport: { _, _ in Transport(server: self) }, records: records)
    await workspace.start(restoring: nil)
    try await waitForOffers(in: workspace)
    return workspace
  }

  func waitForOffers(in workspace: Workspace) async throws {
    let deadline = ContinuousClock.now + Readiness.deadline
    while WorkspaceBroadcast.offers(in: workspace).count != 2, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(WorkspaceBroadcast.offers(in: workspace).count == 2)
  }

  func respond(_ frame: ClientFrame, to queue: FrameQueue<ServerFrame>) async {
    switch frame {
    case .hello: await queue.push(.snapshot(seq: 1, sessions: sessions))
    case let .ping(nonce): await queue.push(.pong(nonce: nonce))
    case let .broadcastText(id, session, _, _):
      writes.append(frame)
      onBroadcast?()
      onBroadcast = nil
      let error = session == "two" ? WireError(code: .refused, message: "This agent refused the message.") : nil
      await queue.push(.writeResult(requestId: id, error: error))
    default: Issue.record("Unexpected frame sent by Workspace")
    }
  }

  private nonisolated struct Transport: HostTransport {
    let server: BroadcastWireFixture
    let queue = FrameQueue<ServerFrame>()
    func connect() async throws(ConnectionError) {}
    func close() async {
      await queue.close()
    }

    func receive() async throws(ConnectionError) -> ServerFrame {
      guard let frame = await queue.next() else { throw .closed }
      return frame
    }

    func send(_ frame: ClientFrame) async throws(ConnectionError) {
      await server.respond(frame, to: queue)
    }
  }
}
