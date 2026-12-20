import AppKit
import Foundation

/// POSIX-safe formatting and encoding for files/folders dropped from Finder onto a local terminal.
/// Never emits raw `\r`, `\n`, ESC, or C1 control bytes so dropping a file never submits or injects escapes.
nonisolated enum LocalTerminalFileDrop {
  private static let shellSpecialScalars = CharacterSet(charactersIn: "\"'`\\$&|;<>()[]{}*?#!~=")

  /// Escapes one local path for shells and coding-agent TUIs (Claude Code, Codex, Antigravity, OpenCode, Pi).
  /// Leaves metacharacter-free paths bare, single-quotes paths containing spaces or shell syntax, and uses
  /// ANSI-C `$'...'` quoting if any C0/DEL/C1 control scalar is present.
  static func escapePath(_ path: String) -> String {
    let cleaned = path.replacingOccurrences(of: "\0", with: "")
    let hasControl = cleaned.unicodeScalars.contains { scalar in
      scalar.value < 0x20 || scalar.value == 0x7F || (0x80 ... 0x9F).contains(scalar.value)
    }
    if hasControl {
      return RemoteShellQuoting.posixQuote(cleaned)
    }
    let needsQuotes = cleaned.isEmpty || cleaned.unicodeScalars.contains { scalar in
      CharacterSet.whitespacesAndNewlines.contains(scalar) || shellSpecialScalars.contains(scalar)
    }
    if !needsQuotes {
      return cleaned
    }
    let escaped = cleaned.replacingOccurrences(of: "'", with: "'\\''")
    return "'\(escaped)'"
  }

  /// Formats dropped file URLs separated by spaces with a trailing space. Ignores non-file URLs.
  static func formattedInsertion(urls: [URL]) -> String {
    let filePaths = urls.filter(\.isFileURL).map(\.path).filter { !$0.isEmpty }
    guard !filePaths.isEmpty else { return "" }
    return filePaths.map(escapePath).joined(separator: " ") + " "
  }

  /// Encodes dropped file URLs for PTY delivery, wrapping in bracketed paste when active and never sending Enter.
  static func encodedDropBytes(urls: [URL], bracketedPasteMode: Bool) -> Data? {
    let formatted = formattedInsertion(urls: urls)
    guard !formatted.isEmpty else { return nil }
    return RemoteShellQuoting.encodedPasteBytes(for: formatted, bracketedPasteMode: bracketedPasteMode)
  }

  /// Intercepts Finder-copied files (where macOS puts both `fileURL` and bare filename `string` on the pasteboard)
  /// and in-memory clipboard images (e.g. Cmd-Ctrl-Shift-4 screenshots) for local terminals.
  /// Returns `nil` for ordinary text pastes so normal text handling runs unchanged.
  @MainActor
  static func encodedPasteBytes(
    from pasteboard: NSPasteboard,
    bracketedPasteMode: Bool,
    clipboardImageDirectory: URL? = nil
  ) -> Data? {
    let urls = PreparedAttachmentFile.extractFileURLs(from: pasteboard)
    if !urls.isEmpty {
      return encodedDropBytes(urls: urls, bracketedPasteMode: bracketedPasteMode)
    }
    if pasteboard.string(forType: .string) != nil {
      return nil
    }
    guard let image = try? PreparedAttachmentFile.prepareImage(from: pasteboard),
          let savedURL = saveClipboardImage(image.data, in: clipboardImageDirectory)
    else {
      return nil
    }
    return encodedDropBytes(urls: [savedURL], bracketedPasteMode: bracketedPasteMode)
  }

  static func defaultClipboardImageDirectory() -> URL {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return caches.appending(path: "TamokWorkspace/ClipboardImages", directoryHint: .isDirectory)
  }

  static func saveClipboardImage(_ pngData: Data, in directory: URL? = nil) -> URL? {
    let folder = directory ?? defaultClipboardImageDirectory()
    let fm = FileManager.default
    do {
      try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      pruneOldClipboardImages(in: folder, maxFiles: 50, maxAge: 86400)
      let stamp = clipboardTimestamp(Date())
      let suffix = UUID().uuidString.prefix(8).lowercased()
      let file = folder.appending(path: "clipboard-\(stamp)-\(suffix).png")
      try pngData.write(to: file, options: [.atomic])
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
      return file
    } catch {
      return nil
    }
  }

  private static func clipboardTimestamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.string(from: date)
  }

  private static func pruneOldClipboardImages(in folder: URL, maxFiles: Int, maxAge: TimeInterval) {
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(
      at: folder,
      includingPropertiesForKeys: [.contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else { return }
    let cutoff = Date().addingTimeInterval(-maxAge)
    let pngs = items.filter { $0.pathExtension.lowercased() == "png" }
    var kept: [(url: URL, modified: Date)] = []
    for url in pngs {
      let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        ?? .distantPast
      if modified < cutoff {
        try? fm.removeItem(at: url)
      } else {
        kept.append((url, modified))
      }
    }
    if kept.count >= maxFiles {
      let oldest = kept.sorted { $0.modified < $1.modified }.prefix(kept.count - maxFiles + 1)
      for entry in oldest {
        try? fm.removeItem(at: entry.url)
      }
    }
  }
}

extension LocalTerminal {
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard acceptsFileDrop,
          !PreparedAttachmentFile.extractFileURLs(from: sender.draggingPasteboard).isEmpty
    else {
      return []
    }
    return .copy
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    handleLocalFileDrop(urls: PreparedAttachmentFile.extractFileURLs(from: sender.draggingPasteboard))
  }

  /// Accepts an explicit user drop onto this local terminal even when the window or split was unfocused/idle.
  @discardableResult
  func handleLocalFileDrop(urls: [URL]) -> Bool {
    guard acceptsFileDrop else { return false }
    let bracketed = renderer.terminalInputStateSnapshot()?.bracketedPasteMode ?? false
    guard let data = LocalTerminalFileDrop.encodedDropBytes(urls: urls, bracketedPasteMode: bracketed) else {
      return false
    }
    onFocusRequest?()
    if let window, window.isVisible {
      if !NSApp.isActive {
        NSApp.activate(ignoringOtherApps: true)
      }
      window.makeKeyAndOrderFront(nil)
      window.makeFirstResponder(self)
    }
    signals.acknowledge()
    sendTransportBytes(Array(data))
    return true
  }

  /// Handles Cmd+V / context-menu Paste when the clipboard carries Finder file URLs or a bitmap image.
  @discardableResult
  func handleLocalPaste(
    pasteboard: NSPasteboard,
    bracketedPasteMode: Bool,
    clipboardImageDirectory: URL? = nil
  ) -> Bool {
    guard acceptsInput(),
          let data = LocalTerminalFileDrop.encodedPasteBytes(
            from: pasteboard,
            bracketedPasteMode: bracketedPasteMode,
            clipboardImageDirectory: clipboardImageDirectory
          )
    else {
      return false
    }
    renderer.returnToCursor()
    signals.acknowledge()
    sendTransportBytes(Array(data))
    return true
  }
}
