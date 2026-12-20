import AppKit
import Darwin
import Foundation
import Observation
import TamokClient
import TamokProtocol

/// POSIX-safe shell quoting for inserting uploaded remote attachment paths into a terminal (`TAM-244`).
/// Guarantees zero `\r` (`0x0D`) or `\n` (`0x0A`) bytes are ever emitted so dropping or pasting a file never submits.
nonisolated enum RemoteShellQuoting {
  /// Quotes a single path for POSIX shells. Paths with C0, DEL, or C1 control characters use ANSI-C
  /// `$'...'` escaping so no raw newline, carriage return, ESC, or 8-bit CSI ever reaches the remote PTY.
  static func posixQuote(_ path: String) -> String {
    let cleaned = path.replacingOccurrences(of: "\0", with: "")
    let needsAnsiC = cleaned.unicodeScalars.contains { scalar in
      scalar.value < 0x20 || scalar.value == 0x7F || (0x80 ... 0x9F).contains(scalar.value)
    }
    if !needsAnsiC {
      let escaped = cleaned.replacingOccurrences(of: "'", with: "'\\''")
      return "'\(escaped)'"
    }
    var out = "$'"
    for scalar in cleaned.unicodeScalars {
      switch scalar.value {
      case 0x0A: out += "\\n"
      case 0x0D: out += "\\r"
      case 0x09: out += "\\t"
      case 0x27: out += "\\'"
      case 0x5C: out += "\\\\"
      case 0x00 ..< 0x20, 0x7F:
        out += String(format: "\\x%02x", scalar.value)
      case 0x80 ... 0x9F:
        out += String(format: "\\u%04x", scalar.value)
      default:
        out.unicodeScalars.append(scalar)
      }
    }
    out += "'"
    return out
  }

  /// Joins one or more remote paths with spaces plus a trailing space for comfortable prompt continuation.
  /// Never appends `\r` or `\n`.
  static func formattedInsertion(paths: [String]) -> String {
    guard !paths.isEmpty else { return "" }
    return paths.map(posixQuote).joined(separator: " ") + " "
  }

  /// Encodes `formatted` for terminal injection without ever appending Enter (`\r` / `\n`) or control escapes.
  /// Strips C0 (`< 0x20`), DEL (`0x7F`), and C1 (`0x80...0x9F`) scalars before wrapping in bracketed paste.
  static func encodedPasteBytes(for formatted: String, bracketedPasteMode: Bool) -> Data {
    let clean = formatted.unicodeScalars.filter { scalar in
      scalar.value >= 0x20 && scalar.value != 0x7F && !(0x80 ... 0x9F).contains(scalar.value)
    }
    let safe = String(String.UnicodeScalarView(clean))
    let payload = bracketedPasteMode ? "\u{1B}[200~" + safe + "\u{1B}[201~" : safe
    return Data(payload.utf8)
  }
}

/// Distinguishes local terminal tabs (unchanged local behavior) from remote paired tabs (upload over
/// `AttachmentStore`).
nonisolated enum TerminalDropRouting: Equatable, Sendable {
  case local
  case remote

  static func route(isRemotePairedSession: Bool) -> Self {
    isRemotePairedSession ? .remote : .local
  }
}

