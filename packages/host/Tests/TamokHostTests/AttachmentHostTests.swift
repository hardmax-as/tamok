import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Attachments and previews over a real server (TAM-25): an upload is chunked, answered with the stored path,
/// and audited once with its name and size; the message that carries the path reaches the fake agent; previews
/// of the fixture repository's image and notes are served, and sensitive files are refused.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct AttachmentHostTests {
  @Test func uploadThenSendGivesTheAgentAPathToARealFile() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, device) = try await connected(host)
    defer { client.close() }
    let png = FixtureAttachments.loginScreenPNG()
    let chunks = AttachmentStoreTests.chunks(png, name: "IMG_0042.png", size: WireLimits.attachmentChunkBytes / 16)
    #expect(chunks.count > 1)
    var stored: StoredAttachment?
    for (index, chunk) in chunks.enumerated() {
      try await client.send(.uploadAttachment(requestId: "u\(index)", sessionId: "fixture:docs", chunk: chunk))
      let frames = try await client.receive { $0.contains { $0.writeResult("u\(index)") != nil } }
      #expect(frames.compactMap { $0.writeResult("u\(index)") }.first == .some(nil))
      stored = frames.compactMap(\.storedAttachment).first ?? stored
    }
    let file = try #require(stored)
    #expect(file.requestId == "u\(chunks.count - 1)")
    #expect(try Data(contentsOf: URL(fileURLWithPath: file.path)) == png)
    #expect(file.path.hasPrefix(host.runtime.config.dataDirectory.appendingPathComponent("attachments").path))

    let text = "What is wrong on this page?\n\(file.path)"
    try await client.send(.sendText(requestId: "s1", sessionId: "fixture:docs", text: text))
    #expect(try await client.receive { $0.writeResult("s1") } == nil)
    #expect(await host.fixture.recordedWrites.contains(.text(sessionID: "docs", text: text)))

    let audit = await host.runtime.audit.entries()
    let upload = try #require(audit.first { $0.kind == .uploadAttachment })
    #expect(audit.count { $0.kind == .uploadAttachment } == 1, "one entry per file, not per chunk")
    #expect(upload.deviceId == device.deviceId)
    #expect(upload.byteCount == png.count)
    #expect(upload.detail == "\(file.name), \(png.count) bytes")
    #expect(upload.result == "ok")
  }

  @Test func refusedUploadsAreAuditedAndUnknownSessionsRefused() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    let zip = AttachmentChunk(
      uploadId: "z", name: "a.zip", totalBytes: 4, offset: 0, data: Data([0x50, 0x4B, 3, 4]), isLast: true
    )
    try await client.send(.uploadAttachment(requestId: "z1", sessionId: "fixture:docs", chunk: zip))
    #expect(try await client.receive { $0.writeResult("z1") }?.code == .refused)
    try await client.send(.uploadAttachment(requestId: "z2", sessionId: "fixture:nope", chunk: zip))
    #expect(try await client.receive { $0.writeResult("z2") }?.code == .unknownSession)
    let entries = await host.runtime.audit.entries().filter { $0.kind == .uploadAttachment }
    #expect(entries.map(\.result) == ["refused", "unknownSession"])
    #expect(entries.allSatisfy { $0.detail == "a.zip, 4 bytes" })
  }

  @Test func previewsServeTheFixtureImageAndNotesAndRefuseSecrets() async throws {
    let worktrees = ChangesHostTests.worktrees()
    defer { try? FileManager.default.removeItem(at: worktrees.directory.deletingLastPathComponent()) }
    try await worktrees.seed()
    try Data("TOKEN=hunter2\n".utf8).write(to: URL(fileURLWithPath: worktrees.root + "/.env"))
    let host = try await TestHost.start(changes: worktrees.service())
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }

    #if canImport(ImageIO)
      let thumb = FileReadRequest(path: FixtureAttachments.imagePath, thumbnailPixels: 120)
      try await client.send(.readFile(requestId: "r1", sessionId: "fixture:auth", request: thumb))
      let frames = try await client.receive { $0.contains { $0.writeResult("r1") != nil } }
      let content = try #require(frames.compactMap(\.fileContent).first)
      #expect(content.isThumbnail && content.isLast)
      #expect(content.contentType == "image/jpeg")
      #expect(Array(content.data.prefix(3)) == [0xFF, 0xD8, 0xFF])
      #expect(frames.last?.writeResult("r1") == .some(nil))
    #endif

    let full = FileReadRequest(path: worktrees.root + "/" + FixtureAttachments.imagePath)
    try await client.send(.readFile(requestId: "r2", sessionId: "fixture:auth", request: full))
    let image = try #require(try await client.receive { $0.fileContent })
    #expect(image.data == FixtureAttachments.loginScreenPNG() && image.isLast && !image.isThumbnail)

    let notesRequest = FileReadRequest(path: FixtureAttachments.notesPath)
    try await client.send(.readFile(requestId: "r3", sessionId: "fixture:auth", request: notesRequest))
    let notes = try #require(try await client.receive { $0.fileContent })
    #expect(notes.kind == .markdown)
    #expect(String(data: notes.data, encoding: .utf8) == FixtureAttachments.notes)

    for (id, path) in [("r4", ".env"), ("r5", "../../../../etc/hosts"), ("r6", "/etc/hosts")] {
      try await client.send(.readFile(requestId: id, sessionId: "fixture:auth", request: FileReadRequest(path: path)))
      #expect(try await client.receive { $0.writeResult(id) }?.code == .refused, "\(path)")
    }
    try await client.send(.readFile(requestId: "r7", sessionId: "fixture:auth", request: FileReadRequest(path: "src")))
    #expect(try await client.receive { $0.writeResult("r7") }?.code == .refused)
    #expect(await host.runtime.audit.entries().isEmpty, "previews are reads, never audited")
  }

  @Test func embeddedImageReadsStayScopedOverThePreviewEndpoint() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let data = try Fixture.data("real/claude/tool-image.jsonl")
    let cache = host.runtime.registry.transcriptImages
    let entries = TranscriptImages.$store.withValue(cache.writer(for: "fixture:docs")) {
      ClaudeParsers.transcript(data, limit: 10)
    }
    let id = try #require(entries.first?.toolResult?.imageIDs.first)
    let (client, reader) = try await connected(host)
    defer { client.close() }
    try await client.send(.readFile(requestId: "full", sessionId: "fixture:docs", request: .init(path: id)))
    let frames = try await client.receive { $0.contains { $0.writeResult("full") != nil } }
    let content = try #require(frames.compactMap(\.fileContent).first)
    #expect(content.kind == .image && content.contentType == "image/png" && content.isLast)
    try await client.send(.readFile(requestId: "other", sessionId: "fixture:auth", request: .init(path: id)))
    #expect(try await client.receive { $0.writeResult("other") }?.previewRefusal == .notFound)

    let (owner, _) = try await connected(host)
    defer { owner.close() }
    _ = try await settingsRequest(owner, .revokeDevice(requestId: "unpair", deviceId: reader.deviceId))
    let preview = ClientFrame.readFile(requestId: "preview", sessionId: "fixture:docs", request: .init(path: id))
    try? await client.send(preview)
    await client.expectServerClose { frame in
      #expect(frame.fileContent == nil)
    }
    try await owner.send(preview)
    let ownerPreview = try await owner.receive { $0.fileContent }
    #expect(ownerPreview.data == content.data && ownerPreview.requestId == "preview")
  }

  @Test func retentionIsAHostSettingThePhoneCanChange() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    #expect(await host.runtime.attachments.retentionDays == 7)
    let change = SettingChange(key: HostSettingKey.attachmentRetentionDays, value: .string("30"))
    try await client.send(.updateSettings(requestId: "t1", changes: [change]))
    let frames = try await client.receive { $0.contains { $0.writeResult("t1") != nil } }
    #expect(frames.last?.writeResult("t1") == .some(nil))
    #expect(await host.runtime.attachments.retentionDays == 30)
    let bad = SettingChange(key: HostSettingKey.attachmentRetentionDays, value: .string("3"))
    try await client.send(.updateSettings(requestId: "t2", changes: [bad]))
    #expect(try await client.receive { $0.writeResult("t2") }?.code != nil)
    try await client.send(.readSettings(requestId: "t3"))
    let settings = try await client.receive { $0.contains { $0.writeResult("t3") != nil } }
    let value = settings.compactMap { frame -> HostSettings? in
      if case let .settings(value) = frame {
        return value
      }
      return nil
    }.last
    #expect(value?.attachmentRetentionDays == 30)
  }

  private func connected(_ host: TestHost) async throws -> (WSClient, PairResponse) {
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    return (client, device)
  }
}

extension ServerFrame {
  var storedAttachment: StoredAttachment? {
    guard case let .attachmentStored(value) = self else { return nil }
    return value
  }

  var fileContent: FileContent? {
    guard case let .fileContent(value) = self else { return nil }
    return value
  }
}
