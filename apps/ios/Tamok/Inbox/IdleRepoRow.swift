import SwiftUI
import TamokClient
import TamokProtocol

/// A repo or folder with no agent running, as a quick entry point: "No agents · start in main · 2 worktrees".
/// The sheet offers each machine's own repo and client when this folder is shared (TAM-26, TAM-55).
struct IdleRepoRow<StartButton: View>: View {
  let entry: IdleRepo
  let startButton: StartButton
  /// The repo as its machine lists it, for the logo (TAM-55); `entry.repo` may carry a machine suffix in its name.
  var logoRepo: RepoEntry?
  let store: HostStore?
  /// Off inside a favourite repo's own group, whose header already shows the logo.
  var showsLogo = true

  var body: some View {
    HStack(spacing: 12) {
      if showsLogo {
        RepoLogoView(repo: logoRepo ?? entry.repo, store: store, size: 34)
      }
      VStack(alignment: .leading, spacing: 3) {
        if showsLogo {
          Text(verbatim: entry.repo.name)
            .font(.hanken(.headline, weight: .bold))
            .foregroundStyle(Palette.ink)
            .lineLimit(1)
        }
        Text(verbatim: entry.summary)
          .font(.mono(.caption))
          .foregroundStyle(Palette.inkSecondary)
          .lineLimit(2)
      }
      Spacer(minLength: 8)
      startButton
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassSurface()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("idle-\(entry.repo.id)")
  }
}
