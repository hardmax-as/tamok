import Foundation
import TamokProtocol

/// The "By machine" view (TAM-55, docs/PLAN.md phase 2 "by host → multiplexer session"): one group per paired
/// machine, in pairing order, and inside it one section per multiplexer session (`MultiplexerSession`). A machine
/// without agents still gets its group ("No agents"), so the view shows every machine. Pure.
nonisolated struct MachineLayout {
  let hosts: [InboxHost]
  let order: RowOrder

  func groups(_ sessions: [SessionSummary]) -> [InboxGroup] {
    var byHost: [String: [SessionSummary]] = [:]
    var unknown: [SessionSummary] = []
    for session in sessions {
      if let key = HostSessionKey(session.id), hosts.contains(where: { $0.id == key.hostId }) {
        byHost[key.hostId, default: []].append(session)
      } else {
        unknown.append(session)
      }
    }
    var result = hosts.map { host in group(id: host.id, title: host.name, byHost[host.id] ?? []) }
    if !unknown.isEmpty {
      result.append(group(id: "this-machine", title: hosts.isEmpty ? "This machine" : "Other", unknown))
    }
    return result
  }

  private func group(id: String, title: String, _ rows: [SessionSummary]) -> InboxGroup {
    let groupID = "machine:\(id)"
    let buckets = Dictionary(grouping: rows) { MultiplexerSession.of($0) }
    let sections = buckets.map { mux, rows in
      InboxSection(id: "\(groupID):\(mux.id)", title: mux.title, isMain: false, sessions: order.sorted(rows))
    }.sorted { lhs, rhs in
      guard let left = lhs.sessions.first, let right = rhs.sessions.first else { return lhs.id < rhs.id }
      return order.precedes(left, right)
    }
    return InboxGroup(
      id: groupID, title: title, kind: .machine, repo: nil, sections: sections, idleEntries: [],
      isFavourite: false, collapsedByDefault: false
    )
  }
}

/// The multiplexer session a terminal session runs in, read from the host's session id, which every adapter builds
/// as `<source>:<…>`: `tmux:<socket>:<pane>`, `zellij:<session>:<pane>`, `kitty:<socket>:<window>` and
/// `wezterm:<socket>:<pane>` name the server or session in the second part, so their sessions group under it
/// ("tmux · default"); `zmx:<name>` and `herdr:<pane>` are one session per agent and group under the multiplexer
/// ("zmx"). The id is opaque to the app otherwise; this only picks a section title.
public nonisolated struct MultiplexerSession: Hashable, Sendable {
  public var id: String
  public var title: String

  public static func of(_ session: SessionSummary) -> MultiplexerSession {
    let raw = HostSessionKey(session.id)?.sessionId ?? session.id
    let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    let source = session.source.isEmpty ? (parts.first ?? "terminal") : session.source
    if parts.count >= 3, !parts[1].isEmpty {
      return MultiplexerSession(id: "\(source):\(parts[1])", title: "\(source) · \(parts[1])")
    }
    return MultiplexerSession(id: source, title: source)
  }
}
