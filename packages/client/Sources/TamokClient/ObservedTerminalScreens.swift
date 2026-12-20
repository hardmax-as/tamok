import Foundation
import TamokProtocol

/// Distinct grids displayed by one visible terminal pane, in order of their last observation.
public struct ObservedTerminalScreens {
  public static let maxBytes = 512 * 1024
  public static let maxScreens = 16
  public private(set) var screens: [ScreenSnapshot] = []
  private var bytes = 0
  private var instance: UUID?

  public init() {}

  public mutating func record(_ screen: ScreenSnapshot, instance: UUID?) {
    if self.instance != instance || screens.last?.sessionId != screen.sessionId {
      self = Self()
      self.instance = instance
    }
    guard screen.vt.utf8.count <= WireLimits.maxScreenBytes else { return }
    var screen = screen
    screen.vt = VTSanitizer.sanitize(screen.vt)
    let size = screen.vt.utf8.count
    if let index = screens.lastIndex(where: { Self.sameGrid($0, screen) }) {
      if index == screens.count - 1 {
        return
      }
      bytes -= screens.remove(at: index).vt.utf8.count
    }
    screens.append(screen)
    bytes += size
    while screens.count > Self.maxScreens || bytes > Self.maxBytes {
      bytes -= screens.removeFirst().vt.utf8.count
    }
  }

  func earlier(than screen: ScreenSnapshot) -> [ScreenSnapshot] {
    guard screens.last?.sessionId == screen.sessionId else { return [] }
    var current = screen
    current.vt = VTSanitizer.sanitize(current.vt)
    return screens.filter { !Self.sameGrid($0, current) }
  }

  private static func sameGrid(_ lhs: ScreenSnapshot, _ rhs: ScreenSnapshot) -> Bool {
    lhs.columns == rhs.columns && lhs.rows == rhs.rows && lhs.vt == rhs.vt
  }
}
