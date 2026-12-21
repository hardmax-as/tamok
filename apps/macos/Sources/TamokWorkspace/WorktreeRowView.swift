import AppKit
import SwiftUI
import TamokClient
import TamokProtocol

/// What a checkout row shows besides its title. Every field is optional so rows stay useful
/// without GitHub data, without git counts and without a running agent.
struct WorktreeRowStatus: Equatable {
  var changes: LineChanges?
  var pullRequest: PullRequestBadge?
  var agents: [AgentIdentity.Mark] = []
  var workingAgents: Set<AgentIdentity.Mark> = []
  var needsYouAgents: Set<AgentIdentity.Mark> = []
  /// Idle and unseen activity (TAM-197).
  var activity = CheckoutActivity()

  /// The VoiceOver sentence for a row: the same facts, in reading order.
  func accessibilityLabel(for row: WorktreeRow) -> String {
    var parts = ["Checkout", row.branch ?? row.title]
    if row.showsFolderName {
      parts.append("folder " + row.folderName)
    }
    if row.isDefault {
      parts.append("Default")
    }
    for mark in agents {
      let state = if needsYouAgents.contains(mark) {
        "needs you"
      } else if workingAgents.contains(mark) {
        "working"
      } else {
        "running"
      }
      parts.append(Self.agentName(mark) + " " + state)
    }
    if let changes, !changes.isEmpty {
      parts.append("\(changes.added) lines added, \(changes.removed) removed")
    }
    if let pullRequest {
      parts.append("pull request \(pullRequest.number), " + Self.stateName(pullRequest.state))
      if let checks = pullRequest.checks {
        parts.append("checks " + Self.checksName(checks))
      }
    }
    parts += activity.accessibilityParts
    return parts.joined(separator: ", ")
  }

  /// The tooltip: PR number, title, state and checks, then the checkout's folder.
  func help(for row: WorktreeRow) -> String {
    guard let pr = pullRequest else { return row.path }
    var lines = ["#\(pr.number)" + (pr.title.map { " " + $0 } ?? "")]
    var state = Self.stateName(pr.state).capitalized
    if let checks = pr.checks {
      state += " · checks " + Self.checksName(checks)
    }
    lines.append(state)
    lines.append(row.path)
    return lines.joined(separator: "\n")
  }

  static func stateName(_ state: PullRequestBadge.State) -> String {
    switch state {
    case .open: "open"
    case .draft: "draft"
    case .merged: "merged"
    case .closed: "closed"
    case .unknown: "state unknown"
    }
  }

  static func checksName(_ checks: PullRequestBadge.Checks) -> String {
    switch checks {
    case .passing: "passing"
    case .failing: "failing"
    case .pending: "running"
    case .unknown: "unknown"
    }
  }

  static func agentName(_ mark: AgentIdentity.Mark) -> String {
    switch mark {
    case .claude: "Claude"
    case .codex: "Codex"
    case .opencode: "OpenCode"
    case .gemini: "Gemini"
    case .pi: "Pi"
    case .kimi: "Kimi"
    case .shell: "Shell"
    case .other: "Agent"
    }
  }
}

struct WorktreeRowView: View {
  static let rowAlignment: VerticalAlignment = .center

  let row: WorktreeRow
  let status: WorktreeRowStatus
  let selected: Bool
  /// Host-verified provider artwork, as on the phone. Nil falls back to the bundled mark.
  var installedMark: (AgentIdentity.Mark) -> CGImage? = { _ in nil }
  var workspace: Workspace?
  let action: () -> Void

