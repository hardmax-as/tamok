import AppKit
import TamokClient
@testable import TamokWorkspace
import Testing

/// A press on a tab's title must be able to start the same tab drag as the rest of the tab. The title is an AppKit
/// button that owns its clicks, so the tab's SwiftUI `.draggable` never sees a drag that starts on it.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TabTitleDragTests {
  private final class Recorder {
    var selects = 0
    var dragBegins = 0
    var startedItems: [NSDraggingItem] = []
    var ended: [Bool] = []
    var source: TabDragSource?
  }

  private func makeButton(paneID: UUID, recorder: Recorder) -> (TabTitle.TitleButton, NSWindow) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 60), styleMask: [.borderless],
      backing: .buffered, defer: true
    )
    window.isReleasedWhenClosed = false
    let button = TabTitle.TitleButton(frame: NSRect(x: 10, y: 10, width: 160, height: 22))
    button.title = "zsh"
    button.target = button
    button.action = #selector(TabTitle.TitleButton.selectTab)
    button.paneID = paneID
    button.onSelect = { recorder.selects += 1 }
    button.onDragBegan = { recorder.dragBegins += 1 }
    button.onDragEnded = { recorder.ended.append($0) }
    button.startDraggingSession = { item, source in
      recorder.startedItems.append(item)
      recorder.source = source
    }
    window.contentView?.addSubview(button)
    return (button, window)
  }

  private func event(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(
      with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
  }

  @Test func dragStartedOnTheTitleCarriesTheTabPayloadAndReordersTheTab() throws {
    var layout = WorkspaceLayout.emptyFolder
    for name in ["a", "b", "c"] {
      layout.open(HostSessionKey(hostId: LocalWorkspace.hostID, sessionId: name))
    }
    let tabs = layout.splits[0].tabs
    let recorder = Recorder()
    let (button, window) = makeButton(paneID: tabs[0].id, recorder: recorder)

    let start = NSPoint(x: 40, y: 20)
    try button.mouseDown(with: event(.leftMouseDown, at: start, in: window))
    try button.mouseDragged(with: event(.leftMouseDragged, at: NSPoint(x: 42, y: 21), in: window))
    #expect(recorder.startedItems.isEmpty, "a movement below the drag threshold started a drag")
    try button.mouseDragged(with: event(.leftMouseDragged, at: NSPoint(x: 70, y: 20), in: window))
    try button.mouseUp(with: event(.leftMouseUp, at: NSPoint(x: 70, y: 20), in: window))

    #expect(recorder.dragBegins == 1)
    #expect(recorder.selects == 0, "a drag must not also count as a click")
    let item = try #require(recorder.startedItems.first)
    let writer = try #require(item.item as? NSPasteboardItem)
    let text = try #require(writer.string(forType: .string))
    #expect(text == TabDragPayload.encode(tabs[0].id))

    // The tab bar's drop handler decodes the same string and moves the tab.
    let dragged = try #require(TabDragPayload.firstID(in: [text]))
    let moved = layout.moveTab(dragged, to: tabs[2].id)
    #expect(moved)
    #expect(layout.splits[0].tabs.map(\.id) == [tabs[1].id, tabs[2].id, tabs[0].id])
  }

  @Test func clickWithoutMovementStillSelectsAndStartsNoDrag() throws {
    let recorder = Recorder()
    let (button, window) = makeButton(paneID: UUID(), recorder: recorder)
    let point = NSPoint(x: 40, y: 20)
    try button.mouseDown(with: event(.leftMouseDown, at: point, in: window))
    try button.mouseDragged(with: event(.leftMouseDragged, at: NSPoint(x: 41, y: 20), in: window))
    try button.mouseUp(with: event(.leftMouseUp, at: NSPoint(x: 41, y: 20), in: window))
    #expect(recorder.selects == 1)
    #expect(recorder.startedItems.isEmpty && recorder.dragBegins == 0)
  }

  @Test func releaseOutsideTheTitleDoesNotSelect() throws {
    let recorder = Recorder()
    let (button, window) = makeButton(paneID: UUID(), recorder: recorder)
    try button.mouseDown(with: event(.leftMouseDown, at: NSPoint(x: 40, y: 20), in: window))
    try button.mouseUp(with: event(.leftMouseUp, at: NSPoint(x: 290, y: 55), in: window))
    #expect(recorder.selects == 0)
  }

  @Test func dragSourceAllowsMovesOnlyInsideTheApp() {
    #expect(TabDragSource.operationMask(for: .withinApplication).contains(.move))
    #expect(TabDragSource.operationMask(for: .outsideApplication).isEmpty)
  }

  /// A drop onto another split removes the tab item that started the drag, so the source must outlive the button
  /// and still report how the drag ended.
  @Test func dragSourceOutlivesTheTitleAndReportsTheEndOnce() throws {
    let recorder = Recorder()
    weak var weakSource: TabDragSource?
    do {
      let (button, window) = makeButton(paneID: UUID(), recorder: recorder)
      try button.mouseDown(with: event(.leftMouseDown, at: NSPoint(x: 40, y: 20), in: window))
      try button.mouseDragged(with: event(.leftMouseDragged, at: NSPoint(x: 80, y: 20), in: window))
      weakSource = recorder.source
      recorder.source = nil
      button.removeFromSuperview()
      window.close()
    }
    try #require(weakSource != nil, "the drag source went away with its title")
    weakSource?.finish([])
    weakSource?.finish(.move)
    #expect(recorder.ended == [false])
    #expect(weakSource == nil, "the drag source stayed alive after the drag ended")
  }
}