/// Validated file or pasted image ready for `uploadAttachment` (`TAM-244`).
nonisolated struct PreparedAttachmentFile: Equatable, Sendable {
  enum Rejection: LocalizedError, Equatable, Sendable {
    case symlink(String)
    case directory(String)
    case unreadable(String)
    case empty(String)
    case tooLarge(name: String, limitMB: Int)
    case tooManyFiles(limit: Int)
    case unsupportedSession
    case uploadFailed(String)

    var errorDescription: String? {
      switch self {
      case let .symlink(name): "Cannot upload symlink “\(name)”."
      case let .directory(name): "Cannot upload folder “\(name)”."
      case let .unreadable(name): "Could not read “\(name)”."
      case let .empty(name): "Cannot upload empty file “\(name)”."
      case let .tooLarge(name, limitMB): "“\(name)” exceeds the \(limitMB) MB attachment limit."
      case let .tooManyFiles(limit): "Drop at most \(limit) files at once."
      case .unsupportedSession: "This remote session does not accept file uploads."
      case let .uploadFailed(reason): reason
      }
    }
  }

  let name: String
  let data: Data

  static func sanitizeFilename(_ raw: String) -> String {
    let base = URL(fileURLWithPath: raw).lastPathComponent
    let scalars = base.unicodeScalars.filter { scalar in
      scalar.value >= 0x20 && scalar.value != 0x7F && scalar != "/" && scalar != "\\"
    }
    let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    let bounded = String(cleaned.prefix(WireLimits.maxAttachmentNameCharacters))
    return bounded.isEmpty || bounded == "." || bounded == ".." ? "attachment.bin" : bounded
  }

  /// Validates and reads one regular file without following symlinks (`O_NOFOLLOW`), enforcing the 20 MiB cap.
  static func prepareFile(
    at url: URL,
    maxBytes: Int = WireLimits.maxAttachmentBytes
  ) throws(Rejection) -> PreparedAttachmentFile {
    let name = sanitizeFilename(url.lastPathComponent)
    guard url.isFileURL else { throw .unreadable(name) }
    var linkStat = stat()
    guard lstat(url.path, &linkStat) == 0 else { throw .unreadable(name) }
    try validateStat(linkStat, name: name, maxBytes: maxBytes)

    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else {
      throw errno == ELOOP ? .symlink(name) : .unreadable(name)
    }
    defer { close(fd) }

    var openedStat = stat()
    guard fstat(fd, &openedStat) == 0 else { throw .unreadable(name) }
    try validateStat(openedStat, name: name, maxBytes: maxBytes)

    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    guard let data = try? handle.read(upToCount: maxBytes + 1) else {
      throw .unreadable(name)
    }
    return try validatedFile(name: name, data: data, maxBytes: maxBytes)
  }

  private static func validateStat(_ info: stat, name: String, maxBytes: Int) throws(Rejection) {
    let fileType = info.st_mode & S_IFMT
    if fileType == S_IFLNK {
      throw .symlink(name)
    }
    if fileType == S_IFDIR {
      throw .directory(name)
    }
    guard fileType == S_IFREG else { throw .unreadable(name) }
    if info.st_size == 0 {
      throw .empty(name)
    }
    if info.st_size > Int64(maxBytes) {
      throw .tooLarge(name: name, limitMB: max(1, maxBytes / 1_048_576))
    }
  }

  private static func validatedFile(
    name: String,
    data: Data,
    maxBytes: Int
  ) throws(Rejection) -> PreparedAttachmentFile {
    if data.isEmpty {
      throw .empty(name)
    }
    if data.count > maxBytes {
      throw .tooLarge(name: name, limitMB: max(1, maxBytes / 1_048_576))
    }
    return PreparedAttachmentFile(name: name, data: data)
  }

  /// Extracts a PNG/TIFF image from `pasteboard` when no plain text paste is present.
  static func prepareImage(
    from pasteboard: NSPasteboard,
    maxBytes: Int = WireLimits.maxAttachmentBytes
  ) throws(Rejection) -> PreparedAttachmentFile? {
    let limitMB = max(1, maxBytes / 1_048_576)
    if let png = pasteboard.data(forType: .png) {
      guard !png.isEmpty else { throw .empty("pasted-image.png") }
      guard png.count <= maxBytes else { throw .tooLarge(name: "pasted-image.png", limitMB: limitMB) }
      return PreparedAttachmentFile(name: "pasted-image.png", data: png)
    }
    if let tiff = pasteboard.data(forType: .tiff) {
      guard !tiff.isEmpty else { throw .empty("pasted-image.png") }
      guard let rep = NSBitmapImageRep(data: tiff),
            let png = rep.representation(using: .png, properties: [:])
      else {
        throw .unreadable("pasted-image.png")
      }
      guard png.count <= maxBytes else { throw .tooLarge(name: "pasted-image.png", limitMB: limitMB) }
      return PreparedAttachmentFile(name: "pasted-image.png", data: png)
    }
    return nil
  }

  static func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
    let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    return (objects as? [URL]) ?? []
  }
}

/// Upload transport abstraction so `RemoteAttachmentCoordinator` can be tested cleanly without live sockets.
nonisolated protocol RemoteAttachmentUploading: Sendable {
  func uploadAttachment(name: String, data: Data, sessionId: String) async throws(ConnectionError) -> StoredAttachment
}

nonisolated extension HostConnection: RemoteAttachmentUploading {
  func uploadAttachment(name: String, data: Data, sessionId: String) async throws(ConnectionError) -> StoredAttachment {
    try await uploadAttachment(name: name, data: data, sessionId: sessionId, progress: nil)
  }
}

