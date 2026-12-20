import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TranscriptFilePolicyTests {
  @Test func theReasonSurvivesAFileRefusal() {
    #expect(FileAccessPolicy.Denial.outsideRoots.message == "Outside this session's folders")
    #expect(FileAccessPolicy.Denial.notFound.message == "File not found")
  }

  @Test func explicitlyReadMemoryFileHasAnExactReferenceInChat() throws {
    let path = "~/.claude/projects/example/memory/tamok-mac-app-vision.md"
    let line = JSONTest.line(["type": "assistant", "uuid": "call", "message": ["content": [
      ["type": "tool_use", "id": "read", "name": "Read", "input": ["file_path": path]],
    ]]])
    let entry = try #require(ClaudeParsers.transcript(Data(line.utf8), limit: 1).first)
    #expect(FileReferences.references(in: entry).map(\.path) == [path])
  }
}

extension TranscriptFilePolicyTests {
  struct PreviewFixture {
    let tree: FileAccessPolicyTests.Tree
    let service: AttachmentService
    let session: SessionSummary

    init() throws {
      let tree = try FileAccessPolicyTests.tree()
      self.tree = tree
      service = AttachmentService(
        store: AttachmentStore(dataDirectory: tree.base),
        changes: ChangesService(rootOverride: { _ in tree.worktree }),
        policy: tree.policy
      )
      session = SessionSummary(
        id: "mine",
        title: "Example",
        agent: "claude",
        source: "fixture",
        cwd: tree.worktree,
        state: .idle,
        statusSource: .stateFile,
        updatedAt: .now
      )
    }

    func read(_ path: String, entries: [TranscriptEntry]) async throws -> FilePreviewReader.Chunk {
      try await service.read(.init(path: path), session: session) { entries }
    }

    func tool(_ name: String, _ path: String) throws -> TranscriptEntry {
      let line = JSONTest.line(["type": "assistant", "uuid": "entry", "message": ["content": [
        ["type": "tool_use", "id": "call", "name": name, "input": ["file_path": path]],
      ]]])
      return try #require(ClaudeParsers.transcript(Data(line.utf8), limit: 1).first)
    }
  }

  @Test func structuredOperandsStayVisibleButCannotGrantAccessToMemoryNotes() async throws {
    let fixture = try PreviewFixture()
    defer { try? FileManager.default.removeItem(at: fixture.tree.base) }
    let note = "~/.claude/projects/example/memory/tamok-mac-app-vision.md"
    try fixture.tree.write(fixture.tree.home + String(note.dropFirst()), "# Vision")
    for name in ["Read", "Write", "Edit"] {
      let entry = try fixture.tool(name, note)
      #expect(FileReferences.references(in: entry).map(\.path) == [note])
      await #expect(throws: WireError(preview: .outsideFolders)) { try await fixture.read(note, entries: [entry]) }
      let rows = await fixture.service.addFileSizes(to: [entry], session: fixture.session, images: TranscriptImages())
      #expect(rows.first?.fileSizes?[note] == nil)
      #expect(rows.first?.fileRefusals?[note] == .outsideFolders)
    }
  }

  @Test func secretFilesStayDeniedDespiteToolAccess() async throws {
    let fixture = try PreviewFixture()
    defer { try? FileManager.default.removeItem(at: fixture.tree.base) }
    for suffix in [
      ".env.local",
      ".ssh/note.md",
      ".aws/readme.txt",
      ".claude/.credentials.json",
      ".agent/Settings.JSON",
      ".agent/sub/config.json",
      "server.pem",
      "deploy.p8",
      "client.p12",
      "dev.key",
      "id_ed25519.pub",
      "credentials.json",
      "login.keychain-db",
      "Library/Keychains/note.md",
    ] {
      let path = fixture.tree.home + "/" + suffix
      try fixture.tree.write(path)
      await #expect(throws: WireError(preview: .sensitive)) { try await fixture.read(
        path,
        entries: [fixture.tool("Write", path)]
      ) }
    }
  }

  @Test func namedTemporaryImagesKeepTheirOriginalScopeAndSizeCap() async throws {
    let fixture = try PreviewFixture()
    defer { try? FileManager.default.removeItem(at: fixture.tree.base) }
    let path = fixture.tree.temporary + "/shot.png"
    let entry = try fixture.tool("Read", path)
    try FixtureAttachments.loginScreenPNG().write(to: URL(fileURLWithPath: path))
    #expect(try await fixture.read(path, entries: [entry]).kind == .image)
    await #expect(throws: WireError(preview: .outsideFolders)) { try await fixture.read(path, entries: []) }
    let file = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    try file.truncate(atOffset: UInt64(WireLimits.maxAttachmentBytes + 1))
    try file.close()
    await #expect(throws: WireError(preview: .tooLarge)) { try await fixture.read(path, entries: [entry]) }
  }

  @Test func patchTargetsComeFromHeadersOnly() async throws {
    let fixture = try PreviewFixture()
    defer { try? FileManager.default.removeItem(at: fixture.tree.base) }
    let file = fixture.tree.home + "/notes.txt"
    let patch = "*** Begin Patch\n*** Update File: " + file + "\n@@\n+*** Add File: /other/file\n*** End Patch"
    let raw = JSONTest.line(["type": "response_item", "payload": [
      "type": "custom_tool_call",
      "name": "apply_patch",
      "call_id": "call",
      "input": patch,
    ]])
    let entries = CodexParsers.transcript(Data(raw.utf8), limit: 10)
    #expect(entries.first?.toolFilePaths == [file])
    await #expect(throws: WireError(preview: .outsideFolders)) { try await fixture.read(file, entries: entries) }
  }
}

