import Foundation
import TamokProtocol

/// Validated HTTPS Sentry DSN for `tamok-host`. Never renders credentials in logs.
public typealias HostSentryDSN = SentryDSN

/// Thin host adapter delegating privacy-first crash scrubbing to `TamokProtocol.CrashScrubbing` (TAM-257).
public enum HostCrashScrubber {
  public static let maxDictionaryEntries = CrashScrubbing.maxDictionaryEntries

  public static func isSensitiveKey(_ key: String) -> Bool {
    CrashScrubbing.isSensitiveKey(key)
  }

  public static func scrubString(_ text: String, maxLength: Int = 512) -> String {
    CrashScrubbing.scrubText(text, maxLength: maxLength)
  }

  public static func scrubPath(_ path: String, maxLength: Int = 200) -> String {
    CrashScrubbing.scrubPath(path, maxLength: maxLength)
  }

  public static func scrubDictionary(
    _ values: [String: String], maxEntries: Int = maxDictionaryEntries
  ) -> [String: String] {
    CrashScrubbing.scrubDictionary(values, maxEntries: maxEntries)
  }
}
