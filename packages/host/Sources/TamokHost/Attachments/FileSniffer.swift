import Foundation
import TamokProtocol

/// What a file is, from its first bytes (TAM-25). The name only tells Markdown from plain text once the bytes
/// are known to be text; it never makes binary data count as an image or text.
enum FileSniffer {
  /// How many leading bytes `sniff` needs.
  static let headBytes = 8 * 1024

  struct Result: Equatable {
    var kind: FileKind
    var contentType: String
    /// The extension the host gives a stored file of this type ("png", "jpg", "pdf"); nil keeps the name's own.
    var canonicalExtension: String?
  }

  static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]

  static func sniff(_ head: Data, name: String) -> Result {
    let bytes = [UInt8](head.prefix(headBytes))
    if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
      return Result(kind: .image, contentType: "image/png", canonicalExtension: "png")
    }
    if bytes.starts(with: [0xFF, 0xD8, 0xFF]) {
      return Result(kind: .image, contentType: "image/jpeg", canonicalExtension: "jpg")
    }
    if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) {
      return Result(kind: .image, contentType: "image/gif", canonicalExtension: "gif")
    }
    if bytes.count >= 12, bytes.starts(with: Array("RIFF".utf8)), Array(bytes[8 ..< 12]) == Array("WEBP".utf8) {
      return Result(kind: .image, contentType: "image/webp", canonicalExtension: "webp")
    }
    if bytes.count >= 12, Array(bytes[4 ..< 8]) == Array("ftyp".utf8),
       ["heic", "heix", "heif", "mif1", "msf1"].contains(String(bytes: bytes[8 ..< 12], encoding: .ascii) ?? "")
    {
      return Result(kind: .image, contentType: "image/heic", canonicalExtension: "heic")
    }
    if bytes.starts(with: Array("%PDF-".utf8)) {
      return Result(kind: .pdf, contentType: "application/pdf", canonicalExtension: "pdf")
    }
    if isText(bytes) {
      let ext = (name as NSString).pathExtension.lowercased()
      return markdownExtensions.contains(ext)
        ? Result(kind: .markdown, contentType: "text/markdown", canonicalExtension: nil)
        : Result(kind: .text, contentType: "text/plain", canonicalExtension: nil)
    }
    return Result(kind: .unknown, contentType: "application/octet-stream", canonicalExtension: nil)
  }

  /// UTF-8 without NUL or other control bytes (tab, newline and carriage return allowed). A multi-byte
  /// character cut at the end of `bytes` still counts as text.
  static func isText(_ bytes: [UInt8]) -> Bool {
    guard !bytes.isEmpty else { return true }
    if bytes.contains(where: { $0 < 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D && $0 != 0x0C }) {
      return false
    }
    if String(validating: bytes, as: UTF8.self) != nil {
      return true
    }
    guard bytes.count == headBytes else { return false }
    // A full probe may end partway through a UTF-8 scalar. Only accept a genuinely completable prefix.
    return [UInt8(0x80), 0xA0].contains { continuation in
      (1 ... 3).contains { missing in
        String(validating: bytes + Array(repeating: continuation, count: missing), as: UTF8.self) != nil
      }
    }
  }

  /// Types the host accepts as attachments: what Claude Code and Codex read from a path (docs/versions,
  /// 2026-11-28-agent-image-paths.md). HEIC is refused; the app converts photos to JPEG first.
  static func isAllowedAttachment(_ result: Result) -> Bool {
    switch result.kind {
    case .image: result.contentType != "image/heic"
    case .pdf, .text, .markdown: true
    case .unknown: false
    }
  }
}
