import Foundation

/// Keys the app may send. Whitelisted: anything else is refused by the host.
public enum TerminalKey: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
  case enter
  case escape
  case tab
  case shiftTab
  case up
  case down
  case left
  case right
  case ctrlC
  case one = "1"
  case two = "2"
  case three = "3"
  case yes = "y"
  case no = "n"
  // Added for the keys sheet (TAM-33). Older hosts refuse them; the keys above keep their wire names.
  case backspace
  case four = "4"
  case five = "5"
  case six = "6"
  case seven = "7"
  case eight = "8"
  case nine = "9"
  // Sticky Ctrl + a letter (the extension below). `ctrlC` above is the same family.
  case ctrlA, ctrlB, ctrlD, ctrlE, ctrlF, ctrlG, ctrlH, ctrlI, ctrlJ, ctrlK, ctrlL, ctrlM, ctrlN
  case ctrlO, ctrlP, ctrlQ, ctrlR, ctrlS, ctrlT, ctrlU, ctrlV, ctrlW, ctrlX, ctrlY, ctrlZ
}

public extension TerminalKey {
  /// 1–9, for numbered menus (the keys sheet's digit rows).
  static let digits: [TerminalKey] = [.one, .two, .three, .four, .five, .six, .seven, .eight, .nine]

  /// Ctrl + every letter a–z, in alphabetical order (the keys sheet while Ctrl is latched).
  static let controlKeys: [TerminalKey] = "abcdefghijklmnopqrstuvwxyz".compactMap { control($0) }

  /// The control key for a letter ("r" or "R" → `.ctrlR`), or nil for anything that is not a–z.
  static func control(_ letter: Character) -> TerminalKey? {
    guard letter.isASCII, letter.isLetter else {
      return nil
    }
    return TerminalKey(rawValue: "ctrl" + letter.uppercased())
  }

  /// The lowercase letter of a control key (`.ctrlR` → "r"), nil for every other key.
  var controlLetter: Character? {
    guard rawValue.count == 5, rawValue.hasPrefix("ctrl"), let last = rawValue.last, last.isUppercase else {
      return nil
    }
    return Character(last.lowercased())
  }
}

public extension ClientFrame {
  /// The `requestId` of a write frame this build cannot decode (a frame from a newer app), so a host can
  /// still answer it with one `writeResult` instead of leaving the app to time out. Nil for anything else.
  static func requestId(inUndecodable data: Data) -> String? {
    guard data.count <= WireLimits.maxFrameBytes,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          object.count == 1,
          let body = object.values.first as? [String: Any],
          let requestId = body["requestId"] as? String,
          !requestId.isEmpty
    else {
      return nil
    }
    return String(requestId.prefix(128))
  }
}
