import UIKit
import XCTest

/// Samples the existing three-point GlassSurface status edge in the composited screen.
@MainActor
struct FixtureStatusEdge {
  enum EdgeColor {
    case working, needsYou, other
  }

  struct Frame {
    let screenshot: XCUIScreenshot
    let started: ContinuousClock.Instant
    let finished: ContinuousClock.Instant
    let color: EdgeColor

    var duration: Duration {
      started.duration(to: finished)
    }
  }

  private let screen: CGRect
  private let sample: CGRect

  init(row: XCUIElement, inbox: XCUIElement, screen: CGRect) {
    self.screen = screen
    // Leave space for the navigation bar and home indicator. Drag in the gutter outside the Today card.
    let viewport = inbox.frame.intersection(screen).insetBy(dx: 0, dy: 54)
    let gutter = inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.55))
    for _ in 0 ..< 8 {
      let frame = row.frame
      if viewport.contains(frame), row.isHittable {
        break
      }
      let distance = frame.isEmpty ? viewport.height / 3 : frame.midY - viewport.midY
      let step = min(viewport.height / 3, max(-viewport.height / 3, distance))
      gutter.press(
        forDuration: 0.05,
        thenDragTo: gutter.withOffset(CGVector(dx: 0, dy: -step)),
        withVelocity: .slow,
        thenHoldForDuration: 0.2
      )
    }
    let frame = row.frame
    XCTAssertTrue(row.isHittable && !frame.isEmpty && viewport.contains(frame), "expected the whole auth row on screen")
    // The straight middle of the edge avoids the card's rounded corners and hairline.
    sample = CGRect(x: frame.minX + 1, y: frame.midY - 4, width: 1, height: 8)
  }

  func isOnEdge(of row: CGRect) -> Bool {
    CGRect(x: row.minX, y: row.minY + 20, width: 3, height: row.height - 40).contains(sample)
  }

  func capture() throws -> Frame {
    let started = ContinuousClock.now
    let screenshot = XCUIScreen.main.screenshot()
    let finished = ContinuousClock.now
    let image = try XCTUnwrap(screenshot.image.cgImage)
    let rect = sample.offsetBy(dx: -screen.minX, dy: -screen.minY)
      .applying(CGAffineTransform(
        scaleX: CGFloat(image.width) / screen.width,
        y: CGFloat(image.height) / screen.height
      ))
    let strip = try XCTUnwrap(image.cropping(to: rect.integral))
    var rgba = [UInt8](repeating: 0, count: 4)
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    try rgba.withUnsafeMutableBytes { bytes in
      let context = try XCTUnwrap(CGContext(
        data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
      ))
      context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    // Light appearance EdgeWorking and EdgeNeedsYou, with a small allowance for glass compositing.
    func matches(_ r: Int, _ g: Int, _ b: Int) -> Bool {
      abs(Int(rgba[0]) - r) <= 25 && abs(Int(rgba[1]) - g) <= 25 && abs(Int(rgba[2]) - b) <= 25
    }
    let color: EdgeColor = if matches(35, 148, 106) {
      .working
    } else if matches(196, 85, 45) {
      .needsYou
    } else {
      .other
    }
    return Frame(screenshot: screenshot, started: started, finished: finished, color: color)
  }
}
