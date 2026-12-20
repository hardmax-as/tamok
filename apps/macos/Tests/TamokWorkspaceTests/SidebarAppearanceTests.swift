import AppKit
import SwiftUI
import TamokClient
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SidebarAppearanceTests {
  @Observable final class Model {
    var mode: InboxMode = .folder
    var selected = false
    var header = CGRect.zero
    var list = CGRect.zero
  }

  private struct Fixture: View {
    @Bindable var model: Model
    var body: some View {
      VStack(spacing: 0) {
        WorkspaceBrowsePicker(selection: $model.mode)
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("column")) } action: { model.header = $0 }
        List {
          Button("Fixture folder") { model.selected = true }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("column")) } action: { model.list = $0 }
        if model.selected {
          Button("New Worktree") {}
        }
        Button("Refresh") {}
      }
      .coordinateSpace(name: "column")
    }
  }

  @Test func headerStaysCompactThroughSelectionFocusAndResize() async throws {
    _ = NSApplication.shared
    let model = Model()
    let host = NSHostingView(rootView: Fixture(model: model))
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 290, height: 600),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.contentView = host
    for step in 0 ..< 5 {
      switch step {
      case 1: model.selected = true
      case 2:
        let responder = LocalTerminal()
        host.addSubview(responder)
        #expect(window.makeFirstResponder(responder))
        #expect(window.firstResponder === responder)
      case 3, 4:
        let control = try #require(findSegments(host))
        #expect(window.makeFirstResponder(control))
        #expect(control.accessibilityLabel() == "Browse sessions")
        #expect(control.segmentCount == 2)
        #expect((0 ..< 2).map { control.label(forSegment: $0) } == ["Repositories", "Inbox"])
        control.selectedSegment = step == 3 ? 1 : 0
        #expect(control.sendAction(control.action, to: control.target))
        #expect(model.mode == (step == 3 ? .status : .folder))

        window.setContentSize(.init(width: 255, height: 760))
      default: break
      }
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(100))
      print("sidebar step=\(step) header=\(model.header) list=\(model.list)")
      if step >= 3 {
        let control = try #require(findSegments(host))
        let frame = control.convert(control.bounds, to: host)
        #expect(host.bounds.width == 255)
        #expect(frame.minX >= 0 && frame.maxX <= host.bounds.maxX)
      }
      #expect(!window.isVisible)
      #expect(model.header.minY == 0)
      #expect((20 ... 55).contains(model.header.height))
      #expect(model.list.height > host.bounds.height - 125)
    }
  }

  private func findSegments(_ view: NSView) -> NSSegmentedControl? {
    if let segments = view as? NSSegmentedControl {
      return segments
    }
    return view.subviews.lazy.compactMap { findSegments($0) }.first
  }
}
