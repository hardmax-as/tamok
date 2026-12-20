import AppKit
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SidebarDragAutoScrollTests {
  @Test func topAndBottomZonesRampSmoothlyAndDeadZoneIsZero() {
    let height: CGFloat = 400
    // Middle of the viewport never scrolls.
    #expect(SidebarDragAutoScroll.visualDelta(fromTop: 200, viewportHeight: height) == 0)
    #expect(SidebarDragAutoScroll.visualDelta(fromTop: 44, viewportHeight: height) == 0)
    #expect(SidebarDragAutoScroll.visualDelta(fromTop: 356, viewportHeight: height) == 0)

    // Near top edge scrolls visually up (negative), ramping faster closer to and past the edge.
    let topInner = SidebarDragAutoScroll.visualDelta(fromTop: 40, viewportHeight: height)
    let topEdge = SidebarDragAutoScroll.visualDelta(fromTop: 0, viewportHeight: height)
    let topAbove = SidebarDragAutoScroll.visualDelta(fromTop: -24, viewportHeight: height)
    #expect(topInner < 0)
    #expect(topEdge < topInner)
    #expect(topEdge == -SidebarDragAutoScroll.maxStep)
    #expect(topAbove == -SidebarDragAutoScroll.maxStep)
    #expect(SidebarDragAutoScroll.visualDelta(fromTop: -60, viewportHeight: height) == 0)

    // Near bottom edge scrolls visually down (positive), ramping faster closer to and past the edge.
    let bottomInner = SidebarDragAutoScroll.visualDelta(fromTop: 360, viewportHeight: height)
    let bottomEdge = SidebarDragAutoScroll.visualDelta(fromTop: 400, viewportHeight: height)
    let bottomPast = SidebarDragAutoScroll.visualDelta(fromTop: 424, viewportHeight: height)
    #expect(bottomInner > 0)
    #expect(bottomEdge > bottomInner)
    #expect(bottomEdge == SidebarDragAutoScroll.maxStep)
    #expect(bottomPast == SidebarDragAutoScroll.maxStep)
    #expect(SidebarDragAutoScroll.visualDelta(fromTop: 460, viewportHeight: height) == 0)
  }

  @Test func clampedOriginStaysWithinDocumentBounds() {
    #expect(SidebarDragAutoScroll.clampedOriginY(current: -80, delta: -12, minY: -90, maxY: 500) == -90)
    #expect(SidebarDragAutoScroll.clampedOriginY(current: 495, delta: 12, minY: -90, maxY: 500) == 500)
    #expect(SidebarDragAutoScroll.clampedOriginY(current: 100, delta: 12, minY: -90, maxY: 500) == 112)
  }

  @MainActor
  @Test func findsTableScrollViewInsideSidebarColumnWithoutCrossingSplitView() {
    let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let sidebarColumn = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 400))
    let detailColumn = NSView(frame: NSRect(x: 240, y: 0, width: 360, height: 400))

    let sidebarScroll = NSScrollView(frame: sidebarColumn.bounds)
    let table = NSTableView(frame: sidebarColumn.bounds)
    sidebarScroll.documentView = table
    let anchor = NSView(frame: .zero)
    sidebarColumn.addSubview(sidebarScroll)
    sidebarColumn.addSubview(anchor)

    let detailScroll = NSScrollView(frame: detailColumn.bounds)
    detailColumn.addSubview(detailScroll)

    split.addArrangedSubview(sidebarColumn)
    split.addArrangedSubview(detailColumn)

    #expect(SidebarDragAutoScrollController.findSidebarScrollView(from: anchor) === sidebarScroll)
  }

  @Test func scrollCollapseHysteresisPreventsBoundaryJitter() {
    #expect(!SidebarScrollCollapse.nextState(current: false, scrolledDistance: 0))
    #expect(!SidebarScrollCollapse.nextState(current: false, scrolledDistance: 44))
    #expect(SidebarScrollCollapse.nextState(current: false, scrolledDistance: 45))
    // Once collapsed, stays collapsed until scrolled back close to top (<= 12 pt).
    #expect(SidebarScrollCollapse.nextState(current: true, scrolledDistance: 30))
    #expect(SidebarScrollCollapse.nextState(current: true, scrolledDistance: 13))
    #expect(!SidebarScrollCollapse.nextState(current: true, scrolledDistance: 12))
    #expect(!SidebarScrollCollapse.nextState(current: true, scrolledDistance: 0))
    #expect(SidebarScrollCollapse.headerHeight >= 36)
  }

  @MainActor
  @Test func scrollCollapseUpdatesIsolatedObservableStateWithoutReattachingSameAnchor() {
    let controller = SidebarDragAutoScrollController()
    let anchor = NSView(frame: .zero)
    controller.anchorView = anchor
    controller.anchorView = anchor
    #expect(!controller.collapseState.isCollapsed)

    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 300))
    let document = FlippedTestView(frame: NSRect(x: 0, y: 0, width: 240, height: 900))
    scroll.documentView = document
    scroll.contentInsets = NSEdgeInsets(top: 70, left: 0, bottom: 0, right: 0)
    scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: -70))
    controller.updateScrollCollapseStateForTesting(scroll)
    #expect(!controller.collapseState.isCollapsed)

    // Scroll 50 pt down -> collapses isolated state.
    scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: -20))
    controller.updateScrollCollapseStateForTesting(scroll)
    #expect(controller.collapseState.isCollapsed)

    // Small bounce back to 20 pt scrolled stays collapsed (hysteresis dead-band).
    scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: -50))
    controller.updateScrollCollapseStateForTesting(scroll)
    #expect(controller.collapseState.isCollapsed)

    // Back within 12 pt of top -> expands cleanly.
    scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: -62))
    controller.updateScrollCollapseStateForTesting(scroll)
    #expect(!controller.collapseState.isCollapsed)
  }
}

private final class FlippedTestView: NSView {
  override var isFlipped: Bool {
    true
  }
}