/// Coordinates explicit remote drag-and-drop and file/image paste uploads for paired terminal panes (`TAM-244`).
@Observable
final class RemoteAttachmentCoordinator {
  private(set) var statusMessage: String?
  private(set) var isError = false
  private(set) var isUploading = false
  @ObservationIgnored private var clearTask: Task<Void, Never>?

  func dismissStatus() {
    clearTask?.cancel()
    clearTask = nil
    statusMessage = nil
    isError = false
  }

  /// Uploads dropped/pasted local files and inserts only their POSIX-quoted remote paths (never Enter).
  func handleDrop(
    urls: [URL],
    uploader: (any RemoteAttachmentUploading)?,
    sessionId: String,
    acceptsInput: Bool,
    maxBytes: Int = WireLimits.maxAttachmentBytes,
    insert: @escaping (String) -> Void
  ) async {
    guard !urls.isEmpty else { return }
    guard acceptsInput, let uploader else {
      showError(PreparedAttachmentFile.Rejection.unsupportedSession.localizedDescription)
      return
    }
    guard urls.count <= WireLimits.maxAttachmentsPerMessage else {
      showError(PreparedAttachmentFile.Rejection.tooManyFiles(limit: WireLimits.maxAttachmentsPerMessage)
        .localizedDescription)
      return
    }
    var prepared: [PreparedAttachmentFile] = []
    for url in urls {
      do {
        try prepared.append(PreparedAttachmentFile.prepareFile(at: url, maxBytes: maxBytes))
      } catch {
        showError(error.localizedDescription)
        return
      }
    }
    await uploadPrepared(prepared, uploader: uploader, sessionId: sessionId, insert: insert)
  }

  /// Intercepts file URLs or images on `pasteboard` during explicit Cmd-V in a remote paired session.
  /// Plain text paste returns `false` so `KeyboardGrid.paste` continues handling normal text unchanged.
  func handlePaste(
    pasteboard: NSPasteboard,
    uploader: (any RemoteAttachmentUploading)?,
    sessionId: String,
    acceptsInput: Bool,
    maxBytes: Int = WireLimits.maxAttachmentBytes,
    insert: @escaping (String) -> Void
  ) -> Bool {
    let urls = PreparedAttachmentFile.extractFileURLs(from: pasteboard)
    if !urls.isEmpty {
      Task {
        await handleDrop(
          urls: urls, uploader: uploader, sessionId: sessionId, acceptsInput: acceptsInput,
          maxBytes: maxBytes, insert: insert
        )
      }
      return true
    }
    // Preserve normal text paste whenever the pasteboard carries a string without a file URL.
    if pasteboard.string(forType: .string) != nil {
      return false
    }
    do {
      guard let image = try PreparedAttachmentFile.prepareImage(from: pasteboard, maxBytes: maxBytes) else {
        return false
      }
      guard acceptsInput, let uploader else {
        showError(PreparedAttachmentFile.Rejection.unsupportedSession.localizedDescription)
        return true
      }
      Task { await uploadPrepared([image], uploader: uploader, sessionId: sessionId, insert: insert) }
      return true
    } catch {
      showError(error.localizedDescription)
      return true
    }
  }

  func uploadPrepared(
    _ files: [PreparedAttachmentFile],
    uploader: any RemoteAttachmentUploading,
    sessionId: String,
    insert: @escaping (String) -> Void
  ) async {
    guard !files.isEmpty else { return }
    clearTask?.cancel()
    isUploading = true
    isError = false
    statusMessage = files.count == 1 ? "Uploading \(files[0].name)…" : "Uploading \(files.count) files…"
    defer { isUploading = false }
    var remotePaths: [String] = []
    for file in files {
      do {
        let stored = try await uploader.uploadAttachment(name: file.name, data: file.data, sessionId: sessionId)
        remotePaths.append(stored.path)
      } catch {
        showError("Upload failed: \(error.message)")
        return
      }
    }
    let formatted = RemoteShellQuoting.formattedInsertion(paths: remotePaths)
    insert(formatted)
    showSuccess(remotePaths.count == 1 ? "Uploaded \(files[0].name)" : "Uploaded \(remotePaths.count) files")
  }

  private func showError(_ message: String) {
    clearTask?.cancel()
    isError = true
    statusMessage = message
  }

  private func showSuccess(_ message: String) {
    clearTask?.cancel()
    isError = false
    statusMessage = message
    clearTask = Task {
      try? await Task.sleep(for: .seconds(4))
      guard !Task.isCancelled else { return }
      statusMessage = nil
    }
  }
}
