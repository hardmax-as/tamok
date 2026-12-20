import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// OSC 7501 Program Status, rev 0.4 (docs/versions/2026-11-28-osc7501-program-status.md). The recorded
/// sequences come from throwaway Claude Code 2.1.332, Codex 0.169.0 and OpenCode 2.4.1 sessions in a fake
/// terminal (Fixtures/real/osc7501/).
@Suite(.timeLimit(.minutes(5)))
struct ProgramStatusReportTests {
  @Test func parsesTheRecordedReportsOfEachAgent() throws {
    let claude = try #require(ProgramStatusReport.parse(
      "state=blocked:app=claude-code:kind=permission:msg=YXBwcm92ZSBCYXNoOiBjdXJsIC1zIGh0dHA6Ly8xMjcuMC4wLjE6OS8="
    ))
    #expect(claude.state == .blocked)
    #expect(claude.kind == .permission)
    #expect(claude.app == "claude-code")
    #expect(claude.msg == "approve Bash: curl -s http://127.0.0.1:9/")
    #expect(claude.id == "")

    let codex = try #require(ProgramStatusReport.parse("state=working:app=codex"))
    #expect(codex.state == .working && codex.app == "codex" && codex.msg == nil)

    let dialog = try #require(ProgramStatusReport.parse("state=blocked:app=codex:kind=permission:id=startup/trust"))
    #expect(dialog.id == "startup/trust")

    #expect(ProgramStatusReport.parse("state=clear")?.state == .clear)
  }

  @Test func followsTheGrammarForPairsKeysAndValues() throws {
    // Whitespace around keys and values is stripped; repeated keys: the last wins; unknown keys are ignored.
    let report = try #require(ProgramStatusReport.parse(" state = idle : state=working : future=yes:app=x "))
    #expect(report.state == .working && report.app == "x")
    // A malformed pair is skipped, the rest still applies.
    #expect(ProgramStatusReport.parse("garbage:=1:app=x:state=done")?.state == .done)
    #expect(ProgramStatusReport.parse("state=idle:app=a b")?.app == nil)
    // `=` is allowed in values (base64 padding): split on the first `=`.
    #expect(ProgramStatusReport.parse("state=done:msg=SGk=")?.msg == "Hi")
    // Padding is optional.
    #expect(ProgramStatusReport.parse("state=done:msg=SGk")?.msg == "Hi")
  }

  @Test func ignoresReportsWithoutAKnownState() {
    #expect(ProgramStatusReport.parse("app=codex") == nil)
    #expect(ProgramStatusReport.parse("state=sleeping") == nil)
    #expect(ProgramStatusReport.parse("") == nil)
    #expect(ProgramStatusReport.parse("?") == nil)
  }

  @Test func kindAndProgressOnlyCountWhereTheSpecAllowsThem() {
    #expect(ProgramStatusReport.parse("state=working:kind=permission")?.kind == nil)
    #expect(ProgramStatusReport.parse("state=blocked:kind=other")?.kind == nil)
    #expect(ProgramStatusReport.parse("state=blocked:kind=auth")?.kind == .auth)
    #expect(ProgramStatusReport.parse("state=working:progress=42")?.progress == 42)
    #expect(ProgramStatusReport.parse("state=working:progress=142")?.progress == nil)
    #expect(ProgramStatusReport.parse("state=idle:progress=42")?.progress == nil)
  }

  @Test func aBadIdDiscardsTheReportInsteadOfFallingBackToTheRoot() {
    #expect(ProgramStatusReport.parse("state=working:id=a//b") == nil)
    #expect(ProgramStatusReport.parse("state=working:id=") == nil)
    let deep = (1 ... 9).map { "s\($0)" }.joined(separator: "/")
    #expect(ProgramStatusReport.parse("state=working:id=\(deep)") == nil)
    let long = String(repeating: "a", count: 33)
    #expect(ProgramStatusReport.parse("state=working:id=\(long)") == nil)
    #expect(ProgramStatusReport.parse("state=working:id=build/test")?.id == "build/test")
  }

  @Test func discardsReportsOverALimitOrWithBadText() {
    func base64(_ text: String) -> String {
      Data(text.utf8).base64EncodedString()
    }
    // msg: 2048 bytes decoded at most.
    #expect(ProgramStatusReport.parse("state=done:msg=\(base64(String(repeating: "a", count: 2048)))") != nil)
    #expect(ProgramStatusReport.parse("state=done:msg=\(base64(String(repeating: "a", count: 2049)))") == nil)
    // title: 192 bytes decoded at most.
    #expect(ProgramStatusReport.parse("state=done:title=\(base64(String(repeating: "t", count: 193)))") == nil)
    // app: 32 bytes at most; a key longer than 16 bytes discards the report.
    #expect(ProgramStatusReport.parse("state=done:app=\(String(repeating: "a", count: 33))") == nil)
    #expect(ProgramStatusReport.parse("state=done:averyveryverylongkey=1") == nil)
    // Invalid base64, invalid UTF-8 and control characters (a newline, ESC, a C1 control).
    #expect(ProgramStatusReport.parse("state=done:msg=A") == nil)
    #expect(ProgramStatusReport.parse("state=done:msg=A=B=") == nil)
    // A byte outside the value set only makes that pair malformed: the report stays, without it.
    #expect(ProgramStatusReport.parse("state=done:msg=@@@")?.msg == nil)
    #expect(ProgramStatusReport.parse("state=done:msg=/w==") == nil)
    #expect(ProgramStatusReport.parse("state=done:msg=\(base64("two\nlines"))") == nil)
    #expect(ProgramStatusReport.parse("state=done:msg=\(base64("esc \u{1B}[31m"))") == nil)
    #expect(ProgramStatusReport.parse("state=done:msg=\(base64("c1 \u{9B}"))") == nil)
  }

  @Test func displayTextDisarmsInvisibleFormatting() throws {
    // A right-to-left override would reverse "exe.txt" on screen; zero-width joiners hide text.
    let tricky = Data("open \u{202E}txt.exe\u{200B} now".utf8).base64EncodedString()
    let report = try #require(ProgramStatusReport.parse("state=blocked:kind=question:msg=\(tricky)"))
    #expect(report.displayMessage == "open txt.exe now")
  }
}

