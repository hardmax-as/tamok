import Foundation
import TamokClient
import TamokProtocol

/// Only siblings on the same machine share an order. IDs here are the machine's own paths or session IDs.
nonisolated struct InboxOrderItem: Codable, Hashable, Sendable {
  enum Kind: String, Codable, Sendable { case folder, favouriteFolder, pin }

  struct Scope: Hashable, Codable, Sendable {
    var host: String
    var kind: Kind
  }

  var scope: Scope
  var id: String
}

struct InboxManualOrder {
  private var orders: [InboxOrderItem.Scope: [String]]

  init(data: Data = Data()) {
    orders = (try? JSONDecoder().decode([InboxOrderItem.Scope: [String]].self, from: data)) ?? [:]
  }

  var data: Data {
    (try? JSONEncoder().encode(orders)) ?? Data()
  }

  /// Use the saved pin set, which also includes pins on offline hosts and hidden rows.
  mutating func prunePins(keeping keys: Set<String>) -> Bool {
    var changed = false
    for (scope, ids) in orders where scope.kind == .pin {
      let kept = ids.filter { keys.contains(HostSessionKey(hostId: scope.host, sessionId: $0).text) }
      if kept.count != ids.count {
        orders[scope] = kept.isEmpty ? nil : kept
        changed = true
      }
    }
    return changed
  }

  static func prunedPins(in data: Data, keeping storedPinned: String) -> Data? {
    var order = Self(data: data)
    return order.prunePins(keeping: StoredSet.decode(storedPinned)) ? order.data : nil
  }

  /// Reorder just the slots occupied by siblings. Other machines, favourites and ordinary rows keep their slots.
  func apply<Element>(_ elements: inout [Element], item: (Element) -> InboxOrderItem?) {
    guard !orders.isEmpty else { return }
    let slots = Dictionary(grouping: elements.indices.compactMap { index in
      item(elements[index]).map { (index: index, item: $0) }
    }, by: { $0.item.scope })
    for (scope, entries) in slots {
      guard let saved = orders[scope] else { continue }
      let rank = Dictionary(saved.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
      let sorted = entries.sorted {
        (rank[$0.item.id] ?? Int.max, $0.index) < (rank[$1.item.id] ?? Int.max, $1.index)
      }.map { elements[$0.index] }
      for (slot, element) in zip(entries, sorted) {
        elements[slot.index] = element
      }
    }
  }

  mutating func move(_ source: InboxOrderItem, to target: InboxOrderItem, among siblings: [InboxOrderItem]) {
    guard source.scope == target.scope, source != target,
          let from = siblings.firstIndex(of: source), let to = siblings.firstIndex(of: target)
    else { return }
    var visible = siblings.map(\.id)
    visible.insert(visible.remove(at: from), at: to)
    // Keep saved slots for sessions or folders that are temporarily absent.
    let present = Set(visible)
    var replacements = visible.makeIterator()
    let saved = orders[source.scope] ?? []
    var updated = saved.compactMap { present.contains($0) ? replacements.next() : $0 }
    updated.append(contentsOf: replacements)
    orders[source.scope] = updated
  }
}

/// Maps the merged inbox back to the host-local IDs used by both drag and VoiceOver.
struct InboxReorderLayout {
  private(set) var groups: [InboxGroup]
  private var folders: [String: InboxOrderItem] = [:]
  private var pins: [String: InboxOrderItem] = [:]
  private var siblings: [InboxOrderItem.Scope: [InboxOrderItem]] = [:]
  private var visibleSiblings: [InboxOrderItem.Scope: [InboxOrderItem]] = [:]

  /// `query` and `activeOnly` narrow the shown groups after the order is applied; moves still save every sibling.
  init(
    groups: [InboxGroup], merged: MergedInbox, order: InboxManualOrder, query: String = "", activeOnly: Bool = false,
    isActive: (SessionSummary) -> Bool = InboxActivity.isActive
  ) {
    self.groups = groups
    for (index, group) in groups.enumerated() {
      if group.kind == .repo, let repo = group.repo {
        let kind: InboxOrderItem.Kind = group.isFavourite ? .favouriteFolder : .folder
        if let origin = merged.repoOrigins[repo.id] {
          folders[group.id] = .init(scope: .init(host: origin.hostId, kind: kind), id: origin.repo.id)
        } else if let origin = group.sessions.compactMap({ merged.origin(of: $0.id) })
          .min(by: { $0.hostId < $1.hostId }),
          let path = origin.session.repoRoot ?? origin.session.cwd
        {
          folders[group.id] = .init(scope: .init(host: origin.hostId, kind: kind), id: path)
        }
      } else if group.kind == .pinned {
        for section in group.sections.indices {
          var rows = group.sections[section].sessions
          for row in rows {
            if let origin = merged.origin(of: row.id) {
              pins[row.id] = .init(scope: .init(host: origin.hostId, kind: .pin), id: origin.session.id)
            }
          }
          order.apply(&rows) { pins[$0.id] }
          self.groups[index].sections[section].sessions = rows
        }
      }
    }
    order.apply(&self.groups) { folders[$0.id] }
    siblings = members(in: self.groups)
    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !activeOnly {
      visibleSiblings = siblings
    } else {
      self.groups = merged.matchingGroups(self.groups, query: query, activeOnly: activeOnly, isActive: isActive)
      visibleSiblings = members(in: self.groups)
    }
  }

  private func members(in groups: [InboxGroup]) -> [InboxOrderItem.Scope: [InboxOrderItem]] {
    let items = groups.flatMap { group -> [InboxOrderItem] in
      if let folder = folders[group.id] {
        return [folder]
      }
      return group.kind == .pinned ? group.sessions.compactMap { pins[$0.id] } : []
    }
    return Dictionary(grouping: items, by: \.scope)
  }

  func move(_ source: InboxOrderItem, to target: InboxOrderItem, in order: inout InboxManualOrder) {
    order.move(source, to: target, among: siblings[target.scope] ?? [])
  }

  func folder(_ id: String) -> InboxOrderItem? {
    folders[id]
  }

  func pin(_ id: String) -> InboxOrderItem? {
    pins[id]
  }

  func peers(of item: InboxOrderItem) -> [InboxOrderItem] {
    visibleSiblings[item.scope] ?? []
  }
}
