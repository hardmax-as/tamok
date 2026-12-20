#if canImport(CoreGraphics)
  import CoreGraphics
#endif
import Foundation
#if canImport(ImageIO)
  import ImageIO
#endif
#if canImport(UniformTypeIdentifiers)
  import UniformTypeIdentifiers
#endif

/// Fixture mode (TAM-25): an image "the agent made" and a notes file in the throwaway repository of
/// "Refactor auth middleware", which its transcript names (`FixtureDemo.auth`), so the chat shows a thumbnail
/// and a file preview against a real host. Invented content, drawn here; nothing is read from the user's files.
public enum FixtureAttachments {
  public static let imagePath = "docs/screens/login.png"
  public static let notesPath = "NOTES.md"
  public static let notes = """
  # Auth middleware notes

  - The check runs **once** per request, in `src/middleware/auth.ts`.
  - Sessions use the `shop_session` cookie (one hour).
  - Next: [rotate the cookie](https://example.com/never-followed) on login.
  """

  /// Writes the image and the notes into `root`.
  static func seed(root: String) throws {
    let image = URL(fileURLWithPath: root).appendingPathComponent(imagePath)
    try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
    try loginScreenPNG().write(to: image)
    try Data(notes.utf8).write(to: URL(fileURLWithPath: root).appendingPathComponent(notesPath))
  }

  /// A 360×240 sketch of a login page in front of a mountain, as PNG.
  public static func loginScreenPNG() -> Data {
    #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers)
      let width = 360
      let height = 240
      let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
      guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      ) else { return Data() }
      let top = CGColor(red: 0.16, green: 0.27, blue: 0.42, alpha: 1)
      let bottom = CGColor(red: 0.55, green: 0.70, blue: 0.80, alpha: 1)
      if let gradient = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1]) {
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: .zero, options: [])
      }
      context.setFillColor(CGColor(red: 0.20, green: 0.30, blue: 0.38, alpha: 1))
      context.move(to: .zero)
      for point in [(0, 70), (90, 130), (160, 80), (250, 150), (360, 60), (360, 0)] {
        context.addLine(to: CGPoint(x: point.0, y: point.1))
      }
      context.fillPath()
      for shape in Self.shapes {
        context.setFillColor(shape.color)
        let radius = shape.radius
        context.addPath(CGPath(roundedRect: shape.rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
      }
      guard let image = context.makeImage() else { return Data() }
      let data = NSMutableData()
      guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
      else { return Data() }
      CGImageDestinationAddImage(destination, image, nil)
      return CGImageDestinationFinalize(destination) ? data as Data : Data()
    #else
      return linuxFixturePNG()
    #endif
  }

  #if !(canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers))
    /// Valid >10 KiB PNG (1x1 RGB + spec-valid tEXt chunk) for fixture seeding and multi-chunk tests on Linux.
    private static func linuxFixturePNG() -> Data {
      var png = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE,
        0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54,
        0x08, 0xD7, 0x63, 0x28, 0x67, 0x68, 0x00, 0x00, 0x00, 0x82, 0x00, 0x81, 0x5E, 0xD4, 0x9C, 0x45,
      ])
      let chunkType = Data("tEXt".utf8)
      let chunkBody = Data(("Comment\0" + String(repeating: " ", count: 10240)).utf8)
      var length = UInt32(chunkBody.count).bigEndian
      withUnsafeBytes(of: &length) { png.append(contentsOf: $0) }
      png.append(chunkType)
      png.append(chunkBody)
      var crc: UInt32 = 0xFFFF_FFFF
      for byte in chunkType + chunkBody {
        crc ^= UInt32(byte)
        for _ in 0 ..< 8 {
          crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
        }
      }
      var finalCRC = (~crc).bigEndian
      withUnsafeBytes(of: &finalCRC) { png.append(contentsOf: $0) }
      png.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
      return png
    }
  #endif

  #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers)
    private static let shapes: [Shape] = [
      Shape(
        rect: CGRect(x: 90, y: 40, width: 180, height: 160),
        radius: 14,
        color: CGColor(red: 0.98, green: 0.98, blue: 0.97, alpha: 1)
      ),
      Shape(
        rect: CGRect(x: 110, y: 170, width: 80, height: 10),
        radius: 3,
        color: CGColor(red: 0.15, green: 0.17, blue: 0.2, alpha: 1)
      ),
      Shape(
        rect: CGRect(x: 110, y: 135, width: 140, height: 22),
        radius: 6,
        color: CGColor(red: 0.9, green: 0.91, blue: 0.92, alpha: 1)
      ),
      Shape(
        rect: CGRect(x: 110, y: 105, width: 140, height: 22),
        radius: 6,
        color: CGColor(red: 0.9, green: 0.91, blue: 0.92, alpha: 1)
      ),
      Shape(
        rect: CGRect(x: 110, y: 62, width: 140, height: 28),
        radius: 8,
        color: CGColor(red: 0.13, green: 0.36, blue: 0.62, alpha: 1)
      ),
      Shape(
        rect: CGRect(x: 160, y: 72, width: 40, height: 8),
        radius: 3,
        color: CGColor(red: 1, green: 1, blue: 1, alpha: 1)
      ),
    ]

    private struct Shape {
      var rect: CGRect
      var radius: CGFloat
      var color: CGColor
    }
  #endif
}