@Suite(.timeLimit(.minutes(5)))
struct OSC7501ScannerTests {
  @Test func findsReportsWithEitherTerminatorInRecordedStreams() throws {
    var scanner = OSC7501Scanner()
    // Claude Code ends with BEL and probes first; Codex and OpenCode end with ESC \.
    let claude = try Fixture.data("real/osc7501/claude-code-2.1.332.bin")
    let reports = scanner.feed(claude).compactMap(\.report)
    #expect(reports.map(\.state) == [.idle, .working, .done, .working, .blocked, .idle, .working, .blocked, .idle])
    #expect(reports[4].msg == "dialog open" && reports[4].kind == nil)
    #expect(reports.last?.app == "claude-code")

    var codexScanner = OSC7501Scanner()
    let codex = try codexScanner.feed(Fixture.data("real/osc7501/codex-0.169.0.bin")).compactMap(\.report)
    #expect(codex.map(\.state) == [.idle, .working, .done, .idle, .working, .idle])
    #expect(codex.allSatisfy { $0.app == "codex" })

    var openScanner = OSC7501Scanner()
    let opencode = try openScanner.feed(Fixture.data("real/osc7501/opencode-2.4.1.bin")).compactMap(\.report)
    #expect(opencode.map(\.state) == [.idle])
    #expect(opencode.first?.app == "opencode")
  }

  @Test func joinsASequenceSplitAcrossReads() {
    let bytes = Array("text\u{1B}]7501;state=working:app=codex\u{1B}\\more".utf8)
    for cut in 1 ..< bytes.count {
      var scanner = OSC7501Scanner()
      let events = scanner.feed(bytes[..<cut]) + scanner.feed(bytes[cut...])
      #expect(events.compactMap(\.report).map(\.state) == [.working], "cut at \(cut)")
    }
  }

  @Test func dropsOversizedSequencesAndResynchronises() {
    var scanner = OSC7501Scanner()
    let huge = "\u{1B}]7501;state=done:msg=" + String(repeating: "A", count: 5000) + "\u{07}"
    let events = scanner.feed(Data((huge + "\u{1B}]7501;state=idle\u{07}").utf8))
    #expect(events.compactMap(\.report).map(\.state) == [.idle])
    // A huge foreign OSC (a clipboard write) is not buffered either.
    var other = OSC7501Scanner()
    let clipboard = "\u{1B}]52;c;" + String(repeating: "Q", count: 100_000) + "\u{07}\u{1B}]7501;state=working\u{07}"
    #expect(other.feed(Data(clipboard.utf8)).compactMap(\.report).map(\.state) == [.working])
    #expect(other.bufferedBytes == 0)
  }

  @Test func anEscapeOrCancelInsideAnOSCAbortsIt() {
    var scanner = OSC7501Scanner()
    let stream = "\u{1B}]7501;state=blocked\u{1B}[31m\u{1B}]7501;state=working\u{18}\u{1B}]7501;state=idle\u{1B}\\"
    #expect(scanner.feed(Data(stream.utf8)).compactMap(\.report).map(\.state) == [.idle])
  }

  @Test func reportsPromptStartsAndFullResets() {
    var scanner = OSC7501Scanner()
    let events = scanner.feed(Data("\u{1B}]133;A\u{07}$ \u{1B}c\u{1B}]7501;?\u{07}".utf8))
    #expect(events == [.promptStart, .reset])
  }

