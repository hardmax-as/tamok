#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(ImageIO)
  import CoreGraphics
  import ImageIO
#endif

/// Choosing a logo path and opening it are separate steps. An entry replaced in between never yields bytes from
/// outside the repository: the open starts at the root's descriptor and refuses a link at every component.
@Suite(.timeLimit(.minutes(5)))
struct RepoLogoReadTests {
  private typealias Files = RepoCatalogTests

  @Test func aSelectedFileReplacedByALinkYieldsNothing() throws {
    let (root, outside) = try Self.repoAndOutside()
    defer { Self.remove(root, outside) }
    try Files.write(root, "logo.png", Files.png)
    let chosen = try #require(RepoLogoFinder.candidatePaths(root: root).first { $0 == "logo.png" })
    #expect(RepoLogoFinder.read(root: root, relative: chosen) == Files.png)

    try FileManager.default.removeItem(atPath: root + "/logo.png")
    try FileManager.default.createSymbolicLink(atPath: root + "/logo.png", withDestinationPath: outside + "/secret.png")
    #expect(RepoLogoFinder.read(root: root, relative: chosen) == nil)
  }

  @Test func aSelectedDirectoryReplacedByALinkYieldsNothing() throws {
    let (root, outside) = try Self.repoAndOutside()
    defer { Self.remove(root, outside) }
    try Files.write(root, "public/logo.png", Files.png)
    try Files.write(outside, "public/logo.png", Files.jpeg)
    let chosen = try #require(RepoLogoFinder.candidatePaths(root: root).first { $0 == "public/logo.png" })

    try FileManager.default.removeItem(atPath: root + "/public")
    try FileManager.default.createSymbolicLink(atPath: root + "/public", withDestinationPath: outside + "/public")
    #expect(RepoLogoFinder.read(root: root, relative: chosen) == nil)
    #expect(RepoLogoFinder.find(root: root) == nil)
  }

  @Test func theTypeAndSizeAreCheckedOnTheOpenedFile() throws {
    let (root, outside) = try Self.repoAndOutside()
    defer { Self.remove(root, outside) }
    #expect(mkfifo(root + "/logo.png", 0o600) == 0)
    #expect(RepoLogoFinder.read(root: root, relative: "logo.png") == nil, "a FIFO neither blocks nor passes")
    try FileManager.default.createDirectory(atPath: root + "/icon.png", withIntermediateDirectories: true)
    #expect(RepoLogoFinder.read(root: root, relative: "icon.png") == nil)
    try Files.write(root, "favicon.png", Files.png + Data(count: 300 * 1024))
    #expect(RepoLogoFinder.read(root: root, relative: "favicon.png") == nil)
    for path in ["", "/etc/hosts", "./logo.png", "public//logo.png", "../logo.png"] {
      #expect(RepoLogoFinder.read(root: root, relative: path) == nil, "\(path)")
    }
  }

  @Test func theLogoFinderScansSingularAppFoldersFaviconAndRootIOSCatalogs() throws {
    let singular = try Files.directory()
    defer { try? FileManager.default.removeItem(atPath: singular) }
    try Files.write(singular, "app/web/public/apple-touch-icon.png", Files.png)
    #expect(RepoLogoFinder.find(root: singular)?.path == "app/web/public/apple-touch-icon.png")

    let favicon = try Files.directory()
    defer { try? FileManager.default.removeItem(atPath: favicon) }
    try Files.write(favicon, "apps/web/public/favicon.png", Files.png)
    #expect(RepoLogoFinder.find(root: favicon)?.path == "apps/web/public/favicon.png")

    let ios = try Files.directory()
    defer { try? FileManager.default.removeItem(atPath: ios) }
    try Files.write(ios, "ios/App/Assets.xcassets/AppIcon.appiconset/icon.png", Files.png)
    #expect(RepoLogoFinder.find(root: ios)?.path == "ios/App/Assets.xcassets/AppIcon.appiconset/icon.png")
  }

  #if canImport(ImageIO)
    @Test func theLogoFinderDeterministicallyDownscalesLargePNGsWithinWireLimit() throws {
      let root = try Files.directory()
      defer { try? FileManager.default.removeItem(atPath: root) }
      let largePNG = try Self.makeLargePNG(size: 512)
      #expect(largePNG.count > WireLimits.maxRepoLogoBytes)
      try Files.write(root, "apps/ios/App/Assets.xcassets/AppIcon.appiconset/icon-1024.png", largePNG)
      let found = try #require(RepoLogoFinder.find(root: root))
      #expect(found.path == "apps/ios/App/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
      #expect(found.info.contentType == "image/png")
      #expect(found.info.byteCount > 0 && found.info.byteCount <= WireLimits.maxRepoLogoBytes)
      let first = try #require(RepoLogoFinder.read(root: root, relative: found.path))
      let second = try #require(RepoLogoFinder.read(root: root, relative: found.path))
      #expect(first == second, "repeated reads must hash identically for RepoCatalogSource")
      #expect(RepoLogoFinder.hash(first) == found.info.hash)
      let source = try #require(CGImageSourceCreateWithData(first as CFData, nil))
      let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
      let width = try #require(props[kCGImagePropertyPixelWidth] as? Int)
      let height = try #require(props[kCGImagePropertyPixelHeight] as? Int)
      #expect(max(width, height) <= RepoLogoFinder.downscaledMaxPixelSize)
    }

    @Test func theLogoFinderRejectsImagesAboveTheRawSourceLimit() throws {
      let root = try Files.directory()
      defer { try? FileManager.default.removeItem(atPath: root) }
      let oversized = Files.png + Data(count: RepoLogoFinder.maxSourceLogoBytes)
      try Files.write(root, "logo.png", oversized)
      #expect(RepoLogoFinder.find(root: root) == nil)
    }

    private static func makeLargePNG(size: Int) throws -> Data {
      var pixels = [UInt8](repeating: 0, count: size * size * 4)
      var state: UInt64 = 0x9E37_79B9_7F4A_7C15
      for index in stride(from: 0, to: pixels.count, by: 4) {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        pixels[index] = UInt8(truncatingIfNeeded: state >> 24)
        pixels[index + 1] = UInt8(truncatingIfNeeded: state >> 32)
        pixels[index + 2] = UInt8(truncatingIfNeeded: state >> 40)
        pixels[index + 3] = 255
      }
      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let data = Data(pixels)
      let provider = try #require(CGDataProvider(data: data as CFData))
      let image = try #require(CGImage(
        width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
        space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
      ))
      let output = NSMutableData()
      let destination = try #require(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
      CGImageDestinationAddImage(destination, image, nil)
      #expect(CGImageDestinationFinalize(destination))
      return output as Data
    }
  #endif

  private static func repoAndOutside() throws -> (String, String) {
    let root = try Files.directory()
    let outside = try Files.directory()
    try Files.write(outside, "secret.png", Files.png)
    return (root, outside)
  }

  private static func remove(_ paths: String...) {
    for path in paths {
      try? FileManager.default.removeItem(atPath: path)
    }
  }
}
