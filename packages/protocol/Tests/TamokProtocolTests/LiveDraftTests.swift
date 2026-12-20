import Foundation
@testable import TamokProtocol
import Testing

/// Live typing (TAM-133): the wire frames and the rules that turn a draft into terminal input.
@Suite(.timeLimit(.minutes(5)))
struct LiveDraftTests {
  static let draftID = UUID(uuidString: "11111111-1111-4111-8111-111111111111") ?? UUID()
  static let instance = UUID(uuidString: "22222222-2222-4222-8222-222222222222") ?? UUID()

  static let frames: [ClientFrame] = [
    .liveDraft(
      requestId: "live-1",
      sessionId: "zmx:supa-0001",
      draft: LiveDraft(id: draftID, instance: instance, seq: 1, text: "Check the lock")
    ),
    .submitLiveDraft(
      requestId: "live-2",
      sessionId: "zmx:supa-0001",
      draft: LiveDraft(id: draftID, instance: instance, seq: 2, text: "Check the lock, then retry\nThanks"),
      typed: true,
      interrupt: false
    ),
  ]

  @Test func liveDraftFramesMatchGoldenFile() throws {
    let url = SessionViewFrameTests.fixtures.appending(path: "client-live-draft.v1.json")
    let encoded = try WireCoding.encoder().encode(Self.frames)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    let golden = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode([ClientFrame].self, from: golden) == Self.frames)
    #expect(encoded == golden, "Encoded frames differ from the golden file; re-record only on purpose")
  }

  /// An older host cannot decode the frames but still answers them with one `writeResult`.
  @Test func anOlderHostCanFindTheRequestId() throws {
    for frame in Self.frames {
      let data = try WireCoding.wireEncoder().encode(frame)
      #expect(ClientFrame.requestId(inUndecodable: data)?.hasPrefix("live-") == true)
    }
  }

  @Test func theCapabilityHasItsOwnBit() {
    let others: SessionCapabilities = [
      .resize, .readTerminalHistory, .readScreen, .readTranscript, .sendText, .sendKeys, .answerPermission,
    ]
    #expect(others.isDisjoint(with: .liveDraft))
    #expect(SessionCapabilities.liveDraft.rawValue == 128)
  }

  // MARK: Mirror form

  @Test func plainTextIsMirroredWhole() {
    #expect(LiveDraftText.mirrored("Fiks innloggingen, takk – nå!") == "Fiks innloggingen, takk – nå!")
    #expect(LiveDraftText.isFullyMirrored("Check “quotes” and ‘this’ … ok"))
    #expect(LiveDraftText.mirrored("") == "")
  }

  /// Enter on the phone keyboard is a newline in the draft. The mirror stops there: typing it would submit.
  @Test func theMirrorStopsAtTheFirstLineBreak() {
    #expect(LiveDraftText.mirrored("first line\nsecond") == "first line")
    #expect(LiveDraftText.mirrored("a\r\nb") == "a")
    #expect(LiveDraftText.mirrored("\nhello") == "")
    #expect(LiveDraftText.mirrored("tab\there") == "tab")
    #expect(!LiveDraftText.isFullyMirrored("two\nlines"))
  }

  @Test func controlAndFormatCharactersStopTheMirror() {
    #expect(LiveDraftText.mirrored("a\u{1B}[201~b") == "a")
    #expect(LiveDraftText.mirrored("a\u{7F}b") == "a")
    #expect(LiveDraftText.mirrored("a\u{0}b") == "a")
    #expect(LiveDraftText.mirrored("abc\u{202E}def") == "abc", "a bidirectional override")
    #expect(LiveDraftText.mirrored("x\u{200B}y") == "x", "a zero-width space")
    #expect(LiveDraftText.mirrored("line\u{2028}next") == "line")
  }

  /// Characters that are not one backspace each in every agent stop the mirror: Send adds them.
  @Test func charactersThatAreNotOneBackspaceStopTheMirror() {
    #expect(LiveDraftText.mirrored("ok 👍 fine") == "ok ", "an emoji outside the BMP")
    #expect(LiveDraftText.mirrored("I ❤️ it") == "I ", "a variation sequence")
    #expect(LiveDraftText.mirrored("cafe\u{301} au lait") == "caf", "a decomposed accent")
    #expect(LiveDraftText.mirrored("café") == "café", "the precomposed accent the keyboard types")
    #expect(LiveDraftText.mirrored("\u{301}x") == "", "a lone combining mark")
    #expect(LiveDraftText.mirrored("한글") == "한글", "precomposed Hangul syllables")
    #expect(LiveDraftText.mirrored("a\u{1100}\u{1161}") == "a", "conjoining jamo")
    #expect(LiveDraftText.mirrored("日本語です") == "日本語です")
  }

  @Test func theMirrorIsCapped() {
    let long = String(repeating: "a", count: LiveDraftText.maxMirroredCharacters + 50)
    #expect(LiveDraftText.mirrored(long).count == LiveDraftText.maxMirroredCharacters)
    #expect(!LiveDraftText.isFullyMirrored(long))
  }

  // MARK: Edits

  @Test func typingAtTheEndOnlyAppends() {
    #expect(LiveDraftText.edit(from: "Check", toward: "Check the") == LiveDraftEdit(deleteCount: 0, insert: " the"))
    #expect(LiveDraftText.edit(from: "", toward: "Hi") == LiveDraftEdit(deleteCount: 0, insert: "Hi"))
    #expect(LiveDraftText.edit(from: "same", toward: "same").isEmpty)
  }

  @Test func deletingAtTheEndOnlyBackspaces() {
    #expect(LiveDraftText.edit(from: "Check the", toward: "Check") == LiveDraftEdit(deleteCount: 4, insert: ""))
    #expect(LiveDraftText.edit(from: "abc", toward: "") == LiveDraftEdit(deleteCount: 3, insert: ""))
  }

  /// An edit in the middle (a cursor move, autocorrect, a dictation replacement) backspaces to the first change
  /// and types the rest again. Nothing before the draft is ever deleted.
  @Test func anEditInTheMiddleRetypesTheTail() {
    let edit = LiveDraftText.edit(from: "the cat sat", toward: "the dog sat")
    #expect(edit == LiveDraftEdit(deleteCount: 7, insert: "dog sat"))
    #expect(LiveDraftText.applying(edit, to: "the cat sat") == "the dog sat")
    let replaced = LiveDraftText.edit(from: "teh", toward: "the ")
    #expect(replaced == LiveDraftEdit(deleteCount: 2, insert: "he "))
  }

  @Test func aBackspaceCountNeverExceedsWhatTheDraftTyped() {
    for (typed, target) in [("abc", ""), ("", "xyz"), ("héllo", "hello"), ("日本", "日")] {
      let edit = LiveDraftText.edit(from: typed, toward: target)
      #expect(edit.deleteCount <= typed.unicodeScalars.count)
      #expect(LiveDraftText.applying(edit, to: typed) == target)
    }
  }

  /// A paste larger than one edit's limit arrives over several edits.
  @Test func aLargeInsertArrivesInSteps() {
    let target = String(repeating: "x", count: 450)
    var typed = ""
    var steps = 0
    while true {
      let edit = LiveDraftText.edit(from: typed, toward: target)
      guard !edit.isEmpty else { break }
      #expect(edit.insert.unicodeScalars.count <= LiveDraftText.maxInsertCharacters)
      typed = LiveDraftText.applying(edit, to: typed)
      steps += 1
    }
    #expect(typed == target)
    #expect(steps == 3)
  }

  /// Canonically equivalent but different scalars are retyped, so the terminal holds exactly the target.
  @Test func editsCompareScalarsNotCanonicalEquivalence() {
    let angstrom = "\u{212B}"
    let ring = "\u{00C5}"
    #expect(angstrom == ring)
    #expect(LiveDraftText.edit(from: angstrom, toward: ring) == LiveDraftEdit(deleteCount: 1, insert: ring))
  }

  @Test func bytesAreBackspacesThenText() {
    #expect(LiveDraftText.bytes(for: LiveDraftEdit(deleteCount: 2, insert: "ok")) == "\u{7F}\u{7F}ok")
    #expect(LiveDraftText.bytes(for: LiveDraftEdit(deleteCount: 0, insert: "")) == "")
  }
}

