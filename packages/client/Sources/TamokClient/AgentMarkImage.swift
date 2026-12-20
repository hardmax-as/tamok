import ImageIO
import SwiftUI
import TamokProtocol
import UniformTypeIdentifiers

/// Decorative companion to the agent's text label. Notifications use the separate, appearance-neutral attachment.
public struct AgentMarkImage: View {
  private let mark: AgentIdentity.Mark
  private let installed: CGImage?
  private let baseSize: CGFloat?
  @ScaledMetric(relativeTo: .footnote) private var markSize = 22.0
  private static var images: [String: CGImage] = [:]

  public init(mark: AgentIdentity.Mark, installed: CGImage? = nil, size: CGFloat? = nil) {
    self.installed = installed
    self.mark = mark
    baseSize = size
  }

  public var body: some View {
    if let pixels = installed ?? bundledImage {
      let resolvedSize = baseSize.map { $0 * (markSize / 22.0) } ?? markSize
      Image(decorative: pixels, scale: 1)
        .renderingMode(.original)
        .resizable()
        .scaledToFit()
        .frame(width: resolvedSize, height: resolvedSize)
    }
  }

  private var bundledImage: CGImage? {
    let name = mark.imageName
    if let cached = Self.images[name] {
      return cached
    }
    guard let url = mark.bundle.url(forResource: name, withExtension: "png"),
          let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    Self.images[name] = image
    return image
  }
}

extension InstalledAgentMarks {
  var images: [AgentIdentity.Mark: CGImage] {
    [.claude: claude, .codex: codex, .gemini: gemini].compactMapValues(decode)
  }

  /// Treat the paired host's bytes as untrusted, including their declared image size.
  private func decode(_ bytes: Data?) -> CGImage? {
    guard let bytes, !bytes.isEmpty, bytes.count <= InstalledAgentMarks.maxBytes,
          let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          CGImageSourceGetType(source) == UTType.png.identifier as CFString,
          CGImageSourceGetCount(source) == 1,
          let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = info[kCGImagePropertyPixelWidth] as? Int,
          let height = info[kCGImagePropertyPixelHeight] as? Int,
          (1 ... InstalledAgentMarks.maxPixels).contains(width),
          (1 ... InstalledAgentMarks.maxPixels).contains(height) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
  }
}
