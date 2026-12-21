import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// The live card's screen tail (TAM-16). Screens are synthetic, laid out like Claude Code 2.1 and Codex
/// 0.169 TUIs captured on 2026-11-28 (structure only; no real content).
@Suite(.timeLimit(.minutes(5)))
struct LiveScreenTailTests {
  static let esc = "\u{1B}["

  /// Claude Code while working: transcript, the activity line with a tip under it, the prompt between two
  /// rules, and the mode footer.
  static let claudeWorking = [
    "\(esc)2J\(esc)H",
    "⏺ Read(src/router.ts)",
    "  ⎿  Read 120 lines",
    "",
    "⏺ The redirect loop comes from the session check running twice. I'll move it into",
    "  one middleware and add a test that logs in and lands on /account.",
    "",
    "⏺ Update(src/middleware/auth.ts)",
    "  ⎿  Updated src/middleware/auth.ts with 12 additions and 3 removals",
    "",
    "\(esc)38;5;208m✻\(esc)0m Cogitating… (2m 3s · ↓ 1.2k tokens)",
    "  ⎿  Tip: Use /memory to edit what Claude remembers",
    "",
    String(repeating: "─", count: 100),
    "❯ ",
    String(repeating: "─", count: 100),
    "  ⏵⏵ accept edits on (shift+tab to cycle) · esc to interrupt",
  ].joined(separator: "\r\n")

  @Test func claudeScreenGivesTheLinesAboveThePromptAndTheActivity() {
    let tail = LiveScreenTail(vt: Self.claudeWorking)
    #expect(tail.activity == "Cogitating… (2m 3s · ↓ 1.2k tokens)")
    #expect(tail.lines == [
      "⏺ Read(src/router.ts)",
      "  ⎿  Read 120 lines",
      "⏺ The redirect loop comes from the session check running twice. I'll move it into",
      "  one middleware and add a test that logs in and lands on /account.",
      "⏺ Update(src/middleware/auth.ts)",
      "  ⎿  Updated src/middleware/auth.ts with 12 additions and 3 removals",
    ])
    #expect(!tail.lines.contains { $0.contains("❯") || $0.contains("⏵⏵") || $0.contains("Tip:") })
  }

  @Test func atMostTenLinesFromTheBottom() {
    let body = (1 ... 30).map { "line \($0)" }
    let vt = (body + ["", String(repeating: "─", count: 40), "❯ ", String(repeating: "─", count: 40)])
      .joined(separator: "\n")
    let tail = LiveScreenTail(vt: vt)
    #expect(tail.lines == (21 ... 30).map { "line \($0)" })
    #expect(LiveScreenTail(vt: vt, maxLines: 3).lines == ["line 28", "line 29", "line 30"])
  }

  @Test func codexWorkingLineIsTheActivityNotALine() {
    let vt = [
      "• Ran cargo test -p config",
      "  └ test result: ok. 41 passed",
      "",
      "• Working (12s • esc to interrupt)",
      "",
      "› Ask Codex to do anything",
    ].joined(separator: "\n")
    let tail = LiveScreenTail(vt: vt)
    #expect(tail.activity == "Working (12s • esc to interrupt)")
    #expect(tail.lines.first == "• Ran cargo test -p config")
    #expect(!tail.lines.contains { $0.hasPrefix("• Working") })
  }

  /// A prompt box far above the bottom (a numbered list in an answer, say) does not cut the tail.
  @Test func onlyRulesNearTheBottomCut() {
    let vt = (["╭" + String(repeating: "─", count: 30) + "╮"] + (1 ... 20).map { "row \($0)" }).joined(separator: "\n")
    #expect(LiveScreenTail(vt: vt).lines.last == "row 20")
  }

  @Test func untrustedScreenIsCappedAndStripped() {
    let long = String(repeating: "x", count: 5000)
    let vt = "\(Self.esc)31m\(long)\(Self.esc)0m\n\u{1B}]8;;https://evil.example\u{1B}\\link\u{1B}]8;;\u{1B}\\"
    let tail = LiveScreenTail(vt: vt)
    #expect(tail.lines.count == 2)
    #expect(tail.lines[0].count == LiveScreenTail.maxLineCharacters)
    #expect(tail.lines[1] == "link")
    #expect(LiveScreenTail(vt: "").lines.isEmpty)
    #expect(LiveScreenTail(vt: "").activity == nil)
  }

  @Test func demoScreenOfAWorkingSessionHasLinesAndActivity() {
    let session = SessionSummary(
      id: "s", title: "T", agent: "claude", source: "zmx", cwd: nil, state: .working, statusSource: .hook,
      updatedAt: Date(), capabilities: [.readScreen]
    )
    let transcript = [TranscriptEntry(id: "1", role: .assistant, text: "Reading the parser")]
    let vt = DemoScreen.render(session, transcript: transcript, live: ["Running cargo test…"])
    let tail = LiveScreenTail(vt: vt)
    #expect(tail.activity?.hasPrefix("Working…") == true)
    #expect(tail.lines.contains("● Reading the parser"))
    #expect(tail.lines.last == "  Running cargo test…")
  }
}

/// Follow the bottom (TAM-40): one `follow` state. The scroll view reports whether the
/// user drives the scroll (dragging or momentum after a drag) and how far the view is from the bottom.
@Suite(.timeLimit(.minutes(5)))
struct FollowBottomTests {
  @Test func startsFollowingAndSnapsOnEveryHeightChange() {
    let follow = FollowBottom()
    #expect(follow.isFollowing)
    #expect(follow.snapsOnHeightChange)
  }

