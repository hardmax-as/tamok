import CryptoKit
import Foundation
import TamokClient
import TamokProtocol

/// A device-local draft, keyed by the paired machine and its session. Attachment bytes are owned by
/// this directory, independently of the photo picker or security-scoped source document.
final class ComposerDraftStore {
  nonisolated struct File: Codable {
    let id: UUID
    let name: String
    let isImage: Bool
    let repositoryPath: String?
    let repositoryTarget: RepositoryAttachmentTarget?
    let stored: StoredUpload?

    @MainActor init(_ attachment: PendingAttachment) {
      id = attachment.id
      name = attachment.name
      isImage = attachment.isImage
      repositoryPath = attachment.repositoryPath
      repositoryTarget = attachment.repositoryTarget
      stored = attachment.stored
    }

    @MainActor func attachment(data: Data) -> PendingAttachment {
      var attachment = PendingAttachment(
        id: id, name: name, data: data, isImage: isImage,
        repositoryPath: repositoryTarget == nil ? nil : repositoryPath,
        repositoryTarget: repositoryTarget
      )
      attachment.stored = stored
      return attachment
    }
  }

  nonisolated struct Record: Codable {
    let text: String
    let files: [File]
    let live: LiveDraftTracker
    let sending: [Sending]
    let deliveredOrder: [String]
    /// Written by earlier versions: the unsent message whose copy also filled the composer.
    var restoredDraftID: String?

    /// The composer holds nothing but that copy. The message's bubble has the text and the files.
    var repeatsUnsentMessage: Bool {
      sending.contains { $0.id == restoredDraftID && $0.text == text && $0.files.map(\.id) == files.map(\.id) }
    }
  }

  nonisolated struct Sending: Codable {
    let id: String
    let text: String
    let files: [File]
    let requestId: String
    let submittedText: String?
    let paths: [String]
    let sizes: [String: Int]
    let createdAt: Date
    let sentAt: Date
    let existingIDs: Set<String>
    let interrupt: Bool
    let state: OutgoingMessage.State
    let canCheckReceipt: Bool
    let receiptRefusal: String?
    let expired: Bool
    let liveDraftID: UUID?
    let followedByHostID: String?
    let unknownSince: Date?
    let earlierAttempt: OutgoingMessage.EarlierAttempt?

    @MainActor init(_ item: OutgoingMessage) {
      id = item.id
      text = item.draft
      files = item.files.map(File.init)
      requestId = item.requestId
      submittedText = item.submittedText
      paths = item.paths
      sizes = item.sizes
      createdAt = item.createdAt
      sentAt = item.sentAt
      existingIDs = item.existingIDs
      interrupt = item.interrupt
      state = item.state
      canCheckReceipt = item.canCheckReceipt
      receiptRefusal = item.receiptRefusal
      expired = item.expired
      liveDraftID = item.liveDraftID
      followedByHostID = item.followedByHostID
      unknownSince = item.unknownSince
      earlierAttempt = item.earlierAttempt
    }

    @MainActor func restore(files: [PendingAttachment]) -> OutgoingMessage {
      let item = OutgoingMessage(
        draft: text, files: files, interrupt: interrupt, existingIDs: existingIDs,
        createdAt: createdAt, id: id
      )
      item.restoreRequestId(requestId)
      item.submittedText = submittedText
      item.paths = paths
      item.sizes = sizes
      item.sentAt = sentAt
      // Process death during upload leaves a message to retry; once text could have reached the
      // terminal, only a receipt check is safe. Finished attempts preserve their exact outcome.
      item.state = state == .sending ? (submittedText == nil ? .failed : .unconfirmed) : state
      item.canCheckReceipt = state == .sending ? submittedText != nil : canCheckReceipt
      item.receiptRefusal = item.state == .failed ? receiptRefusal ?? OutgoingMessage.closedMessage : receiptRefusal
      item.expired = expired
      item.liveDraftID = liveDraftID
      item.followedByHostID = followedByHostID
      item.unknownSince = unknownSince
      item.earlierAttempt = earlierAttempt
      if state == .sending, submittedText == nil {
        item.returnToEarlierAttempt(at: .now)
      }
      return item
    }
  }

  let directory: URL
  private var directoryPrepared = false
  private var lastRetainedAttachmentIDs: Set<UUID>?
  private var manifest: URL {
    directory.appending(path: "draft.plist")
  }

  init(root: URL, key: HostSessionKey) {
    directory = root.appending(path: Self.digest(key.hostId)).appending(path: Self.digest(key.sessionId))
  }

