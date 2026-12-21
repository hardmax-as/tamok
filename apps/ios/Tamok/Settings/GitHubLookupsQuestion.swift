import SwiftUI
import TamokClient
import TamokProtocol

/// Asks once per machine whether it may look up pull requests on GitHub (inbox badges and Changes details). The
/// Mac keeps lookups off until the user answers. "Not now" is an answer too, so the question does not come back;
/// both choices can be changed in the machine's settings. Machines without `gh`, demo machines and older hosts
/// never ask (`HostSettings.githubLookupsUndecided`).
struct GitHubLookupsQuestion: ViewModifier {
  let hosts: [HostLink]
  @State private var asking: HostLink?
  @State private var checked: Set<String> = []

  private var liveIDs: [String] {
    hosts.filter { !$0.isDemo && $0.store.connection.isLive }.map(\.id)
  }

  func body(content: Content) -> some View {
    content
      .task(id: liveIDs) { await check() }
      .alert(
        "Show pull requests from GitHub?",
        isPresented: Binding(get: { asking != nil }, set: {
          if !$0 {
            asking = nil
          }
        }),
        presenting: asking
      ) { host in
        Button("Allow") { answer(host, allow: true) }
          .accessibilityIdentifier("github-lookups-allow")
        Button("Not now", role: .cancel) { answer(host, allow: false) }
          .accessibilityIdentifier("github-lookups-decline")
      } message: { host in
        Text(
          "\(host.name) can use gh to ask GitHub about each session's branch, to show pull request badges and "
            + "details. GitHub then sees the repository, the branch name and when Tamok asks. Nothing is sent "
            + "until you allow it. You can change this in the machine's settings."
        )
      }
  }

  private func check() async {
    // While an update is required the Mac could not be told the answer.
    for host in hosts where liveIDs.contains(host.id) && !checked.contains(host.id) && !host.store.writeGate.isClosed {
      if host.store.hostSettings == nil {
        try? await host.client.readSettings()
      }
      guard host.store.hostSettings != nil else { continue }
      checked.insert(host.id)
      if asking == nil, host.store.hostSettings?.githubLookupsUndecided == true {
        asking = host
        return
      }
    }
  }

  private func answer(_ host: HostLink, allow: Bool) {
    asking = nil
    Task {
      // A failed save leaves the Mac undecided; the question comes back on the next launch.
      try? await host.client.updateSettings([SettingChange(key: HostSettingKey.githubLookups, value: .bool(allow))])
      await check()
    }
  }
}

extension View {
  func githubLookupsQuestion(hosts: [HostLink]) -> some View {
    modifier(GitHubLookupsQuestion(hosts: hosts))
  }
}
