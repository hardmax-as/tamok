import Foundation
import TamokProtocol

extension SessionRegistry {
  /// Avoids duplicate sessions when a live terminal multiplexer (`zmx`, `tmux`, `herdr`, `wezterm`, `kitty`,
  /// `cmux`, `rex`, `keeper`, `terminal`) already owns the same agent session ID or worktree path as a
  /// read-only `ParadevSource` workspace. Matches exact `agentSessionID` first (deterministically by sorted
  /// session ID), falls back to canonical `cwd` only if no `agentSessionID` matches, and updates `rows[matchID]`
  /// directly so multiple Paradev rows never overwrite earlier merged metadata.
  func reconcileParadev(in rows: inout [String: SessionSummary]) {
    let paradevRows = rows.values
      .filter { $0.source == "paradev" }
      .sorted { $0.id < $1.id }
    guard !paradevRows.isEmpty else { return }

    let liveSources: Set = [
      "zmx", "herdr", "tmux", "zellij", "wezterm", "kitty", "cmux", "rex", "keeper", "terminal",
    ]
    let liveIDs = rows.values
      .filter { liveSources.contains($0.source) }
      .map(\.id)
      .sorted()
    guard !liveIDs.isEmpty else { return }

    for paradev in paradevRows {
      let matchID: String? = if let pid = paradev.agentSessionID, !pid.isEmpty,
                                let exact = liveIDs.first(where: { rows[$0]?.agentSessionID == pid })
      {
        exact
      } else if let pCwd = normalizedDirectory(paradev.cwd) {
        liveIDs.first { normalizedDirectory(rows[$0]?.cwd) == pCwd }
      } else {
        nil
      }
      guard let matchID, var live = rows[matchID] else { continue }
      if live.repoRoot == nil, let repoRoot = paradev.repoRoot {
        live.repoRoot = repoRoot
      }
      if live.branch == nil, let branch = paradev.branch {
        live.branch = branch
      }
      rows[matchID] = live
      rows.removeValue(forKey: paradev.id)
    }
  }

  private func normalizedDirectory(_ path: String?) -> String? {
    guard let path, !path.isEmpty else { return nil }
    let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    return FileAccessPolicy.realPath(trimmed) ?? trimmed
  }
}
