import AppKit
import SwiftUI

/// Pure vertical edge-scroll math for sidebar drag-and-drop auto-scrolling.
nonisolated enum SidebarDragAutoScroll {
  /// Points inside the visible top and bottom viewport edges that trigger auto-scrolling.
  static let edgeZone: CGFloat = 44
  /// Points beyond the viewport edge (for example over the sidebar header or status bar) that keep scrolling.
  static let outerMargin: CGFloat = 56
  /// Horizontal slack outside the scroll view bounds so dragging near the window edge still scrolls.
  static let horizontalMargin: CGFloat = 24
  static let minStep: CGFloat = 4
  static let maxStep: CGFloat = 18

  /// Signed visual scroll delta per 60 Hz tick: negative scrolls visually up, positive scrolls visually down.
  static func visualDelta(fromTop: CGFloat, viewportHeight: CGFloat) -> CGFloat {
    guard viewportHeight > 0 else { return 0 }
    let zone = min(edgeZone, viewportHeight / 3)
    let fromBottom = viewportHeight - fromTop
    if fromTop >= -outerMargin, fromTop < zone {
      let progress = min(1, max(0, (zone - fromTop) / zone))
      return -(minStep + (maxStep - minStep) * progress)
    }
    if fromBottom >= -outerMargin, fromBottom < zone {
      let progress = min(1, max(0, (zone - fromBottom) / zone))
      return minStep + (maxStep - minStep) * progress
    }
    return 0
  }

  /// Clamps a proposed `NSClipView` vertical origin to the document's scrollable range.
  static func clampedOriginY(current: CGFloat, delta: CGFloat, minY: CGFloat, maxY: CGFloat) -> CGFloat {
    let lower = min(minY, maxY)
    let upper = max(minY, maxY)
    return min(upper, max(lower, current + delta))
  }
}

/// Drives smooth 60 Hz edge auto-scrolling on the sidebar's backing `NSScrollView` during an active AppKit drag,
/// and observes scroll position to collapse/expand the sidebar's top chrome without SwiftUI layout loops.
@MainActor
final class SidebarDragAutoScrollController {
  weak var anchorView: NSView? {
    didSet {
      guard oldValue !== anchorView else { return }
      attachScrollObserverIfNeeded()
    }
  }

  let collapseState = SidebarScrollCollapseState()
  var onScrollCollapsedChange: ((Bool) -> Void)?
  private var isScrollCollapsed = false
  private var timer: Timer?
  private weak var observedClipView: NSClipView?
  private var boundsObserver: NSObjectProtocol?
  private var attachScheduled = false