  var body: some View {
    HStack(alignment: Self.rowAlignment, spacing: 5) {
      Button(action: action) {
        HStack(alignment: Self.rowAlignment, spacing: 7) {
          WorktreeBranchMark(badge: status.pullRequest)
          VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
              Text(verbatim: row.title).font(.body).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
              ForEach(status.agents, id: \.self) {
                SidebarAgentMark(
                  mark: $0,
                  installed: installedMark($0),
                  isWorking: status.workingAgents.contains($0),
                  needsYou: status.needsYouAgents.contains($0)
                )
                .fixedSize()
              }
            }
            if row.isDefault {
              Text("Default").font(.caption2.weight(.semibold)).foregroundStyle(TabStatusMark.warmAmber)
            } else if row.showsFolderName {
              Text(verbatim: row.folderName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
          }
          Spacer(minLength: 4)
          HStack(spacing: 5) {
            if let workspace {
              WorkspaceScopeNotificationBadge(mode: workspace.notifications?.settings
                .explicitWorktreeRule(for: row.path))
              SidebarMemoryBadge(workspace: workspace, paths: [row.path])
            }
            if status.activity.idle {
              IdleMark()
            }
            if let changes = status.changes, !changes.isEmpty {
              HStack(spacing: 3) {
                Text(verbatim: "+\(changes.added.formatted(.number.locale(WorkspaceLocale.english)))")
                  .foregroundStyle(Color.green)
                Text(verbatim: "−\(changes.removed.formatted(.number.locale(WorkspaceLocale.english)))")
                  .foregroundStyle(Color.red)
              }
              .font(.caption.monospacedDigit())
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      // The label replaces the button's text and keeps its press action for VoiceOver and keyboard users.
      .accessibilityLabel(Text(verbatim: status.accessibilityLabel(for: row)))
      .accessibilityValue(selected ? Text("Selected") : Text(""))
      .accessibilityAddTraits(selected ? .isSelected : [])
      if let pr = status.pullRequest {
        PullRequestNumber(badge: pr)
      }
      if let unseen = status.activity.unseen {
        UnseenDot(unseen: unseen)
      }
    }
    .help(status.help(for: row))
  }
}

extension EnvironmentValues {
  @Entry var worktreeSymbolBundle: Bundle = .main
}

struct WorktreeBranchMark: View {
  let badge: PullRequestBadge?
  @Environment(\.worktreeSymbolBundle) private var bundle

  var body: some View {
    PullRequestIcon(state: badge?.state, bundle: bundle)
      .font(.callout)
      .frame(width: 18, height: 18)
      .overlay(alignment: .bottomTrailing) {
        if let checks = badge?.checks {
          ElvCheckMark(checks, bundle: bundle)
            .font(.caption2)
            .background(.background, in: .circle)
            .offset(x: 3, y: 3)
        }
      }
      .accessibilityHidden(true)
  }
}

/// "#123" after the row; clicking opens the PR in the browser. Without a usable link it is plain text.
struct PullRequestNumber: View {
  let badge: PullRequestBadge

  var body: some View {
    let label = Text(verbatim: "#\(badge.number)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    if let url = Self.link(badge) {
      Button {
        NSWorkspace.shared.open(url)
      } label: {
        label
      }
      .buttonStyle(.plain)
      .pointerStyle(.link)
      .accessibilityLabel(Text(verbatim: "Open pull request \(badge.number) in the browser"))
    } else {
      label.accessibilityHidden(true)
    }
  }

  /// Only https links, opened by an explicit click.
  static func link(_ badge: PullRequestBadge) -> URL? {
    PullRequestList.safeURL(badge.url).flatMap(URL.init(string:))
  }
}

/// The iPhone's bundled agent marks at sidebar size. Decorative: the row label names the agent.
/// Gently pulses with an aurora halo while the agent is actively working (respecting Reduce Motion).
struct SidebarAgentMark: View {
  let mark: AgentIdentity.Mark
  var installed: CGImage?
  var size: CGFloat = 14
  var isWorking = false
  var needsYou = false
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.controlActiveState) private var controlActiveState
  @Environment(\.scenePhase) private var scenePhase
  private static var cache: [String: CGImage] = [:]

  private var shouldAnimatePulse: Bool {
    WorkingPulsePolicy.shouldAnimate(
      isWorking: isWorking,
      reduceMotion: reduceMotion,
      controlActiveState: controlActiveState,
      scenePhase: scenePhase
    )
  }

  private var cornerRadius: CGFloat {
    installed != nil ? size * 0.22 : size * 0.24
  }

  var body: some View {
    if let image = installed ?? Self.image(mark, scheme: colorScheme) {
      Image(decorative: image, scale: 1)
        .resizable()
        .interpolation(.high)
        .scaledToFit()
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: installed != nil ? size * 0.22 : 0, style: .continuous))
        .overlay { statusRing }
        .accessibilityHidden(true)
    }
  }

  @ViewBuilder
  private var statusRing: some View {
    if isWorking {
      PulsingAuroraRing(cornerRadius: cornerRadius + 1, animate: shouldAnimatePulse)
        .padding(-1.5)
        .allowsHitTesting(false)
    } else if needsYou {
      RoundedRectangle(cornerRadius: cornerRadius + 1, style: .continuous)
        .stroke(TabStatusMark.warmAmber.opacity(0.88), lineWidth: 1.25)
        .padding(-1.5)
    }
  }

  static func image(_ mark: AgentIdentity.Mark, scheme _: ColorScheme = .dark) -> CGImage? {
    guard [.claude, .codex, .opencode, .gemini, .pi, .kimi].contains(mark) else { return nil }
    let name = mark.imageName
    if let cached = cache[name] {
      return cached
    }
    guard let url = mark.bundle.url(forResource: name, withExtension: "png"),
          let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    cache[name] = image
    return image
  }
}

extension LocalShell {
  var mark: AgentIdentity.Mark? {
    LocalLiveAgents.shared.mark(for: id) ?? agent.map { AgentIdentity(program: $0.rawValue).mark }
  }
}

extension LocalWorkspace {
  static func normalizedSidebarPath(_ path: String) -> String {
    URL(filePath: path).standardizedFileURL.path
  }

