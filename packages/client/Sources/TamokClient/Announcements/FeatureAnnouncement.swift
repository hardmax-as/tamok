import Foundation

/// Release content is part of the signed client bundle. A stable ID identifies a feature across releases.
public nonisolated struct FeatureAnnouncement: Decodable, Identifiable, Sendable {
  public enum Preview: String, Decodable, Sendable { case keeperResume }
  public enum Media: Decodable, Sendable {
    case image(light: String, dark: String)
    case video(file: String, light: String, dark: String)
    case live(preview: Preview)
  }

  public let id: String
  public let title: String
  public let paragraphs: [String]
  public let media: Media
  public let mediaDescription: String
  public let primaryTitle: String?
  /// Optional identifier handled by the presenting app when the primary button is pressed.
  public let action: String?
  /// Optional GitHub contributor handles (with or without leading `@`) credited for this feature.
  public let contributors: [String]?

  public init(
    id: String, title: String, paragraphs: [String], media: Media, mediaDescription: String,
    primaryTitle: String? = nil, action: String? = nil, contributors: [String]? = nil
  ) {
    self.id = id
    self.title = title
    self.paragraphs = paragraphs
    self.media = media
    self.mediaDescription = mediaDescription
    self.primaryTitle = primaryTitle
    self.action = action
    self.contributors = contributors
  }

  /// Sanitized, deduplicated GitHub usernames (without `@`) ready for `@handle` display and profile links.
  public var validatedContributors: [String] {
    var seen = Set<String>()
    var result: [String] = []
    for raw in contributors ?? [] {
      guard let handle = Self.validGitHubHandle(raw) else { continue }
      let key = handle.lowercased()
      if seen.insert(key).inserted {
        result.append(handle)
      }
    }
    return result
  }

  /// Accepts a GitHub username (optional leading `@`), enforcing GitHub's 1–39 character alphanumeric/single-hyphen
  /// rule so untrusted strings can never escape `https://github.com/<handle>`.
  public static func validGitHubHandle(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let stripped = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
    let bytes = Array(stripped.utf8)
    guard !stripped.isEmpty, stripped.count <= 39, !stripped.contains("--"),
          let first = bytes.first, let last = bytes.last,
          isASCIIAlnum(first), isASCIIAlnum(last),
          bytes.allSatisfy({ isASCIIAlnum($0) || $0 == 0x2D })
    else { return nil }
    return stripped
  }

  public static func gitHubProfileURL(for handle: String) -> URL? {
    guard let valid = validGitHubHandle(handle) else { return nil }
    return URL(string: "https://github.com/\(valid)")
  }

  private static func isASCIIAlnum(_ byte: UInt8) -> Bool {
    (0x30 ... 0x39).contains(byte) || (0x41 ... 0x5A).contains(byte) || (0x61 ... 0x7A).contains(byte)
  }

  public static let bundled: [Self] = {
    guard let file = resource("features.json"), let data = try? Data(contentsOf: file),
          let pages = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
    return pages
  }()

  static func resource(_ filename: String) -> URL? {
    guard !filename.isEmpty, !filename.contains("/"), !filename.contains(":") else { return nil }
    #if os(macOS)
      if let directory = Bundle.main.resourceURL,
         let packed = Bundle(url: directory.appending(path: "TamokClient_TamokClient.bundle")),
         let url = packed.url(forResource: filename, withExtension: nil)
      {
        return url
      }
    #endif
    return Bundle.module.url(forResource: filename, withExtension: nil)
  }
}

/// A fresh install baselines the features already in its bundle. A subsequent bundle introduces new IDs;
/// this also works for skipped releases without comparing TestFlight and Sparkle version numbers.
public struct AnnouncementHistory {
  public static let optOutKey = "suppressFeatureAnnouncements"
  private static let seenKey = "seenFeatureAnnouncements"
  public let defaults: UserDefaults?
  public let pages: [FeatureAnnouncement]

  public init(
    defaults: UserDefaults?,
    returningUser: Bool,
    pages: [FeatureAnnouncement] = FeatureAnnouncement.bundled
  ) {
    self.defaults = defaults
    self.pages = pages
    if let defaults, defaults.object(forKey: Self.seenKey) == nil {
      defaults.set(returningUser ? [] : pages.map(\.id), forKey: Self.seenKey)
    }
  }

  public func pending() -> [FeatureAnnouncement] {
    guard let defaults else { return [] }
    if defaults.bool(forKey: Self.optOutKey) {
      remember(pages.map(\.id))
      return []
    }
    let seen = Set(defaults.stringArray(forKey: Self.seenKey) ?? [])
    return pages.filter { !seen.contains($0.id) }
  }

  public func didDisplay(_ id: String) {
    remember([id])
  }

  private func remember(_ ids: [String]) {
    guard let defaults else { return }
    let seen = Set(defaults.stringArray(forKey: Self.seenKey) ?? [])
    let updated = seen.union(ids)
    if updated != seen {
      defaults.set(updated.sorted(), forKey: Self.seenKey)
    }
  }
}
