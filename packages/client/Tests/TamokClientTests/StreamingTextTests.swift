import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// The screen fallback for streaming reply text (TAM-44): the last text block on the agent's screen, joined
/// back from the terminal's hard wraps. Fixtures: `Fixtures/screens/` holds screens of throwaway Claude Code
/// 2.1.332 and Codex 0.169.0 sessions run against a loopback mock API (real rendering, invented text), and
/// scrubbed screens of real sessions (every non-UI word replaced by x's of the same length).
@Suite(.timeLimit(.minutes(5)))
struct ScreenReplyTextTests {
  static let firstRow = "Here is a short plan for the parser. First, read the screen from the bottom up and find "
    + "the last block that starts"
  static let firstParagraph = firstRow + " with the agent's bullet, skipping tool calls and their indented results. "
    + "Second, join the lines that the terminal wrapped at its width back into one paragraph, but keep real "
    + "paragraph breaks."
  static let secondParagraph = "Third, stop at the prompt box so the input area never leaks into the reply. That is "
    + "all it needs; the final transcript message replaces the streamed text once the turn ends."

  static func screen(_ name: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appending(path: "Fixtures/screens/\(name)")
    return try String(contentsOf: url, encoding: .utf8)
  }

  static func reply(_ name: String, agent: String) throws -> ScreenReplyText? {
    try ScreenReplyText(vt: screen(name), agent: agent)
  }

