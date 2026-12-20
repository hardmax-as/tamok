import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Synchronization

/// A witness color painted by the fixture shell with full-block glyphs.
struct WitnessColor {
  let name: String
  let red: Int
  let green: Int
  let blue: Int

  var paint: String {
    "paint \(red) \(green) \(blue)"
  }

  static let keyA = WitnessColor(name: "red", red: 230, green: 20, blue: 20)
  static let keyB = WitnessColor(name: "green", red: 20, green: 210, blue: 20)
  static let locate = WitnessColor(name: "magenta", red: 230, green: 20, blue: 230)
  static let idle = WitnessColor(name: "gray", red: 128, green: 128, blue: 128)
  static let tabs = [
    WitnessColor(name: "blue", red: 30, green: 60, blue: 230),
    WitnessColor(name: "yellow", red: 230, green: 210, blue: 20),
    WitnessColor(name: "cyan", red: 20, green: 210, blue: 220),
    WitnessColor(name: "orange", red: 240, green: 130, blue: 20),
  ]

  func matches(red r: Int, green g: Int, blue b: Int) -> Bool {
    abs(r - red) < 60 && abs(g - green) < 60 && abs(b - blue) < 60
  }
}

/// One frame the window server composited for the captured window.
struct FrameRecord {
  let display: UInt64
  let counts: [Int]
  let sampled: Int
}

/// Receives ScreenCaptureKit frames on its own queue and keeps their display times and color counts.
final class FrameSink: NSObject, SCStreamOutput {
  let colors: [WitnessColor]
  let frames = Mutex<[FrameRecord]>([])

  init(colors: [WitnessColor]) {
    self.colors = colors
  }

  func stream(_: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen,
          let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
          as? [[SCStreamFrameInfo: Any]], let info = attachments.first,
          let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
          let ticks = info[.displayTime] as? UInt64 else { return }
    let (counts, sampled) = colors.isEmpty ? ([], 0) : count(CMSampleBufferGetImageBuffer(buffer))
    let record = FrameRecord(display: BenchClock.nanoseconds(ticks: ticks), counts: counts, sampled: sampled)
    frames.withLock { $0.append(record) }
  }

  private func count(_ image: CVPixelBuffer?) -> ([Int], Int) {
    guard let image, CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return ([], 0) }
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(image) else { return ([], 0) }
    let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
    let stride = CVPixelBufferGetBytesPerRow(image)
    let bytes = base.assumingMemoryBound(to: UInt8.self)
    var counts = [Int](repeating: 0, count: colors.count)
    var sampled = 0
    for y in Swift.stride(from: 0, to: height, by: 2) {
      for x in Swift.stride(from: 0, to: width, by: 2) {
        let offset = y * stride + x * 4
        let blue = Int(bytes[offset]), green = Int(bytes[offset + 1]), red = Int(bytes[offset + 2])
        sampled += 1
        if let index = colors.firstIndex(where: { $0.matches(red: red, green: green, blue: blue) }) {
          counts[index] += 1
        }
      }
    }
    return (counts, sampled)
  }
}

/// A ScreenCaptureKit stream of one window of the launched app.
final class WindowCapture {
  let stream: SCStream
  let sink: FrameSink
  private let queue = DispatchQueue(label: "benchmark.capture", qos: .userInteractive)

