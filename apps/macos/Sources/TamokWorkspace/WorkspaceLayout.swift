import Foundation
import TamokClient

/// One window's splits. Each split owns its tabs, and each tab is one pane: a reader or terminal
/// for one host-scoped session. Saved layouts contain only view identities, ordering, focus and
/// host-scoped session keys.
struct WorkspaceLayout: Equatable {
  struct Pane: Codable, Equatable, Identifiable {
    private(set) var id = UUID()
    private var session: String?

    var key: HostSessionKey? {
      get { session.flatMap(HostSessionKey.init) }
      set { session = newValue?.text }
    }

    init(key: HostSessionKey? = nil) {
      session = key?.text
    }
  }

  /// A split shows its selected tab. Only the sole split of a folder layout may have no tabs.
  struct Split: Codable, Equatable, Identifiable {
    private(set) var id = UUID()
    var tabs: [Pane]
    var index = 0

    var selected: Pane? {
      tabs.indices.contains(index) ? tabs[index] : nil
    }

    init(tabs: [Pane] = [Pane()], selected: UUID? = nil) {
      self.tabs = tabs
      index = tabs.firstIndex { $0.id == selected } ?? 0
    }

    fileprivate mutating func select(_ id: UUID) {
      if let next = tabs.firstIndex(where: { $0.id == id }) {
        index = next
      }
    }

    fileprivate mutating func append(_ pane: Pane) {
      tabs.append(pane)
      index = tabs.count - 1
    }

    /// Removing the selected tab selects its right neighbour, or the new last tab.
    mutating func remove(_ id: UUID) {
      guard let position = tabs.firstIndex(where: { $0.id == id }) else { return }
      tabs.remove(at: position)
      if position < index || index >= tabs.count {
        index = max(0, index - 1)
      }
    }

    /// Inserts `pane` at a clamped position and selects it.
    mutating func insert(_ pane: Pane, at position: Int) {
      let clamped = max(0, min(position, tabs.count))
      tabs.insert(pane, at: clamped)
      index = clamped
    }
  }

  enum SplitEdge: Equatable {
    case right, left, down, up
  }

  var splits = [Split()]
  var focusIndex = 0
  var stacked: Bool?
  var zoomed: Bool?
  /// The leading split's share of the window. Nil keeps the splits equal.
  var ratio: Double?
  /// A folder layout may close its last tab and show the empty state.
  private var localFolder: Bool?

  /// One identity for every unvisited folder, so reading a folder's layout twice gives equal layouts.
  private static let emptySplit = Split(tabs: [])

  static var emptyFolder: Self {
    var layout = Self()
    layout.splits = [emptySplit]
    layout.localFolder = true
    return layout
  }

  var focusedSplit: Split {
    splits[focusIndex]
  }

  /// The selected tab of the focused split. Nil only for an empty folder.
  var focused: Pane? {
    focusedSplit.selected
  }

  /// Every split's selected tab, in split order.
  var visible: [Pane] {
    splits.compactMap(\.selected)
  }

  /// Every tab in every split.
  var panes: [Pane] {
    splits.flatMap(\.tabs)
  }

  var isEmpty: Bool {
    panes.isEmpty
  }

  var isSplit: Bool {
    splits.count > 1
  }

  var isStacked: Bool {
    stacked == true && isSplit
  }

  /// Only a split layout can zoom. Closing a split ends the zoom.
  var isZoomed: Bool {
    zoomed == true && isSplit
  }

  /// The share of the leading (left or top) split. A new split starts at one half.
  var leadingShare: Double {
    ratio ?? 0.5
  }

  static let shareRange = 0.1 ... 0.9

  var canCloseTab: Bool {
    panes.count > 1 || (localFolder == true && !isEmpty) || focused?.key != nil
  }

  var canSplit: Bool {
    !isSplit && focused?.key != nil
  }

  func split(containing id: UUID) -> Split? {
    splits.first { $0.tabs.contains { $0.id == id } }
  }

  /// Shows the session in the focused tab. An empty folder opens it in a new tab.
  mutating func select(_ key: HostSessionKey?) {
    guard focusedSplit.selected != nil else {
      if let key {
        splits[focusIndex].append(Pane(key: key))
      }
      return
    }
    splits[focusIndex].tabs[focusedSplit.index].key = key
  }