  @Test func claudeStreamsRowByRowAndTheWrapsAreJoined() throws {
    let first = try Self.reply("claude-2.1.332-streaming-first-row.txt", agent: "claude")
    #expect(first?.text == Self.firstRow)
    let wrapped = try Self.reply("claude-2.1.332-streaming-wrapped.txt", agent: "claude")
    #expect(wrapped?.text.hasPrefix("Here is a short plan") == true)
    #expect(wrapped?.text.hasSuffix("starts with the agent's bullet, skipping tool calls and their indented results. "
        + "Second, join the lines that the terminal") == true)
    #expect(wrapped?.text.contains("\n") == false)
    #expect(wrapped?.truncated == false)
  }

  @Test func claudeParagraphBreaksStayAndTheStatusLinesGo() throws {
    let streaming = try Self.reply("claude-2.1.332-streaming-paragraphs.txt", agent: "claude")
    #expect(streaming?.text == Self.firstParagraph + "\n\nThird, stop at the prompt box so the input area never leaks "
      + "into the reply. That is all it needs; the final transcript")
    let finished = try Self.reply("claude-2.1.332-finished.txt", agent: "claude")
    #expect(finished?.text == Self.firstParagraph + "\n\n" + Self.secondParagraph)
  }

  @Test func codexStreamsMidRowAndItsTurnFooterIsNotText() throws {
    let streaming = try Self.reply("codex-0.169.0-streaming.txt", agent: "codex")
    #expect(streaming?.text == Self.firstRow + " with the agent's bullet, skipping tool calls and their indented "
      + "results. Second, join the lines that")
    let finished = try Self.reply("codex-0.169.0-finished.txt", agent: "codex")
    #expect(finished?.text == Self.firstParagraph + "\n\n" + Self.secondParagraph)
    // The second turn's reply, not the first one above it.
    let second = try Self.reply("codex-0.169.0-second-turn.txt", agent: "codex")
    #expect(second?.text.hasSuffix("keep real paragraph breaks.\nThird, stop at the prompt") == true)
  }

  @Test func listItemsKeepTheirLinesAndTheirWrapsJoin() throws {
    let reply = try #require(try Self.reply("claude-real-numbered-list.txt", agent: "claude"))
    let lines = reply.text.components(separatedBy: "\n")
    #expect(lines.count == 9)
    #expect(lines[0] == "Xxx xxxxxxxxx xxxxx xxxxxxxxxxx:")
    #expect(lines[1].isEmpty && lines[7].isEmpty)
    #expect((1 ... 5).allSatisfy { lines[$0 + 1].hasPrefix("\($0). ") })
    // Item 1 was wrapped over two rows of a 120-column screen; joined, it is longer than one row.
    #expect(lines[2].count > 120)
    #expect(lines[8].hasPrefix("Si «ja»"))
  }

  /// Negatives: nothing that is not the agent's reply text may become streaming text.
  @Test func toolBlocksDialogsNoticesAndAnEmptyBulletGiveNothing() throws {
    let claude = [
      "claude-2.1.332-waiting-for-text.txt", // "⏺" with no text yet, under the spinner
      "claude-2.1.332-tool-in-reply.txt", // a tool call ("⎿ $ curl …") drawn inside the reply block
      "claude-2.1.332-permission-dialog.txt", // a dialog below the tool call
      "claude-real-agent-notices.txt", // "⏺ Agent "…" is working on its own …" notices
      "claude-real-compacted-notice.txt", // "⏺ Compacted while idle …"
    ]
    for name in claude {
      #expect(try Self.reply(name, agent: "claude") == nil, "\(name)")
    }
    // Codex at work after tool calls ("• Ran …", "└ …"), with its "• Working (…)" status line.
    #expect(try Self.reply("codex-real-working-after-tools.txt", agent: "codex") == nil)
    // Another agent's layout, or an unknown agent, is never parsed.
    #expect(try Self.reply("claude-2.1.332-finished.txt", agent: "codex") == nil)
    #expect(try Self.reply("claude-2.1.332-finished.txt", agent: "shell") == nil)
    #expect(ScreenReplyText(vt: "", agent: "claude") == nil)
  }

  @Test func aReplyWhoseStartScrolledAwayIsMarkedTruncated() {
    let rows = (1 ... 6).map { "  continuation row \($0) of a long reply that started above the top of the screen" }
    let vt = (rows + ["", String(repeating: "─", count: 90), "❯", String(repeating: "─", count: 90)])
      .joined(separator: "\n")
    let reply = ScreenReplyText(vt: vt, agent: "claude")
    #expect(reply?.truncated == true)
    #expect(reply?.text.hasPrefix("continuation row 1") == true)
  }

  @Test func capsTheTextAndKeepsTheEnd() {
    let long = (1 ... 300).map { "  paragraph \($0) " + String(repeating: "y", count: 60) + "\n" }
      .joined(separator: "\n")
    let vt = "⏺ start\n" + long + "\n" + String(repeating: "─", count: 90) + "\n❯\n" + String(repeating: "─", count: 90)
    let reply = ScreenReplyText(vt: vt, agent: "claude")
    #expect((reply?.text.count ?? 0) <= ScreenReplyText.maxCharacters)
    #expect(reply?.truncated == true)
    #expect(reply?.text.hasSuffix("paragraph 300 " + String(repeating: "y", count: 60)) == true)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct HostStoreStreamingTextTests {
  @Test func keepsTheLatestTextPerSessionAndAnEmptyTextClearsIt() {
    let store = HostStore()
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    store.apply(.streamingText(StreamingText(
      sessionId: "s", text: "Partial", source: .hook, complete: false, truncated: false, updatedAt: date
    )))
    #expect(store.streamingTexts["s"]?.text == "Partial")
    store.apply(.streamingText(StreamingText(
      sessionId: "s", text: "", source: .hook, complete: true, truncated: false, updatedAt: date
    )))
    #expect(store.streamingTexts["s"] == nil)
  }

  @Test func evictsStreamingTextsOnSessionRemovedSnapshotAndReset() {
    let store = HostStore()
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let session1 = SessionSummary(
      id: "s1", title: "One", agent: "claude", source: "zmx", cwd: nil, state: .working,
      statusSource: .hook, updatedAt: date, capabilities: []
    )
    let session2 = SessionSummary(
      id: "s2", title: "Two", agent: "codex", source: "zmx", cwd: nil, state: .working,
      statusSource: .hook, updatedAt: date, capabilities: []
    )
    store.apply(.snapshot(seq: 1, sessions: [session1, session2]), at: date)
    for id in ["s1", "s2", "s3"] {
      store.apply(.streamingText(StreamingText(
        sessionId: id, text: "Draft \(id)", source: .hook, complete: false, truncated: false, updatedAt: date
      )), at: date)
    }

    store.apply(.sessionRemoved(seq: 2, id: "s1"), at: date)
    #expect(store.streamingTexts["s1"] == nil)
    #expect(store.streamingTexts["s2"]?.text == "Draft s2")

    store.apply(.snapshot(seq: 3, sessions: [session2]), at: date)
    #expect(store.streamingTexts["s3"] == nil)
    #expect(store.streamingTexts["s2"]?.text == "Draft s2")

    store.reset()
    #expect(store.streamingTexts.isEmpty)
  }

  @Test func lastUpdatedIgnoresPongAndSessionResources() {
    let store = HostStore()
    let t1 = Date(timeIntervalSince1970: 1_800_000_000)
    let t2 = t1.addingTimeInterval(5)
    let t3 = t1.addingTimeInterval(10)
    let t4 = t1.addingTimeInterval(15)
    let session = SessionSummary(
      id: "s1", title: "One", agent: "claude", source: "zmx", cwd: nil, state: .working,
      statusSource: .hook, updatedAt: t1, capabilities: []
    )

    store.apply(.snapshot(seq: 1, sessions: [session]), at: t1)
    #expect(store.lastUpdated == t1)

    store.apply(.pong(nonce: 1), at: t2)
    #expect(store.lastUpdated == t1)

    store.apply(.sessionResources(SessionResources(asOf: t3, sessions: [
      "s1": SessionResourceUsage(cpuPercent: 12.5, memoryBytes: 1024, processes: 1, unreadable: 0),
    ])), at: t3)
    #expect(store.lastUpdated == t1)

    store.apply(.sessionUpdated(seq: 2, session: session), at: t4)
    #expect(store.lastUpdated == t4)
  }
}

