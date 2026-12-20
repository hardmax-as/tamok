import AppKit
import ApplicationServices
import ScreenCaptureKit

extension NativeRestoreTests {
  enum EchoColor { case red, green }

  struct EchoCapture {
    let filter: SCContentFilter
    let config: SCStreamConfiguration
    let tile: CGRect
  }

  private func frame(of node: AXUIElement) throws -> CGRect {
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard let position = attribute(node, "AXPosition"), CFGetTypeID(position) == AXValueGetTypeID(),
          let extent = attribute(node, "AXSize"), CFGetTypeID(extent) == AXValueGetTypeID(),
          AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &origin),
          AXValueGetValue(unsafeDowncast(extent, to: AXValue.self), .cgSize, &size)
    else {
      throw Failure(step: "keyboard capture geometry")
    }
    return CGRect(origin: origin, size: size)
  }

  func echoCapture(_ app: NSRunningApplication, pane: KeyboardPane) async throws -> EchoCapture {
    guard gridHasFocus(pane.grid, in: app), let owner = attribute(pane.grid, "AXWindow"),
          CFGetTypeID(owner) == AXUIElementGetTypeID() else { throw Failure(step: "north keyboard window") }
    let bounds = try frame(of: unsafeDowncast(owner, to: AXUIElement.self))
    let inventory = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    let windows = inventory.windows.filter {
      $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 && $0.frame.equalTo(bounds)
    }
    guard windows.count == 1, let window = windows.first else { throw Failure(step: "identify north reader window") }
    let grid = try frame(of: pane.grid)
    let reader = try frame(of: pane.reader)
    let cell = CGSize(
      width: grid.width / CGFloat(KeyboardFixture.columns),
      height: grid.height / CGFloat(KeyboardFixture.rows)
    )
    // The witness paints rows 2…6 and columns 4…27. Sample interior cells at window point resolution.
    let tile = CGRect(
      x: grid.minX + 4 * cell.width,
      y: grid.minY + 2 * cell.height,
      width: 12 * cell.width,
      height: 3 * cell.height
    )
    let scroll = elements(pane.reader).first { text($0, "AXRole") == "AXScrollArea" &&
      elements($0).contains(pane.grid)
    }
    guard let scroll, try frame(of: scroll).intersection(reader).intersection(bounds).contains(tile) else {
      throw Failure(step: "north echo tile outside its visible scroll area")
    }
    let config = SCStreamConfiguration()
    config.width = Int(bounds.width.rounded())
    config.height = Int(bounds.height.rounded())
    config.ignoreShadowsSingleWindow = true
    config.showsCursor = false
    return EchoCapture(
      filter: SCContentFilter(desktopIndependentWindow: window),
      config: config,
      tile: tile.offsetBy(dx: -bounds.minX, dy: -bounds.minY).integral
    )
  }

  func requireColor(_ color: EchoColor, capture: EchoCapture) async throws {
    var peak = 0
    let deadline = ContinuousClock.now + .seconds(3)
    let width = 48, height = 24
    repeat {
      let image = try await SCScreenshotManager.captureImage(
        contentFilter: capture.filter,
        configuration: capture.config
      )
      guard image.width == capture.config.width, image.height == capture.config.height,
            let tile = image.cropping(to: capture.tile) else { throw Failure(step: "north echo crop") }
      var rgba = [UInt8](repeating: 0, count: width * height * 4)
      let matches = rgba.withUnsafeMutableBytes { buffer -> Int in
        guard let context = CGContext(
          data: buffer.baseAddress,
          width: width,
          height: height,
          bitsPerComponent: 8,
          bytesPerRow: width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
        else { return 0 }
        context.draw(tile, in: CGRect(x: 0, y: 0, width: width, height: height))
        var count = 0
        for offset in stride(from: 0, to: buffer.count, by: 4) {
          let red = Int(buffer[offset]), green = Int(buffer[offset + 1]), blue = Int(buffer[offset + 2])
          let signal = color == .red ? red : green
          let other = color == .red ? green : red
          if signal > 160, signal - max(other, blue) > 75 {
            count += 1
          }
        }
        return count
      }
      peak = max(peak, matches)
      if matches > width * height / 3 {
        return
      }
    } while ContinuousClock.now < deadline
    throw Failure(step: "visible north PTY echo (peak \(peak) of \(width * height) pixels)")
  }
}
