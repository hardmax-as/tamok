import SwiftUI

@Observable
final class InboxHeaderScroll {
  @ObservationIgnored private var offset: CGFloat = 0
  @ObservationIgnored private var height: CGFloat = 1
  @ObservationIgnored private var controlsBottom: CGFloat?
  @ObservationIgnored private var searchBottom: CGFloat?
  @ObservationIgnored private(set) var searchTop: CGFloat = 0
  private(set) var searchAboveViewport = false
  private(set) var controlsAboveViewport = false
  private(set) var progress: CGFloat = 0

  func scrolled(to offset: CGFloat) {
    self.offset = offset
    updateProgress()
  }

  func measured(height: CGFloat) {
    self.height = height
    updateProgress()
  }

  func measuredControls(bottom: CGFloat?) {
    controlsBottom = bottom
    updateProgress()
  }

  func measuredSearch(top: CGFloat = 0, bottom: CGFloat?) {
    searchTop = top
    searchBottom = bottom
    updateProgress()
  }

  private func updateProgress() {
    let searchAbove = searchBottom.map { offset >= $0 } ?? false
    if searchAbove != searchAboveViewport {
      searchAboveViewport = searchAbove
    }
    let above = controlsBottom.map { offset >= $0 } ?? false
    if above != controlsAboveViewport {
      controlsAboveViewport = above
    }
    let fraction = min(1, max(0, offset / max(1, height)))
    if fraction != progress {
      progress = fraction
    }
  }
}

/// Read the changing fraction in the two header views, outside the dashboard's merge and layout.
struct InboxHeaderProgress<Content: View>: View {
  let scroll: InboxHeaderScroll
  @ViewBuilder let content: (CGFloat) -> Content

  var body: some View {
    content(scroll.progress)
  }
}

extension View {
  func trackHeaderOffset(_ scroll: InboxHeaderScroll) -> some View {
    onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
      scroll.scrolled(to: offset)
    }
  }
}
