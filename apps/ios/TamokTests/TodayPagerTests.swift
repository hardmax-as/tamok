import SwiftUI
@testable import Tamok
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TodayPagerTests {
  let pages = TodayPage.allCases

  private func sample(
    _ offset: CGFloat, count: Int = 2, direction: LayoutDirection = .leftToRight
  ) -> TodayPagerGeometry {
    // ScrollGeometry's viewport coordinate follows logical page order in RTL. The argument
    // models the corresponding physical UIKit offset and converts it before constructing geometry.
    let logicalOffset = direction == .rightToLeft ? CGFloat(count - 1) * 320 - offset : offset
    let logicalGeometry = ScrollGeometry(
      contentOffset: CGPoint(x: logicalOffset, y: 0), contentSize: CGSize(width: 320 * count, height: 100),
      contentInsets: .init(), containerSize: CGSize(width: 320, height: 100)
    )
    return TodayPagerGeometry(logicalGeometry, count: count)
  }

  @Test func reversingThroughMidpointAndCancellingDoesNotSelectTheNextPage() {
    let progress = TodayPagerProgress()
    progress.scrolling(.interacting, pages: pages)
    for offset: CGFloat in [0, 80, 160, 240, 160, 80, 0] {
      #expect(progress.moved(sample(offset), pages: pages) == nil)
      let fraction = offset / 320
      #expect(progress.fraction == fraction)
      #expect(TodayPageDots.weight(index: 0, fraction: fraction) == 1 - fraction)
      #expect(TodayPageDots.weight(index: 1, fraction: fraction) == fraction)
    }
    #expect(progress.settled(sample(0), pages: pages) == .today)
  }

  @Test func nextPreviousOverscrollAndOptionalPagesUseLogicalIndices() {
    let progress = TodayPagerProgress()
    let pages: [TodayPage] = [.today, .earnings]
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      let start: CGFloat = direction == .leftToRight ? -20 : 340
      let end: CGFloat = direction == .leftToRight ? 340 : -20
      for (offset, page) in [(end, TodayPage.earnings), (start, .today)] {
        progress.scrolling(.interacting, pages: pages)
        #expect(progress.moved(sample(160, count: 2, direction: direction), pages: pages) == nil)
        #expect(progress.fraction == 0.5)
        #expect(progress.settled(sample(offset, count: 2, direction: direction), pages: pages) == page)
      }
    }
  }

  @Test func tapsCommitAtTheirDestinationAndRestorationDoesNotCommit() {
    let progress = TodayPagerProgress()
    #expect(progress.moved(sample(0), pages: pages) == nil)
    #expect(progress.tap(.earnings, pages: pages) == nil)
    #expect(progress.moved(sample(160), pages: pages) == nil)
    #expect(progress.moved(sample(320), pages: pages) == .earnings)
    #expect(progress.tap(.earnings, pages: pages) == .earnings)
    #expect(progress.tap(.today, pages: pages) == nil)
    progress.scrolling(.animating, pages: pages)
    #expect(progress.moved(sample(0), pages: pages) == nil)
    #expect(progress.settled(sample(0), pages: pages) == .today)
    #expect(progress.tap(.earnings, pages: pages) == nil)
    progress.scrolling(.interacting, pages: pages)
    #expect(progress.moved(sample(0), pages: pages) == nil)
    #expect(progress.settled(sample(320), pages: pages) == .earnings)
    progress.scrolling(.interacting, pages: pages)
    #expect(progress.settled(sample(0, count: 1), pages: [.today]) == nil)
  }

  @Test func reducedMotionUsesOnlyTheCrossfadeDuringADrag() {
    let midpoint = TodayPageDots.weight(index: 1, fraction: 0.5)
    #expect(midpoint == 0.5)
    #expect(TodayPageDots.width(weight: midpoint, reduceMotion: false) == 11.5)
    for weight: CGFloat in [0, midpoint, 1] {
      #expect(TodayPageDots.width(weight: weight, reduceMotion: true) == 10)
    }
  }
}
