import Foundation
import Synchronization
@testable import TamokClient
import TamokProtocol
import Testing

/// Attachments and previews in the client (TAM-25): finding file paths in transcript text, the message that
/// carries uploaded paths, chunked uploads and reads through `HostConnection`, and the thumbnail cache.
@Suite(.timeLimit(.minutes(5)))
struct AttachmentClientTests {
  struct Live {
    let store: HostStore
    let connection: HostConnection
    let host: DemoHost
  }

  func live() async -> Live {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    _ = await connection.waitUntilLive(timeout: .seconds(2))
    return Live(store: store, connection: connection, host: host)
  }

  // MARK: Finding paths

  @Test func findsImagesAndFilesTheTextNames() {
    let text = """
    Saved /Users/demo/dev/shop/docs/login.png and ~/Desktop/shot.JPG.
    ![Release page](docs/release/hero.png) Notes are in NOTES.md, see also ./plan/v2.md.
    """
    #expect(FileReferences.scan(text) == [
      FileReference(path: "/Users/demo/dev/shop/docs/login.png", kind: .image),
      FileReference(path: "~/Desktop/shot.JPG", kind: .image),
      FileReference(path: "docs/release/hero.png", kind: .image),
      FileReference(path: "NOTES.md", kind: .document),
    ])
  }

  /// The app quotes attachment paths with spaces; the whole quoted path is one reference, never its tail.
  @Test func quotedPathsWithSpacesAreOneReference() {
    let text = "Look\n\"/Users/a/Library/Application Support/Tamok/attachments/s-1/x-photo.jpg\""
    #expect(FileReferences.scan(text) == [
      FileReference(path: "/Users/a/Library/Application Support/Tamok/attachments/s-1/x-photo.jpg", kind: .image),
    ])
  }

  @Test func ignoresUrlsSchemesUnknownTypesAndCapsTheCount() {
    #expect(FileReferences.scan("See https://example.com/a.png and data:image/png;base64,xx").isEmpty)
    #expect(FileReferences.scan("![x](https://example.com/b.png) ![y](file:///etc/c.png)").isEmpty)
    #expect(FileReferences.scan("Built /tmp/out.zip and src/main.swift, version 1.2").isEmpty)
    #expect(FileReferences.scan("a.png b.png a.png").map(\.path) == ["a.png", "b.png"], "no duplicates")
    #expect(FileReferences.scan("1.png 2.png 3.png 4.png 5.png 6.png").count == FileReferences.maxPerEntry)
    #expect(FileReferences.scan("plan.md: done")[0].name == "plan.md")
  }

  // MARK: The message

  @Test func pathsFollowTheTextAndPathsWithSpacesAreQuoted() {
    #expect(AttachmentRules.message(text: "Why?", paths: ["/d/a.jpg"]) == "Why?\n/d/a.jpg")
    #expect(AttachmentRules.message(text: "  ", paths: ["/d/a.jpg", "/d/b.pdf"]) == "/d/a.jpg\n/d/b.pdf")
    #expect(AttachmentRules.message(text: "x", paths: ["/Users/a/Application Support/b.png"])
      == "x\n\"/Users/a/Application Support/b.png\"")
  }

  // MARK: Transfers

  @Test func uploadsInChunksAndReturnsTheStoredPath() async throws {
    let live = await live()
    let (connection, host) = (live.connection, live.host)
    defer { Task { await connection.stop() } }
    let data = Data(repeating: 0x41, count: WireLimits.attachmentChunkBytes * 2 + 10)
    let fractions = Fractions()
    let stored = try await connection.uploadAttachment(name: "log.txt", data: data, sessionId: "demo-notes") {
      await fractions.add($0)
    }
    #expect(stored.path.hasPrefix(DemoFiles.attachmentsFolder))
    #expect(stored.byteCount == data.count)
    #expect(await fractions.values.count == 3)
    #expect(await fractions.values.last == 1)
    #expect(await host.uploads[stored.path]?.data == data)
  }

  @Test func savesAnUploadInTheSessionsFolderOnceAndNeverOverAFile() async throws {
    let live = await live()
    let (connection, host, store) = (live.connection, live.host, live.store)
    defer { Task { await connection.stop() } }
    #expect(store.sessions["demo-notes"]?.repositoryAttachmentTarget != nil)
    let data = Data("design".utf8)
    let stored = try await connection.uploadAttachment(name: "design.txt", data: data, sessionId: "demo-notes")
    let target = try #require(store.sessions["demo-notes"]?.repositoryAttachmentTarget)
    await #expect(throws: ConnectionError.self, "a session that moved since the choice") {
      try await connection.storeAttachmentInRepository(
        storedName: stored.name, path: "attachments/design.txt", target: .init(
          folder: "/Users/demo/dev/other",
          identity: target.identity
        ),
        operationId: "op-1", sessionId: "demo-notes"
      )
    }
    let saved = try await connection.storeAttachmentInRepository(
      storedName: stored.name, path: "attachments/design.txt", target: target, operationId: "op-1",
      sessionId: "demo-notes"
    )
    #expect(saved.path == "/Users/demo/dev/docs/attachments/design.txt")
    #expect(await host.uploads[saved.path]?.data == data)
    // Review 16: the reply was lost and the phone retries the send: a new upload, the same operation.
    let again = try await connection.uploadAttachment(name: "design.txt", data: data, sessionId: "demo-notes")
    let repeated = try await connection.storeAttachmentInRepository(
      storedName: again.name, path: "attachments/design.txt", target: target, operationId: "op-1",
      sessionId: "demo-notes"
    )
    #expect(repeated.path == saved.path, "the first result comes back instead of a collision")
    for path in ["attachments/design.txt", "../outside.txt", "/abs.txt"] {
      await #expect(throws: ConnectionError.self, "\(path)") {
        try await connection.storeAttachmentInRepository(
          storedName: stored.name, path: path, target: target, operationId: "op-2", sessionId: "demo-notes"
        )
      }
    }
  }

  @Test func refusesTooLargeFilesBeforeSendingAnything() async {
    let connection = await live().connection
    defer { Task { await connection.stop() } }
    let huge = Data(count: WireLimits.maxAttachmentBytes + 1)
    let refusal = ConnectionError.server(WireError(code: .tooLarge, message: AttachmentRules.tooLargeMessage))
    await #expect(throws: refusal) {
      _ = try await connection.uploadAttachment(name: "big.png", data: huge, sessionId: "demo-notes")
    }
  }

  @Test func readsFilesAndThumbnailsAndRefusesDotfiles() async throws {
    let connection = await live().connection
    defer { Task { await connection.stop() } }
    let notes = try await connection.readFile(sessionId: "demo-notes", path: DemoFiles.notesPath)
    #expect(notes.kind == .markdown)
    #expect(String(data: notes.data, encoding: .utf8) == DemoFiles.notes)
    let thumb = try await connection.readFile(sessionId: "demo-notes", path: DemoFiles.heroPath, thumbnailPixels: 480)
    #expect(thumb.isThumbnail && thumb.kind == .image && !thumb.data.isEmpty)
    await #expect(throws: ConnectionError.self) {
      _ = try await connection.readFile(sessionId: "demo-notes", path: ".env")
    }
  }

  @Test func theCacheLoadsEachThumbnailOnce() async {
    let connection = await live().connection
    defer { Task { await connection.stop() } }
    let cache = FilePreviewCache(sessionId: "demo-notes", client: ConnectionHostClient(connection: connection))
    await cache.loadThumbnail(DemoFiles.heroPath)
    guard case let .loaded(data) = cache.thumbnails[DemoFiles.heroPath] else {
      Issue.record("thumbnail not loaded")
      return
    }
    #expect(!data.isEmpty)
    await cache.loadThumbnail("missing.png")
    #expect(cache.thumbnails["missing.png"] != nil && cache.thumbnails["missing.png"] != .loading)
  }

  @Test func repliesNobodyWaitsForAreNotKeptForever() {
    let store = HostStore()
    for index in 0 ..< 40 {
      store.apply(.fileContent(FileContent(
        requestId: "r\(index)", sessionId: "s", path: "a.png", name: "a.png", kind: .image,
        contentType: "image/png", totalBytes: 1, offset: 0, data: Data([1]), isLast: true
      )))
    }
    #expect(store.fileReplies.count <= 16)
  }
}

