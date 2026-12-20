import Foundation

public enum TerminalSheetInput: Codable, Equatable, Sendable {
  case key(TerminalKey)
  case paste(String)
}

public extension SessionSummary {
  var acceptsSheetInput: Bool {
    pendingPermission == nil && state != .needsYou(reason: .permission) && state != .needsYou(reason: .question)
      && capabilities.contains(.sendKeys)
  }
}