  @Test func surveysTenThousandRandomStreamsWithoutCrashing() {
    var generator = SplitMix64(seed: 7501)
    let alphabet = Array("\u{1B}\u{07}\u{18}]\\;:=7501stateworkingAB+/c133".utf8) + [0x9C, 0xC3, 0xA6]
    for _ in 0 ..< 10000 {
      var scanner = OSC7501Scanner()
      let count = Int(generator.next() % 200)
      let bytes = (0 ..< count).map { _ in alphabet[Int(generator.next() % UInt64(alphabet.count))] }
      _ = scanner.feed(bytes)
      #expect(scanner.bufferedBytes <= OSC7501Scanner.maxSequenceBytes)
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct ProgramStatusRecordsTests {
  let start = Date(timeIntervalSince1970: 1_800_000_000)

  func report(_ body: String) throws -> ProgramStatusEvent {
    try .report(#require(ProgramStatusReport.parse(body)))
  }

  @Test func mapsTheMostUrgentRecordToASessionState() throws {
    var records = ProgramStatusRecords()
    try records.apply(report("state=idle:app=codex"), at: start)
    #expect(records.summary?.state == .idle)
    // A child dialog record next to an idle root: the session waits on the user.
    try records.apply(report("state=blocked:kind=permission:id=startup/trust"), at: start.addingTimeInterval(1))
    #expect(records.summary?.state == .needsYou(reason: .permission))
    #expect(records.summary?.app == "codex")
    try records.apply(report("state=clear:id=startup"), at: start.addingTimeInterval(2))
    #expect(records.summary?.state == .idle)

    let cases: [(String, SessionState)] = [
      ("state=working", .working),
      ("state=done", .idle),
      ("state=error", .failed),
      ("state=blocked:kind=question", .needsYou(reason: .question)),
      ("state=blocked:kind=auth", .needsYou(reason: .input)),
      ("state=blocked", .needsYou(reason: .input)),
    ]
    for (body, state) in cases {
      var single = ProgramStatusRecords()
      try single.apply(report(body), at: start)
      #expect(single.summary?.state == state, "\(body)")
    }
  }

  @Test func eachReportReplacesItsRecordAndClearRemovesTheSubtree() throws {
    var records = ProgramStatusRecords()
    try records.apply(report("state=working:app=make:msg=QnVpbGRpbmc="), at: start)
    #expect(records.summary?.activity == "Building")
    // Full replacement: the omitted msg is gone.
    try records.apply(report("state=working"), at: start.addingTimeInterval(1))
    #expect(records.summary?.activity == nil)
    #expect(records.summary?.app == nil)
    try records.apply(report("state=blocked:id=build/test"), at: start.addingTimeInterval(2))
    try records.apply(report("state=clear:id=build"), at: start.addingTimeInterval(3))
    #expect(records.summary?.state == .working)
    try records.apply(report("state=clear"), at: start.addingTimeInterval(4))
    #expect(records.summary == nil)
  }

  @Test func promptStartsDropWorkingAndBlockedButKeepDoneAndError() throws {
    var records = ProgramStatusRecords()
    try records.apply(report("state=working"), at: start)
    records.apply(.promptStart, at: start.addingTimeInterval(1))
    #expect(records.summary == nil)
    try records.apply(report("state=done:msg=VXBncmFkZWQ="), at: start.addingTimeInterval(2))
    records.apply(.promptStart, at: start.addingTimeInterval(3))
    #expect(records.summary?.state == .idle)
    records.processExited(at: start.addingTimeInterval(4))
    #expect(records.summary?.state == .idle)
    records.apply(.reset, at: start.addingTimeInterval(5))
    #expect(records.summary == nil)
  }

  @Test func evictsTheLeastRecentlyUpdatedRecordAtTheCap() throws {
    var records = ProgramStatusRecords()
    try records.apply(report("state=blocked:id=first"), at: start)
    for index in 0 ..< ProgramStatusRecords.maxRecords {
      try records.apply(report("state=idle:id=w\(index)"), at: start.addingTimeInterval(Double(index + 1)))
    }
    #expect(records.count == ProgramStatusRecords.maxRecords)
    #expect(records.summary?.state == .idle)
  }

  @Test func summaryTimeIsWhenTheStateLastChanged() throws {
    var records = ProgramStatusRecords()
    try records.apply(report("state=working"), at: start)
    try records.apply(report("state=working:msg=QQ=="), at: start.addingTimeInterval(5))
    #expect(records.summary?.changedAt == start)
    try records.apply(report("state=idle"), at: start.addingTimeInterval(9))
    #expect(records.summary?.changedAt == start.addingTimeInterval(9))
  }
}

/// A small deterministic generator for the random-stream survey.
struct SplitMix64: RandomNumberGenerator {
  var state: UInt64

  init(seed: UInt64) {
    state = seed
  }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}