actor Fractions {
  var values: [Double] = []
  func add(_ value: Double) {
    values.append(value)
  }
}

extension AttachmentClientTests {
  @Test func sentAttachmentPathsBecomeReferencesAndLeaveTheCaptionIntact() {
    let root = "~/Library/Application Support/Tamok/attachments/s1/"
    let paths = [root + "drawing.png", root + "report.pdf", root + "source.swift"]
    let message = AttachmentRules.message(text: "Please compare\nthese files.", paths: paths)
    let result = FileReferences.sentAttachments(in: message)
    #expect(result.caption == "Please compare\nthese files.")
    #expect(result.files.map(\.path) == paths)
    #expect(result.files.map(\.kind) == [.image, .document, .document])
    #expect(FileReferences.sentAttachments(in: "Review /tmp/readme.pdf").files.isEmpty)
  }

  @Test func midUploadDropContinuesFileTwoAfterTheLastConfirmedChunk() async throws {
    let recorder = UploadRetryRecorder()
    let factory = makeRetryFactory(recorder: recorder)
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "dev", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    try #require(await connection.waitUntilLive(timeout: .seconds(2)))
    defer { Task { await connection.stop() } }

    let file1 = Data((0 ..< (WireLimits.attachmentChunkBytes + 64)).map { UInt8($0 % 251) })
    let file2 = Data((0 ..< (WireLimits.attachmentChunkBytes * 2 + 17)).map { UInt8(($0 * 7) % 251) })
    let stored1 = try await connection.uploadAttachment(name: "photo1.jpg", data: file1, sessionId: "s1")
    #expect(stored1.byteCount == file1.count)

    let stored2 = try await connection.uploadAttachment(name: "photo2.jpg", data: file2, sessionId: "s1")
    #expect(stored2.byteCount == file2.count)
    #expect(factory.all.count == 2)
    let summary = recorder.snapshot()
    #expect(summary.completed["photo1.jpg"] == file1)
    #expect(summary.completed["photo2.jpg"] == file2)
    #expect(summary.uploadIDs["photo2.jpg"]?.count == 1, "the host continues the same upload")
    let chunk = WireLimits.attachmentChunkBytes
    #expect(summary.offsets["photo2.jpg"] == [0, chunk, chunk * 2], "no confirmed chunk goes out twice")
  }

