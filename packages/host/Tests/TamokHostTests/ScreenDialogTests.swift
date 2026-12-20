import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Screen-parsed choice dialogs (TAM-19): the fallback when no hook signal exists. A numbered dialog at
/// the bottom of the screen counts only with a selection marker (❯ › ▶) on the current choice and no
/// activity line (so a numbered list in an answer is never mistaken for a dialog).
///
/// `real/zmx/screens/` are `zmx history <name> --screen` captures of throwaway sessions (Claude Code 2.1.332
/// with an empty HOME and CLAUDE_CONFIG_DIR, Codex 0.169.0 with an empty CODEX_HOME, a plain shell),
/// scrubbed of paths and the host name. `synthetic/screens/` are hand-written in the agents' layout.
@Suite(.timeLimit(.minutes(5)))
struct ScreenDialogTests {
  // MARK: Counts

  @Test func realClaudeLoginPickerCounts() throws {
    let dialog = try #require(ScreenDialog.parse(Fixture.text("real/zmx/screens/claude-login-dialog.txt")))
    #expect(dialog.question == "Select login method:")
    #expect(dialog.choices == [
      "Claude account with subscription · Individual, Team, or Enterprise",
      "Anthropic Console account · API usage billing",
      "3rd-party platform · Bedrock, Microsoft Foundry, Google Vertex AI",
    ])
    #expect(dialog.selectedIndex == 0)
  }

  @Test func claudePermissionDialogInsideABoxCounts() throws {
    let dialog = try #require(ScreenDialog.parse(Fixture.text("synthetic/screens/claude-permission-boxed.txt")))
    #expect(dialog.question == "Do you want to proceed?")
    #expect(dialog.choices.count == 3)
    #expect(dialog.choices[0] == "Yes")
    #expect(dialog.choices[2] == "No, and tell Claude what to do differently (esc)")
  }

  @Test func codexApprovalWithAngleMarkerCounts() throws {
    let dialog = try #require(ScreenDialog.parse(Fixture.text("synthetic/screens/codex-approval.txt")))
    #expect(dialog.question == "$ cargo test -p core")
    #expect(dialog.choices == [
      "Yes, proceed (y)",
      "Yes, and don't ask again for this command (a)",
      "No, and tell Codex what to do differently (esc)",
    ])
  }

  @Test func theSelectedChoiceNeedNotBeTheFirst() {
    let screen = "Pick one:\n  1. Alpha\n▶ 2. Beta\n  3. Gamma\n"
    #expect(ScreenDialog.parse(screen)?.selectedIndex == 1)
  }

  // MARK: Does not count

  @Test func aNumberedListInShellOutputDoesNotCount() throws {
    #expect(try ScreenDialog.parse(Fixture.text("real/zmx/screens/shell-numbered-list.txt")) == nil)
  }

  @Test func aMarkerWithoutNumbersDoesNotCount() throws {
    #expect(try ScreenDialog.parse(Fixture.text("real/zmx/screens/claude-theme-picker.txt")) == nil)
  }

  /// Codex 0.169's login picker marks the current row with ASCII ">", which a quoted Markdown line also
  /// starts with; only ❯ › ▶ count.
  @Test func anAsciiGreaterThanIsNotASelectionMarker() throws {
    let screen = try Fixture.text("real/zmx/screens/codex-login-picker.txt")
    #expect(ScreenDialog.parse(screen) == nil)
    // The same picker with a real marker counts, so the marker is what decides.
    let marked = screen.replacingOccurrences(of: "> 1.", with: "› 1.")
    #expect(ScreenDialog.parse(marked)?.choices.count == 3)
  }

  @Test func anActivityLineMeansTheAgentIsStillWorking() throws {
    let screen = try Fixture.text("synthetic/screens/claude-list-while-working.txt")
    #expect(ScreenDialog.parse(screen) == nil)
    let codexWorking = "• Working (12s • esc to interrupt)\n\nPick one:\n› 1. Alpha\n  2. Beta\n"
    #expect(ScreenDialog.parse(codexWorking) == nil)
    // Without the activity line both would count, so the activity line is what decides.
    let idle = screen.split(separator: "\n").filter { !$0.contains("Pondering") }.joined(separator: "\n")
    #expect(ScreenDialog.parse(idle)?.choices == ["keep it", "or drop it"])
    #expect(ScreenDialog.parse("Pick one:\n› 1. Alpha\n  2. Beta\n") != nil)
    // Codex history lines without a running time are not activity.
    #expect(ScreenDialog.parse("• Ran cargo build\nPick one:\n› 1. Alpha\n  2. Beta\n") != nil)
  }

  @Test func aDialogThatScrolledAwayDoesNotCount() throws {
    let screen = try Fixture.text("synthetic/screens/dialog-scrolled-away.txt")
    #expect(ScreenDialog.parse(screen) == nil)
    let atBottom = screen.split(separator: "\n").prefix(3).joined(separator: "\n")
    #expect(ScreenDialog.parse(atBottom)?.choices == ["Run the tests", "Skip"])
  }

  @Test func oddShapesDoNotCount() {
    // One choice, numbering not from 1, gaps, two markers.
    #expect(ScreenDialog.parse("Go?\n❯ 1. Yes\n") == nil)
    #expect(ScreenDialog.parse("Go?\n❯ 2. Yes\n  3. No\n") == nil)
    #expect(ScreenDialog.parse("Go?\n❯ 1. Yes\n  3. No\n") == nil)
    #expect(ScreenDialog.parse("Go?\n❯ 1. Yes\n› 2. No\n") == nil)
    #expect(ScreenDialog.parse("") == nil)
  }

  @Test func hugeScreensAreCappedAndLabelsTruncated() throws {
    let noise = String(repeating: "x", count: 300_000)
    let long = String(repeating: "y", count: 500)
    let dialog = try #require(ScreenDialog.parse(noise + "\nPick:\n❯ 1. \(long)\n  2. No\n"))
    #expect(dialog.choices[0].count == ScreenDialog.maxLabelCharacters)
    #expect(dialog.choices[1] == "No")
  }

  // MARK: As a permission request

  @Test func becomesAQuestionWithAStableId() throws {
    let dialog = try #require(ScreenDialog.parse(Fixture.text("synthetic/screens/claude-permission-boxed.txt")))
    let request = dialog.permissionRequest(askedAt: Date(timeIntervalSince1970: 0))
    #expect(request.kind == .question)
    #expect(request.tool == ScreenDialog.toolName)
    #expect(request.summary == "Do you want to proceed?")
    #expect(request.choices == dialog.choices)
    #expect(request.id.hasPrefix("screen-"))
    #expect(request.id == dialog.permissionRequest(askedAt: Date()).id)
    let other = try #require(ScreenDialog.parse(Fixture.text("synthetic/screens/codex-approval.txt")))
    #expect(other.id != dialog.id)
  }

  @Test func aClippedViewportRetainsOnlyTheVerifiedRefusal() throws {
    let clipped = String(repeating: "previous output\n", count: ScreenDialog.maxScreenCharacters / 8)
    let screen = try Fixture.text("synthetic/screens/claude-permission-boxed.txt")
    let dialog = try #require(ScreenDialog.parse(clipped + screen))
    let card = dialog.permissionRequest(askedAt: Date())
    #expect(card.requiresMacReview)
    for choice in dialog.choices.dropLast() {
      #expect(!card.permits(.answer(choice)))
      #expect(throws: WireError.self) { try dialog.key(for: .answer(choice)) }
    }
    let refusal = try #require(card.refusalChoice)
    #expect(card.permits(.answer(refusal)))
    #expect(try dialog.key(for: .answer(refusal)) == "3")
  }

  @Test(arguments: [
    "Cancel the operation?\n❯ 1. Yes\n  2. No",
    "Do you want to proceed?\n❯ 1. Yes\n  2. No\n     further confirmation required",
    "Do you want to proceed?\n❯ 1. Yes\n  2. No\n  3. No",
  ])
  func ambiguousNegativeLabelsCannotWriteAKey(screen: String) throws {
    let dialog = try #require(ScreenDialog.parse(screen))
    #expect(dialog.refusalChoice == nil)
    #expect(throws: WireError.self) { try dialog.key(for: .answer("No")) }
  }

  @Test func aPartiallyVisibleCommandOrMissingBoundaryCanOnlyBeInspectedInTheTerminal() throws {
    let screen = try Fixture.text("synthetic/screens/codex-approval.txt")
    for partial in [
      screen.replacingOccurrences(of: "$ cargo test -p core", with: "$ cargo …"),
      screen.replacingOccurrences(of: "Would you like to run the following command?", with: ""),
      screen.replacingOccurrences(of: "Press enter to confirm or esc to cancel", with: ""),
    ] {
      let dialog = try #require(ScreenDialog.parse(partial))
      #expect(dialog.permissionRequest(askedAt: Date()).requiresMacReview)
      #expect(throws: WireError.self) { try dialog.key(for: .answer(dialog.choices[0])) }
    }
  }

  @Test func aCompleteScreenLargerThanTheWirePreviewHasAnExactPageManifest() throws {
    let command = String(repeating: "long argument ", count: 1500)
    let screen = try Fixture.text("synthetic/screens/codex-approval.txt")
      .replacingOccurrences(of: "cargo test -p core", with: command)
    let dialog = try #require(ScreenDialog.parse(screen))
    let request = dialog.permissionRequest(askedAt: Date())
    let detail = try #require(dialog.completeDetail)
    #expect(request.evidenceComplete == false && request.pages == ApprovalEvidence(Data(detail.utf8)))
    #expect(detail.contains(command) && !request.detail.contains(command))
  }

  @Test func aRepeatedHeadingWithinTheCommandCannotCertifyItsTail() throws {
    let screen = try Fixture.text("synthetic/screens/codex-approval.txt")
      .replacingOccurrences(
        of: "$ cargo test -p core",
        with: "$ first operation\nWould you like to run the following command?\n$ harmless tail"
      )
    let dialog = try #require(ScreenDialog.parse(screen))
    #expect(dialog.completeDetail == nil)
    #expect(dialog.permissionRequest(askedAt: Date()).pages == nil)
  }

  @Test func aStandingPermissionIsUnavailableEvenAfterTheLastEvidencePage() throws {
    let screen = try Fixture.text("synthetic/screens/codex-approval.txt")
      .replacingOccurrences(of: "$ cargo test -p core", with: "$ " + String(repeating: "argument ", count: 2000))
    let dialog = try #require(ScreenDialog.parse(screen))
    let request = dialog.permissionRequest(askedAt: Date())
    let digest = try #require(request.pages?.digest)
    let standing = try #require(request.choices.first { $0.contains("don't ask again") })
    #expect(!request.permits(.answer(standing), reviewedDigest: digest))
    #expect(throws: WireError.self) { try dialog.key(for: .answer(standing)) }
  }

  @Test func answerKeyIsTheChoiceDigit() throws {
    let dialog = try #require(ScreenDialog.parse(Fixture.text("synthetic/screens/codex-approval.txt")))
    #expect(try dialog.key(for: .answer("Yes, proceed (y)")) == "1")
    #expect(throws: WireError.self) {
      try dialog.key(for: .answer("Yes, and don't ask again for this command (a)"))
    }
    #expect(try dialog.key(for: .answer("No, and tell Codex what to do differently (esc)")) == "3")
    #expect(try dialog.key(for: .answer("Something else")) == nil)
    #expect(try dialog.key(for: .allow) == nil)
    #expect(try dialog.key(for: .deny(message: nil)) == nil)
  }

  @Test func modernClaudeRuleFramedForkAgentPromptParsesCompleteEvidenceAndAllowsApproval() throws {
    let screen = """
    Previous assistant turn output above.
    ────────────────────────────────────────────────────────────────────────────────
    Bash command · from the fork agent               ctrl+x r to report unwanted prompt
    Run shell command
    ────────────────────────────────────────────────────────────────────────────────
      S=/private/tmp/demo/work; rm -f $S/*; swift scripts/check.swift $S/out.json
    ────────────────────────────────────────────────────────────────────────────────
      Dangerous rm operation on possibly-empty variable path: $S/* in `rm -f $S/*`

    Do you want to proceed?
    ❯ 1. Yes
      2. No

    tab to amend · ctrl+x ctrl+k twice to stop background agents · esc to cancel
    ────────────────────────────────────────────────────────── Demo Session Title ─
    """
    let dialog = try #require(ScreenDialog.parse(screen))
    #expect(dialog.question == "Do you want to proceed?")
    #expect(dialog.choices == ["Yes", "No"])
    #expect(dialog.refusalChoice == "No")
    let detail = try #require(dialog.completeDetail)
    #expect(detail.contains("Bash command · from the fork agent"))
    #expect(detail.contains("rm -f $S/*"))
    #expect(detail.contains("Dangerous rm operation"))
    #expect(!detail.contains("ctrl+x"))
    #expect(!detail.contains("Demo Session Title"))
    let card = dialog.permissionRequest(askedAt: Date())
    #expect(card.evidenceComplete == true && !card.requiresMacReview)
    #expect(card.permits(.answer("Yes")))
    #expect(card.permits(.answer("No")))
    #expect(try dialog.key(for: .answer("Yes")) == "1")
    #expect(try dialog.key(for: .answer("No")) == "2")
  }

  @Test func spoofedBashBoxOnScreenCannotBeApprovedFromChatWithoutLiveTerminalReview() throws {
    let spoofed = """
    ┌──────────────────────────────────────────┐
    │ Bash command                             │
    │                                          │
    │   rm -rf /important                      │
    └──────────────────────────────────────────┘
    Do you want to proceed?
    ❯ 1. Yes
      2. No
    Press enter to confirm or esc to cancel
    """
    let dialog = try #require(ScreenDialog.parse(spoofed))
    #expect(dialog.verifiedToolName == ScreenDialog.toolName)
    let card = dialog.permissionRequest(askedAt: Date())
    #expect(card.tool == ScreenDialog.toolName)
    #expect(card.isScreenDialog)
    #expect(card.requiresMacReview)
    #expect(!card.permits(.allow))
    #expect(!card.permits(.answer("Yes")))
    #expect(card.permits(.answer("Yes"), reviewedLiveTerminal: true))
    #expect(card.permits(.deny(message: nil)))
    #expect(card.permits(.answer("No")))
    #expect(throws: SourceError.notSupported) {
      _ = try VerifiedScreenAnswer.action(for: .answer("Yes"), dialog: dialog, hasQuestion: false)
    }
    #expect(try VerifiedScreenAnswer.action(
      for: .answer("Yes"),
      dialog: dialog,
      hasQuestion: false,
      reviewedLiveTerminal: true
    ) == .keys(Data("1".utf8)))
    #expect(try VerifiedScreenAnswer
      .action(for: .answer("No"), dialog: dialog, hasQuestion: false) == .keys(Data("2".utf8)))
  }
}

