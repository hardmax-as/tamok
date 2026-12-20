import TamokProtocol

/// A machine's original catalog entry and the client that reads and writes there. Never a merged worktree list.
public struct StartDestination: Identifiable {
  public let host: InboxHost
  public let repo: RepoEntry
  public let client: any HostClient

  public var id: String {
    host.id
  }

  public init(host: InboxHost, repo: RepoEntry, client: any HostClient) {
    self.host = host
    self.repo = repo
    self.client = client
  }

  public static func choices(
    repoId: String, in merged: MergedInbox, clientForHost: (String) -> (any HostClient)?
  ) -> [StartDestination] {
    (merged.repoStartOrigins[repoId] ?? []).compactMap { origin in
      guard let host = merged.host(id: origin.hostId), let client = clientForHost(origin.hostId) else { return nil }
      return StartDestination(host: host, repo: origin.repo, client: client)
    }
  }
}
