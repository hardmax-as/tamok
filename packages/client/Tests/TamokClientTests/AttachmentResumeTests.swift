import Foundation
import Synchronization
@testable import TamokClient
import TamokProtocol
import Testing

/// Attachments the host has, in part or in full, are not uploaded again.
extension AttachmentClientTests {
  @Test func aLaterAttemptWithTheSameUploadIDContinues() async throws {
    let recorder = UploadRetryRecorder()
    let refusals = Mutex(0)
    let factory = FakeHostFactory { _ in
      (nil, { frame -> [ServerFrame] in
        switch frame {
        case .hello: return [.snapshot(seq: 1, sessions: [])]
        case let .ping(nonce): return [.pong(nonce: nonce)]
        case let .uploadAttachment(requestId, sessionId, chunk):
          // The host lost its first part once (a restart): it refuses a chunk from the middle.
          if chunk.offset > 0, refusals.withLock({ $0 }) == 1 {
            refusals.withLock { $0 = 2 }
            return [.writeResult(requestId: requestId, error: WireError(code: .refused, message: "Out of order"))]
          }
          return recorder.accept(requestId: requestId, sessionId: sessionId, chunk: chunk)
        default: return []
        }
      })
    }
    let connection = HostConnection(store: HostStore(), deviceId: "dev", configuration: Fixtures.fast) {
      factory.make()
    }
    await connection.start()
    try #require(await connection.waitUntilLive(timeout: .seconds(2)))
    defer { Task { await connection.stop() } }
    let size = WireLimits.attachmentChunkBytes
    let file = Data((0 ..< (size * 2 + 9)).map { UInt8($0 % 249) })

    await connection.setUploadOffset(size, for: "file-1")
    _ = recorder.accept(requestId: "earlier", sessionId: "s1", chunk: AttachmentChunk(
      uploadId: "file-1", name: "a.jpg", totalBytes: file.count, offset: 0, data: file.prefix(size), isLast: false
    ))
    _ = try await connection.uploadAttachment(name: "a.jpg", data: file, sessionId: "s1", uploadId: "file-1")
    #expect(recorder.snapshot().completed["a.jpg"] == file)
    #expect(recorder.snapshot().offsets["a.jpg"] == [0, size, size * 2])

    refusals.withLock { $0 = 1 }
    await connection.setUploadOffset(size, for: "file-2")
    _ = try await connection.uploadAttachment(name: "b.jpg", data: file, sessionId: "s1", uploadId: "file-2")
    #expect(recorder.snapshot().completed["b.jpg"] == file)
    #expect(recorder.snapshot().offsets["b.jpg"] == [0, size, size * 2], "it starts over, once")
    #expect(await connection.uploads.isEmpty)
  }

  /// A host from before resumed uploads wrote the first chunk, its answer was lost, and it refuses the same chunk
  /// again.
  @Test func anOlderHostThatRefusesARepeatedFirstChunkGetsTheFileOnce() async throws {
    let recorder = UploadRetryRecorder()
    let seen = Mutex(0)
    let holder = Mutex<FakeHostFactory?>(nil)
    let factory = FakeHostFactory { _ in
      (nil, { frame -> [ServerFrame] in
        switch frame {
        case .hello: return [.snapshot(seq: 1, sessions: [])]
        case let .ping(nonce): return [.pong(nonce: nonce)]
        case let .uploadAttachment(requestId, sessionId, chunk):
          switch seen.withLock({ $0 += 1; return $0 }) {
          case 1:
            if let transport = holder.withLock({ $0?.all.first }) {
              Task { await transport.fail(.transport("connection reset")) }
            }
            return []
          case 2:
            return [.writeResult(requestId: requestId, error: WireError(code: .refused, message: "Out of order"))]
          default:
            return recorder.accept(requestId: requestId, sessionId: sessionId, chunk: chunk)
          }
        default: return []
        }
      })
    }
    holder.withLock { $0 = factory }
    let connection = HostConnection(store: HostStore(), deviceId: "dev", configuration: Fixtures.fast) {
      factory.make()
    }
    await connection.start()
    try #require(await connection.waitUntilLive(timeout: .seconds(2)))
    defer { Task { await connection.stop() } }
    let file = Data(repeating: 7, count: WireLimits.attachmentChunkBytes + 5)
    _ = try await connection.uploadAttachment(name: "a.jpg", data: file, sessionId: "s1", uploadId: "file-1")
    #expect(recorder.snapshot().completed["a.jpg"] == file)
  }

  @Test func asksForOneByteToSeeWhetherTheHostStillHasAFile() async throws {
    let live = await live()
    defer { Task { await live.connection.stop() } }
    let data = Data("design".utf8)
    let stored = try await live.connection.uploadAttachment(name: "design.txt", data: data, sessionId: "demo-notes")
    #expect(try await live.connection.hasAttachment(stored))
    var gone = stored
    gone.path += ".deleted"
    #expect(try await !live.connection.hasAttachment(gone))
    var other = stored
    other.byteCount += 1
    #expect(try await !live.connection.hasAttachment(other), "another file at that path")
    await live.connection.stop()
    await #expect(throws: ConnectionError.self, "unknown is not gone") {
      _ = try await live.connection.hasAttachment(stored)
    }
  }
}

extension HostConnection {
  func setUploadOffset(_ offset: Int, for id: String) {
    uploads[id] = UploadProgress(wireId: id, confirmed: offset)
  }
}