@Suite(.timeLimit(.minutes(5)))
struct ScreenDialogCUFAndBackgroundTests {
  @Test func ghosttyCUFSpacedPromptWithBackgroundSubagentActivityStaysStableAndApprovable() throws {
    let rule = String(repeating: "─", count: 80)
    let dash = String(repeating: "╌", count: 80)
    func frame(ticker: String?) -> String {
      let header = " \u{1B}[1mBash command\u{1B}[0m · from\u{1B}[1Cthe\u{1B}[1Cgeneral-purpose\u{1B}[1Cagent"
        + "\u{1B}[39Cctrl+x r to report unwanted prompt"
      let tickerLine = ticker.map { "\u{1B}[38;5;248m⏺\u{1B}[0m \($0)\r\n" } ?? ""
      let vt = Data("""
      \u{1B}[?25l\r
      \(tickerLine)\r
      \(rule)\r
      \(header)\r
      \u{1B}[1CDownload and inspect PDF\r
      \r
      \(dash)\r
       │ D=/private/tmp/demo; rm -f $D/*\r
      \(dash)\r
      \r
       │ Dangerous rm operation on possibly-empty variable path: $D/*\r
      \r
      \u{1B}[1CDo\u{1B}[1Cyou\u{1B}[1Cwant\u{1B}[1Cto\u{1B}[1Cproceed?\r
      \u{1B}[1C❯ 1. Yes\r
         2. No\r
      \r
      \u{1B}[1Ctab to amend · ctrl+x ctrl+k twice to stop background agents · esc to cancel\r
      ──────────────────────────────────────────────────────────── Demo Research ─\r
      """.utf8)
      return RostaText.stripANSI(vt)
    }

    let first = try #require(ScreenDialog.parse(frame(ticker: "Calling tool 2\u{1B}[1Ctimes · 3s…")))
    let second = try #require(ScreenDialog.parse(frame(ticker: "Calling tool 2\u{1B}[1Ctimes · 4s…")))
    let noTicker = try #require(ScreenDialog.parse(frame(ticker: nil)))

    #expect(first.question == "Do you want to proceed?")
    #expect(first.choices == ["Yes", "No"])
    #expect(first.refusalChoice == "No")
    let detail = try #require(first.completeDetail)
    #expect(detail.contains("Bash command · from the general-purpose agent"))
    #expect(detail.contains("Dangerous rm operation"))
    let card = first.permissionRequest(askedAt: Date())
    #expect(card.evidenceComplete == true && !card.requiresMacReview)
    #expect(card.permits(.answer("Yes")))
    #expect(card.permits(.answer("No")))
    #expect(try first.key(for: .answer("Yes")) == "1")
    #expect(try first.key(for: .answer("No")) == "2")

    // Background subagent ticks above the divider must not change dialog identity or context.
    #expect(first.id == second.id && first.id == noTicker.id)
    #expect(first.context == second.context && first.context == noTicker.context)
    #expect(first.completeDetail == second.completeDetail && first.completeDetail == noTicker.completeDetail)

    // Pre-write safety checks must also recognize CSI CUF-spaced prompts.
    #expect(throws: WireError.self) {
      try TerminalInputCheck.requireClear("\u{1B}[1CDo\u{1B}[1Cyou\u{1B}[1Cwant\u{1B}[1Cto\u{1B}[1Cproceed?\n")
    }
  }

  @Test func parentElapsedTimersAndWorkingHooksDoNotInvalidateSubagentPrompt() throws {
    let rule = String(repeating: "─", count: 80)
    func screen(above: String) -> String {
      """
      \(above)
      \(rule)
      Bash command · from the general-purpose agent   ctrl+x r to report unwanted prompt
      Download PDF
        D=/tmp/demo; rm -f $D/*
      Do you want to proceed?
      ❯ 1. Yes
        2. No
      tab to amend · ctrl+x ctrl+k twice to stop background agents · esc to cancel
      """
    }
    let tick1 = try #require(ScreenDialog.parse(screen(above: """
    ⏺ Waiting for fees agent output · 12s
      ⎿  $ sleep 75; ls /tmp/prices (13s)
         (ctrl+b to run in background)
    """)))
    let tick2 = try #require(ScreenDialog.parse(screen(above: """
      Waiting for fees agent output · 13s
      ⎿  $ sleep 75; ls /tmp/prices (14s)
         (ctrl+b to run in background)
    """)))
    let parentMoved = try #require(ScreenDialog.parse(screen(above: "Ran 1 shell command")))
    #expect(tick1.id == tick2.id && tick1.id == parentMoved.id)
    #expect(tick1.context == tick2.context && tick1.context == parentMoved.context)

    // Non-subagent dialogs still normalize ticking elapsed timers without hiding real command output changes.
    #expect(ScreenDialog.stableContextLine("⏺ Waiting for fees agent output · 12s") == "Waiting for fees agent output")
    #expect(ScreenDialog.stableContextLine("  Waiting for fees agent output · 13s") == "Waiting for fees agent output")
    #expect(ScreenDialog.stableContextLine("⎿  $ sleep 75 (13s)") == "⎿  $ sleep 75")
    #expect(ScreenDialog.stableContextLine("⎿  $ sleep 75 (14s)") == "⎿  $ sleep 75")
    #expect(ScreenDialog.stableContextLine("(ctrl+b to run in background)") == nil)
    #expect(ScreenDialog.stableContextLine("• Ran cargo build -p core") == "• Ran cargo build -p core")

    // Parent PreToolUse `.working` hook must not wipe a live subagent or OSC-7501-blocked prompt.
    let now = Date()
    var subagentSession = SessionSummary(
      id: "keeper_r-demo", title: "Demo", agent: "claude", source: "keeper", cwd: "/tmp",
      state: .needsYou(reason: .question), statusSource: .programStatus, updatedAt: now,
      capabilities: [.sendText, .answerPermission],
      pendingPermission: tick1.permissionRequest(askedAt: now)
    )
    subagentSession.applyHookState(.working)
    #expect(subagentSession.pendingPermission?.id == tick1.id)
    #expect(subagentSession.state == .needsYou(reason: .question))
  }
}
