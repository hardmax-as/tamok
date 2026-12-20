import Foundation
import TamokProtocol

/// Validated HTTPS Sentry DSN for Tamok Workspace. Empty or non-HTTPS values stay offline.
typealias WorkspaceCrashDSN = SentryDSN

/// Thin macOS Workspace adapter delegating privacy-first crash scrubbing to `TamokProtocol.CrashScrubbing` (TAM-257).
nonisolated enum WorkspaceCrashScrubber {
  static let maxTagEntries = CrashScrubbing.maxTagEntries

  static func isSensitiveKey(_ key: String) -> Bool {
    CrashScrubbing.isSensitiveKey(key)
  }

  static func isSensitiveContextKey(section: String, key: String) -> Bool {
    CrashScrubbing.isSensitiveContextKey(section: section, key: key)
  }

  static func shouldDropBreadcrumb(category: String?, type: String?) -> Bool {
    CrashScrubbing.shouldDropBreadcrumb(category: category, type: type)
  }

  static func scrubString(_ text: String, maxLength: Int = 512) -> String {
    CrashScrubbing.scrubText(text, maxLength: maxLength)
  }

  static func scrubPath(_ path: String, maxLength: Int = 200) -> String {
    CrashScrubbing.scrubPath(path, maxLength: maxLength)
  }

  static func scrubTags(_ tags: [String: String], maxEntries: Int = maxTagEntries) -> [String: String] {
    CrashScrubbing.scrubDictionary(tags, maxEntries: maxEntries)
  }

  static func scrubContext(_ context: [String: [String: Any]]) -> [String: [String: Any]] {
    CrashScrubbing.scrubContext(context)
  }
}
