#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import Synchronization
import TamokProtocol
#if canImport(ImageIO)
  import ImageIO
#endif

/// A parser can publish an image only during a transcript read scoped by the registry.
final class TranscriptImages: Sendable {
  typealias Store = @Sendable (Data, FileSniffer.Result) -> String
  @TaskLocal static var store: Store?
  static let prefix = "image:"
  static let maxBytes = 1024 * 1024

  private struct Blob {
    var sessionID: String
    var id: String
    var data: Data
    var type: FileSniffer.Result
  }

  struct Owner: Equatable, Sendable {
    let adapter: ObjectIdentifier
    let provider: String
    let native: String
    let historySource: String
    let historyID: String
  }

  struct Lease: Equatable, Sendable {
    let owner: Owner
    let generation = UUID()
  }

  private struct State {
    var blobs: [Blob] = []
    var leases: [String: Lease] = [:]
  }

  private let state = Mutex(State())

  func sync(_ owners: [String: Owner]) {
    state.withLock { state in
      for (id, lease) in state.leases where owners[id] != lease.owner {
        state.leases[id] = nil
        state.blobs.removeAll { $0.sessionID == id }
      }
      for (id, owner) in owners where state.leases[id] == nil {
        state.leases[id] = Lease(owner: owner)
      }
    }
  }

  func lease(for sessionID: String) -> Lease? {
    state.withLock { $0.leases[sessionID] }
  }

  func revoke(_ lease: Lease, for sessionID: String) {
    state.withLock { state in
      guard state.leases[sessionID] == lease else { return }
      state.leases[sessionID] = nil
      state.blobs.removeAll { $0.sessionID == sessionID }
    }
  }

  func writer(for sessionID: String, lease: Lease? = nil) -> Store {
    { data, type in
      var hash = SHA256()
      if let lease {
        hash.update(data: Data(lease.generation.uuidString.utf8))
      }
      hash.update(data: data)
      let id = Self.prefix + hash.finalize().map { String(format: "%02x", $0) }.joined()
      self.state.withLock { state in
        guard state.leases[sessionID] == lease else { return }
        state.blobs.removeAll { $0.id == id && $0.sessionID == sessionID }
        state.blobs.append(Blob(sessionID: sessionID, id: id, data: data, type: type))
        var bytes = state.blobs.reduce(0) { $0 + $1.data.count }
        while state.blobs.count > 128 || bytes > 16 * Self.maxBytes {
          bytes -= state.blobs.removeFirst().data.count
        }
      }
      return id
    }
  }

  static func capture(_ source: [String: Any]) -> String? {
    guard let store, source["type"] as? String == "base64", let encoded = source["data"] as? String,
          encoded.utf8.count <= ((maxBytes + 2) / 3) * 4,
          let data = Data(base64Encoded: encoded), data.count <= maxBytes else { return nil }
    let type = FileSniffer.sniff(data, name: "")
    guard type.kind == .image else { return nil }
    return store(data, type)
  }

  func byteCount(_ id: String, sessionID: String) -> Int? {
    state.withLock { $0.blobs.last { $0.id == id && $0.sessionID == sessionID }?.data.count }
  }

  func read(_ request: FileReadRequest, sessionID: String, lease: Lease? = nil) throws -> FilePreviewReader.Chunk {
    guard let blob = state.withLock({ state -> Blob? in
      guard state.leases[sessionID] == lease else { return nil }
      return state.blobs.last { $0.sessionID == sessionID && $0.id == request.path }
    }) else {
      throw WireError(preview: .notFound)
    }
    let name = "Tool image." + (blob.type.canonicalExtension ?? "png")
    if let pixels = request.thumbnailPixels {
      #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers)
        let source = CGImageSourceCreateWithData(blob.data as CFData, nil)
        let data = try FilePreviewReader.thumbnail(
          source: source,
          pixels: min(max(pixels, 64), WireLimits.maxThumbnailPixels)
        )
        return .init(
          name: name,
          kind: .image,
          contentType: "image/jpeg",
          totalBytes: data.count,
          offset: 0,
          data: data,
          isLast: true,
          isThumbnail: true,
          truncated: false
        )
      #else
        _ = pixels
        throw WireError(preview: .unreadable)
      #endif
    }
    guard blob.data.indices.contains(request.offset) else { throw WireError(code: .refused, message: "Invalid offset") }
    let end = min(request.offset + WireLimits.attachmentChunkBytes, blob.data.count)
    return .init(
      name: name,
      kind: .image,
      contentType: blob.type.contentType,
      totalBytes: blob.data.count,
      offset: request.offset,
      data: blob.data.subdata(in: request.offset ..< end),
      isLast: end == blob.data.count,
      isThumbnail: false,
      truncated: false
    )
  }
}