  @Test func uploadDoesNotRetryServerRefusalOrTooLarge() async throws {
    let attempts = Mutex(0)
    let factory = FakeHostFactory { _ in
      (nil, { frame -> [ServerFrame] in
        switch frame {
        case .hello:
          return [.snapshot(seq: 1, sessions: [])]
        case let .ping(nonce):
          return [.pong(nonce: nonce)]
        case let .uploadAttachment(requestId, _, _):
          attempts.withLock { $0 += 1 }
          return [.writeResult(requestId: requestId, error: WireError(code: .tooLarge, message: "Too big."))]
        default:
          return []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "dev", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    try #require(await connection.waitUntilLive(timeout: .seconds(2)))
    defer { Task { await connection.stop() } }

    let expected = ConnectionError.server(WireError(code: .tooLarge, message: "Too big."))
    await #expect(throws: expected) {
      _ = try await connection.uploadAttachment(name: "huge.jpg", data: Data([1, 2, 3]), sessionId: "s1")
    }
    #expect(attempts.withLock { $0 } == 1)
    #expect(factory.all.count == 1)
  }

  @Test func foregroundResumeKeepsLiveSocketAndActiveUploads() async throws {
    let (factory, heldRequestId) = makeHoldUploadFactory()
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "dev", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    try #require(await connection.waitUntilLive(timeout: .seconds(2)))
    defer { Task { await connection.stop() } }

    let initialID = try #require(store.liveID)
    await connection.ensureConnectedAfterForeground(fromBackground: false)
    #expect(factory.all.count == 1 && store.liveID == initialID)

    let uploadTask = Task {
      try await connection.uploadAttachment(name: "a.jpg", data: Data([1, 2, 3]), sessionId: "s1")
    }
    try #require(await eventually { heldRequestId() != nil })
    let requestId = try #require(heldRequestId())
    let first = try #require(factory.all.first)
    let pingsBefore = await pingCount(on: first)

    await connection.ensureConnectedAfterForeground(fromBackground: true)
    #expect(factory.all.count == 1 && store.liveID == initialID, "active upload must be probed, not dropped")
    #expect(await pingCount(on: first) > pingsBefore)

    await first.deliver(.attachmentStored(StoredAttachment(
      requestId: requestId, sessionId: "s1", uploadId: "u", name: "a.jpg", path: "/a.jpg",
      byteCount: 3, kind: .image, contentType: "image/jpeg"
    )))
    await first.deliver(.writeResult(requestId: requestId, error: nil))
    #expect(try await uploadTask.value.path == "/a.jpg")

    await connection.ensureConnectedAfterForeground(fromBackground: true)
    #expect(await eventually { factory.all.count == 2 && store.connection == .live })
  }

  private func pingCount(on transport: FakeTransport) async -> Int {
    await transport.sent.count { frame in
      if case .ping = frame {
        true
      } else {
        false
      }
    }
  }

  private func makeHoldUploadFactory() -> (FakeHostFactory, @Sendable () -> String?) {
    let held = Mutex<String?>(nil)
    let factory = FakeHostFactory { _ in
      (nil, { frame -> [ServerFrame] in
        switch frame {
        case .hello:
          return [.snapshot(seq: 1, sessions: [])]
        case let .ping(nonce):
          return [.pong(nonce: nonce)]
        case let .uploadAttachment(requestId, _, _):
          held.withLock { $0 = requestId }
          return []
        default:
          return []
        }
      })
    }
    return (factory, { held.withLock { $0 } })
  }

  private func makeRetryFactory(recorder: UploadRetryRecorder) -> FakeHostFactory {
    let holder = Mutex<FakeHostFactory?>(nil)
    let factory = FakeHostFactory { index in
      (nil, { frame in
        switch frame {
        case .hello:
          return [.snapshot(seq: 1, sessions: [])]
        case let .ping(nonce):
          return [.pong(nonce: nonce)]
        case let .uploadAttachment(requestId, sessionId, chunk):
          if index == 0, chunk.name == "photo2.jpg", chunk.offset > 0 {
            recorder.recordAttempt(chunk)
            if let transport = holder.withLock({ $0?.all.first }) {
              Task { await transport.fail(.transport("connection reset")) }
            }
            return []
          }
          return recorder.accept(requestId: requestId, sessionId: sessionId, chunk: chunk)
        default:
          return []
        }
      })
    }
    holder.withLock { $0 = factory }
    return factory
  }
}

final nonisolated class UploadRetryRecorder: Sendable {
  struct State {
    var buffers: [String: Data] = [:]
    var completed: [String: Data] = [:]
    var uploadIDs: [String: Set<String>] = [:]
    var offsets: [String: [Int]] = [:]
  }

  private let state = Mutex(State())

  func recordAttempt(_ chunk: AttachmentChunk) {
    _ = state.withLock { $0.uploadIDs[chunk.name, default: []].insert(chunk.uploadId) }
  }

  func accept(requestId: String, sessionId: String, chunk: AttachmentChunk) -> [ServerFrame] {
    let finished: Data? = state.withLock { state in
      state.uploadIDs[chunk.name, default: []].insert(chunk.uploadId)
      state.offsets[chunk.name, default: []].append(chunk.offset)
      var data = chunk.offset == 0 ? Data() : (state.buffers[chunk.uploadId] ?? Data())
      data.append(chunk.data)
      state.buffers[chunk.uploadId] = data
      guard chunk.isLast else { return nil }
      state.completed[chunk.name] = data
      return data
    }
    guard let finished else {
      return [.writeResult(requestId: requestId, error: nil)]
    }
    let stored = StoredAttachment(
      requestId: requestId, sessionId: sessionId, uploadId: chunk.uploadId, name: chunk.name,
      path: "/host/attachments/\(chunk.name)", byteCount: finished.count, kind: .image, contentType: "image/jpeg"
    )
    return [.attachmentStored(stored), .writeResult(requestId: requestId, error: nil)]
  }

  func snapshot() -> State {
    state.withLock { $0 }
  }
}
