import AppKit
import Testing

enum WorkspaceSnapshot {
  static func assert(_ actual: CGImage, file: URL) throws {
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_SNAPSHOTS"] == "1" {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try #require(NSBitmapImageRep(cgImage: actual).representation(using: .png, properties: [:])).write(to: file)
    } else {
      let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
      let reference = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      try compare(actual, with: reference)
    }
  }

  private static func compare(_ image: CGImage, with reference: CGImage) throws {
    try #require(image.width == reference.width && image.height == reference.height)
    let actual = try pixels(image)
    let expected = try pixels(reference)
    // Allow minor rasterisation differences while detecting changes to a glyph, percentage or separator.
    let different = zip(actual, expected).count { abs(Int($0.0) - Int($0.1)) > 12 }
    #expect(Double(different) / Double(actual.count) < 0.001)
  }

  private static func pixels(_ image: CGImage) throws -> [UInt8] {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: data, count: image.height * context.bytesPerRow))
  }
}
