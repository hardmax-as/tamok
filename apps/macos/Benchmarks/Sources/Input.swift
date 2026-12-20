import CoreGraphics
import Foundation

/// Synthetic keys go only to a process this harness launched, never to the session-wide event tap,
/// so a focus change can never send them to another app. A key posted to a process that is not
/// frontmost is dropped by that app's own focus rules. Command chords posted this way do not reach
/// SwiftUI menu shortcuts, so tabs are opened and selected through Accessibility instead.
struct KeyPoster {
  let pid: pid_t
  private static let codes: [Character: CGKeyCode] = [
    "a": 0, "b": 11, "p": 35, "t": 17, "w": 13, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26,
    "8": 28, "9": 25,
  ]

  /// True while the topmost ordinary window belongs to the measured instance. Checked before every key, so a
  /// key is never posted while another app, such as the user's own terminal, is in front.
  func frontmostIsOurs() -> Bool {
    Windows.frontmost(pid: pid)
  }

  func press(_ character: Character, command: Bool = false) {
    guard let code = Self.codes[character] else { return }
    let source = CGEventSource(stateID: .privateState)
    var text = Array(String(character).utf16)
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
      event.flags = command ? .maskCommand : []
      event.keyboardSetUnicodeString(stringLength: text.count, unicodeString: &text)
      event.postToPid(pid)
    }
  }
}
