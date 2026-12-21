import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Real loopback WebSocket stress & recovery tests for back-to-back multi-megabyte photo uploads.
@Suite(.serialized, .timeLimit(.minutes(5)))
struct MultiPhotoUploadHostTests {
  @Test func uploadsTwoThreeMegabyteJPEGsBackToBackOnOneWebSocket() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, device) = try await connected(host)
    defer { client.close() }

    // Subscribe to the active session so screen/transcript frames share the socket during upload.
    try await client.send(.subscribe(sessionId: "fixture:docs", transcript: true, screen: true))

    let photo1 = Self.makeValidJPEG(targetBytes: 3_050_000, seed: 0x31)
    let photo2 = Self.makeValidJPEG(targetBytes: 3_020_000, seed: 0x73)

    let stored1 = try await uploadAll(
      photo1, name: "IMG_0001.jpg", uploadId: "u-photo-1", prefix: "p1", over: client
    )
    let stored2 = try await uploadAll(
      photo2, name: "IMG_0002.jpg", uploadId: "u-photo-2", prefix: "p2", over: client
    )

    #expect(stored1.byteCount == photo1.count)
    #expect(stored2.byteCount == photo2.count)
    #expect(try Data(contentsOf: URL(fileURLWithPath: stored1.path)) == photo1)
    #expect(try Data(contentsOf: URL(fileURLWithPath: stored2.path)) == photo2)

    let audits = await host.runtime.audit.entries().filter { $0.kind == .uploadAttachment }
    #expect(audits.count == 2)
    #expect(audits.allSatisfy { $0.deviceId == device.deviceId && $0.result == "ok" })
    #expect(audits.map(\.byteCount) == [photo1.count, photo2.count])
  }

  @Test func recoversCleanlyWhenWebSocketDropsMidUploadOnSecondPhoto() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client1, device) = try await connected(host)

    let photo1 = Self.makeValidJPEG(targetBytes: 3_000_000, seed: 0x19)
    let photo2 = Self.makeValidJPEG(targetBytes: 3_000_000, seed: 0x5A)

    let stored1 = try await uploadAll(
      photo1, name: "IMG_1001.jpg", uploadId: "u-1", prefix: "a", over: client1
    )
    #expect(try Data(contentsOf: URL(fileURLWithPath: stored1.path)) == photo1)

    // Send 5 chunks of photo 2, then abruptly close the WebSocket before completing it.
    let partialChunks = Self.chunks(photo2, name: "IMG_1002.jpg", uploadId: "u-2-dropped")
    for index in 0 ..< 5 {
      let id = "drop-\(index)"
      try await client1.send(.uploadAttachment(requestId: id, sessionId: "fixture:docs", chunk: partialChunks[index]))
      let frames = try await client1.receive(timeout: .seconds(15)) { $0.contains { $0.writeResult(id) != nil } }
      #expect(frames.compactMap { $0.writeResult(id) }.first == .some(nil))
    }
    client1.close()

    // Reconnect on a fresh WebSocket and upload photo 2 cleanly from offset 0 with a fresh uploadId.
    let client2 = host.connect(token: device.token)
    defer { client2.close() }
    try await client2.hello(deviceId: device.deviceId)
    _ = try await client2.receive(timeout: .seconds(10))

    let stored2 = try await uploadAll(
      photo2, name: "IMG_1002.jpg", uploadId: "u-2-retry", prefix: "b", over: client2
    )
    #expect(stored2.byteCount == photo2.count)
    #expect(try Data(contentsOf: URL(fileURLWithPath: stored2.path)) == photo2)

    let audits = await host.runtime.audit.entries().filter { $0.kind == .uploadAttachment }
    #expect(audits.count == 2)
    #expect(audits.allSatisfy { $0.result == "ok" })
    #expect(audits.map(\.byteCount) == [photo1.count, photo2.count])
  }

  @Test func aDroppedUploadContinuesOnTheNextWebSocketAndIsAuditedOnce() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (first, device) = try await connected(host)
    let photo = Self.makeValidJPEG(targetBytes: 700_000, seed: 0x42)
    let pieces = Self.chunks(photo, name: "IMG_1.jpg", uploadId: "resumed")
    func send(_ piece: AttachmentChunk, id: String, over client: WSClient) async throws -> StoredAttachment? {
      try await client.send(.uploadAttachment(requestId: id, sessionId: "fixture:docs", chunk: piece))
      let frames = try await client.receive(timeout: .seconds(15)) { $0.contains { $0.writeResult(id) != nil } }
      #expect(frames.compactMap { $0.writeResult(id) }.first == .some(nil))
      return frames.compactMap(\.storedAttachment).first
    }
    for index in 0 ..< 3 {
      _ = try await send(pieces[index], id: "a\(index)", over: first)
    }
    first.close()

    let second = host.connect(token: device.token)
    defer { second.close() }
    try await second.hello(deviceId: device.deviceId)
    _ = try await second.receive(timeout: .seconds(10))
    // The phone never saw the answer to the third chunk, so it starts with that one.
    var stored: StoredAttachment?
    for index in 2 ..< pieces.count {
      stored = try await send(pieces[index], id: "b\(index)", over: second)
    }
    let file = try #require(stored)
    #expect(try Data(contentsOf: URL(fileURLWithPath: file.path)) == photo)
    let repeated = try await send(#require(pieces.last), id: "again", over: second)
    #expect(repeated?.path == file.path)
    let audits = await host.runtime.audit.entries().filter { $0.kind == .uploadAttachment }
    #expect(audits.map(\.result) == ["ok"])
  }

  private func connected(_ host: TestHost) async throws -> (WSClient, PairResponse) {
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive(timeout: .seconds(10))
    return (client, device)
  }

  private func uploadAll(
    _ data: Data,
    name: String,
    uploadId: String,
    prefix: String,
    over client: WSClient
  ) async throws -> StoredAttachment {
    let pieces = Self.chunks(data, name: name, uploadId: uploadId)
    var stored: StoredAttachment?
    for (index, chunk) in pieces.enumerated() {
      let id = "\(prefix)-\(index)"
      try await client.send(.uploadAttachment(requestId: id, sessionId: "fixture:docs", chunk: chunk))
      let frames = try await client.receive(timeout: .seconds(15)) { $0.contains { $0.writeResult(id) != nil } }
      #expect(frames.compactMap { $0.writeResult(id) }.first == .some(nil))
      stored = frames.compactMap(\.storedAttachment).first ?? stored
    }
    return try #require(stored)
  }

  private static func chunks(_ data: Data, name: String, uploadId: String) -> [AttachmentChunk] {
    var result: [AttachmentChunk] = []
    var offset = 0
    while offset < data.count {
      let end = min(offset + WireLimits.attachmentChunkBytes, data.count)
      result.append(AttachmentChunk(
        uploadId: uploadId,
        name: name,
        totalBytes: data.count,
        offset: offset,
        data: data.subdata(in: offset ..< end),
        isLast: end == data.count
      ))
      offset = end
    }
    return result
  }

  /// Builds a valid JPEG payload of exact `targetBytes` using JFIF header, JPEG COM segments, and EOI marker.
  private static func makeValidJPEG(targetBytes: Int, seed: UInt8) -> Data {
    var bytes = Data([
      0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01,
      0x00, 0x00,
    ])
    var blockIndex: UInt8 = 0
    while bytes.count + 2 < targetBytes {
      let remaining = targetBytes - 2 - bytes.count
      guard remaining >= 4 else {
        bytes.append(Data(repeating: seed, count: remaining))
        break
      }
      let payloadLength = min(remaining - 4, 65000)
      let segmentLength = UInt16(payloadLength + 2)
      bytes.append(contentsOf: [0xFF, 0xFE, UInt8(segmentLength >> 8), UInt8(segmentLength & 0xFF)])
      let fill = seed &+ blockIndex
      bytes.append(Data(repeating: fill, count: payloadLength))
      blockIndex &+= 1
    }
    bytes.append(contentsOf: [0xFF, 0xD9])
    return bytes
  }
}
