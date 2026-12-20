import Foundation
import TamokProtocol

/// A read belongs to one gesture. The observed alternatives are frozen at the same time as the live grid.
public enum TerminalHistoryReading {
  case live
  case loading(UUID, ScreenSnapshot, [ScreenSnapshot], previous: TerminalHistory? = nil)
  case paused(ScreenSnapshot, TerminalHistory, error: ConnectionError? = nil)
  case observed([ScreenSnapshot], index: Int)
  case unavailable
  case failed(ConnectionError)

  public var request: UUID? {
    if case let .loading(id, _, _, _) = self {
      id
    } else {
      nil
    }
  }

  public mutating func loadOlder() {
    guard case let .paused(snapshot, page, _) = self, page.older != nil else { return }
    self = .loading(UUID(), snapshot, [], previous: page)
  }

  public var page: TerminalHistory? {
    switch self {
    case let .paused(_, page, _): page
    case let .loading(_, _, _, previous): previous
    default: nil
    }
  }

  public var frozen: ScreenSnapshot? {
    switch self {
    case let .loading(_, snapshot, _, _), let .paused(snapshot, _, _): snapshot
    case let .observed(screens, index): screens.indices.contains(index) ? screens[index] : nil
    default: nil
    }
  }

  public mutating func begin(
    at snapshot: ScreenSnapshot, observations: ObservedTerminalScreens = .init(), readSource: Bool = true
  ) {
    guard case .live = self else { return }
    let earlier = observations.earlier(than: snapshot)
    self = readSource ? .loading(UUID(), snapshot, earlier) : Self.fallback(earlier, empty: .unavailable)
  }

  /// Maximum retained rows accumulated locally across paginated scrollback loads.
  public static let maxAccumulatedRows = 4096

  public mutating func receive(_ page: TerminalHistory?, for id: UUID) {
    guard case let .loading(active, snapshot, earlier, previous) = self, active == id else { return }
    guard let page else {
      if let previous {
        self = .paused(snapshot, TerminalHistory(text: previous.text, columns: previous.columns, older: nil))
      } else {
        self = Self.fallback(earlier, empty: .unavailable)
      }
      return
    }
    let combined = previous.map { Self.prepend(older: page, onto: $0) } ?? page
    self = .paused(snapshot, combined)
  }

  /// Prepends an older scrollback page above already loaded history so the user can scroll continuously
  /// back and forth without losing newer rows below.
  private static func prepend(older: TerminalHistory, onto existing: TerminalHistory) -> TerminalHistory {
    let olderLines = older.text.split(separator: "\n", omittingEmptySubsequences: false)
    let existingLines = existing.text.split(separator: "\n", omittingEmptySubsequences: false)
    let mergedLines = Array((olderLines + existingLines).prefix(maxAccumulatedRows))
    let reachedCap = olderLines.count + existingLines.count >= maxAccumulatedRows
    return TerminalHistory(
      text: mergedLines.joined(separator: "\n"),
      columns: existing.columns ?? older.columns,
      older: reachedCap ? nil : older.older
    )
  }

  public mutating func fail(_ error: ConnectionError, for id: UUID) {
    guard case let .loading(active, snapshot, earlier, previous) = self, active == id else { return }
    self = previous.map { .paused(snapshot, $0, error: error) } ?? Self.fallback(earlier, empty: .failed(error))
  }

  private static func fallback(_ earlier: [ScreenSnapshot], empty: Self) -> Self {
    earlier.isEmpty ? empty : .observed(earlier, index: earlier.count - 1)
  }

  public mutating func moveObserved(by step: Int) {
    guard case let .observed(screens, index) = self, screens.indices.contains(index), [-1, 1].contains(step),
          screens.indices.contains(index + step) else { return }
    self = .observed(screens, index: index + step)
  }

  public func offersChat(capabilities: SessionCapabilities) -> Bool {
    guard capabilities.contains(.readTranscript) else { return false }
    switch self {
    case .observed, .unavailable, .failed: return true
    case .live: return !capabilities.contains(.readTerminalHistory)
    default: return false
    }
  }
}
