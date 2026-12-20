#if canImport(CoreGraphics)
  import CoreGraphics
#endif
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol
#if canImport(ImageIO)
  import ImageIO
#endif
#if canImport(UniformTypeIdentifiers)
  import UniformTypeIdentifiers
#endif

/// Reads one chunk of a file `FileAccessPolicy` allowed (TAM-25): images (whole, or a JPEG thumbnail made with
/// ImageIO) and text or Markdown (at most `WireLimits.maxTextPreviewBytes`). Everything else is refused; the
/// type comes from the file's bytes. Opens with `O_NOFOLLOW`, so a symlink swapped in after the policy check is
/// not followed.
enum FilePreviewReader {
  struct Chunk: Equatable {
    var name: String
    var kind: FileKind
    var contentType: String
    var totalBytes: Int
    var offset: Int
    var data: Data
    var isLast: Bool
    var isThumbnail: Bool
    var truncated: Bool
  }

  static func read(
    realPath: String,
    offset: Int,
    thumbnailPixels: Int?,
    requiresOwnedFile: Bool = false
  ) throws -> Chunk {
    let file = try PreviewFile(path: realPath, requiresOwnedFile: requiresOwnedFile)
    let handle = file.handle
    let size = file.size
    let name = (realPath as NSString).lastPathComponent
    let type = file.type
    switch type.kind {
    case .image, .pdf:
      guard size <= WireLimits.maxImagePreviewBytes else {
        throw WireError(preview: .tooLarge)
      }
      if type.kind == .image, let pixels = thumbnailPixels {
        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers)
          try handle.seek(toOffset: 0)
          let bytes = try handle.read(upToCount: size) ?? Data()
          let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
          let data = try thumbnail(source: source, pixels: min(max(pixels, 64), WireLimits.maxThumbnailPixels))
          return Chunk(
            name: name, kind: .image, contentType: "image/jpeg", totalBytes: data.count, offset: 0, data: data,
            isLast: true, isThumbnail: true, truncated: false
          )
        #else
          _ = pixels
          throw WireError(preview: .unreadable)
        #endif
      }
      let data = try slice(handle, total: size, offset: offset)
      return Chunk(
        name: name, kind: type.kind, contentType: type.contentType, totalBytes: size, offset: offset, data: data,
        isLast: offset + data.count >= size, isThumbnail: false, truncated: false
      )
    case .text, .markdown:
      let total = min(size, WireLimits.maxTextPreviewBytes)
      let data = try slice(handle, total: total, offset: offset)
      return Chunk(
        name: name, kind: type.kind, contentType: type.contentType, totalBytes: total, offset: offset, data: data,
        isLast: offset + data.count >= total, isThumbnail: false, truncated: size > total
      )
    case .unknown:
      throw WireError(preview: .fileType)
    }
  }

  /// At most one chunk of the first `total` bytes, from `offset`.
  private static func slice(_ handle: FileHandle, total: Int, offset: Int) throws -> Data {
    guard offset >= 0, offset < max(total, 1) else {
      throw WireError(code: .refused, message: "Read past the end of the file")
    }
    try handle.seek(toOffset: UInt64(offset))
    let length = min(WireLimits.attachmentChunkBytes, total - offset)
    return length > 0 ? try handle.read(upToCount: length) ?? Data() : Data()
  }

  #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers)
    /// A JPEG of the image, longest side at most `pixels`, on white (for transparent images), small enough for one
    /// chunk: lower quality first, then fewer pixels.
    static func thumbnail(source: CGImageSource?, pixels: Int) throws -> Data {
      let failure = WireError(preview: .unreadable)
      guard let source else { throw failure }
      var size = pixels
      while size >= 64 {
        let options = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: size,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let flat = onWhite(image)
        else { throw failure }
        for quality in [0.8, 0.6, 0.4] {
          if let data = jpeg(flat, quality: quality), data.count <= WireLimits.attachmentChunkBytes {
            return data
          }
        }
        size /= 2
      }
      throw failure
    }

    private static func onWhite(_ image: CGImage) -> CGImage? {
      guard let context = CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      ) else { return nil }
      let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
      context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      context.fill(rect)
      context.draw(image, in: rect)
      return context.makeImage()
    }

    private static func jpeg(_ image: CGImage, quality: Double) -> Data? {
      let data = NSMutableData()
      guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
      else { return nil }
      CGImageDestinationAddImage(
        destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
      )
      return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
  #endif
}
