#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import TamokProtocol

/// Files the user attached on the phone (TAM-25), kept in the host's own data directory: one folder per session
/// under `attachments/` (0700), each file 0600, never inside the user's repository. Chunks arrive in order, over one
/// connection or several: a phone that lost its connection continues where it stopped. The last chunk is checked (size,
/// type by magic bytes, allow-list) before the file gets its final name. Files older
/// than the retention setting are deleted (`purge`; default 7 days, 0 keeps them).
public actor AttachmentStore {
  public static let defaultRetentionDays = 7
  /// The phone's choices for the retention setting, in days; 0 keeps attachments until deleted on the Mac.
  public static let retentionChoices = [1, 7, 30, 0]
  static let maxOpenUploads = 8
  /// How long an unfinished upload waits for its next chunk.
  static let staleUpload: TimeInterval = 600
  static let maxRememberedUploads = 64

  public nonisolated let directory: URL
  public private(set) var retentionDays: Int
  private let now: @Sendable () -> Date
  private var uploads: [String: Upload] = [:]
  /// Finished uploads, oldest first, for a phone that repeats the last chunk because its answer was lost.
  private var finished: [Finished] = []
  /// Finished repository saves, for a retry after a lost reply (AttachmentStore+RepositorySaves.swift).
  var repositorySaves = RepositorySaves()

  private struct Finished {
    let key: String
    let sessionId: String
    let file: StoredFile
  }

  struct Upload {
    var sessionId: String
    var name: String
    var totalBytes: Int
    var written: Int
    var file: URL
    var lastChunkAt: Date
  }

  public init(
    dataDirectory: URL,
    retentionDays: Int = AttachmentStore.defaultRetentionDays,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    directory = dataDirectory.appendingPathComponent("attachments", isDirectory: true)
    self.retentionDays = max(0, retentionDays)
    self.now = now
  }

  public func setRetention(days: Int) {
    retentionDays = max(0, days)
  }

  /// The session's folder: its id made safe for a file name, plus a hash so two ids never share one.
  public nonisolated func folder(for sessionId: String) -> URL {
    let safe = String(sessionId.unicodeScalars.map { scalar -> Character in
      CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII || scalar == "-" ? Character(scalar) : "_"
    }.prefix(48))
    let hash = SHA256.hash(data: Data(sessionId.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    return directory.appendingPathComponent("\(safe)-\(hash)", isDirectory: true)
  }

  /// Takes one chunk. Returns the stored file after the last one, nil before. Any refusal drops the upload.
  public func receive(_ chunk: AttachmentChunk, sessionId: String, deviceId: String) throws -> StoredFile? {
    let key = deviceId + "\u{1F}" + chunk.uploadId
    do {
      return try accept(chunk, key: key, sessionId: sessionId)
    } catch {
      discard(key)
      throw error
    }
  }

  public struct StoredFile: Equatable, Sendable {
    public var name: String
    public var path: String
    public var byteCount: Int
    public var kind: FileKind
    public var contentType: String
    /// Digest of the bytes written by a completed repository save.
    var repositoryDigest: Data?
    /// The answer to a repeated last chunk: this file was stored, and audited, before.
    var isRepeat = false
  }

  private func accept(_ chunk: AttachmentChunk, key: String, sessionId: String) throws -> StoredFile? {
    guard !chunk.uploadId.isEmpty, chunk.uploadId.count <= 128 else { throw Self.refused("Invalid upload id") }
    guard chunk.totalBytes > 0, chunk.totalBytes <= WireLimits.maxAttachmentBytes else {
      let megabytes = WireLimits.maxAttachmentBytes / 1_048_576
      throw WireError(code: .tooLarge, message: "Attachments can be at most \(megabytes) MB")
    }
    guard chunk.data.count <= WireLimits.attachmentChunkBytes else {
      throw WireError(code: .tooLarge, message: "Chunk too large")
    }
    if let stored = finishedUpload(chunk, key: key, sessionId: sessionId) {
      return stored
    }
    if chunk.offset == 0, uploads[key] == nil {
      try begin(chunk, key: key, sessionId: sessionId)
    }
    guard var upload = uploads[key], upload.sessionId == sessionId, upload.totalBytes == chunk.totalBytes,
          chunk.offset >= 0, chunk.offset <= upload.written,
          chunk.offset + chunk.data.count <= upload.totalBytes
    else { throw Self.refused("Upload chunks arrived out of order") }
    // A chunk whose answer was lost comes again. Its bytes are in the file already.
    let repeated = chunk.offset < upload.written
    guard !repeated || chunk.offset + chunk.data.count <= upload.written else {
      throw Self.refused("Upload chunks arrived out of order")
    }
    if !repeated {
      try append(chunk.data, to: upload.file)
      upload.written += chunk.data.count
    }
    upload.lastChunkAt = now()
    uploads[key] = upload
    guard chunk.isLast else { return nil }
    guard upload.written == upload.totalBytes else { throw Self.refused("The upload is incomplete") }
    return try finish(upload, key: key)
  }

  private func finishedUpload(_ chunk: AttachmentChunk, key: String, sessionId: String) -> StoredFile? {
    guard chunk.isLast, uploads[key] == nil,
          var stored = finished.last(where: { $0.key == key && $0.sessionId == sessionId })?.file,
          stored.byteCount == chunk.totalBytes, FileManager.default.fileExists(atPath: stored.path) else { return nil }
    stored.isRepeat = true
    return stored
  }

  private func begin(_ chunk: AttachmentChunk, key: String, sessionId: String) throws {
    dropStale()
    guard uploads.count < Self.maxOpenUploads else {
      throw WireError(code: .rateLimited, message: "Too many uploads at once")
    }
    let partial = directory.appendingPathComponent(".partial", isDirectory: true)
    try SecureFile.ensureDirectory(partial)
    let file = partial.appendingPathComponent(UUID().uuidString)
    guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else { throw Self.refused("Could not store the attachment") }
    let name = String(chunk.name.prefix(WireLimits.maxAttachmentNameCharacters))
    uploads[key] = Upload(
      sessionId: sessionId, name: name, totalBytes: chunk.totalBytes, written: 0, file: file, lastChunkAt: now()
    )
  }

  private func append(_ data: Data, to file: URL) throws {
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: data)
  }

  private func finish(_ upload: Upload, key: String) throws -> StoredFile {
    let handle = try FileHandle(forReadingFrom: upload.file)
    let head = try handle.read(upToCount: FileSniffer.headBytes) ?? Data()
    try? handle.close()
    let type = FileSniffer.sniff(head, name: upload.name)
    guard FileSniffer.isAllowedAttachment(type) else {
      throw WireError(
        code: .refused,
        message: "Tamok attaches images (PNG, JPEG, GIF, WebP), PDFs and text files only"
      )
    }
    let folder = folder(for: upload.sessionId)
    try SecureFile.ensureDirectory(folder)
    let stamp = Self.stamp(now())
    let base = Self.cleanName(upload.name, extension: type.canonicalExtension)
    var target = folder.appendingPathComponent("\(stamp)-\(base)")
    var counter = 2
    while FileManager.default.fileExists(atPath: target.path) {
      target = folder.appendingPathComponent("\(stamp)-\(counter)-\(base)")
      counter += 1
    }
    try FileManager.default.moveItem(at: upload.file, to: target)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    uploads[key] = nil
    let stored = StoredFile(
      name: target.lastPathComponent, path: target.path, byteCount: upload.totalBytes, kind: type.kind,
      contentType: type.contentType
    )
    finished.append(Finished(key: key, sessionId: upload.sessionId, file: stored))
    finished.removeFirst(max(0, finished.count - Self.maxRememberedUploads))
    return stored
  }

  private func discard(_ key: String) {
    if let upload = uploads.removeValue(forKey: key) {
      try? FileManager.default.removeItem(at: upload.file)
    }
  }

  private func dropStale() {
    let cutoff = now().addingTimeInterval(-Self.staleUpload)
    for (key, upload) in uploads where upload.lastChunkAt < cutoff {
      discard(key)
    }
  }

  // MARK: Retention

  /// Deletes stored attachments older than the retention setting, and unfinished uploads. Returns how many
  /// files were deleted. Nothing outside `directory` is touched.
  @discardableResult
  public func purge() -> Int {
    dropStale()
    guard retentionDays > 0 else { return 0 }
    let cutoff = now().addingTimeInterval(-Double(retentionDays) * 86400)
    let manager = FileManager.default
    let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
    var deleted = 0
    let folders = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    for folder in folders where !folder.lastPathComponent.hasPrefix(".") {
      let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
      for file in files {
        let values = try? file.resourceValues(forKeys: Set(keys))
        guard values?.isSymbolicLink != true, let modified = values?.contentModificationDate, modified < cutoff
        else { continue }
        if (try? manager.removeItem(at: file)) != nil {
          deleted += 1
        }
      }
      if (try? manager.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
        try? manager.removeItem(at: folder)
      }
    }
    return deleted
  }

  // MARK: Names

  static func stamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.string(from: date)
  }

  /// The user's file name reduced to letters, digits, `.`, `-` and `_` (no spaces, no leading dot), at most 80
  /// characters, with `ext` as its extension when given. Text files keep a short extension of their own.
  static func cleanName(_ name: String, extension ext: String?) -> String {
    let last = name.split(separator: "/").last.map(String.init) ?? ""
    var cleaned = String(last.unicodeScalars.map { scalar -> Character in
      scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar))
        ? Character(scalar) : "-"
    })
    while cleaned.hasPrefix(".") || cleaned.hasPrefix("-") {
      cleaned.removeFirst()
    }
    var stem = (cleaned as NSString).deletingPathExtension
    var own = (cleaned as NSString).pathExtension.lowercased()
    if stem.isEmpty {
      stem = "attachment"
    }
    if own.isEmpty || own.count > 10 || FileAccessPolicy.keyExtensions.contains(own) {
      own = "txt"
    }
    return String(stem.prefix(70)) + "." + (ext ?? own)
  }

  static func refused(_ message: String) -> WireError {
    WireError(code: .refused, message: message)
  }
}
