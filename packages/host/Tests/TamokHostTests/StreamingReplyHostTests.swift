import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Streaming reply text from Claude Code's `MessageDisplay` hook (TAM-44). The hook body shape was recorded from
/// a throwaway Claude Code 2.1.332 session (docs/versions/2026-11-28-claude-message-display-hook.md); the
/// fixture's ids and paths are invented.
@Suite(.timeLimit(.minutes(5)))
struct MessageDisplayHookTests {
  @Test func parsesTheBatchAndCountsAsWorking() throws {
    let event = try ClaudeHookEvent.parse(hookFixture("message-display"))
    guard case let .messageDisplay(batch) = event.kind else {
      Issue.record("expected a MessageDisplay batch")
      return
    }
    #expect(batch.messageID == "3368c7a1-0000-4000-8000-000000000003")
    #expect(batch.index == 0 && !batch.final)
    #expect(batch.delta.hasPrefix("Here is a short plan") && batch.delta.hasSuffix("results.\n"))
    #expect(event.state == .working)
    #expect(event.clears == .none)
    #expect(event.activity == .keep)
  }

  @Test func capsAHugeDeltaAndKeepsItsEnd() throws {
    let delta = String(repeating: "a", count: 100_000) + "END"
    let body = try JSONSerialization.data(withJSONObject: [
      "session_id": "s1", "hook_event_name": "MessageDisplay", "message_id": "m1", "index": 3, "final": true,
      "delta": delta,
    ])
    let event = try ClaudeHookEvent.parse(body)
    guard case let .messageDisplay(batch) = event.kind else {
      Issue.record("expected a MessageDisplay batch")
      return
    }
    #expect(batch.delta.count == StreamingText.maxCharacters)
    #expect(batch.delta.hasSuffix("END") && batch.final && batch.index == 3)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct StreamingReplyStoreTests {
  let start = Date(timeIntervalSince1970: 1_900_000_000)

  func batch(_ message: String, _ index: Int, _ delta: String, final: Bool = false) -> MessageDisplayBatch {
    MessageDisplayBatch(messageID: message, index: index, final: final, delta: delta)
  }

  @Test func joinsTheBatchesOfAMessageAndStartsOverForTheNext() {
    var store = StreamingReplyStore()
    store.add(batch("m1", 0, "First paragraph.\n"), agentSessionID: "a", at: start)
    store.add(batch("m1", 1, "\n"), agentSessionID: "a", at: start)
    store.add(batch("m1", 2, "Second, mid-li", final: true), agentSessionID: "a", at: start)
    let reply = store.reply(agentSessionID: "a", now: start)
    #expect(reply?.text == "First paragraph.\n\nSecond, mid-li")
    #expect(reply?.complete == true && reply?.truncated == false)
    store.add(batch("m2", 0, "Next message.\n"), agentSessionID: "a", at: start)
    #expect(store.reply(agentSessionID: "a", now: start)?.text == "Next message.")
    #expect(store.reply(agentSessionID: "a", now: start)?.complete == false)
  }

  @Test func aMissedFirstBatchMarksTheTextTruncated() {
    var store = StreamingReplyStore()
    store.add(batch("m1", 2, "late start\n"), agentSessionID: "a", at: start)
    #expect(store.reply(agentSessionID: "a", now: start)?.truncated == true)
  }

  @Test func capsTheTextAndForgetsOldReplies() {
    var store = StreamingReplyStore()
    for index in 0 ..< 200 {
      store.add(batch("m1", index, String(repeating: "x", count: 99) + "\n"), agentSessionID: "a", at: start)
    }
    let reply = store.reply(agentSessionID: "a", now: start)
    #expect((reply?.text.count ?? 0) <= StreamingText.maxCharacters && reply?.truncated == true)
    #expect(store.reply(agentSessionID: "a", now: start.addingTimeInterval(StreamingReplyStore.lifetime + 1)) == nil)
    store.clear(agentSessionID: "a")
    #expect(store.reply(agentSessionID: "a", now: start) == nil)
  }

  @Test func keepsAtMostSoManySessions() {
    var store = StreamingReplyStore()
    for index in 0 ..< (StreamingReplyStore.maxSessions + 10) {
      store.add(batch("m", 0, "x"), agentSessionID: "s\(index)", at: start.addingTimeInterval(Double(index)))
    }
    #expect(store.count == StreamingReplyStore.maxSessions)
    #expect(store.reply(agentSessionID: "s0", now: start) == nil)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct StreamingReplyRoutingTests {
  @Test func theHookTextReachesTheSessionThatTheHookMatched() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (data, response) = try await host.post("/hooks/claude/event", body: hookFixture("message-display"))
    #expect(response.statusCode == 200)
    #expect(data.isEmpty, "no displayContent: Claude Code shows its own text unchanged")
    let registry = host.runtime.registry
    try await eventually { await registry.streamingText(sessionID: "hook:abc123") != nil }
    let streaming = try #require(await registry.streamingText(sessionID: "hook:abc123"))
    #expect(streaming.source == .hook && streaming.sessionId == "hook:abc123")
    #expect(streaming.text.hasPrefix("Here is a short plan"))
    #expect(await registry.session("hook:abc123")?.state == .working)
    #expect(await registry.streamingText(sessionID: "fixture:none") == nil)
  }

  @Test func theSubscriptionSendsEachChangeAndAnEmptyTextWhenItGoes() async {
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    let outbox = Outbox()
    await registry.record(HookSignal(agentSessionID: "a1", state: .working, at: Date()))
    let task = Task {
      await SubscriptionStreams.streamingText(
        "hook:a1",
        registry: registry,
        outbox: outbox,
        interval: .milliseconds(10)
      )
    }
    defer { task.cancel() }
    await registry.recordStreaming(
      MessageDisplayBatch(messageID: "m", index: 0, final: false, delta: "One.\n"),
      agentSessionID: "a1",
      at: Date()
    )
    guard case let .streamingText(first) = await outbox.nextFrame() else {
      Issue.record("expected streaming text")
      return
    }
    #expect(first.text == "One.")
    await registry.clearStreaming(agentSessionID: "a1")
    guard case let .streamingText(cleared) = await outbox.nextFrame() else {
      Issue.record("expected a clearing frame")
      return
    }
    #expect(cleared.text.isEmpty)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct MessageDisplayInstallTests {
  @Test func theInstallerAddsMessageDisplayWithAShortTimeout() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "settings.json")
    let installer = ClaudeHookInstaller(
      settingsPath: file.path,
      executablePath: "/fixture/tamok-host",
      socketPath: "/fixture/h"
    )
    _ = try installer.install(now: Date())
    let settings = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    let hooks = try #require(settings["hooks"] as? [String: Any])
    let groups = try #require(hooks["MessageDisplay"] as? [[String: Any]])
    let handler = try #require((groups.first?["hooks"] as? [[String: Any]])?.first)
    #expect((handler["command"] as? String)?.contains("hook claude MessageDisplay --socket") == true)
    // Claude Code holds each batch until the hook returns; the host answers at once, and a dead host costs
    // at most this long before Claude Code shows its own text.
    #expect(handler["timeout"] as? Int == ClaudeHookInstaller.messageDisplayTimeout)
    #expect(ClaudeHookInstaller.messageDisplayTimeout <= 2)
  }
}
