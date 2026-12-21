import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Uploads on the host (TAM-25): chunks in order into a per-session folder in the data directory (0700/0600),
/// the size cap, the type allow-list by magic bytes, clean names, and the retention purge.
@Suite(.timeLimit(.minutes(5)))
struct AttachmentStoreTests {
  static let png = FixtureAttachments.loginScreenPNG()
  static let date = Date(timeIntervalSince1970: 1_795_852_800) // 2026-11-28T08:00:00Z

  static func chunks(_ data: Data, name: String, uploadId: String = "up-1", size: Int) -> [AttachmentChunk] {
    stride(from: 0, to: data.count, by: size).map { offset in
      let end = min(offset + size, data.count)
      return AttachmentChunk(
        uploadId: uploadId, name: name, totalBytes: data.count, offset: offset, data: data[offset ..< end],
        isLast: end == data.count
      )
    }
  }

  func upload(_ store: AttachmentStore, _ data: Data, name: String, size: Int = 4096) async throws
    -> AttachmentStore.StoredFile?
  {
    var stored: AttachmentStore.StoredFile?
    for chunk in Self.chunks(data, name: name, size: size) {
      stored = try await store.receive(chunk, sessionId: "fixture:auth", deviceId: "d1")
    }
    return stored
  }

  @Test func chunksBecomeOnePrivateFileInTheSessionsFolder() async throws {
    let data = try makeTempDirectory()
    let store = AttachmentStore(dataDirectory: data, now: { Self.date })
    let stored = try #require(try await upload(store, Self.png, name: "My Screen Shot.PNG"))
    #expect(stored.kind == .image)
    #expect(stored.contentType == "image/png")
    #expect(stored.byteCount == Self.png.count)
    #expect(stored.name.hasSuffix("-My-Screen-Shot.png"))
    #expect(stored.path.hasPrefix(data.appendingPathComponent("attachments").path + "/fixture_auth-"))
    #expect(try Data(contentsOf: URL(fileURLWithPath: stored.path)) == Self.png)
    #expect(SecureFile.permissions(of: URL(fileURLWithPath: stored.path)) == 0o600)
    #expect(SecureFile.permissions(of: store.folder(for: "fixture:auth")) == 0o700)
    #expect(!stored.path.contains(" "), "a path without spaces reads cleanly in a prompt")
  }

