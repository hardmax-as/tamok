import Foundation
import TamokProtocol

/// The positions visible when a vertical drag began. Row values still come from each new frame.
public nonisolated struct InboxScrollOrder {
  private let groups: [InboxGroup]
  private let initialRows: [String: SessionSummary]
  private let preferences: InboxPreferences
  private let catalog: RepoCatalog?
  private let hosts: [InboxHost]
  private let resources: [String: SessionResourceUsage]
  private let date: Date

  public init(groups: [InboxGroup], inbox: MergedInbox, preferences: InboxPreferences, now: Date) {
    self.groups = groups
    initialRows = Dictionary(uniqueKeysWithValues: inbox.sessions.map { ($0.id, $0) })
    self.preferences = preferences
    catalog = inbox.catalog
    hosts = inbox.hosts
    resources = inbox.resources
    date = now
  }

  /// Whether `row` was active (`InboxActivity`) when the drag began, so the Active filter does not drop a row that
  /// stops working mid-drag. A row that arrived since then counts by its live state.
  public func wasActive(_ row: SessionSummary) -> Bool {
    InboxActivity.isActive(initialRows[row.id] ?? row)
  }

  public func layout(inbox: MergedInbox, preferences: InboxPreferences, now: Date) -> [InboxGroup] {
    guard preferences == self.preferences else {
      return InboxLayout.make(
        sessions: inbox.sessions, catalog: inbox.catalog, preferences: preferences, now: now, hosts: inbox.hosts,
        resources: inbox.resources
      )
    }

    let live = Dictionary(uniqueKeysWithValues: inbox.sessions.map { ($0.id, $0) })
    let structure: [InboxGroup] = if live.keys == initialRows.keys, hosts == inbox.hosts,
                                     catalog?.repos == inbox.catalog?.repos
    {
      groups
    } else {
      // Account for arrivals, removals and catalog changes immediately. Surviving sessions
      // retain their gesture-start sorting inputs even when their state or activity changes.
      InboxLayout.make(
        sessions: inbox.sessions.map { initialRows[$0.id] ?? $0 }, catalog: inbox.catalog,
        preferences: preferences, now: date, hosts: inbox.hosts,
        resources: resources.merging(inbox.resources.filter { initialRows[$0.key] == nil }) { old, _ in old }
      )
    }
    return structure.map { group in
      var updated = group
      updated.sections = group.sections.map { section in
        var updated = section
        updated.sessions = section.sessions.compactMap { live[$0.id] }
        return updated
      }
      return updated
    }
  }
}