  /// Opens the session in a split, reusing that split's selected tab when it is empty.
  mutating func open(_ key: HostSessionKey, in split: UUID? = nil) {
    focusSplit(split)
    if let selected = focusedSplit.selected, selected.key == nil {
      splits[focusIndex].tabs[focusedSplit.index].key = key
    } else {
      splits[focusIndex].append(Pane(key: key))
    }
  }

  /// An empty tab at the end of a split, selected and focused.
  mutating func newTab(in split: UUID? = nil) {
    focusSplit(split)
    splits[focusIndex].append(Pane())
  }

  /// Selects a tab and focuses its split.
  mutating func focus(_ id: UUID) {
    guard let position = splits.firstIndex(where: { $0.tabs.contains { $0.id == id } }) else { return }
    splits[position].select(id)
    focusIndex = position
  }

  mutating func focusSplit(_ id: UUID?) {
    if let id, let position = splits.firstIndex(where: { $0.id == id }) {
      focusIndex = position
    }
  }

  mutating func focusNextSplit() {
    guard isSplit else { return }
    focusIndex = (focusIndex + 1) % splits.count
  }

  mutating func focusPreviousSplit() {
    guard isSplit else { return }
    focusIndex = (focusIndex - 1 + splits.count) % splits.count
  }

  /// Next Tab and Previous Tab stay within the focused split.
  mutating func cycle(by direction: Int) {
    let count = focusedSplit.tabs.count
    guard count > 0 else { return }
    splits[focusIndex].index = (focusedSplit.index + direction % count + count) % count
  }

  /// ⌘1 to ⌘9 select the tab of the focused split that shows that number.
  mutating func selectTab(number: Int) {
    guard (1 ... 9).contains(number), focusedSplit.tabs.indices.contains(number - 1) else { return }
    splits[focusIndex].index = number - 1
  }

  mutating func split() {
    split(.right)
  }

  /// Opens a new split on one edge, at half the window, and focuses it. Its tab shows `key`, or
  /// a second reader of the focused session.
  mutating func split(_ edge: SplitEdge, key: HostSessionKey? = nil) {
    guard canSplit, let key = key ?? focused?.key else { return }
    let copy = Split(tabs: [Pane(key: key)])
    stacked = edge == .down || edge == .up ? true : nil
    zoomed = nil
    ratio = nil
    if edge == .left || edge == .up {
      splits.insert(copy, at: focusIndex)
    } else {
      focusIndex += 1
      splits.insert(copy, at: focusIndex)
    }
  }

  mutating func equalizeSplits() {
    ratio = nil
  }

  /// Dragging the divider. The share stays within `shareRange`; one half clears it.
  mutating func resize(leadingShare share: Double) {
    guard isSplit, share.isFinite else { return }
    let clamped = min(max(share, Self.shareRange.lowerBound), Self.shareRange.upperBound)
    ratio = abs(clamped - 0.5) < 0.0005 ? nil : clamped
  }

  mutating func toggleSplitZoom() {
    guard isSplit else { return }
    zoomed = isZoomed ? nil : true
  }

  /// ⌘W and a tab's close button. A split without tabs closes. The last tab of a folder leaves
  /// its empty state; the paired readers keep one empty tab.
  mutating func close(_ id: UUID? = nil) {
    guard canCloseTab, let id = id ?? focused?.id,
          let position = splits.firstIndex(where: { $0.tabs.contains { $0.id == id } }) else { return }
    splits[position].remove(id)
    guard splits[position].tabs.isEmpty else { return }
    if isSplit {
      splits.remove(at: position)
      if focusIndex > position || focusIndex >= splits.count {
        focusIndex = max(0, focusIndex - 1)
      }
      stacked = nil
      zoomed = nil
      ratio = nil
    } else if localFolder != true {
      splits[position].append(Pane())
    }
  }

  mutating func clearKeys(where remove: (String) -> Bool) {
    for split in splits.indices {
      for tab in splits[split].tabs.indices {
        if let key = splits[split].tabs[tab].key, remove(key.hostId) {
          splits[split].tabs[tab].key = nil
        }
      }
    }
  }

  init() {}

  /// A layout restored from the splits of an earlier one. Splits without tabs are dropped.
  init(restoring splits: [Split], focus: Int, folder: Bool) {
    let kept = splits.filter { !$0.tabs.isEmpty }
    localFolder = folder ? true : nil
    if !kept.isEmpty {
      self.splits = kept
      focusIndex = max(0, min(focus, kept.count - 1))
    } else if folder {
      self.splits = [Split(tabs: [])]
    }
  }

