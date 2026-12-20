import UIKit
import XCTest

/// Sample the displayed field so UIKit's actual glass and the text field's prompt styling are both exercised.
@MainActor
final class ComposerContrastUITests: TimedUITestCase {
  func testDraftAndPromptMeetAAOnGlass() throws {
    for appearance in ["light", "dark"] {
      let app = XCUIApplication()
      app.launchArguments = ["-TamokDemo", "YES", "-TamokAppearance", appearance] + InboxLaunch.reset
      app.launch()
      InboxUITestNavigation.openSession(app, "demo-parser")
      let field = app.descendants(matching: .any)["composer-field"].firstMatch
      XCTAssertTrue(field.waitForExistence(timeout: 10))
      try check(field, appearance: appearance, state: "prompt")
      field.tap()
      field.typeText("Review the parser")
      try check(field, appearance: appearance, state: "draft")
      app.terminate()
    }
  }

  private func check(_ field: XCUIElement, appearance: String, state: String) throws {
    let ratio = try contrast(in: field, dark: appearance == "dark")
    let description = String(format: "%@ %@ contrast %.2f:1", appearance, state, ratio)
    XCTContext.runActivity(named: description) { _ in
      XCTAssertGreaterThanOrEqual(ratio, 4.5, description)
    }
  }

  private func contrast(in field: XCUIElement, dark: Bool) throws -> Double {
    let image = try XCTUnwrap(field.screenshot().image.cgImage)
    let width = image.width
    let height = image.height
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    guard width > 2, height > 4 else {
      XCTFail("The composer field has no visible interior")
      return 1
    }
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    try bytes.withUnsafeMutableBytes { buffer in
      let context = try XCTUnwrap(CGContext(
        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
      ))
      context.draw(image, in: bounds)
    }
    let linear = (0 ... 255).map { value in
      let c = Double(value) / 255
      return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    // The centre half excludes the glass rim. The median samples the background and the outer
    // percentile samples the solid strokes, away from the antialiased edges or a single stray pixel.
    var levels: [Double] = []
    for y in (height / 4) ..< (3 * height / 4) {
      for x in 1 ..< (width - 1) {
        let i = 4 * (y * width + x)
        let red = linear[Int(bytes[i])]
        let green = linear[Int(bytes[i + 1])]
        let blue = linear[Int(bytes[i + 2])]
        levels.append(0.2126 * red + 0.7152 * green + 0.0722 * blue)
      }
    }
    levels.sort()
    let background = levels[levels.count / 2]
    let foreground = levels[dark ? levels.count * 99 / 100 : levels.count / 100]
    return (max(foreground, background) + 0.05) / (min(foreground, background) + 0.05)
  }
}