  /// Active coding-agent marks running in live local terminals for `path` (launched directly or detected live).
  func runningAgents(in path: String) -> [AgentIdentity.Mark] {
    let target = Self.normalizedSidebarPath(path)
    var marks: [AgentIdentity.Mark] = []
    for shell in sessions where !hasEnded(shell) && !agentUnavailable(shell) {
      let matchesFolder = Self.normalizedSidebarPath(shell.folder) == target
      let matchesWorking = Self.normalizedSidebarPath(workingDirectory(for: shell)) == target
      guard matchesFolder || matchesWorking else { continue }
      let detected = LocalLiveAgents.shared.mark(for: shell.id)
      let mark = detected ?? (canStart ? shell.mark : nil)
      if let mark, [.claude, .codex, .opencode, .gemini, .pi, .kimi].contains(mark), !marks.contains(mark) {
        marks.append(mark)
      }
    }
    return marks
  }
}

extension Workspace {
  /// Distinct active coding-agent marks in `path` from local terminals and live loopback host sessions.
  func runningAgents(in path: String) -> [AgentIdentity.Mark] {
    runningAgents(in: [path])
  }

  /// Distinct active coding-agent marks across one or more paths (e.g. a repository and its worktrees).
  func runningAgents(in paths: [String]) -> [AgentIdentity.Mark] {
    let pathSet = Set(paths.map(LocalWorkspace.normalizedSidebarPath))
    var marks: [AgentIdentity.Mark] = []
    if let local {
      for path in paths {
        for mark in local.runningAgents(in: path) where !marks.contains(mark) {
          marks.append(mark)
        }
      }
    }
    for host in localHosts {
      for session in host.store.sessions.values {
        guard let cwd = session.cwd, pathSet.contains(LocalWorkspace.normalizedSidebarPath(cwd)) else { continue }
        let mark = AgentIdentity(session: session).mark
        if [.claude, .codex, .opencode, .gemini, .pi, .kimi].contains(mark), !marks.contains(mark) {
          marks.append(mark)
        }
      }
    }
    return marks
  }

  /// The PR a paired host on this Mac's loopback address reports for a session in this checkout. Rows prefer
  /// the Workspace's own list (`pullRequest(for:repository:)`).
  func pullRequest(forCheckout path: String) -> PullRequestBadge? {
    for host in hosts where host.endpoint.map(Self.isLoopback) == true {
      for session in host.store.sessions.values where session.cwd == path {
        if let badge = session.inboxRow?.pullRequest {
          return badge
        }
      }
    }
    return nil
  }

  static func isLoopback(_ endpoint: HostEndpoint) -> Bool {
    ["127.0.0.1", "localhost", "::1", "[::1]"].contains(endpoint.baseURL.host()?.lowercased() ?? "")
  }

  /// The verified provider icon from a paired host (preferring loopback) or directly from installed apps on this Mac.
  func installedMark(_ mark: AgentIdentity.Mark) -> CGImage? {
    let local = hosts.filter { $0.endpoint.map(Self.isLoopback) == true }
    if let paired = (local + hosts).lazy.compactMap({ $0.store.agentMarks[mark] }).first {
      return paired
    }
    return localAgentMarks.image(for: mark)
  }

  func rowStatus(_ row: WorktreeRow) -> WorktreeRowStatus {
    WorktreeRowStatus(
      changes: local?.changes[row.path],
      pullRequest: pullRequest(for: row, repository: local?.repository(forCheckout: row.path)?.id),
      agents: runningAgents(in: row.path),
      workingAgents: workingAgentMarks(in: row.path),
      needsYouAgents: needsYouAgentMarks(in: row.path),
      activity: checkoutActivity(row.path)
    )
  }
}