  private static func digest(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private static var defaultRoot: URL {
    URL.applicationSupportDirectory.appending(path: "ComposerDrafts", directoryHint: .isDirectory)
  }

  static func forget(hostId: String) {
    try? FileManager.default.removeItem(at: defaultRoot.appending(path: digest(hostId)))
  }

  static func device(key: HostSessionKey) -> ComposerDraftStore? {
    var root = defaultRoot
    #if DEBUG
      // UI tests reset inbox settings on launch. Only the relaunch regression opts into persistent drafts,
      // in its own namespace, so unrelated screenshot and interaction tests cannot inherit its drafts.
      let arguments = ProcessInfo.processInfo.arguments
      if arguments.contains("-TamokResetInboxViews") {
        guard let index = arguments.firstIndex(of: "-TamokDraftTestNamespace"),
              arguments.indices.contains(index + 1), let namespace = UUID(uuidString: arguments[index + 1])
        else { return nil }
        root = root.appending(path: namespace.uuidString)
      }
    #endif
    return ComposerDraftStore(root: root, key: key)
  }

  private func body(_ id: UUID) -> URL {
    directory.appending(path: id.uuidString)
  }

  struct Snapshot {
    let text: String
    let attachments: [PendingAttachment]
    let live: LiveDraftTracker
    let sending: [OutgoingMessage]
    let deliveredOrder: [String]
  }

  func load() throws -> Snapshot? {
    guard FileManager.default.fileExists(atPath: manifest.path) else {
      directoryPrepared = false
      lastRetainedAttachmentIDs = nil
      if FileManager.default.fileExists(atPath: directory.path) {
        try FileManager.default.removeItem(at: directory)
      }
      return nil
    }
    let record = try PropertyListDecoder().decode(Record.self, from: Data(contentsOf: manifest))
    let attachments = try record.files.map { file in
      try file.attachment(data: Data(contentsOf: body(file.id)))
    }
    var live = record.live
    live.resumeAfterRelaunch()
    let sending = try record.sending.map { saved in
      try saved.restore(files: saved.files.map { file in
        try file.attachment(data: Data(contentsOf: body(file.id)))
      })
    }
    let all = attachments + sending.flatMap(\.files)
    try? prune(keeping: all)
    directoryPrepared = true
    lastRetainedAttachmentIDs = Set(all.map(\.id))
    let onlyRepeats = record.repeatsUnsentMessage
    return Snapshot(
      text: onlyRepeats ? "" : record.text, attachments: onlyRepeats ? [] : attachments,
      live: live, sending: sending, deliveredOrder: record.deliveredOrder
    )
  }

  func save(_ snapshot: Snapshot) throws {
    let (text, attachments, live) = (snapshot.text, snapshot.attachments, snapshot.live)
    let sending = snapshot.sending
    let deliveredOrder = snapshot.deliveredOrder
    let manager = FileManager.default
    if text.isEmpty, attachments.isEmpty, live.instance == nil, sending.isEmpty, deliveredOrder.isEmpty {
      directoryPrepared = false
      lastRetainedAttachmentIDs = nil
      if manager.fileExists(atPath: directory.path) {
        try manager.removeItem(at: directory)
      }
      return
    }
    let all = attachments + sending.flatMap(\.files)
    let retainedIDs = Set(all.map(\.id))
    let attachmentsChanged = lastRetainedAttachmentIDs != retainedIDs
    let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    let record = Record(
      text: text, files: attachments.map(File.init), live: live,
      sending: sending.map(Sending.init), deliveredOrder: deliveredOrder
    )
    let data = try PropertyListEncoder().encode(record)
    if !directoryPrepared {
      try prepareDirectory()
    }
    do {
      if attachmentsChanged {
        try writeMissingAttachments(all, options: options)
      }
      try data.write(to: manifest, options: options)
    } catch {
      directoryPrepared = false
      lastRetainedAttachmentIDs = nil
      try prepareDirectory()
      try writeMissingAttachments(all, options: options)
      try data.write(to: manifest, options: options)
    }
    if lastRetainedAttachmentIDs != retainedIDs {
      try prune(keeping: all)
      lastRetainedAttachmentIDs = retainedIDs
    }
  }

  private func prepareDirectory() throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    )
    var protectedDirectory = directory
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try protectedDirectory.setResourceValues(values)
    directoryPrepared = true
  }

  private func writeMissingAttachments(_ all: [PendingAttachment], options: Data.WritingOptions) throws {
    let manager = FileManager.default
    for attachment in all where !manager.fileExists(atPath: body(attachment.id).path) {
      try attachment.data.write(to: body(attachment.id), options: options)
    }
  }

  private func prune(keeping all: [PendingAttachment]) throws {
    let manager = FileManager.default
    let retained = Set(all.map(\.id.uuidString) + [manifest.lastPathComponent])
    for file in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      where !retained.contains(file.lastPathComponent)
    {
      try manager.removeItem(at: file)
    }
  }
}
