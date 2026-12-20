import SwiftUI

/// The midpoint of the visible viewport, in logical pages. Ignore geometry from the previous
/// layout while SwiftUI inserts or removes an optional page.
nonisolated struct TodayPagerGeometry: Equatable {
  let width: CGFloat
  let contentWidth: CGFloat
  let fraction: CGFloat?

  init(_ geometry: ScrollGeometry, count: Int) {
    width = geometry.containerSize.width
    contentWidth = geometry.contentSize.width
    guard count > 0, width > 0, abs(contentWidth - CGFloat(count) * width) <= 1 else {
      fraction = nil
      return
    }
    let last = CGFloat(count - 1)
    // SwiftUI's visibleRect is already expressed in the scroll view's logical content order.
    // UIKit's contentOffset is physical, so applying another RTL reversal here double-inverts it.
    fraction = min(last, max(0, geometry.visibleRect.midX / width - 0.5))
  }

  func settledPage(in pages: [TodayPage]) -> TodayPage? {
    guard let fraction, pages.indices.contains(Int(fraction.rounded())) else { return nil }
    return pages[Int(fraction.rounded())]
  }
}

/// Only the dots observe this value. The page faces and inbox do not read it in their bodies.
@Observable
final class TodayPagerProgress {
  private(set) var fraction: CGFloat?
  @ObservationIgnored private var dragPages: [TodayPage]?
  @ObservationIgnored private var atRest = true
  @ObservationIgnored var pendingTap: TodayPage?

  var isDragging: Bool {
    dragPages != nil
  }

  func scrolling(_ phase: ScrollPhase, pages: [TodayPage]) {
    atRest = false
    if phase == .interacting {
      pendingTap = nil
      dragPages = pages
    }
  }

  func settled(_ sample: TodayPagerGeometry, pages: [TodayPage]) -> TodayPage? {
    let dragged = dragPages == pages
    dragPages = nil
    atRest = true
    if let tapped = moved(sample, pages: pages) {
      return tapped
    }
    return dragged ? sample.settledPage(in: pages) : nil
  }

  func tap(_ page: TodayPage, pages: [TodayPage]) -> TodayPage? {
    dragPages = nil
    pendingTap = page
    return reachedTap(pages: pages, tolerance: 0)
  }

  func moved(_ sample: TodayPagerGeometry, pages: [TodayPage]) -> TodayPage? {
    fraction = sample.fraction
    return reachedTap(pages: pages, tolerance: 0.5 / max(1, sample.width))
  }

  private func reachedTap(pages: [TodayPage], tolerance: CGFloat) -> TodayPage? {
    guard atRest, let pendingTap, let index = pages.firstIndex(of: pendingTap), let fraction,
          abs(fraction - CGFloat(index)) <= tolerance else { return nil }
    self.pendingTap = nil
    return pendingTap
  }
}

struct TodayPageDots: View {
  let pages: [TodayPage]
  let current: TodayPage
  let progress: TodayPagerProgress
  let ink: GlassCardInk
  let reduceMotion: Bool
  let select: (TodayPage) -> Void

  var body: some View {
    let fraction = progress.fraction ?? CGFloat(pages.firstIndex(of: current) ?? 0)
    HStack(spacing: 8) {
      ForEach(Array(pages.enumerated()), id: \.element) { index, page in
        let weight = Self.weight(index: index, fraction: fraction)
        Button { select(page) } label: {
          Capsule()
            .fill(ink.secondary.opacity(0.55))
            .overlay { Capsule().fill(ink.primary).opacity(weight) }
            .frame(width: Self.width(weight: weight, reduceMotion: reduceMotion), height: 7)
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(page.title)
        .accessibilityAddTraits(page == current ? .isSelected : [])
        .accessibilityIdentifier("today-card-dot-\(page.rawValue)")
      }
    }
  }

  nonisolated static func weight(index: Int, fraction: CGFloat) -> CGFloat {
    max(0, 1 - abs(CGFloat(index) - fraction))
  }

  nonisolated static func width(weight: CGFloat, reduceMotion: Bool) -> CGFloat {
    reduceMotion ? 10 : 7 + 9 * weight
  }
}
