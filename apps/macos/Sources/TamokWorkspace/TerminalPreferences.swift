import AppKit
import Observation
import SwiftTerm

/// Controls whether Option acts as Meta (sending ESC prefix) while preserving international keyboard characters.
nonisolated enum TerminalOptionAsMeta: String, CaseIterable, Identifiable, Codable, Sendable {
  case off
  case left
  case right
  case both

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .off: "Off"
    case .left: "Left Option"
    case .right: "Right Option"
    case .both: "Both"
    }
  }

  var isEnabled: Bool {
    self != .off
  }

  var swiftTermSide: OptionMetaSide {
    switch self {
    case .left: .left
    case .right: .right
    case .off, .both: .both
    }
  }
}

/// Cursor geometry for terminal panes; combined with `cursorBlink` to select SwiftTerm's `CursorStyle`.
nonisolated enum TerminalCursorShape: String, CaseIterable, Identifiable, Codable, Sendable {
  case block
  case bar
  case underline

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .block: "Block"
    case .bar: "Bar"
    case .underline: "Underline"
    }
  }

  func swiftTermStyle(blinking: Bool) -> CursorStyle {
    switch (self, blinking) {
    case (.block, true): .blinkBlock
    case (.block, false): .steadyBlock
    case (.bar, true): .blinkBar
    case (.bar, false): .steadyBar
    case (.underline, true): .blinkUnderline
    case (.underline, false): .steadyUnderline
    }
  }
}

/// Immutable value snapshot applied to `LocalTerminal` and `MacTerminalSurface` without observing SwiftUI state.
nonisolated struct TerminalPreferencesSnapshot: Equatable, Sendable {
  var fontFamily: String
  var cursorShape: TerminalCursorShape
  var cursorBlink: Bool
  var optionAsMeta: TerminalOptionAsMeta
  var scrollbackLines: Int
  var copyOnSelect: Bool
  var trimTrailingWhitespaceOnCopy: Bool
  var pinchToZoom: Bool

  static let `default` = TerminalPreferencesSnapshot(
    fontFamily: "",
    cursorShape: .block,
    cursorBlink: true,
    optionAsMeta: .off,
    scrollbackLines: 10000,
    copyOnSelect: false,
    trimTrailingWhitespaceOnCopy: true,
    pinchToZoom: false
  )

  var swiftTermCursorStyle: CursorStyle {
    cursorShape.swiftTermStyle(blinking: cursorBlink)
  }
}

/// Persisted terminal typography, keyboard, scrollback, selection, and gesture preferences.
@Observable
final class TerminalPreferencesStore {
  static let fontFamilyKey = "workspace.terminal.fontFamily"
  static let cursorShapeKey = "workspace.terminal.cursorShape"
  static let cursorBlinkKey = "workspace.terminal.cursorBlink"
  static let optionAsMetaKey = "workspace.terminal.optionAsMeta"
  static let scrollbackLinesKey = "workspace.terminal.scrollbackLines"
  static let copyOnSelectKey = "workspace.terminal.copyOnSelect"
  static let trimTrailingWhitespaceKey = "workspace.terminal.trimTrailingWhitespaceOnCopy"
  static let pinchToZoomKey = "workspace.terminal.pinchToZoom"

  nonisolated static let scrollbackPresets: [Int] = [2000, 10000, 25000, 50000, 100_000]
  nonisolated static let minScrollbackLines = 500
  nonisolated static let maxScrollbackLines = 200_000

  nonisolated static func clampedScrollback(_ lines: Int) -> Int {
    min(max(lines, minScrollbackLines), maxScrollbackLines)
  }

  private let defaults: UserDefaults?

  var fontFamily: String {
    didSet { defaults?.set(fontFamily, forKey: Self.fontFamilyKey) }
  }

  var cursorShape: TerminalCursorShape {
    didSet { defaults?.set(cursorShape.rawValue, forKey: Self.cursorShapeKey) }
  }

  var cursorBlink: Bool {
    didSet { defaults?.set(cursorBlink, forKey: Self.cursorBlinkKey) }
  }

  var optionAsMeta: TerminalOptionAsMeta {
    didSet { defaults?.set(optionAsMeta.rawValue, forKey: Self.optionAsMetaKey) }
  }

  var scrollbackLines: Int {
    didSet {
      let clamped = Self.clampedScrollback(scrollbackLines)
      if clamped != scrollbackLines {
        scrollbackLines = clamped
        return
      }
      defaults?.set(scrollbackLines, forKey: Self.scrollbackLinesKey)
    }
  }

  var copyOnSelect: Bool {
    didSet { defaults?.set(copyOnSelect, forKey: Self.copyOnSelectKey) }
  }

  var trimTrailingWhitespaceOnCopy: Bool {
    didSet { defaults?.set(trimTrailingWhitespaceOnCopy, forKey: Self.trimTrailingWhitespaceKey) }
  }

  var pinchToZoom: Bool {
    didSet { defaults?.set(pinchToZoom, forKey: Self.pinchToZoomKey) }
  }

