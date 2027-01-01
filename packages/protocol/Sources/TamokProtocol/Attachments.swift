import Foundation

// MARK: - Attachments and file previews (TAM-25)

// The client frames (Protocol.swift), each answered with exactly one `writeResult` (`notSupported` from an
// older host); the answer frame, when there is one, comes first:
// - `uploadAttachment`: one chunk of a file the user attached in the composer. Chunks are sent in order, each
//   after the previous one's `writeResult`. The last chunk is answered with `attachmentStored` (the absolute path
//   on the host). Only after the user's Send tap; the host audits each finished upload with its file name and
//   size, never its contents. The app then sends the message text with the path(s) appended (`sendText`).
// - `saveRepositoryAttachment`: after an upload, copies that file into the session's folder at a relative path
//   the user saw in the composer, answered with `attachmentStored` (its new absolute path). Only for a session with
//   a repositoryAttachmentTarget, while the checkout and folder still match the offer, and only inside the
//   git work tree holding it; audited with the path. A repeat with the same `operationId` (a retry after a lost
//   reply) is answered with the first result.
// - `readFile`: a file the transcript mentions, read-only, answered with `fileContent`. The host serves only
//   files under the session's worktree, its attachments folder or temporary files the session mentioned, and
//   refuses dotfiles, keys and anything a symlink takes elsewhere (`FileAccessPolicy` on the host). Not audited.

/// What a file is, from its first bytes (never from its name alone). Decoding never fails on a new value.
public enum FileKind: String, Codable, Equatable, Hashable, Sendable {
  case image
  case text
  case markdown
  case pdf
  case unknown

  public init(from decoder: any Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    self = FileKind(rawValue: raw) ?? .unknown
  }
}

/// One piece of an upload. `offset` is where `data` starts; the host accepts chunks only in order and only up
/// to `totalBytes`, which must not exceed `WireLimits.maxAttachmentBytes`.
public struct AttachmentChunk: Codable, Equatable, Sendable {
  /// Client-chosen, the same for every chunk of one file.
  public var uploadId: String
  /// The file name the user saw ("IMG_0042.jpg"); the host keeps a cleaned copy of it in the stored name.
  public var name: String
  public var totalBytes: Int
  public var offset: Int
  /// At most `WireLimits.attachmentChunkBytes` (base64 on the wire).
  public var data: Data
  public var isLast: Bool

  public init(uploadId: String, name: String, totalBytes: Int, offset: Int, data: Data, isLast: Bool) {
    self.uploadId = uploadId
    self.name = name
    self.totalBytes = totalBytes
    self.offset = offset
    self.data = data
    self.isLast = isLast
  }
}

/// A finished upload: the answer to the last `uploadAttachment` chunk.
public struct StoredAttachment: Codable, Equatable, Hashable, Sendable {
  public var requestId: String
  public var sessionId: String
  public var uploadId: String
  /// The cleaned file name the host stored ("20261128-101500-IMG_0042.jpg").
  public var name: String
  /// Absolute path on the host, inside its own data directory. The app appends it to the message text.
  public var path: String
  public var byteCount: Int
  public var kind: FileKind
  /// "image/jpeg", "application/pdf", "text/plain", from the file's bytes.
  public var contentType: String

  public init(
    requestId: String,
    sessionId: String,
    uploadId: String,
    name: String,
    path: String,
    byteCount: Int,
    kind: FileKind,
    contentType: String
  ) {
    self.requestId = requestId
    self.sessionId = sessionId
    self.uploadId = uploadId
    self.name = name
    self.path = path
    self.byteCount = byteCount
    self.kind = kind
    self.contentType = contentType
  }
}

/// Which file to read, and how much. `path` is untrusted text from the transcript: absolute, `~/…`, or relative
/// to the session's worktree. The host decides whether it may be read.
public struct FileReadRequest: Codable, Equatable, Hashable, Sendable {
  public var path: String
  /// Where to start, for files larger than one chunk.
  public var offset: Int
  /// For an image: a downscaled JPEG whose longest side is at most this many pixels, in one chunk (the chat's
  /// thumbnails). Nil for the file's own bytes. Capped at `WireLimits.maxThumbnailPixels`.
  public var thumbnailPixels: Int?

  public init(path: String, offset: Int = 0, thumbnailPixels: Int? = nil) {
    self.path = path
    self.offset = offset
    self.thumbnailPixels = thumbnailPixels
  }
}

/// One chunk of a file: the answer to `readFile`.
public struct FileContent: Codable, Equatable, Sendable {
  public var requestId: String
  public var sessionId: String
  /// The path as the app asked for it, so the app can match the answer.
  public var path: String
  /// The file's own name on the host.
  public var name: String
  public var kind: FileKind
  public var contentType: String
  /// The whole file (or the whole thumbnail) in bytes; for text, at most `WireLimits.maxTextPreviewBytes`.
  public var totalBytes: Int
  public var offset: Int
  public var data: Data
  /// True for the last chunk.
  public var isLast: Bool
  /// True when `data` is a downscaled thumbnail, not the file's bytes.
  public var isThumbnail: Bool
  /// True when a text file was cut at `WireLimits.maxTextPreviewBytes`.
  public var truncated: Bool

  public init(
    requestId: String,
    sessionId: String,
    path: String,
    name: String,
    kind: FileKind,
    contentType: String,
    totalBytes: Int,
    offset: Int,
    data: Data,
    isLast: Bool,
    isThumbnail: Bool = false,
    truncated: Bool = false
  ) {
    self.requestId = requestId
    self.sessionId = sessionId
    self.path = path
    self.name = name
    self.kind = kind
    self.contentType = contentType
    self.totalBytes = totalBytes
    self.offset = offset
    self.data = data
    self.isLast = isLast
    self.isThumbnail = isThumbnail
    self.truncated = truncated
  }
}

public extension WireLimits {
  /// One attached file. The app refuses larger files before uploading; the host refuses them too.
  static let maxAttachmentBytes = 20 * 1024 * 1024
  /// Files attached to one message.
  static let maxAttachmentsPerMessage = 6
  /// One chunk's bytes, upload and download. Base64 adds a third, which still fits inside `maxFrameBytes`.
  static let attachmentChunkBytes = 128 * 1024
  /// An image served at full size in the preview.
  static let maxImagePreviewBytes = 20 * 1024 * 1024
  /// A text or Markdown file's preview; longer files are cut and marked `truncated`.
  static let maxTextPreviewBytes = 512 * 1024
  static let maxThumbnailPixels = 1024
  static let maxAttachmentNameCharacters = 120
}

/// The absolute session folder shown in the composer and the host's filesystem identity for that checkout and folder.
public struct RepositoryAttachmentTarget: Codable, Hashable, Sendable {
  public let folder: String
  public let identity: String

  public let attachmentsDirectory: String?

  public init(folder: String, identity: String, attachmentsDirectory: String? = nil) {
    self.folder = folder
    self.attachmentsDirectory = attachmentsDirectory
    self.identity = identity
  }
}

public extension SessionCapabilities {
  /// Legacy path-only save capability. New hosts advertise the bound repositoryAttachmentTarget instead.
  static let storeAttachmentInRepository = SessionCapabilities(rawValue: 1 << 18)
}
