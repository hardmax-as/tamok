import AppKit
import Foundation
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalTerminalFileDropTests {
  @Test func escapesPathsSafelyWithoutEverEmittingEnterOrControlBytes() throws {
    #expect(
      LocalTerminalFileDrop.formattedInsertion(urls: [URL(fileURLWithPath: "/Users/dev/Desktop/photo.png")])
        == "/Users/dev/Desktop/photo.png "
    )
    #expect(
      LocalTerminalFileDrop.formattedInsertion(urls: [
        URL(fileURLWithPath: "/Users/dev/Desktop/My Photo's 1.png"),
        URL(fileURLWithPath: "/Users/dev/docs"),
      ]) == "'/Users/dev/Desktop/My Photo'\\''s 1.png' /Users/dev/docs "
    )
    #expect(
      try LocalTerminalFileDrop.formattedInsertion(urls: [#require(URL(string: "https://example.com/file.png"))])
        .isEmpty
    )

    let malicious = URL(fileURLWithPath: "/tmp/evil\r\n\u{1B}[31m.png")
    let raw = LocalTerminalFileDrop.encodedDropBytes(urls: [malicious], bracketedPasteMode: false)
    #expect(raw != nil)
    if let raw {
      #expect(!raw.contains(0x0A) && !raw.contains(0x0D) && !raw.contains(0x1B))
    }

    let bracketed = LocalTerminalFileDrop.encodedDropBytes(
      urls: [URL(fileURLWithPath: "/tmp/a.png")],
      bracketedPasteMode: true
    )
    #expect(bracketed == Data("\u{1B}[200~/tmp/a.png \u{1B}[201~".utf8))
  }

  @Test func idleUnfocusedLocalTerminalAcceptsFinderFileDropAndFocusesPane() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "tamok-drop-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let captured = dir.appending(path: "captured")
    let ready = dir.appending(path: "ready")
    let terminal = LocalTerminal()
    #expect(terminal.registeredDraggedTypes.contains(.fileURL))
    #expect(terminal.localRenderer.registeredDraggedTypes.contains(.fileURL))

    var focused = false
    terminal.onFocusRequest = { focused = true }

    // Before a transport attaches, drags are declined.
    let imageURL = URL(fileURLWithPath: "/tmp/Screen Shot 2026-12-12.png")
    let pasteboard = NSPasteboard(name: .init("tamok.drop.test.\(UUID().uuidString)"))
    pasteboard.clearContents()
    pasteboard.writeObjects([imageURL as NSURL])
    let dragInfo = FakeDraggingInfo(pasteboard: pasteboard)
    #expect(terminal.draggingEntered(dragInfo) == [])
    #expect(terminal.localRenderer.draggingEntered(dragInfo) == [])

    // Start a real PTY while the terminal has no key window / keyboard focus (unfocused/idle state).
    terminal.startProcess(
      executable: "/bin/sh",
      args: [
        "-c",
        "stty raw -echo min 1 time 5 && touch \"$1\" && /bin/dd of=\"$2\" bs=4096 count=1 2>/dev/null",
        "sh", ready.path, captured.path,
      ],
      environment: ["PATH=/usr/bin:/bin", "LANG=C"],
      currentDirectory: dir.path
    )
    defer { terminal.terminate() }

    try await waitFor("shell PTY became ready") {
      FileManager.default.fileExists(atPath: ready.path)
    }

    #expect(!terminal.hasKeyboardFocus)
    #expect(terminal.draggingEntered(dragInfo) == .copy)
    #expect(terminal.localRenderer.draggingEntered(dragInfo) == .copy)
    #expect(terminal.localRenderer.draggingUpdated(dragInfo) == .copy)

    #expect(terminal.localRenderer.performDragOperation(dragInfo))
    #expect(focused)

    try await waitFor("dropped path bytes reached PTY") {
      (try? Data(contentsOf: captured)).map { !$0.isEmpty } == true
    }
    let received = try #require(String(bytes: Data(contentsOf: captured), encoding: .utf8))
    #expect(received == "'/tmp/Screen Shot 2026-12-12.png' ")
    #expect(!received.contains("\r") && !received.contains("\n"))

    terminal.terminate()
    #expect(terminal.draggingEntered(dragInfo) == [])
    #expect(!terminal.performDragOperation(dragInfo))
  }

  @Test func pastePrefersFinderFileURLOverBareFilenameStringAndSavesClipboardImages() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "tamok-paste-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // 1. Finder Cmd+C puts BOTH fileURL and bare display filename string on the pasteboard.
    let finderBoard = NSPasteboard(name: .init("tamok.paste.finder.\(UUID().uuidString)"))
    finderBoard.clearContents()
    let screenshotURL = URL(fileURLWithPath: "/Users/dev/Desktop/Skjermbilde 2026-12-14 kl. 17.53.15.png")
    let item = NSPasteboardItem()
    item.setString(screenshotURL.absoluteString, forType: .fileURL)
    item.setString("Skjermbilde 2026-12-14 kl. 17.53.15", forType: .string)
    finderBoard.writeObjects([item])

    let fileBytes = try #require(LocalTerminalFileDrop.encodedPasteBytes(from: finderBoard, bracketedPasteMode: false))
    #expect(
      String(bytes: fileBytes, encoding: .utf8) == "'/Users/dev/Desktop/Skjermbilde 2026-12-14 kl. 17.53.15.png' "
    )

    // 2. Plain text paste without file URL returns nil so normal text paste runs unchanged.
    let textBoard = NSPasteboard(name: .init("tamok.paste.text.\(UUID().uuidString)"))
    textBoard.clearContents()
    textBoard.setString("hello world", forType: .string)
    #expect(LocalTerminalFileDrop.encodedPasteBytes(from: textBoard, bracketedPasteMode: false) == nil)

    // 3. In-memory PNG screenshot (Cmd+Ctrl+Shift+4) saves a 0600 file and inserts its path.
    let imageBoard = NSPasteboard(name: .init("tamok.paste.img.\(UUID().uuidString)"))
    imageBoard.clearContents()
    let png = Data([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
      0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
      0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
      0x42, 0x60, 0x82,
    ])
    imageBoard.setData(png, forType: .png)

    let imageBytes = try #require(
      LocalTerminalFileDrop.encodedPasteBytes(
        from: imageBoard,
        bracketedPasteMode: true,
        clipboardImageDirectory: dir
      )
    )
    let inserted = try #require(String(bytes: imageBytes, encoding: .utf8))
    #expect(inserted.hasPrefix("\u{1B}[200~") && inserted.hasSuffix(" \u{1B}[201~"))
    let savedFiles = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    #expect(savedFiles.count == 1)
    let attrs = try FileManager.default.attributesOfItem(atPath: savedFiles[0].path)
    let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue
    #expect(mode == 0o600)
    #expect(inserted.contains(savedFiles[0].lastPathComponent))
  }

  private func waitFor(_ description: String, condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(condition(), "Timed out waiting for \(description)")
  }
}

private final class FakeDraggingInfo: NSObject, NSDraggingInfo {
  let draggingPasteboard: NSPasteboard

  init(pasteboard: NSPasteboard) {
    draggingPasteboard = pasteboard
  }

  var draggingDestinationWindow: NSWindow? {
    nil
  }

  var draggingSourceOperationMask: NSDragOperation {
    .copy
  }

  var draggingLocation: NSPoint {
    .zero
  }

  var draggedImageLocation: NSPoint {
    .zero
  }

  var draggedImage: NSImage? {
    nil
  }

  var draggingSource: Any? {
    nil
  }

  var draggingSequenceNumber: Int {
    1
  }

  var draggingFormation: NSDraggingFormation = .default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1

  var springLoadingHighlight: NSSpringLoadingHighlight {
    .none
  }

  func slideDraggedImage(to _: NSPoint) {}
  func enumerateDraggingItems(
    options _: NSDraggingItemEnumerationOptions,
    for _: NSView?,
    classes _: [AnyClass],
    searchOptions _: [NSPasteboard.ReadingOptionKey: Any],
    using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
  func resetSpringLoading() {}
}
