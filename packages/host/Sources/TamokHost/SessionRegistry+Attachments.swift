import Foundation
import TamokProtocol

extension SessionRegistry {
  /// Capture the destination during discovery. Hook events that only change activity reuse this offer.
  static func repositoryAttachmentTarget(for session: SessionSummary) -> RepositoryAttachmentTarget? {
    guard let folder = session.cwd, folder.hasPrefix("/"), session.repoRoot != nil,
          !session.isStoredPiHistory, session.capabilities.contains(.sendText),
          let opened = try? RepositoryAttachmentFolder.open(folder) else { return nil }
    defer { close(opened.fd) }
    return opened.target
  }
}