  @Test func onlyAUserScrollUpTurnsItOff() {
    var follow = FollowBottom()
    // Content grew under a following view: not the user, still following.
    follow.scrolled(distanceFromBottom: 400)
    #expect(follow.isFollowing)
    follow.userScrolling(true)
    follow.scrolled(distanceFromBottom: 300)
    #expect(!follow.isFollowing)
    #expect(!follow.snapsOnHeightChange)
  }

  @Test func aUserScrollBackToTheBottomResumesIt() {
    var follow = FollowBottom()
    follow.userScrolling(true)
    follow.scrolled(distanceFromBottom: 500)
    #expect(!follow.isFollowing)
    follow.scrolled(distanceFromBottom: FollowBottom.nearBottom - 1)
    #expect(follow.isFollowing)
    // Rubber-banding past the bottom is still the bottom.
    follow.scrolled(distanceFromBottom: -30)
    #expect(follow.isFollowing)
  }

  @Test func layoutChangesAfterTheGestureKeepThePosition() {
    var follow = FollowBottom()
    follow.userScrolling(true)
    follow.scrolled(distanceFromBottom: 300)
    follow.userScrolling(false)
    #expect(!follow.isFollowing)
    // A new message makes the distance grow; that is not the user, nothing changes.
    follow.scrolled(distanceFromBottom: 900)
    #expect(!follow.isFollowing)
    // Nor does a layout pass that happens to land near the bottom.
    follow.scrolled(distanceFromBottom: 0)
    #expect(!follow.isFollowing)
  }

  @Test func sendingOpeningAndTheButtonResumeFollowing() {
    var follow = FollowBottom()
    follow.userScrolling(true)
    follow.scrolled(distanceFromBottom: 300)
    follow.resume()
    #expect(follow.isFollowing)
  }
}

/// The demo host reacts to the session view's writes like `tamok-host --fixtures` does.
@Suite(.timeLimit(.minutes(5)))
struct DemoSessionViewTests {
  func live(liveInterval: Duration = .seconds(60)) async -> (HostStore, HostConnection) {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(200), liveInterval: liveInterval)
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    _ = await eventually { store.connection == .live && !store.sessions.isEmpty }
    return (store, connection)
  }

  @Test func interruptAndSendStopsTheAgentThenDeliversTheText() async throws {
    let (store, connection) = await live()
    await connection.subscribe(sessionId: "demo-parser")
    #expect(await eventually { !store.transcript(for: "demo-parser").isEmpty })
    #expect(store.sessions["demo-parser"]?.state == .working)
    try await connection.interruptAndSend("Keep the old API", sessionId: "demo-parser")
    // The next reply may already be present when the client observes the interrupt and delivery.
    #expect(await eventually {
      store.transcript(for: "demo-parser").contains {
        $0.role == .assistant && $0.text == DemoScript.reply(to: "Keep the old API")
      }
    })
    let transcript = store.transcript(for: "demo-parser")
    #expect(zip(transcript, transcript.dropFirst()).contains { interruption, message in
      interruption.role == .system && interruption.text == "Interrupted by user"
        && message.role == .user && message.text == "Keep the old API"
    })
    await connection.stop()
  }

  @Test func pasteAndNewKeysAreAccepted() async throws {
    let (_, connection) = await live()
    try await connection.paste("~/notes.md", sessionId: "demo-notes")
    try await connection.sendKey(.ctrlR, sessionId: "demo-notes")
    try await connection.sendKey(.backspace, sessionId: "demo-notes")
    await connection.stop()
  }

  @Test func aWorkingSessionsScreenGrowsLiveLines() async {
    let (store, connection) = await live(liveInterval: .milliseconds(30))
    await connection.subscribe(sessionId: "demo-parser")
    #expect(await eventually {
      guard let vt = store.screens["demo-parser"]?.vt else { return false }
      return LiveScreenTail(vt: vt).lines.count >= 3 && LiveScreenTail(vt: vt).activity != nil
    })
    let finalReply = DemoScript.streamingSentences.joined(separator: " ")
    #expect(await eventually { store.streamingTexts["demo-parser"]?.text == finalReply })
    let first = LiveScreenTail(vt: store.screens["demo-parser"]?.vt ?? "").lines
    #expect(await eventually {
      guard let vt = store.screens["demo-parser"]?.vt else { return false }
      return LiveScreenTail(vt: vt).lines != first
    })
    await connection.stop()
  }
}

/// The client sends exactly one frame per tap and waits for its result.
@Suite(.timeLimit(.minutes(5)))
struct SessionViewConnectionTests {
  @Test func interruptAndSendAndPasteAreOneWriteEach() async throws {
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [Fixtures.session("a", .working)])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        case let .interruptAndSend(id, _, _, _, _), let .paste(id, _, _, _): [.writeResult(requestId: id, error: nil)]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(
      store: store, deviceId: "d", configuration: Fixtures.fast
    ) { factory.make() }
    await connection.start()
    #expect(await eventually { store.connection == .live })
    try await connection.interruptAndSend("stop and do this", sessionId: "a")
    try await connection.paste("a path", sessionId: "a")
    let transport = try #require(factory.all.first)
    let writes = await transport.sent.compactMap { frame -> String? in
      switch frame {
      case let .interruptAndSend(_, session, text, _, _): "interrupt \(session) \(text)"
      case let .paste(_, session, text, _): "paste \(session) \(text)"
      case .sendText, .sendKey: "unexpected"
      default: nil
      }
    }
    #expect(writes == ["interrupt a stop and do this", "paste a a path"])
    #expect(store.pendingWrites.isEmpty)
    await connection.stop()
  }
}
