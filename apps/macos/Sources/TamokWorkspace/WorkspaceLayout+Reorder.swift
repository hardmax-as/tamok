import Foundation

/// Pure tab reordering and cross-split movement operations (TAM-241).
/// Every move preserves the exact `Pane` identity (`id` and `key`) so live terminals never remount.
extension WorkspaceLayout {
  /// Moves `paneID` to the slot of `targetPaneID` (within the same split or across splits),
  /// focusing the moved tab. Returns `true` when the layout changed.
  @discardableResult
  mutating func moveTab(_ paneID: UUID, to targetPaneID: UUID) -> Bool {
    guard paneID != targetPaneID,
          let source = location(of: paneID),
          let target = location(of: targetPaneID)
    else { return false }

    if source.split == target.split {
      return reorderTab(in: source.split, from: source.tab, to: target.tab)
    }
    return transferTab(from: source, toSplit: target.split, at: target.tab)
  }

  /// Moves `paneID` to the end of `targetSplitID` (within the same split or across splits),
  /// focusing the moved tab. Returns `true` when the layout changed.
  @discardableResult
  mutating func moveTab(_ paneID: UUID, toEndOfSplit targetSplitID: UUID) -> Bool {
    guard let source = location(of: paneID),
          let targetSplit = splits.firstIndex(where: { $0.id == targetSplitID })
    else { return false }

    if source.split == targetSplit {
      let lastIndex = splits[targetSplit].tabs.count - 1
      guard source.tab != lastIndex else { return false }
      return reorderTab(in: targetSplit, from: source.tab, to: lastIndex)
    }
    return transferTab(from: source, toSplit: targetSplit, at: splits[targetSplit].tabs.count)
  }

  /// Moves `paneID` by `offset` (`-1` left, `+1` right) within its own split (keyboard / VoiceOver parity).
  @discardableResult
  mutating func stepTab(_ paneID: UUID, by offset: Int) -> Bool {
    guard offset != 0, let source = location(of: paneID) else { return false }
    let destination = source.tab + offset
    guard splits[source.split].tabs.indices.contains(destination) else { return false }
    return reorderTab(in: source.split, from: source.tab, to: destination)
  }

  /// Reorders a tab within a single split, placing it at `destination` (clamped) and focusing it.
  private mutating func reorderTab(in splitIndex: Int, from sourceIndex: Int, to destination: Int) -> Bool {
    guard splits.indices.contains(splitIndex),
          splits[splitIndex].tabs.indices.contains(sourceIndex)
    else { return false }
    let clamped = max(0, min(destination, splits[splitIndex].tabs.count - 1))
    guard sourceIndex != clamped else { return false }
    let pane = splits[splitIndex].tabs.remove(at: sourceIndex)
    splits[splitIndex].insert(pane, at: clamped)
    focusIndex = splitIndex
    return true
  }

  /// Moves a tab from one split into another, collapsing the source split if it becomes empty.
  private mutating func transferTab(
    from source: (split: Int, tab: Int),
    toSplit targetSplit: Int,
    at targetIndex: Int
  ) -> Bool {
    guard source.split != targetSplit,
          splits.indices.contains(source.split),
          splits.indices.contains(targetSplit),
          splits[source.split].tabs.indices.contains(source.tab)
    else { return false }

    let pane = splits[source.split].tabs[source.tab]
    splits[source.split].remove(pane.id)
    splits[targetSplit].insert(pane, at: targetIndex)

    var destination = targetSplit
    if splits[source.split].tabs.isEmpty {
      splits.remove(at: source.split)
      if source.split < destination {
        destination -= 1
      }
      stacked = nil
      zoomed = nil
      ratio = nil
    }
    focusIndex = destination
    return true
  }

  private func location(of paneID: UUID) -> (split: Int, tab: Int)? {
    for (splitIndex, split) in splits.enumerated() {
      if let tabIndex = split.tabs.firstIndex(where: { $0.id == paneID }) {
        return (splitIndex, tabIndex)
      }
    }
    return nil
  }
}

/// Strictly prefixed transfer string for terminal tab drag-and-drop, so drops of sidebar paths,
/// Finder files, or arbitrary text onto a tab bar are cleanly ignored.
nonisolated enum TabDragPayload {
  static let prefix = "tamok-tab:"

  static func encode(_ paneID: UUID) -> String {
    prefix + paneID.uuidString.lowercased()
  }

  static func decode(_ text: String) -> UUID? {
    guard text.hasPrefix(prefix) else { return nil }
    let raw = String(text.dropFirst(prefix.count))
    guard raw.count == 36 else { return nil }
    return UUID(uuidString: raw)
  }

  static func firstID(in items: [String]) -> UUID? {
    for item in items {
      if let id = decode(item) {
        return id
      }
    }
    return nil
  }
}