  /// `region` is in window points. Nil captures the whole window at a quarter of its point size.
  /// With `display`, the stream films that part of the display instead of the window, so a tab that is a
  /// separate window in the same frame, such as a native macOS window tab, stays in view after a switch.
  init(window: SCWindow, region: CGRect?, colors: [WitnessColor], refresh: Double, display: SCDisplay? = nil) throws {
    let config = SCStreamConfiguration()
    if let region {
      config.sourceRect = display.map {
        region.offsetBy(dx: window.frame.minX - $0.frame.minX, dy: window.frame.minY - $0.frame.minY)
      } ?? region
      config.width = Int(region.width.rounded(.up))
      config.height = Int(region.height.rounded(.up))
    } else {
      config.width = max(64, Int(window.frame.width / 4))
      config.height = max(64, Int(window.frame.height / 4))
    }
    config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(30, refresh.rounded())))
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.colorSpaceName = CGColorSpace.sRGB
    config.showsCursor = false
    config.queueDepth = 8
    config.ignoreShadowsSingleWindow = true
    sink = FrameSink(colors: colors)
    let filter = display.map { SCContentFilter(display: $0, excludingWindows: []) }
      ?? SCContentFilter(desktopIndependentWindow: window)
    stream = SCStream(filter: filter, configuration: config, delegate: nil)
    try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: queue)
  }

  func start() async throws {
    try await stream.startCapture()
  }

  func stop() async {
    try? await stream.stopCapture()
  }

  func frames(after time: UInt64) -> [FrameRecord] {
    sink.frames.withLock { $0.filter { $0.display > time } }
  }

  func clear() {
    sink.frames.withLock { $0.removeAll(keepingCapacity: true) }
  }

  /// The display time of the first frame after `time` where `color` covers at least `fraction`
  /// of the sampled pixels.
  func firstFrame(color: Int, fraction: Double, after time: UInt64, timeout: Double) async -> UInt64? {
    await BenchClock.poll(timeout: timeout, interval: 1) { match(color: color, fraction: fraction, after: time) }
  }

  private func match(color: Int, fraction: Double, after time: UInt64) -> UInt64? {
    let frames = sink.frames.withLock { $0 }
    for frame in frames where frame.display > time && frame.sampled > 0 {
      let share = Double(frame.counts[color]) / Double(frame.sampled)
      if share >= fraction {
        return frame.display
      }
    }
    return nil
  }
}

enum Windows {
  /// The app's largest normal window that is on screen, from the window server's list.
  static func onscreen(pid: pid_t) -> CGRect? {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
    return list.compactMap { entry -> CGRect? in
      guard entry[kCGWindowOwnerPID as String] as? Int32 == pid, entry[kCGWindowLayer as String] as? Int == 0,
            let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 200, rect.height > 150 else { return nil }
      return rect
    }.max { $0.width * $0.height < $1.width * $1.height }
  }

  /// True when the frontmost normal window on screen belongs to `pid`.
  /// On-screen windows of the system's alert and permission agents.
  static func alerts() -> [CGRect] {
    let owners: Set = ["CoreServicesUIAgent", "UserNotificationCenter", "SecurityAgent"]
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
    return list.compactMap { entry -> CGRect? in
      guard owners.contains(entry[kCGWindowOwnerName as String] as? String ?? ""),
            let bounds = entry[kCGWindowBounds as String] as? NSDictionary else { return nil }
      return CGRect(dictionaryRepresentation: bounds)
    }
  }

  static func frontmost(pid: pid_t) -> Bool {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return false }
    let first = list.first {
      $0[kCGWindowLayer as String] as? Int == 0 && ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0
    }
    return first?[kCGWindowOwnerPID as String] as? Int32 == pid
  }

  static func shareable(pid: pid_t) async throws -> SCWindow {
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    let windows = content.windows.filter {
      $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 200
    }
    guard let window = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
      throw BenchError("no capturable window for pid \(pid)")
    }
    return window
  }

  /// The display that holds most of `window`.
  static func display(for window: SCWindow) async throws -> SCDisplay {
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    let area = { (display: SCDisplay) -> CGFloat in
      let overlap = display.frame.intersection(window.frame)
      return overlap.isNull ? 0 : overlap.width * overlap.height
    }
    guard let display = content.displays.max(by: { area($0) < area($1) }), area(display) > 0 else {
      throw BenchError("no display shows the window")
    }
    return display
  }

  /// Finds the rectangle, in window points, covered by `color` in a one-off capture.
  static func locate(_ color: WitnessColor, in window: SCWindow) async throws -> CGRect {
    let config = SCStreamConfiguration()
    config.width = Int(window.frame.width)
    config.height = Int(window.frame.height)
    config.colorSpaceName = CGColorSpace.sRGB
    config.showsCursor = false
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    guard let box = bounds(of: color, in: image) else { throw BenchError("witness \(color.name) not visible") }
    return box
  }

  private static func bounds(of color: WitnessColor, in image: CGImage) -> CGRect? {
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(
        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      ) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    var box: CGRect?
    for y in 0 ..< height {
      for x in 0 ..< width {
        let offset = (y * width + x) * 4
        guard color.matches(red: Int(pixels[offset]), green: Int(pixels[offset + 1]), blue: Int(pixels[offset + 2]))
        else { continue }
        box = box?.union(CGRect(x: x, y: y, width: 1, height: 1)) ?? CGRect(x: x, y: y, width: 1, height: 1)
      }
    }
    // Row 0 of the bitmap holds the top row of the image, as window points do.
    return box
  }
}
