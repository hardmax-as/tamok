import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import Observation
import TamokClient

/// Reads verified macOS app icons locally on this Mac for Claude, Codex, and Gemini/Antigravity.
/// Mirrors `InstalledAgentMarkSource` in `TamokHost`: only known app bundles in `/Applications` or
/// `~/Applications` (plus the pinned Codex support file) qualify, every path component rejects symlinks
/// via `O_NOFOLLOW_ANY`, file reads are strictly size-bounded, `Info.plist` metadata is checked, and raw
/// artwork bytes must match the pinned SHA-256 digest before rasterizing off the main thread.
@Observable
final class LocalInstalledAgentMarks {
  nonisolated struct Asset: Equatable, Sendable {
    var apps: [String]
    var bundleID: String
    var resource: String
    var digest: String
    var usesBundleIcon: Bool

    static let claude = Self(
      apps: ["Claude.app"],
      bundleID: "com.anthropic.claudefordesktop",
      resource: "electron.icns",
      digest: "7d0ffbc29b82d47ec63962f60d6dcb8c0659c62959a19d650191006e0d84cc27",
      usesBundleIcon: true
    )
    static let codex = Self(
      apps: ["Codex.app", "ChatGPT.app"],
      bundleID: "com.openai.codex",
      resource: "icon-codex-dark-color.png",
      digest: "69fb4384e161be8a20dcb94a9ac34aea4fbfaeb67514110a71e7b0732eccb0fc",
      usesBundleIcon: false
    )
    static let gemini = Self(
      apps: ["Gemini.app"],
      bundleID: "com.google.GeminiMacOS",
      resource: "AppIcon.icns",
      digest: "123ac6fa84b234c018c10f14f7d8d387e8b21859f4f367fe2aa1b534fcd0c3d8",
      usesBundleIcon: true
    )
    static let antigravity = Self(
      apps: ["Antigravity.app"],
      bundleID: "com.google.antigravity",
      resource: "icon.icns",
      digest: "3a68b731a558ce48a41bffd24ff48b0ec2f7b344bb78b6151df287f61efc9133",
      usesBundleIcon: true
    )
  }

  nonisolated struct Assets: Equatable, Sendable {
    var claude: Asset = .claude
    var codex: Asset = .codex
    var gemini: Asset = .gemini
    var antigravity: Asset = .antigravity

    static let defaults = Self()
  }

  nonisolated static let targetPixels = 128
  nonisolated static let maxInfoPlistBytes = 256 * 1024
  nonisolated static let maxArtworkBytes = 4 * 1024 * 1024

  nonisolated static var defaultApplicationDirectories: [URL] {
    [
      URL(filePath: "/Applications"),
      FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications"),
    ]
  }

  static let shared = LocalInstalledAgentMarks()

  private(set) var images: [AgentIdentity.Mark: CGImage] = [:]

  @ObservationIgnored private let directories: [URL]
  @ObservationIgnored private let supportDirectory: URL
  @ObservationIgnored private let assets: Assets
  @ObservationIgnored private var loaded = false
  @ObservationIgnored private var loadTask: Task<Void, Never>?

  init(
    directories: [URL] = defaultApplicationDirectories,
    supportDirectory: URL = .applicationSupportDirectory,
    assets: Assets = .defaults
  ) {
    self.directories = directories
    self.supportDirectory = supportDirectory
    self.assets = assets
  }

  func image(for mark: AgentIdentity.Mark) -> CGImage? {
    if !loaded {
      loadIfNeeded()
    }
    return images[mark]
  }

  /// Starts a non-blocking off-main-actor scan once so Workspace launch stays at 0 ms overhead.
  func loadIfNeeded() {
    guard !loaded, loadTask == nil else { return }
    loadTask = Task { [weak self] in
      guard let self else { return }
      await runScan()
    }
  }

  /// Runs a fresh off-main-actor scan and awaits completion. Primarily for tests and explicit refreshes.
  func reload() async {
    loadTask?.cancel()
    loadTask = nil
    await runScan()
  }

  private func runScan() async {
    let found = await Self.scan(directories: directories, supportDirectory: supportDirectory, assets: assets)
    guard !Task.isCancelled else { return }
    images = found
    loaded = true
    loadTask = nil
  }

  @concurrent
  private nonisolated static func scan(
    directories: [URL],
    supportDirectory: URL,
    assets: Assets
  ) async -> [AgentIdentity.Mark: CGImage] {
    var found: [AgentIdentity.Mark: CGImage] = [:]
    if let claudeImage = read(assets.claude, in: directories) {
      found[.claude] = claudeImage
    }
    let codexFallback = supportDirectory.appending(path: "Tamok/AgentMarks/icon-codex-dark-color.png")
    if let codexImage = read(assets.codex, in: directories) ?? verifiedImage(codexFallback, for: assets.codex) {
      found[.codex] = codexImage
    }
    if let geminiImage = read(assets.gemini, in: directories) ?? read(assets.antigravity, in: directories) {
      found[.gemini] = geminiImage
    }
    return found
  }

  private nonisolated static func read(_ asset: Asset, in directories: [URL]) -> CGImage? {
    for directory in directories {
      for app in asset.apps {
        let contents = directory.appending(path: app).appending(path: "Contents")
        guard let info = readRegularFile(contents.appending(path: "Info.plist"), limit: maxInfoPlistBytes),
              let plist = try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == asset.bundleID,
              !asset.usesBundleIcon || matchesBundleIcon(plist, resource: asset.resource),
              let image = verifiedImage(
                contents.appending(path: "Resources").appending(path: asset.resource),
                for: asset
              )
        else { continue }
        return image
      }
    }
    return nil
  }

  private nonisolated static func matchesBundleIcon(_ plist: [String: Any], resource: String) -> Bool {
    guard let iconFile = plist["CFBundleIconFile"] as? String else { return false }
    if iconFile == resource {
      return true
    }
    return resource.hasSuffix(".icns") && iconFile + ".icns" == resource
  }

  private nonisolated static func verifiedImage(_ url: URL, for asset: Asset) -> CGImage? {
    guard let bytes = readRegularFile(url, limit: maxArtworkBytes),
          sha256Hex(bytes) == asset.digest
    else { return nil }
    return raster(bytes)
  }

  nonisolated static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private nonisolated static func readRegularFile(_ url: URL, limit: Int) -> Data? {
    let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0,
          info.st_mode & S_IFMT == S_IFREG,
          (1 ... limit).contains(Int(info.st_size)),
          let bytes = try? handle.read(upToCount: limit + 1),
          bytes.count == Int(info.st_size)
    else { return nil }
    return bytes
  }

  private nonisolated static func raster(_ bytes: Data, maxPixels: Int = targetPixels) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
    let representations = (0 ..< CGImageSourceGetCount(source)).compactMap { index -> (index: Int, width: Int)? in
      guard let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
            let width = info[kCGImagePropertyPixelWidth] as? Int else { return nil }
      return (index, width)
    }
    let best = representations.filter { $0.width >= maxPixels }.min { $0.width < $1.width }
      ?? representations.max { $0.width < $1.width }
    let options = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixels,
      kCGImageSourceShouldCacheImmediately: true,
    ] as CFDictionary
    guard let best else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, best.index, options)
  }
}
