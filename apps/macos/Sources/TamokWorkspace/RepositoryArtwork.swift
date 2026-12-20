import AppKit
import Darwin
import ImageIO
import TamokProtocol

/// Cache misses as well as thumbnails so expanding and selecting rows stays cheap.
actor RepositoryArtwork {
  static let shared = RepositoryArtwork()

  private enum Entry {
    case image(CGImage)
    case missing
  }

  private var entries: [String: (entry: Entry, expires: ContinuousClock.Instant)] = [:]
  /// Mac app icons first, then the host's list, including `apps/<app>/` and `app/<app>/`.
  static let macCandidates = RepoLogoCandidates.mac

  static func candidates(in root: URL) -> [String] {
    let apps = root.appending(path: "apps")
    let app = root.appending(path: "app")
    let appNames = apps.resolvingSymlinksInPath().path == apps.path
      ? (try? FileManager.default.contentsOfDirectory(atPath: apps.path)) ?? [] : []
    let singularAppNames = app.resolvingSymlinksInPath().path == app.path
      ? (try? FileManager.default.contentsOfDirectory(atPath: app.path)) ?? [] : []
    return macCandidates + RepoLogoCandidates.paths(appNames: appNames, singularAppNames: singularAppNames)
  }

  func image(at path: String) -> CGImage? {
    let entry: Entry
    if let cached = entries[path], cached.expires > .now {
      entry = cached.entry
    } else {
      entry = load(at: path).map(Entry.image) ?? .missing
      if entries.count >= 256, let key = entries.keys.first {
        entries.removeValue(forKey: key)
      }
      entries[path] = (entry, .now + .seconds(300))
    }
    if case let .image(image) = entry {
      return image
    }
    return nil
  }

  private func load(at path: String) -> CGImage? {
    guard path.hasPrefix("/") else { return nil }
    let root = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else { return nil }

    // Finder stores kHasCustomIcon (0x0400, big endian) at offset 8 of FinderInfo.
    var info = [UInt8](repeating: 0, count: 32)
    if getxattr(root.path, "com.apple.FinderInfo", &info, info.count, 0, XATTR_NOFOLLOW) == info.count,
       info[8] & 0x04 != 0
    {
      let icon = NSWorkspace.shared.icon(forFile: root.path)
      var rect = CGRect(x: 0, y: 0, width: 32, height: 32)
      if let cgImage = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
        return cgImage
      }
    }
    for candidate in Self.candidates(in: root) {
      let url = root.appending(path: candidate)
      if let image = thumbnail(url) {
        return image
      }
    }
    return catalogImage(in: root)
  }

  private nonisolated struct Catalog: Decodable {
    let images: [CatalogItem]
  }

  private nonisolated struct CatalogItem: Decodable { let filename: String? }

  private func catalogImage(in root: URL) -> CGImage? {
    for platform in ["apps/ios", "apps/macos", "ios", "macos"] {
      let base = root.appending(path: platform)
      guard base.resolvingSymlinksInPath().path == base.path,
            let targets = FileManager.default.enumerator(
              at: base,
              includingPropertiesForKeys: nil,
              options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
            )
      else { continue }
      for case let target as URL in targets.prefix(24) {
        let set = base.appending(component: target.lastPathComponent)
          .appending(path: "Assets.xcassets/AppIcon.appiconset")
        guard let data = bytes(at: set.appending(path: "Contents.json"), limit: 16 * 1024),
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { continue }
        for item in catalog.images.prefix(32) {
          guard let name = item.filename, name.hasSuffix(".png"), !name.contains("/"),
                let image = thumbnail(set.appending(component: name)) else { continue }
          return image
        }
      }
    }
    return nil
  }

  private func bytes(at url: URL, limit: Int) -> Data? {
    guard url.resolvingSymlinksInPath().path == url.path else { return nil }
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, (1 ... limit).contains(Int(info.st_size)),
          let bytes = try? handle.read(upToCount: limit + 1), bytes.count <= limit else { return nil }
    return bytes
  }

  private func thumbnail(_ url: URL) -> CGImage? {
    guard let bytes = bytes(at: url, limit: 2 * 1024 * 1024),
          let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          let type = CGImageSourceGetType(source) as String?,
          ["public.png", "public.jpeg", "com.apple.icns", "com.microsoft.ico"].contains(type),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          (1 ... 4096).contains(width), (1 ... 4096).contains(height)
    else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 32,
    ] as CFDictionary)
  }
}
