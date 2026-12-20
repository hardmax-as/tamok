import Foundation
import Observation
import TamokProtocol

public typealias FileReference = TamokProtocol.FileReference
public typealias FileReferences = TamokProtocol.FileReferences

/// Thumbnails for the chat's inline images (TAM-25), read from the host once per path while the session is open.
@Observable
public final class FilePreviewCache {
  public enum State: Equatable {
    case loading
    case loaded(Data)
    case failed(String)
  }

  public static let thumbnailPixels = 480
  public static let maxThumbnailEntries = 64
  public static let maxThumbnailBytes = 8 * 1024 * 1024
  public private(set) var thumbnails: [String: State] = [:]
  private let sessionId: String
  private let client: (any HostClient)?
  private let maxEntries: Int
  private let maxBytes: Int
  @ObservationIgnored private var lruOrder: [String] = []
  @ObservationIgnored private var loadedBytes = 0

  public init(
    sessionId: String,
    client: (any HostClient)?,
    maxEntries: Int = FilePreviewCache.maxThumbnailEntries,
    maxBytes: Int = FilePreviewCache.maxThumbnailBytes
  ) {
    self.sessionId = sessionId
    self.client = client
    self.maxEntries = max(1, maxEntries)
    self.maxBytes = max(1, maxBytes)
  }

  /// The sender already has the image. Keep only its small preview under the exact path returned by the host.
  public func rememberUploadedThumbnail(_ data: Data, path: String) {
    store(.loaded(data), for: path)
  }

  /// Loads the thumbnail of `path` unless it is loaded, loading, or already failed.
  public func loadThumbnail(_ path: String) async {
    if thumbnails[path] != nil {
      touch(path)
      return
    }
    guard let client else {
      return
    }
    store(.loading, for: path)
    do {
      let payload = try await client.readFile(
        sessionId: sessionId, path: path, thumbnailPixels: Self.thumbnailPixels
      )
      guard thumbnails[path] == .loading else { return }
      store(payload.kind == .image ? .loaded(payload.data) : .failed("Not an image"), for: path)
    } catch {
      guard thumbnails[path] == .loading else { return }
      store(.failed(error.filePreviewMessage), for: path)
    }
  }

  private func touch(_ path: String) {
    if let index = lruOrder.firstIndex(of: path) {
      lruOrder.remove(at: index)
    }
    lruOrder.append(path)
  }

  private func store(_ state: State, for path: String) {
    if case let .loaded(previous) = thumbnails[path] {
      loadedBytes -= previous.count
    }
    thumbnails[path] = state
    if case let .loaded(data) = state {
      loadedBytes += data.count
    }
    touch(path)
    evictIfNeeded(keeping: path)
  }

  private func evictIfNeeded(keeping protectedPath: String) {
    while thumbnails.count > maxEntries || loadedBytes > maxBytes {
      guard let index = lruOrder.firstIndex(where: { key in
        key != protectedPath && thumbnails[key] != .loading
      }) else {
        break
      }
      let evicted = lruOrder.remove(at: index)
      if case let .loaded(data) = thumbnails.removeValue(forKey: evicted) {
        loadedBytes -= data.count
      }
    }
  }

  /// The whole file, for the full-size viewer and text previews. Not cached: it may be large.
  public func loadFile(_ path: String) async throws(ConnectionError) -> FilePayload {
    guard let client else {
      throw .notConnected
    }
    return try await client.readFile(sessionId: sessionId, path: path, thumbnailPixels: nil)
  }
}

public extension ConnectionError {
  var filePreviewMessage: String {
    guard case let .server(error) = self else {
      return self == .timeout ? "The file request timed out." : message
    }
    if let reason = error.previewRefusal {
      return reason.message
    }
    if let reason = Self.legacyFileRefusal(error.message) {
      return reason.message
    }
    switch error.code {
    case .tooLarge: return FilePreviewRefusal.tooLarge.message
    case .adapterFailed: return FilePreviewRefusal.unreadable.message
    case .notSupported: return "This host does not support file previews. Update the host."
    default: return message
    }
  }

  /// Older hosts used notSupported for missing or unreadable files as well as an unknown endpoint.
  private static func legacyFileRefusal(_ detail: String) -> FilePreviewRefusal? {
    switch detail {
    case "That file does not exist on the Mac.", "This image is no longer available": .notFound
    case "That is not a file.": .notRegular
    case "Tamok never shows dotfiles, keys or credentials.": .sensitive
    case "This image could not be read": .unreadable
    case _ where detail.hasPrefix("Tamok shows only files"): .outsideFolders
    case _ where detail.hasPrefix("Tamok previews"): .fileType
    default: nil
    }
  }
}
