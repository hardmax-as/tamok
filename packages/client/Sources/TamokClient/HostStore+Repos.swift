import CryptoKit
import Foundation
import TamokProtocol

/// The repo catalog and logos in the store (TAM-22). Untrusted: the catalog is capped again, and a logo is kept
/// only when its catalog entry announced exactly these bytes (SHA-256 prefix) and they fit the size cap.
public extension HostStore {
  /// The logo for a repo, when the host sent the image its catalog entry announced.
  func logo(for repoId: String) -> RepoLogo? {
    repoLogos[repoId]
  }

  /// True when the catalog announces a logo for the repo that the store does not hold yet.
  func needsLogo(_ repoId: String) -> Bool {
    guard let info = entry(repoId)?.logo else { return false }
    return repoLogos[repoId]?.hash != info.hash
  }

  /// Marks a logo as asked for; false when it was already, or there is nothing to ask for.
  func beginLogoRequest(_ repoId: String) -> Bool {
    guard needsLogo(repoId), let hash = entry(repoId)?.logo?.hash else { return false }
    return requestedLogos.insert(Self.logoRequestKey(repoId, hash: hash)).inserted
  }

  /// Releases a pending logo request after a failure or cancellation so a later view or reconnect can retry.
  func cancelLogoRequest(_ repoId: String, hash: String) {
    requestedLogos.remove(Self.logoRequestKey(repoId, hash: hash))
  }

  private nonisolated static func logoRequestKey(_ repoId: String, hash: String) -> String {
    repoId + "\u{1F}" + hash
  }

  /// The first 16 hex digits of the SHA-256, as the host computes them.
  nonisolated static func logoHash(_ data: Data) -> String {
    SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  internal func applyRepoFrame(_ frame: ServerFrame) {
    switch frame {
    case let .repos(catalog):
      let capped = Self.capped(catalog)
      repoCatalog = capped
      let announced = Dictionary(
        capped.repos.compactMap { entry in entry.logo.map { (entry.id, $0.hash) } },
        uniquingKeysWith: { first, _ in first }
      )
      repoLogos = repoLogos.filter { announced[$0.key] == $0.value.hash }
      let validKeys = Set(announced.map { Self.logoRequestKey($0.key, hash: $0.value) })
      requestedLogos = requestedLogos.intersection(validKeys)
    case let .groups(layout):
      // The host enforces these limits. A client keeps them too, as it does for the catalog.
      let capped = Self.capped(layout)
      groups = capped
      inboxGroups.receive(capped, liveID: liveID)
    case let .repoLogo(logo):
      guard let info = entry(logo.repoId)?.logo, info.hash == logo.hash,
            logo.data.count <= WireLimits.maxRepoLogoBytes, Self.logoHash(logo.data) == info.hash
      else { return }
      repoLogos[logo.repoId] = logo
    default:
      return
    }
  }

  private func entry(_ repoId: String) -> RepoEntry? {
    repoCatalog?.repos.first { $0.id == repoId }
  }

  /// A received layout within the host's limits: at most `maxGroups` definitions, mappings only to a definition
  /// that was kept, and at most `maxMembers` folder and pinned-session mappings together, chosen by key so every
  /// client keeps the same ones.
  internal static func capped(_ layout: InboxGroups) -> InboxGroups {
    let definitions = Array(layout.groups.prefix(InboxGroups.maxGroups))
    let kept = Set(definitions.map(\.id))
    var budget = InboxGroups.maxMembers
    func members(_ mapping: [String: UUID]) -> [String: UUID] {
      let chosen = mapping.filter { kept.contains($0.value) }.sorted { $0.key < $1.key }.prefix(budget)
      budget -= chosen.count
      return Dictionary(chosen.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
    }
    let folders = members(layout.folders)
    return InboxGroups(groups: definitions, folders: folders, pinnedSessions: members(layout.pinnedSessions))
  }

  internal static func capped(_ catalog: RepoCatalog) -> RepoCatalog {
    var copy = catalog
    copy.repos = catalog.repos.prefix(WireLimits.maxRepos).map { repo in
      var entry = repo
      entry.id = String(repo.id.prefix(WireLimits.maxPathCharacters))
      entry.name = WireLimits.truncate(repo.name, to: WireLimits.maxPreviewCharacters)
      entry.worktrees = repo.worktrees.map { list in
        list.prefix(WireLimits.maxWorktreesPerRepo).map { worktree in
          var item = worktree
          item.path = String(worktree.path.prefix(WireLimits.maxPathCharacters))
          item.branch = worktree.branch.map { WireLimits.truncate($0, to: WireLimits.maxPreviewCharacters) }
          return item
        }
      }
      return entry
    }
    return copy
  }
}

/// The logo read itself: one request, answered by the image and a `writeResult` (or a timeout).
public extension HostConnection {
  func readRepoLogo(repoId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.readRepoLogo(requestId: id, repoId: repoId), id: id, pending: nil)
  }
}
