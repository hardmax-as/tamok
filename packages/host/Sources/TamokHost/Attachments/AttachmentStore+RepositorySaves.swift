import Foundation
import TamokProtocol

/// Repository saves the host already finished, by the client's operation id (`storeAttachmentInRepository`). A phone
/// whose reply was lost retries the whole send: it uploads the file again and asks for the same save. The first result
/// answers that repeat while its file is still where it was written, so the retry neither collides with its own file
/// nor writes a second one. Another operation that meets an existing file is still refused.
struct RepositorySaves {
  /// Enough for a few messages' worth of retries; the oldest is forgotten first.
  static let capacity = 64

  struct Key: Hashable {
    let deviceId: String
    let sessionId: String
    let operationId: String
    let target: RepositoryAttachmentTarget
    let path: String
  }

  private var results: [Key: AttachmentStore.StoredFile] = [:]
  private var order: [Key] = []

  mutating func record(_ file: AttachmentStore.StoredFile, for key: Key) {
    guard !key.operationId.isEmpty else { return }
    if results.updateValue(file, forKey: key) == nil {
      order.append(key)
    }
    while order.count > Self.capacity {
      results[order.removeFirst()] = nil
    }
  }

  /// The caller verifies the upload and the destination through the chosen directory descriptor.
  func result(for key: Key) -> AttachmentStore.StoredFile? {
    results[key]
  }
}

extension AttachmentStore {
  func finishedRepositorySave(_ key: RepositorySaves.Key) -> StoredFile? {
    repositorySaves.result(for: key)
  }

  func recordRepositorySave(_ file: StoredFile, for key: RepositorySaves.Key) {
    repositorySaves.record(file, for: key)
  }
}
