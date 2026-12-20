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
#if canImport(UniformTypeIdentifiers)
  import UniformTypeIdentifiers
#endif

/// Only known artwork can leave the Mac. Pin the bytes as well as the app identifier and resource path.
public actor InstalledAgentMarkSource {
  struct Asset {
    var apps: [String]
    var bundleID: String
    var resource: String
    var digest: String
    var usesBundleIcon: Bool

    static let claude = Self(
      apps: ["Claude.app"], bundleID: "com.anthropic.claudefordesktop", resource: "electron.icns",
      digest: "7d0ffbc29b82d47ec63962f60d6dcb8c0659c62959a19d650191006e0d84cc27", usesBundleIcon: true
    )
    static let codex = Self(
      apps: ["Codex.app", "ChatGPT.app"], bundleID: "com.openai.codex", resource: "icon-codex-dark-color.png",
      digest: "69fb4384e161be8a20dcb94a9ac34aea4fbfaeb67514110a71e7b0732eccb0fc", usesBundleIcon: false
    )
    static let gemini = Self(
      apps: ["Gemini.app"], bundleID: "com.google.GeminiMacOS", resource: "AppIcon.icns",
      digest: "123ac6fa84b234c018c10f14f7d8d387e8b21859f4f367fe2aa1b534fcd0c3d8", usesBundleIcon: true
    )
    static let antigravity = Self(
      apps: ["Antigravity.app"], bundleID: "com.google.antigravity", resource: "icon.icns",
      digest: "3a68b731a558ce48a41bffd24ff48b0ec2f7b344bb78b6151df287f61efc9133", usesBundleIcon: true
    )
  }

  private let directories: [URL]
  private let supportDirectory: URL
  private let claude: Asset
  private let codex: Asset
  private let gemini: Asset
  private let antigravity: Asset
  private var cached: (marks: InstalledAgentMarks, expires: ContinuousClock.Instant)?

  private static let applicationDirectories = [
    URL(filePath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications"),
  ]

  private static var defaultSupportDirectory: URL {
    #if os(Linux)
      FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/share", directoryHint: .isDirectory)
    #else
      URL.applicationSupportDirectory
    #endif
  }

  init(
    directories: [URL] = applicationDirectories, supportDirectory: URL = defaultSupportDirectory,
    claude: Asset = .claude, codex: Asset = .codex, gemini: Asset = .gemini, antigravity: Asset = .antigravity
  ) {
    self.supportDirectory = supportDirectory
    self.directories = directories
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
    self.antigravity = antigravity
  }

  func read() -> InstalledAgentMarks {
    if let cached, cached.expires > .now {
      return cached.marks
    }
    let fallback = supportDirectory.appending(path: "Tamok/AgentMarks/icon-codex-dark-color.png")
    let marks = InstalledAgentMarks(
      claude: read(claude),
      codex: read(codex) ?? Self.verifiedImage(fallback, for: codex),
      gemini: read(gemini) ?? read(antigravity)
    )
    cached = (marks, .now.advanced(by: .seconds(60)))
    return marks
  }

  private func read(_ asset: Asset) -> Data? {
    for directory in directories {
      for app in asset.apps {
        let contents = directory.appending(path: app).appending(path: "Contents")
        guard let info = Self.file(contents.appending(path: "Info.plist"), limit: 256 * 1024),
              let plist = try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == asset.bundleID,
              !asset.usesBundleIcon || Self.matchesBundleIcon(plist, resource: asset.resource),
              let image = Self.verifiedImage(
                contents.appending(path: "Resources").appending(path: asset.resource),
                for: asset
              )
        else { continue }
        return image
      }
    }
    return nil
  }

  private static func matchesBundleIcon(_ plist: [String: Any], resource: String) -> Bool {
    guard let iconFile = plist["CFBundleIconFile"] as? String else { return false }
    if iconFile == resource {
      return true
    }
    return resource.hasSuffix(".icns") && iconFile + ".icns" == resource
  }

  private static func verifiedImage(_ url: URL, for asset: Asset) -> Data? {
    guard let bytes = file(url, limit: 4 * 1024 * 1024),
          SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == asset.digest else { return nil }
    return raster(bytes)
  }

  private static func file(_ url: URL, limit: Int) -> Data? {
    let fd = PlatformFile.openNoFollowAny(url.path, flags: O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, (1 ... limit).contains(Int(info.st_size)),
          let bytes = try? handle.read(upToCount: limit + 1), bytes.count == Int(info.st_size) else { return nil }
    return bytes
  }

  private static func raster(_ bytes: Data) -> Data? {
    #if canImport(ImageIO) && canImport(UniformTypeIdentifiers)
      guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
      // ICNS can store several representations. Choose the closest one at or above the phone size.
      let target = InstalledAgentMarks.maxPixels
      let representations = (0 ..< CGImageSourceGetCount(source)).compactMap { index -> (index: Int, width: Int)? in
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int else { return nil }
        return (index, width)
      }
      let best = representations.filter { $0.width >= target }.min { $0.width < $1.width }
        ?? representations.max { $0.width < $1.width }
      let options = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: target,
      ] as CFDictionary
      let png = NSMutableData()
      guard let best, let image = CGImageSourceCreateThumbnailAtIndex(source, best.index, options),
            let output = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
      else { return nil }
      CGImageDestinationAddImage(output, image, nil)
      guard CGImageDestinationFinalize(output), png.length <= InstalledAgentMarks.maxBytes else { return nil }
      return png as Data
    #else
      _ = bytes
      return nil
    #endif
  }
}
