import Foundation

/// A paired Mac's optional provider icons, rasterized locally. Each field carries a single PNG.
public struct InstalledAgentMarks: Codable, Equatable, Sendable {
  public static let maxPixels = 96
  public static let maxBytes = 48 * 1024
  public var claude: Data?
  public var codex: Data?
  public var gemini: Data?

  public init(claude: Data? = nil, codex: Data? = nil, gemini: Data? = nil) {
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
  }
}