  /// Starts (or refreshes) the `.common`-mode auto-scroll timer while a drag hovers the sidebar.
  func notifyDragActivity() {
    guard timer == nil else { return }
    let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.tick()
      }
    }
    // `.common` includes `.eventTracking`, which AppKit enters for the entire duration of an `NSDraggingSession`.
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    detachScrollObserver()
  }

  /// Smoothly scrolls the sidebar list back to its top resting position.
  func scrollToTop() {
    guard let anchorView,
          let scrollView = Self.findSidebarScrollView(from: anchorView),
          let documentView = scrollView.documentView
    else { return }
    let clipView = scrollView.contentView
    let insets = scrollView.contentInsets
    let targetY: CGFloat = clipView.isFlipped
      ? -insets.top
      : max(-insets.bottom, documentView.frame.height - clipView.bounds.height + insets.top)
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.22
      ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
      clipView.animator().setBoundsOrigin(NSPoint(x: clipView.bounds.origin.x, y: targetY))
    } completionHandler: {
      MainActor.assumeIsolated {
        scrollView.reflectScrolledClipView(clipView)
        self.updateScrollCollapseState(for: scrollView)
      }
    }
  }

  func attachScrollObserverIfNeeded() {
    guard onScrollCollapsedChange != nil, let anchorView, !attachScheduled else { return }
    attachScheduled = true
    DispatchQueue.main.async { [weak self, weak anchorView] in
      guard let self else { return }
      attachScheduled = false
      guard let anchorView,
            let scrollView = Self.findSidebarScrollView(from: anchorView) else { return }
      let clipView = scrollView.contentView
      guard observedClipView !== clipView else { return }
      detachScrollObserver()
      clipView.postsBoundsChangedNotifications = true
      observedClipView = clipView
      boundsObserver = NotificationCenter.default.addObserver(
        forName: NSView.boundsDidChangeNotification,
        object: clipView,
        queue: .main
      ) { [weak self, weak scrollView] _ in
        MainActor.assumeIsolated {
          guard let self, let scrollView else { return }
          self.updateScrollCollapseState(for: scrollView)
        }
      }
      updateScrollCollapseState(for: scrollView)
    }
  }

  private func detachScrollObserver() {
    if let boundsObserver {
      NotificationCenter.default.removeObserver(boundsObserver)
      self.boundsObserver = nil
    }
    observedClipView = nil
  }

  func updateScrollCollapseStateForTesting(_ scrollView: NSScrollView) {
    updateScrollCollapseState(for: scrollView)
  }

  private func updateScrollCollapseState(for scrollView: NSScrollView) {
    let clipView = scrollView.contentView
    let insets = scrollView.contentInsets
    let scrolledDistance: CGFloat
    if clipView.isFlipped {
      scrolledDistance = max(0, clipView.bounds.origin.y + insets.top)
    } else if let documentView = scrollView.documentView {
      let topOrigin = max(-insets.bottom, documentView.frame.height - clipView.bounds.height + insets.top)
      scrolledDistance = max(0, topOrigin - clipView.bounds.origin.y)
    } else {
      scrolledDistance = 0
    }
    let next = SidebarScrollCollapse.nextState(current: isScrollCollapsed, scrolledDistance: scrolledDistance)
    if next != isScrollCollapsed {
      isScrollCollapsed = next
      collapseState.isCollapsed = next
      onScrollCollapsedChange?(next)
    }
  }

  private func tick() {
    guard NSEvent.pressedMouseButtons & 1 != 0,
          let anchorView,
          let window = anchorView.window,
          let scrollView = Self.findSidebarScrollView(from: anchorView),
          let documentView = scrollView.documentView
    else {
      stop()
      return
    }
    let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
    let point = scrollView.convert(windowPoint, from: nil)
    let minX = scrollView.bounds.minX - SidebarDragAutoScroll.horizontalMargin
    let maxX = scrollView.bounds.maxX + SidebarDragAutoScroll.horizontalMargin
    guard point.x >= minX, point.x <= maxX else { return }

    let insets = scrollView.contentInsets
    let viewportHeight = scrollView.bounds.height - insets.top - insets.bottom
    let fromTop = scrollView.isFlipped
      ? (point.y - scrollView.bounds.minY - insets.top)
      : (scrollView.bounds.maxY - insets.top - point.y)
    let visualStep = SidebarDragAutoScroll.visualDelta(fromTop: fromTop, viewportHeight: viewportHeight)
    guard visualStep != 0 else { return }

    let clipView = scrollView.contentView
    let documentDelta = clipView.isFlipped ? visualStep : -visualStep
    let minY = clipView.isFlipped ? -insets.top : -insets.bottom
    let trailingInset = clipView.isFlipped ? insets.bottom : insets.top
    let maxY = max(minY, documentView.frame.height - clipView.bounds.height + trailingInset)
    let currentY = clipView.bounds.origin.y
    let nextY = SidebarDragAutoScroll.clampedOriginY(current: currentY, delta: documentDelta, minY: minY, maxY: maxY)
    guard abs(nextY - currentY) > 0.1 else { return }
    clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: nextY))
    scrollView.reflectScrolledClipView(clipView)
  }

  /// Locates the `NSScrollView` backing the sidebar `List` without crossing into adjacent split-view columns.
  static func findSidebarScrollView(from anchor: NSView) -> NSScrollView? {
    if let direct = anchor.enclosingScrollView {
      return direct
    }
    var container: NSView? = anchor
    for _ in 0 ..< 5 {
      guard let current = container else { break }
      if let found = firstTableScrollView(in: current) {
        return found
      }
      guard let parent = current.superview, !(parent is NSSplitView) else { break }
      container = parent
    }
    return nil
  }

  private static func firstTableScrollView(in root: NSView) -> NSScrollView? {
    var queue = [root]
    var fallback: NSScrollView?
    while !queue.isEmpty {
      let view = queue.removeFirst()
      if let table = view as? NSTableView, let scroll = table.enclosingScrollView {
        return scroll
      }
      if fallback == nil, let scroll = view as? NSScrollView {
        fallback = scroll
      }
      queue.append(contentsOf: view.subviews)
    }
    return fallback
  }
}

struct SidebarDragAutoScrollerView: NSViewRepresentable {
  let controller: SidebarDragAutoScrollController

  func makeNSView(context _: Context) -> NSView {
    let view = NSView()
    controller.anchorView = view
    return view
  }

  func updateNSView(_ nsView: NSView, context _: Context) {
    if controller.anchorView !== nsView {
      controller.anchorView = nsView
    }
  }

  static func dismantleNSView(_: NSView, coordinator _: ()) {}
}

extension EnvironmentValues {
  @Entry var sidebarDragAutoScroller: SidebarDragAutoScrollController?
}
