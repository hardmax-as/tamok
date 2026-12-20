#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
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

/// Finds a repo's logo cheaply and safely (TAM-22): a fixed list of common icon paths under the repo root,
/// `apps/*`, `app/*`, and Xcode `.appiconset` folders. Choosing a path and opening it are separate steps: the open
/// starts at the repo root's descriptor and refuses a symlink at every component, and the type and size are
/// checked on the opened file. Small PNG/JPEG files pass through unchanged; on macOS, larger PNG/JPEG and
/// `.icns`/`.ico` files up to `maxSourceLogoBytes` are validated for pixel bounds and deterministically downscaled
/// into a 128 px PNG within `WireLimits.maxRepoLogoBytes`. SVG is never accepted.
enum RepoLogoFinder {
  struct Found: Equatable {
    var path: String
    var info: RepoLogoInfo
  }

  static let candidates = RepoLogoCandidates.root
  static let appCandidates = RepoLogoCandidates.app
  static let maxAppDirectories = RepoLogoCandidates.maxAppDirectories
  #if canImport(ImageIO)
    static let maxSourceLogoBytes = 2 * 1024 * 1024
    static let maxSourcePixelDimension = 4096
    static let downscaledMaxPixelSize = 128
  #else
    static let maxSourceLogoBytes = WireLimits.maxRepoLogoBytes
  #endif

  static func find(root: String) -> Found? {
    for relative in candidatePaths(root: root) {
      if let data = read(root: root, relative: relative) {
        return Found(path: relative, info: info(for: data))
      }
    }
    return nil
  }

  /// The paths `find` tries, in order. Choosing them opens nothing; `read` opens one.
  static func candidatePaths(root: String) -> [String] {
    let apps = URL(fileURLWithPath: root).appending(path: "apps").path
    let appRoot = URL(fileURLWithPath: root).appending(path: "app").path
    let appDirectories = RepoLogoCandidates.appDirectories(
      (try? FileManager.default.contentsOfDirectory(atPath: apps)) ?? []
    )
    let singularAppDirectories = RepoLogoCandidates.appDirectories(
      (try? FileManager.default.contentsOfDirectory(atPath: appRoot)) ?? []
    )
    var paths = candidates
    #if canImport(ImageIO)
      paths += RepoLogoCandidates.mac
    #endif
    paths += appDirectories.flatMap { app in
      appCandidates.map { "apps/\(app)/\($0)" } + appIconSet(root: root, prefix: "apps/\(app)")
    }
    paths += singularAppDirectories.flatMap { app in
      appCandidates.map { "app/\(app)/\($0)" } + appIconSet(root: root, prefix: "app/\(app)")
    }
    paths += ["ios", "macos"].flatMap { appIconSet(root: root, prefix: $0) }
    return paths
  }

  /// The logo's bytes, re-checked on every read (the file may have changed since the catalog was built).
  /// Opened component by component from the root's descriptor without following a link, so an entry replaced
  /// after it was chosen cannot lead outside the repo.
  static func read(root: String, relative: String) -> Data? {
    let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard !relative.hasPrefix("/"), let name = parts.last,
          !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
    else { return nil }
    var directory = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard directory >= 0 else { return nil }
    defer { close(directory) }
    for component in parts.dropLast() {
      let next = openat(directory, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
      guard next >= 0 else { return nil }
      close(directory)
      directory = next
    }
    let descriptor = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
    guard descriptor >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_size > 0, info.st_size <= off_t(maxSourceLogoBytes),
          let raw = try? handle.read(upToCount: maxSourceLogoBytes + 1),
          raw.count <= maxSourceLogoBytes
    else { return nil }
    return normalizeForWire(raw)
  }

  static func info(for data: Data) -> RepoLogoInfo {
    RepoLogoInfo(hash: hash(data), contentType: contentType(of: data) ?? "image/png", byteCount: data.count)
  }

  static func hash(_ data: Data) -> String {
    SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  /// `image/png` or `image/jpeg` from the first bytes; nil for anything else (SVG, ICO, HTML named .png).
  static func contentType(of data: Data) -> String? {
    let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    if data.starts(with: png) {
      return "image/png"
    }
    if data.starts(with: [0xFF, 0xD8, 0xFF]) {
      return "image/jpeg"
    }
    return nil
  }

  /// Small PNG/JPEG pass through unchanged; on macOS, oversized PNG/JPEG and `.icns`/`.ico` are downscaled to PNG.
  private static func normalizeForWire(_ raw: Data) -> Data? {
    if raw.count <= WireLimits.maxRepoLogoBytes, contentType(of: raw) != nil {
      return raw
    }
    #if canImport(ImageIO)
      return downscaleToPNG(raw)
    #else
      return nil
    #endif
  }

  #if canImport(ImageIO)
    private static let allowedImageIOTypes: Set<String> = [
      "public.png", "public.jpeg", "com.apple.icns", "com.microsoft.ico",
    ]

    private static func downscaleToPNG(_ raw: Data) -> Data? {
      guard isAllowedSourceMagic(raw),
            let source = CGImageSourceCreateWithData(raw as CFData, nil),
            let type = CGImageSourceGetType(source) as String?,
            allowedImageIOTypes.contains(type),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            (1 ... maxSourcePixelDimension).contains(width),
            (1 ... maxSourcePixelDimension).contains(height),
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceThumbnailMaxPixelSize: downscaledMaxPixelSize,
              kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary)
      else { return nil }
      let output = NSMutableData()
      guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
      else { return nil }
      CGImageDestinationAddImage(destination, thumbnail, nil)
      guard CGImageDestinationFinalize(destination) else { return nil }
      let encoded = output as Data
      guard !encoded.isEmpty, encoded.count <= WireLimits.maxRepoLogoBytes,
            contentType(of: encoded) == "image/png"
      else { return nil }
      return encoded
    }

    private static func isAllowedSourceMagic(_ data: Data) -> Bool {
      if contentType(of: data) != nil {
        return true
      }
      // Apple ICNS ("icns") and Windows ICO (0x00 0x00 0x01 0x00).
      return data.starts(with: [0x69, 0x63, 0x6E, 0x73]) || data.starts(with: [0x00, 0x00, 0x01, 0x00])
    }
  #endif

  /// An Xcode app icon one level down: `<prefix>/<target>/Assets.xcassets/AppIcon.appiconset/*.png`.
  private static func appIconSet(root: String, prefix: String) -> [String] {
    let basePath = URL(fileURLWithPath: root).appending(path: prefix)
    let targets = ((try? FileManager.default.contentsOfDirectory(atPath: basePath.path)) ?? [])
      .filter { !$0.hasPrefix(".") }
      .sorted()
      .prefix(maxAppDirectories)
    return targets.flatMap { target -> [String] in
      let set = "\(prefix)/\(target)/Assets.xcassets/AppIcon.appiconset"
      let files = (try? FileManager.default.contentsOfDirectory(atPath: basePath.appending(path: target).path
          + "/Assets.xcassets/AppIcon.appiconset")) ?? []
      return files.filter { $0.hasSuffix(".png") }.sorted().prefix(4).map { "\(set)/\($0)" }
    }
  }
}
