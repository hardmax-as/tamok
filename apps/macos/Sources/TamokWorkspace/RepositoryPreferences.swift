import AppKit
import Observation
import SwiftUI

/// Per-repository or per-folder visual overrides persisted on this Mac (TAM-278).
struct RepositoryAppearance: Codable, Equatable, Sendable {
  static let maxTitleLength = 80

  var customTitle: String?
  var tintHex: String?

  init(customTitle: String? = nil, tintHex: String? = nil) {
    self.customTitle = Self.sanitizeTitle(customTitle)
    self.tintHex = Self.sanitizeHex(tintHex)
  }

  var isEmpty: Bool {
    customTitle == nil && tintHex == nil
  }

  var tintNSColor: NSColor? {
    guard let tintHex, let rgb = Self.parseHex(tintHex) else { return nil }
    return NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
  }

  var tintColor: Color? {
    guard let tintHex, let rgb = Self.parseHex(tintHex) else { return nil }
    return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)
  }

  /// Trims whitespace, collapses newlines to a single line, and caps at 80 characters.
  static func sanitizeTitle(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let singleLine = raw
      .split(whereSeparator: \.isNewline)
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !singleLine.isEmpty else { return nil }
    return String(singleLine.prefix(maxTitleLength))
  }

  /// Validates and normalizes `#RRGGBB` sRGB hex strings.
  static func sanitizeHex(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
    guard stripped.count == 6,
          stripped.unicodeScalars.allSatisfy({
            ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") || ($0 >= "A" && $0 <= "F")
          })
    else {
      return nil
    }
    return "#" + stripped.uppercased()
  }

  static func hex(from color: NSColor) -> String? {
    guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
    let red = Int((min(max(srgb.redComponent, 0), 1) * 255).rounded())
    let green = Int((min(max(srgb.greenComponent, 0), 1) * 255).rounded())
    let blue = Int((min(max(srgb.blueComponent, 0), 1) * 255).rounded())
    return String(format: "#%02X%02X%02X", red, green, blue)
  }

  private struct RGBComponents {
    let red: Double
    let green: Double
    let blue: Double
  }

  private static func parseHex(_ hex: String) -> RGBComponents? {
    guard let normalized = sanitizeHex(hex) else { return nil }
    let digits = String(normalized.dropFirst())
    guard let value = UInt32(digits, radix: 16) else { return nil }
    return RGBComponents(
      red: Double((value >> 16) & 0xFF) / 255.0,
      green: Double((value >> 8) & 0xFF) / 255.0,
      blue: Double(value & 0xFF) / 255.0
    )
  }
}

/// Curated macOS accent swatches for sidebar repository and folder tinting.
struct RepositoryTintSwatch: Identifiable, Equatable, Sendable {
  let name: String
  let hex: String

  var id: String {
    hex
  }

  var color: Color {
    RepositoryAppearance(tintHex: hex).tintColor ?? .accentColor
  }

  static let presets: [RepositoryTintSwatch] = [
    RepositoryTintSwatch(name: "Red", hex: "#FF453A"),
    RepositoryTintSwatch(name: "Orange", hex: "#FF9F0A"),
    RepositoryTintSwatch(name: "Yellow", hex: "#FFD60A"),
    RepositoryTintSwatch(name: "Green", hex: "#30D158"),
    RepositoryTintSwatch(name: "Cyan", hex: "#64D2FF"),
    RepositoryTintSwatch(name: "Blue", hex: "#0A84FF"),
    RepositoryTintSwatch(name: "Purple", hex: "#BF5AF2"),
  ]
}

/// Persists per-repository and per-folder appearance overrides keyed by canonical resolved path.
@Observable
final class WorkspaceRepositoryPreferencesStore {
  static let storageKey = "workspace.repositoryAppearances"

  private let defaults: UserDefaults
  private(set) var appearances: [String: RepositoryAppearance]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let data = defaults.data(forKey: Self.storageKey),
       let decoded = try? JSONDecoder().decode([String: RepositoryAppearance].self, from: data)
    {
      var normalized: [String: RepositoryAppearance] = [:]
      for (key, value) in decoded {
        let sanitized = RepositoryAppearance(customTitle: value.customTitle, tintHex: value.tintHex)
        if !sanitized.isEmpty {
          normalized[LocalRepositories.resolvedPath(key)] = sanitized
        }
      }
      appearances = normalized
    } else {
      appearances = [:]
    }
  }

  func canonicalKey(for path: String) -> String {
    LocalRepositories.resolvedPath(path)
  }

  func appearance(for path: String) -> RepositoryAppearance {
    let key = canonicalKey(for: path)
    return appearances[key] ?? appearances[path] ?? RepositoryAppearance()
  }

  func displayTitle(for path: String, fallback: String) -> String {
    appearance(for: path).customTitle ?? fallback
  }

  func tintColor(for path: String) -> Color? {
    appearance(for: path).tintColor
  }

  func setAppearance(_ appearance: RepositoryAppearance, for path: String) {
    let key = canonicalKey(for: path)
    let sanitized = RepositoryAppearance(customTitle: appearance.customTitle, tintHex: appearance.tintHex)
    if sanitized.isEmpty {
      appearances.removeValue(forKey: key)
    } else {
      appearances[key] = sanitized
    }
    if key != path {
      appearances.removeValue(forKey: path)
    }
    save()
  }

  func reset(for path: String) {
    let key = canonicalKey(for: path)
    let removedCanonical = appearances.removeValue(forKey: key) != nil
    let removedRaw = key != path && appearances.removeValue(forKey: path) != nil
    if removedCanonical || removedRaw {
      save()
    }
  }

  private func save() {
    if appearances.isEmpty {
      defaults.removeObject(forKey: Self.storageKey)
    } else {
      defaults.set(try? JSONEncoder().encode(appearances), forKey: Self.storageKey)
    }
  }
}
