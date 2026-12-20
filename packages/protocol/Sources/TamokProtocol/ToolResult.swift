import Foundation

/// Completion metadata on the original tool call. Older hosts and calls still in flight omit it.
public struct ToolResult: Codable, Equatable, Hashable, Sendable {
  /// Nil when the agent reported completion without a success or failure signal.
  public var failed: Bool?
  public var endedAt: Date?
  public var output: String?
  public var imageIDs: [String]

  public init(failed: Bool?, endedAt: Date?, output: String? = nil, imageIDs: [String] = []) {
    self.failed = failed
    self.endedAt = endedAt
    self.output = output.map { text in
      // One grapheme may contain thousands of combining scalars.
      let scalars = text.unicodeScalars
      return scalars.prefix(2049).count > 2048 ? String(scalars.prefix(2047)) + "…" : text
    }
    self.imageIDs = Array(imageIDs.prefix(4))
  }
}