  init(defaults: UserDefaults? = nil) {
    self.defaults = defaults
    let fallback = TerminalPreferencesSnapshot.default
    fontFamily = defaults?.string(forKey: Self.fontFamilyKey) ?? fallback.fontFamily
    cursorShape = defaults?.string(forKey: Self.cursorShapeKey).flatMap(TerminalCursorShape.init(rawValue:))
      ?? fallback.cursorShape
    cursorBlink = (defaults?.object(forKey: Self.cursorBlinkKey) as? Bool) ?? fallback.cursorBlink
    optionAsMeta = defaults?.string(forKey: Self.optionAsMetaKey).flatMap(TerminalOptionAsMeta.init(rawValue:))
      ?? fallback.optionAsMeta
    let storedScrollback = (defaults?.object(forKey: Self.scrollbackLinesKey) as? NSNumber)?.intValue
    scrollbackLines = storedScrollback.map(Self.clampedScrollback) ?? fallback.scrollbackLines
    copyOnSelect = (defaults?.object(forKey: Self.copyOnSelectKey) as? Bool) ?? fallback.copyOnSelect
    trimTrailingWhitespaceOnCopy = (defaults?.object(forKey: Self.trimTrailingWhitespaceKey) as? Bool)
      ?? fallback.trimTrailingWhitespaceOnCopy
    pinchToZoom = (defaults?.object(forKey: Self.pinchToZoomKey) as? Bool) ?? fallback.pinchToZoom
  }

  var snapshot: TerminalPreferencesSnapshot {
    TerminalPreferencesSnapshot(
      fontFamily: fontFamily,
      cursorShape: cursorShape,
      cursorBlink: cursorBlink,
      optionAsMeta: optionAsMeta,
      scrollbackLines: scrollbackLines,
      copyOnSelect: copyOnSelect,
      trimTrailingWhitespaceOnCopy: trimTrailingWhitespaceOnCopy,
      pinchToZoom: pinchToZoom
    )
  }

  var isDefault: Bool {
    snapshot == .default
  }

  func resetDefaults() {
    let fallback = TerminalPreferencesSnapshot.default
    fontFamily = fallback.fontFamily
    cursorShape = fallback.cursorShape
    cursorBlink = fallback.cursorBlink
    optionAsMeta = fallback.optionAsMeta
    scrollbackLines = fallback.scrollbackLines
    copyOnSelect = fallback.copyOnSelect
    trimTrailingWhitespaceOnCopy = fallback.trimTrailingWhitespaceOnCopy
    pinchToZoom = fallback.pinchToZoom
  }
}

/// Discovers installed monospaced fonts and resolves terminal `NSFont` instances safely.
enum TerminalFontCatalog {
  static let systemDefaultLabel = "System Mono (SF Mono)"

  private static let preferredOrder = [
    "SF Mono",
    "Menlo",
    "JetBrains Mono",
    "JetBrainsMono Nerd Font",
    "Fira Code",
    "MesloLGS NF",
    "Berkeley Mono",
    "Cascadia Code",
    "Cascadia Mono",
    "Hack",
    "Iosevka",
    "Monaco",
    "Courier New",
  ]

  static func installedMonospaceFamilies() -> [String] {
    let manager = NSFontManager.shared
    let monospace = manager.availableFontFamilies.filter { family in
      guard let font = manager.font(withFamily: family, traits: [], weight: 5, size: 13) else { return false }
      return font.isFixedPitch || font.fontDescriptor.symbolicTraits.contains(.monoSpace)
    }
    let preferredIndex = Dictionary(uniqueKeysWithValues: preferredOrder.enumerated().map { ($1, $0) })
    return monospace.sorted { lhs, rhs in
      switch (preferredIndex[lhs], preferredIndex[rhs]) {
      case let (left?, right?): left < right
      case (_?, nil): true
      case (nil, _?): false
      case (nil, nil): lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
      }
    }
  }

  static func resolveFont(family: String, size: CGFloat) -> NSFont {
    let clamped = WorkspaceAppearanceStore.clampedTerminalFontSize(size)
    let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty,
       let custom = NSFontManager.shared.font(withFamily: trimmed, traits: [], weight: 5, size: clamped)
       ?? NSFont(name: trimmed, size: clamped)
    {
      return custom
    }
    return .monospacedSystemFont(ofSize: clamped, weight: .regular)
  }
}

/// Formats copied terminal text (optionally stripping trailing horizontal whitespace per line).
nonisolated enum TerminalTextCopyFormatter {
  static func format(_ text: String, trimTrailingWhitespace: Bool) -> String {
    guard trimTrailingWhitespace, !text.isEmpty else { return text }
    var result = ""
    result.reserveCapacity(text.count)
    var lineStart = text.startIndex
    var index = text.startIndex
    while index < text.endIndex {
      let ch = text[index]
      if ch.isNewline {
        appendTrimmed(text[lineStart ..< index], to: &result)
        result.append(ch)
        index = text.index(after: index)
        lineStart = index
      } else {
        index = text.index(after: index)
      }
    }
    if lineStart < text.endIndex {
      appendTrimmed(text[lineStart ..< text.endIndex], to: &result)
    }
    return result
  }

  private static func appendTrimmed(_ line: Substring, to output: inout String) {
    var end = line.endIndex
    while end > line.startIndex {
      let prev = line.index(before: end)
      let ch = line[prev]
      if ch == " " || ch == "\t" {
        end = prev
      } else {
        break
      }
    }
    output.append(contentsOf: line[line.startIndex ..< end])
  }
}

/// Accumulates trackpad pinch magnification and emits discrete +/- font-size steps.
nonisolated struct TerminalPinchZoomAccumulator: Sendable {
  static let stepThreshold: CGFloat = 0.14
  private(set) var accumulated: CGFloat = 0

  mutating func consume(magnification: CGFloat, ended: Bool) -> Int {
    guard magnification.isFinite else {
      if ended {
        accumulated = 0
      }
      return 0
    }
    accumulated += magnification
    var steps = 0
    while accumulated >= Self.stepThreshold {
      accumulated -= Self.stepThreshold
      steps += 1
    }
    while accumulated <= -Self.stepThreshold {
      accumulated += Self.stepThreshold
      steps -= 1
    }
    if ended {
      accumulated = 0
    }
    return steps
  }

  mutating func reset() {
    accumulated = 0
  }
}