extension TranscriptFilePolicyTests {
  @Test func anInScopeMessageIncludesFileSizeWithoutAToolGrant() async throws {
    let fixture = try PreviewFixture()
    defer { try? FileManager.default.removeItem(at: fixture.tree.base) }
    let path = fixture.tree.worktree + "/notes.md"
    try fixture.tree.write(path, "Notes")
    let message = TranscriptEntry(id: "done", role: .assistant, text: "Saved " + path)
    let rows = await fixture.service.addFileSizes(
      to: [message],
      session: fixture.session,
      images: TranscriptImages()
    )
    #expect(rows.first?.fileSizes?[path] == 5)
  }

  @Test func missingDirectoryAndFailedToolHaveDistinctRefusals() async throws {
    let fixture = try PreviewFixture()
    defer { try? FileManager.default.removeItem(at: fixture.tree.base) }
    let missing = fixture.tree.worktree + "/missing.md"
    await #expect(throws: WireError(preview: .notFound)) {
      try await fixture.read(missing, entries: [fixture.tool("Read", missing)])
    }
    let folder = fixture.tree.worktree + "/docs"
    await #expect(throws: WireError(preview: .notRegular)) { try await fixture.read(folder, entries: []) }
    let path = fixture.tree.home + "/notes.txt"
    var failed = try fixture.tool("Edit", path)
    failed.toolResult = ToolResult(failed: true, endedAt: .now)
    await #expect(throws: WireError(preview: .outsideFolders)) { try await fixture.read(path, entries: [failed]) }
  }

  @Test func symlinkToAnAbsentExternalTargetIsDeniedBeforeExistenceLookup() async throws {
    let fixture = try PreviewFixture()
    defer { try? FileManager.default.removeItem(at: fixture.tree.base) }
    let alias = fixture.tree.worktree + "/note.md"
    try fixture.tree.link(alias, to: fixture.tree.home + "/absent.md")
    let tool = try fixture.tool("Read", alias)
    await #expect(throws: WireError(preview: .outsideFolders)) { try await fixture.read(alias, entries: [tool]) }
    let rows = await fixture.service.addFileSizes(to: [tool], session: fixture.session, images: TranscriptImages())
    #expect(rows.first?.fileRefusals?[alias] == .outsideFolders)
  }

  @Test func theReaderRejectsAReplacedDirectoryAndLeaf() throws {
    let tree = try FileAccessPolicyTests.tree()
    defer { try? FileManager.default.removeItem(at: tree.base) }
    let directory = tree.worktree + "/docs/test"
    let target = directory + "/notes.md"
    try tree.write(target, "original")
    let location = try tree.policy
      .locate(target, worktree: tree.worktree, attachments: nil) { _ in false }
    let files = FileManager.default
    try files.moveItem(atPath: directory, toPath: directory + "-old")
    try tree.link(directory, to: directory + "-old")
    #expect(throws: WireError.self) {
      try PreviewFile(path: location.path, requiresOwnedFile: location.requiresOwnedFile)
    }
    try files.removeItem(atPath: directory)
    try files.moveItem(atPath: directory + "-old", toPath: directory)
    try files.removeItem(atPath: target)
    try tree.link(target, to: tree.home + "/notes.txt")
    #expect(throws: WireError.self) {
      try PreviewFile(path: location.path, requiresOwnedFile: location.requiresOwnedFile)
    }
  }
}

extension TranscriptFilePolicyTests {
  @Test func transcriptOperandsCannotDiscloseHomeFileContentsExistenceOrSize() async throws {
    let fixture = try PreviewFixture()
    defer { try? FileManager.default.removeItem(at: fixture.tree.base) }
    for name in ["notes.txt", "does-not-exist.txt"] {
      let path = fixture.tree.home + "/" + name
      let entry = try fixture.tool("Read", path)
      await #expect(throws: WireError(preview: .outsideFolders)) { try await fixture.read(path, entries: [entry]) }
      let rows = await fixture.service.addFileSizes(
        to: [entry], session: fixture.session, images: TranscriptImages()
      )
      #expect(rows.first?.fileSizes?[path] == nil)
      #expect(rows.first?.fileRefusals?[path] == .outsideFolders)
      #expect(rows.first?.toolFilePaths == [path])
    }
  }
}