/// Which streaming text the live card shows (TAM-44): the host's hook text first, else the screen fallback, and
/// never text the transcript already holds.
@Suite(.timeLimit(.minutes(5)))
struct LiveReplyTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  func hook(_ text: String, complete: Bool = false) -> StreamingText {
    StreamingText(sessionId: "s", text: text, source: .hook, complete: complete, truncated: false, updatedAt: now)
  }

  @Test func prefersTheHookTextOverTheScreen() {
    let screen = ScreenReplyText(text: "from the screen", truncated: false)
    let live = LiveReply.pick(streaming: hook("from the hook"), screen: screen, transcript: [])
    #expect(live == LiveReply(text: "from the hook", truncated: false, source: .hook))
    #expect(LiveReply.pick(streaming: hook(""), screen: screen, transcript: [])?.source == .screen)
    #expect(LiveReply.pick(streaming: nil, screen: nil, transcript: []) == nil)
  }

  @Test func theFinalTranscriptMessageReplacesTheStreamedText() {
    let streamed = "Here is the plan.\n\nFirst, parse the screen."
    let older = TranscriptEntry(id: "1", role: .assistant, text: "Earlier answer")
    #expect(LiveReply.pick(streaming: hook(streamed, complete: true), screen: nil, transcript: [older]) != nil)
    // The same text with Markdown line breaks rendered differently still counts as the same message.
    let final = TranscriptEntry(id: "2", role: .assistant, text: "Here is the plan.\n\nFirst, parse the  screen.")
    #expect(LiveReply.pick(streaming: hook(streamed, complete: true), screen: nil, transcript: [older, final]) == nil)
    // A screen reply that the transcript already ends with is gone too.
    let screen = ScreenReplyText(text: "First, parse the screen.", truncated: true)
    #expect(LiveReply.pick(streaming: nil, screen: screen, transcript: [older, final]) == nil)
    // A user message after the final answer: a new turn, so the old answer does not hide new text.
    let user = TranscriptEntry(id: "3", role: .user, text: "Next?")
    let fresh = ScreenReplyText(text: "Next, the tests.", truncated: false)
    #expect(LiveReply.pick(streaming: nil, screen: fresh, transcript: [older, final, user])?.text == "Next, the tests.")
  }
}
