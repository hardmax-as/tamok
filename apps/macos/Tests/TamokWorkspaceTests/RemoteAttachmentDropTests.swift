import AppKit
import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Unit tests for Mac Workspace remote file drop & paste upload (`TAM-244`).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct RemoteAttachmentDropTests {
  @Test func posixQuotingEscapesSpacesQuotesMetacharactersAndNewlinesWithoutEnterBytes() {
    #expect(RemoteShellQuoting.posixQuote("/tmp/plain.png") == "'/tmp/plain.png'")
    #expect(RemoteShellQuoting.posixQuote("/tmp/with spaces/a file.png") == "'/tmp/with spaces/a file.png'")
    #expect(RemoteShellQuoting.posixQuote("/tmp/it's here.png") == "'/tmp/it'\\''s here.png'")

    let hostile = "/tmp/$(rm -rf /)/`id`;|&*?~#\"name\".txt"
    let quotedHostile = RemoteShellQuoting.posixQuote(hostile)
    #expect(quotedHostile == "'/tmp/$(rm -rf /)/`id`;|&*?~#\"name\".txt'")

    let withNewlines = "/tmp/line1\nline2\rline3\0.txt"
    let quotedNewlines = RemoteShellQuoting.posixQuote(withNewlines)
    #expect(quotedNewlines == "$'/tmp/line1\\nline2\\rline3.txt'")
    #expect(!quotedNewlines.contains("\n") && !quotedNewlines.contains("\r") && !quotedNewlines.contains("\0"))

    let formatted = RemoteShellQuoting.formattedInsertion(paths: [
      "/tmp/with spaces/a.png",
      withNewlines,
    ])
    #expect(formatted == "'/tmp/with spaces/a.png' $'/tmp/line1\\nline2\\rline3.txt' ")
    #expect(!formatted.contains("\n") && !formatted.contains("\r"))

    for bracketed in [true, false] {
      let bytes = RemoteShellQuoting.encodedPasteBytes(for: formatted, bracketedPasteMode: bracketed)
      #expect(!bytes.contains(UInt8(ascii: "\r")), "encoded paste must never contain CR")
      #expect(!bytes.contains(UInt8(ascii: "\n")), "encoded paste must never contain LF")
      if bracketed {
        #expect(String(bytes: bytes, encoding: .utf8)?.hasPrefix("\u{1B}[200~") == true)
        #expect(String(bytes: bytes, encoding: .utf8)?.hasSuffix("\u{1B}[201~") == true)
      }
    }
  }

  @Test func prepareFileRejectsSymlinksDirectoriesEmptyAndOversizedFiles() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "tamok-drop-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Regular file succeeds.
    let regular = dir.appending(path: "notes.txt")
    try Data("hello remote".utf8).write(to: regular)
    let prepared = try PreparedAttachmentFile.prepareFile(at: regular)
    #expect(prepared.name == "notes.txt")
    #expect(prepared.data == Data("hello remote".utf8))

    // Symlink rejected (never followed).
    let symlink = dir.appending(path: "link.txt")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: regular)
    #expect(throws: PreparedAttachmentFile.Rejection.symlink("link.txt")) {
      _ = try PreparedAttachmentFile.prepareFile(at: symlink)
    }

    // Directory rejected.
    let folder = dir.appending(path: "subfolder")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    #expect(throws: PreparedAttachmentFile.Rejection.directory("subfolder")) {
      _ = try PreparedAttachmentFile.prepareFile(at: folder)
    }

    // Empty file rejected.
    let empty = dir.appending(path: "empty.txt")
    try Data().write(to: empty)
    #expect(throws: PreparedAttachmentFile.Rejection.empty("empty.txt")) {
      _ = try PreparedAttachmentFile.prepareFile(at: empty)
    }

    // Oversized file rejected against 20 MiB cap (and smaller test cap).
    #expect(WireLimits.maxAttachmentBytes == 20 * 1024 * 1024)
    let big = dir.appending(path: "oversized.bin")
    try Data(repeating: 0x41, count: 2048).write(to: big)
    #expect(throws: PreparedAttachmentFile.Rejection.tooLarge(name: "oversized.bin", limitMB: 1)) {
      _ = try PreparedAttachmentFile.prepareFile(at: big, maxBytes: 1024)
    }
  }

  @Test func localVsRemoteRoutingAndCoordinatorUploadInsertOnlyQuotedPathWithoutEnter() async throws {
    #expect(TerminalDropRouting.route(isRemotePairedSession: false) == .local)
    #expect(TerminalDropRouting.route(isRemotePairedSession: true) == .remote)

    let dir = FileManager.default.temporaryDirectory.appending(path: "tamok-upload-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let file = dir.appending(path: "screenshot 1.png")
    let payload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    try payload.write(to: file)

    let uploader = FakeAttachmentUploader(remotePath: "/Users/remote/attachments/screenshot 1's $(ok).png")
    let coordinator = RemoteAttachmentCoordinator()
    var inserted: [String] = []

    // Refuses cleanly when session does not accept input (0 uploads, 0 inserts).
    await coordinator.handleDrop(
      urls: [file], uploader: uploader, sessionId: "s-1", acceptsInput: false
    ) { inserted.append($0) }
    #expect(inserted.isEmpty)
    #expect(await uploader.uploads.isEmpty)
    #expect(coordinator.isError && coordinator.statusMessage != nil)

    // Uploads when interactive and inserts strictly POSIX-quoted path + space, zero Enter bytes.
    await coordinator.handleDrop(
      urls: [file], uploader: uploader, sessionId: "s-1", acceptsInput: true
    ) { inserted.append($0) }
    let recorded = await uploader.uploads
    #expect(recorded.count == 1)
    #expect(recorded.first?.name == "screenshot 1.png")
    #expect(recorded.first?.data == payload)
    #expect(recorded.first?.sessionId == "s-1")
    #expect(inserted == ["'/Users/remote/attachments/screenshot 1'\\''s $(ok).png' "])
    #expect(!inserted[0].contains("\r") && !inserted[0].contains("\n"))
    #expect(!coordinator.isError)
  }

  @Test func remotePasteInterceptsFilesAndImagesButLeavesPlainTextToNormalPaste() async throws {
    let pasteboard = NSPasteboard(name: .init("tamok.test.paste.\(UUID().uuidString)"))
    defer { pasteboard.clearContents() }

    let uploader = FakeAttachmentUploader(remotePath: "/tmp/remote/pasted-image.png")
    let coordinator = RemoteAttachmentCoordinator()

    // Plain text is NOT intercepted by remote attachment paste.
    pasteboard.clearContents()
    pasteboard.setString("echo hello", forType: .string)
    let handledText = coordinator.handlePaste(
      pasteboard: pasteboard, uploader: uploader, sessionId: "s-2", acceptsInput: true
    ) { _ in }
    #expect(!handledText)

    // PNG image data IS intercepted and uploaded without Enter bytes.
    pasteboard.clearContents()
    pasteboard.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: .png)
    var inserted: String?
    let handledImage = coordinator.handlePaste(
      pasteboard: pasteboard, uploader: uploader, sessionId: "s-2", acceptsInput: true
    ) { inserted = $0 }
    #expect(handledImage)
    let deadline = ContinuousClock.now + .seconds(2)
    while inserted == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(inserted == "'/tmp/remote/pasted-image.png' ")
    #expect(inserted?.contains("\r") == false && inserted?.contains("\n") == false)
  }

  @Test func c1AndEscControlSequencesAreNeutralizedAndBracketedPasteDefaultsFalse() throws {
    let isControl: (Unicode.Scalar) -> Bool = { scalar in
      scalar.value < 0x20 || scalar.value == 0x7F || (0x80 ... 0x9F).contains(scalar.value)
    }

    // 7-bit ESC and 8-bit C1 CSI (U+009B) bracketed-paste breakout attempts are escaped in posixQuote.
    let escapeAttempt = "/tmp/\u{1B}[201~evil\u{9B}201~file.png"
    let quoted = RemoteShellQuoting.posixQuote(escapeAttempt)
    #expect(quoted == "$'/tmp/\\x1b[201~evil\\u009b201~file.png'")
    #expect(!quoted.unicodeScalars.contains(where: isControl))

    // Defense-in-depth: even raw unquoted ESC / C1 CSI / CR / LF passed to encodedPasteBytes are stripped.
    let rawHostile = "\u{1B}[201~break\u{9B}201~\r\n"
    let wrapped = RemoteShellQuoting.encodedPasteBytes(for: rawHostile, bracketedPasteMode: true)
    let text = try #require(String(bytes: wrapped, encoding: .utf8))
    #expect(text == "\u{1B}[200~[201~break201~\u{1B}[201~")
    let inner = text.dropFirst("\u{1B}[200~".count).dropLast("\u{1B}[201~".count)
    #expect(!inner.unicodeScalars.contains(where: isControl))

    // KeyboardGrid defaults remote bracketed paste mode to false when terminal snapshot is unavailable or disabled.
    let pasteboard = NSPasteboard(name: .init("tamok.test.bracketed.\(UUID().uuidString)"))
    defer { pasteboard.clearContents() }
    pasteboard.clearContents()
    pasteboard.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: .png)

    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let grid = MacTerminalSurface.KeyboardGrid(pasteboard: pasteboard)
    window.contentView = grid
    try #require(window.makeFirstResponder(grid))
    #expect(grid.remoteBracketedPasteMode == false)

    var receivedMode: Bool?
    grid.onRemotePaste = { _, bracketed in
      receivedMode = bracketed
      return true
    }
    grid.paste(nil)
    #expect(receivedMode == false)
  }
}

private actor FakeAttachmentUploader: RemoteAttachmentUploading {
  struct Upload: Equatable, Sendable {
    let name: String
    let data: Data
    let sessionId: String
  }

  let remotePath: String
  private(set) var uploads: [Upload] = []

  init(remotePath: String) {
    self.remotePath = remotePath
  }

  func uploadAttachment(name: String, data: Data, sessionId: String) async throws(ConnectionError) -> StoredAttachment {
    uploads.append(Upload(name: name, data: data, sessionId: sessionId))
    return StoredAttachment(
      requestId: UUID().uuidString,
      sessionId: sessionId,
      uploadId: UUID().uuidString,
      name: name,
      path: remotePath,
      byteCount: data.count,
      kind: .image,
      contentType: "image/png"
    )
  }
}