extension LiveDraftTests {
  static func session(_ state: SessionState, capabilities: SessionCapabilities = [.sendText, .liveDraft])
    -> SessionSummary
  {
    var session = SessionSummary(
      id: "zmx:a", title: "A", agent: "claude", source: "zmx", cwd: nil, state: state, statusSource: .hook,
      updatedAt: GoldenFixtureTests.sampleDate, capabilities: capabilities
    )
    session.terminalInstance = instance
    return session
  }

  @Test func liveTypingWaitsWhileAnythingCouldTakeTypedTextAsAnAnswer() {
    for state in [SessionState.working, .idle, .done, .failed, .needsYou(reason: .input)] {
      #expect(Self.session(state).acceptsLiveDraft, "\(state)")
    }
    for state in [SessionState.needsYou(reason: .permission), .needsYou(reason: .question), .unknown] {
      #expect(!Self.session(state).acceptsLiveDraft, "\(state)")
    }
    var prompted = Self.session(.idle)
    prompted.pendingPermission = GoldenFixtureTests.permission
    #expect(!prompted.acceptsLiveDraft, "a held or screen-read prompt")
    #expect(!Self.session(.idle, capabilities: [.sendText]).acceptsLiveDraft, "no capability")
    var noInstance = Self.session(.idle)
    noInstance.terminalInstance = nil
    #expect(!noInstance.acceptsLiveDraft, "no terminal instance to bind the draft to")
  }
}