  /// The tabs of each split for which `include` holds. The selected tab stays selected when
  /// included; otherwise the nearest included tab before it is selected.
  func keeping(_ include: (Pane) -> Bool) -> (splits: [Split], focus: Int?) {
    var kept: [Split] = []
    var focus: Int?
    for (position, split) in splits.enumerated() {
      let tabs = split.tabs.filter(include)
      guard !tabs.isEmpty else { continue }
      let selected = split.tabs.prefix(split.index + 1).last(where: include)?.id
      var copy = split
      copy.tabs = tabs
      copy.index = tabs.firstIndex { $0.id == selected } ?? 0
      if position == focusIndex {
        focus = kept.count
      }
      kept.append(copy)
    }
    return (kept, focus)
  }

  var isValid: Bool {
    let panes = panes
    let empty = splits.filter(\.tabs.isEmpty)
    return !splits.isEmpty && splits.indices.contains(focusIndex) && (ratio.map(Self.shareRange.contains) ?? true) &&
      (empty.isEmpty || (localFolder == true && splits.count == 1)) &&
      splits.allSatisfy { $0.tabs.isEmpty ? $0.index == 0 : $0.tabs.indices.contains($0.index) } &&
      Set(splits.map(\.id)).count == splits.count && Set(panes.map(\.id)).count == panes.count
  }

  var saved: String? {
    (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) }
  }

  static func restored(from saved: String?) -> Self {
    guard let saved else { return Self() }
    if let layout = try? JSONDecoder().decode(Self.self, from: Data(saved.utf8)), layout.isValid {
      return layout
    }
    var layout = Self()
    // Earlier releases saved just the selected host/session pair.
    if !saved.hasPrefix("{") {
      layout.select(HostSessionKey(saved))
    }
    return layout
  }
}

extension WorkspaceLayout: Codable {
  private enum CodingKeys: String, CodingKey {
    case splits, focus, stacked, zoomed, ratio, localFolder
    /// Layouts saved before splits owned their tabs: window tabs of one or two panes.
    case tabs, index
  }

  private struct LegacyTab: Decodable {
    let id: UUID
    let first: Pane
    let second: Pane?
    let focusSecond: Bool?
    let stacked: Bool?
    let zoomed: Bool?
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let folder = try container.decodeIfPresent(Bool.self, forKey: .localFolder)
    guard container.contains(.splits) else {
      let tabs = try container.decode([LegacyTab].self, forKey: .tabs)
      let index = try container.decodeIfPresent(Int.self, forKey: .index) ?? 0
      self = Self(legacy: tabs, index: index, localFolder: folder)
      return
    }
    localFolder = folder
    splits = try container.decode([Split].self, forKey: .splits)
    focusIndex = try container.decode(Int.self, forKey: .focus)
    stacked = try container.decodeIfPresent(Bool.self, forKey: .stacked)
    zoomed = try container.decodeIfPresent(Bool.self, forKey: .zoomed)
    ratio = try container.decodeIfPresent(Double.self, forKey: .ratio)
  }

  /// The selected window tab keeps its split. Every other tab's panes become tabs of the first
  /// split, in order, so no pane is lost.
  private init(legacy tabs: [LegacyTab], index: Int, localFolder: Bool?) {
    self.localFolder = localFolder
    guard !tabs.isEmpty else {
      splits = [Split(tabs: localFolder == true ? [] : [Pane()])]
      return
    }
    let active = tabs[max(0, min(index, tabs.count - 1))]
    var left: [Pane] = []
    for tab in tabs {
      left.append(tab.first)
      if tab.id != active.id, let second = tab.second {
        left.append(second)
      }
    }
    splits = [Split(tabs: left, selected: active.first.id)]
    if let second = active.second {
      splits.append(Split(tabs: [second]))
      focusIndex = active.focusSecond == true ? 1 : 0
      stacked = active.stacked
      zoomed = active.zoomed
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(splits, forKey: .splits)
    try container.encode(focusIndex, forKey: .focus)
    try container.encodeIfPresent(stacked, forKey: .stacked)
    try container.encodeIfPresent(zoomed, forKey: .zoomed)
    try container.encodeIfPresent(ratio, forKey: .ratio)
    try container.encodeIfPresent(localFolder, forKey: .localFolder)
  }
}