  @Test func textAndPdfAreAllowedBinaryAndHeicAreNot() async throws {
    let store = try AttachmentStore(dataDirectory: makeTempDirectory())
    let text = try await upload(store, Data("# Plan\n\nShip it.\n".utf8), name: "plan.md")
    #expect(text?.kind == .markdown)
    let pdf = try await upload(store, Data("%PDF-1.7\n%âãÏÓ\n".utf8), name: "spec")
    #expect(pdf?.kind == .pdf)
    #expect(pdf?.name.hasSuffix("-spec.pdf") == true)
    let zip = Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x01, 0x02, 0x03])
    await #expect(throws: WireError.self) { _ = try await upload(store, zip, name: "photo.png") }
    let heic = Data([0, 0, 0, 0x18] + Array("ftypheic".utf8) + [0, 0, 0, 0])
    await #expect(throws: WireError.self) { _ = try await upload(store, heic, name: "IMG_0001.HEIC") }
    let partial = store.directory.appendingPathComponent(".partial")
    #expect((try? FileManager.default.contentsOfDirectory(atPath: partial.path))?.isEmpty == true)
  }

  @Test func tooLargeOutOfOrderAndIncompleteUploadsAreRefused() async throws {
    let store = try AttachmentStore(dataDirectory: makeTempDirectory())
    let huge = AttachmentChunk(
      uploadId: "big", name: "a.png", totalBytes: WireLimits.maxAttachmentBytes + 1, offset: 0, data: Data([1]),
      isLast: false
    )
    await #expect(throws: WireError(code: .tooLarge, message: "Attachments can be at most 20 MB")) {
      _ = try await store.receive(huge, sessionId: "s", deviceId: "d")
    }
    let parts = Self.chunks(Self.png, name: "a.png", uploadId: "u2", size: 4096)
    _ = try await store.receive(parts[0], sessionId: "s", deviceId: "d")
    await #expect(throws: WireError.self) { _ = try await store.receive(parts[2], sessionId: "s", deviceId: "d") }
    // After a refusal the upload is gone: starting over works.
    var stored: AttachmentStore.StoredFile?
    for part in parts {
      stored = try await store.receive(part, sessionId: "s", deviceId: "d")
    }
    #expect(stored?.byteCount == Self.png.count)
    var early = parts[0]
    early.uploadId = "u3"
    early.isLast = true
    await #expect(throws: WireError.self) { _ = try await store.receive(early, sessionId: "s", deviceId: "d") }
  }

  @Test func aRepeatedChunkIsAcceptedOnceAndTheUploadContinues() async throws {
    let store = try AttachmentStore(dataDirectory: makeTempDirectory())
    let parts = Self.chunks(Self.png, name: "a.png", uploadId: "u", size: 4096)
    try #require(parts.count > 2)
    _ = try await store.receive(parts[0], sessionId: "s", deviceId: "d")
    // The answers were lost: the phone sends the same chunk again, then goes on from there.
    _ = try await store.receive(parts[0], sessionId: "s", deviceId: "d")
    var stored: AttachmentStore.StoredFile?
    for part in parts.dropFirst() {
      stored = try await store.receive(part, sessionId: "s", deviceId: "d")
    }
    let file = try #require(stored)
    #expect(try Data(contentsOf: URL(fileURLWithPath: file.path)) == Self.png)

    let last = try #require(parts.last)
    let again = try #require(try await store.receive(last, sessionId: "s", deviceId: "d"))
    #expect(again.path == file.path && again.isRepeat)
    let folder = store.folder(for: "s").path
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder).count == 1, "the file is stored once")

    try FileManager.default.removeItem(atPath: file.path)
    await #expect(throws: WireError.self, "the host no longer has it") {
      _ = try await store.receive(last, sessionId: "s", deviceId: "d")
    }
    await #expect(throws: WireError.self, "another device") {
      _ = try await store.receive(last, sessionId: "s", deviceId: "other")
    }
  }

  @Test func aSlowUploadIsStaleOnlyAfterItStops() async throws {
    let clock = Mutex(Self.date)
    let store = try AttachmentStore(dataDirectory: makeTempDirectory()) { clock.withLock { $0 } }
    let parts = Self.chunks(Self.png, name: "a.png", uploadId: "slow", size: Self.png.count / 3 + 1)
    try #require(parts.count == 3)
    for part in parts.dropLast() {
      _ = try await store.receive(part, sessionId: "s", deviceId: "d")
      clock.withLock { $0 += AttachmentStore.staleUpload - 1 }
      await store.purge()
    }
    #expect(try await store.receive(parts[2], sessionId: "s", deviceId: "d")?.byteCount == Self.png.count)
  }

  @Test func namesAreCleaned() {
    #expect(AttachmentStore.cleanName("../../.ssh/id rsa", extension: nil) == "id-rsa.txt")
    #expect(AttachmentStore.cleanName(".env", extension: nil) == "env.txt")
    #expect(AttachmentStore.cleanName("Skjermbilde 2026.heic", extension: "jpg") == "Skjermbilde-2026.jpg")
    #expect(AttachmentStore.cleanName("", extension: "png") == "attachment.png")
    #expect(AttachmentStore.cleanName("server.pem", extension: nil) == "server.txt")
    #expect(AttachmentStore.cleanName("notes.md", extension: nil) == "notes.md")
  }

  @Test func purgeDeletesFilesOlderThanTheRetention() async throws {
    let store = try AttachmentStore(dataDirectory: makeTempDirectory(), retentionDays: 7) { Self.date }
    let old = try #require(try await upload(store, Self.png, name: "old.png"))
    let fresh = try #require(try await upload(store, Data("hi\n".utf8), name: "fresh.txt"))
    let eightDaysAgo = Self.date.addingTimeInterval(-8 * 86400)
    try FileManager.default.setAttributes([.modificationDate: eightDaysAgo], ofItemAtPath: old.path)
    try FileManager.default.setAttributes([.modificationDate: Self.date], ofItemAtPath: fresh.path)
    await store.setRetention(days: 0)
    #expect(await store.purge() == 0, "0 keeps attachments")
    await store.setRetention(days: 7)
    #expect(await store.purge() == 1)
    #expect(!FileManager.default.fileExists(atPath: old.path))
    #expect(FileManager.default.fileExists(atPath: fresh.path))
  }

  @Test func snifferReadsMagicBytesNotNames() {
    #expect(FileSniffer.sniff(Self.png, name: "notes.txt").kind == .image)
    #expect(FileSniffer.sniff(Data([0xFF, 0xD8, 0xFF, 0xE0]), name: "x").contentType == "image/jpeg")
    #expect(FileSniffer.sniff(Data("GIF89a....".utf8), name: "x").contentType == "image/gif")
    #expect(FileSniffer.sniff(Data("RIFF\0\0\0\0WEBPVP8 ".utf8), name: "x").contentType == "image/webp")
    #expect(FileSniffer.sniff(Data("# Hi".utf8), name: "README.md").kind == .markdown)
    #expect(FileSniffer.sniff(Data("æøå ok".utf8), name: "a.png").kind == .text)
    #expect(FileSniffer.sniff(Data([0x00, 0x01, 0x02]), name: "a.txt").kind == .unknown)
    // A multi-byte character cut at the end of the head is still text.
    #expect(FileSniffer.isText(Array("blåbær".utf8).dropLast()))
  }
}
