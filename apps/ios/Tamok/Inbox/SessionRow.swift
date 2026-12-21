import SwiftUI
import TamokClient
import TamokProtocol

/// One inbox row on a native glass card: agent icon, title, repo/branch, status (with an uncertainty mark when
/// scraped), the PR badge, the live activity line while working or waiting, the last line, and when the agent
/// last did something. A green leading edge means working, ember means it needs you. Session text is shown
/// as inert plain text; Markdown in previews and activity lines is stripped before display.
/// With several machines paired, a badge names the machine (TAM-55).
struct SessionRow: View, Equatable {
  let session: SessionSummary
  let activityTime: String
  let isPinned: Bool
  /// The machine's name, shown as a badge while more than one machine is paired.
  let hostName: String?
  let connection: HostConnection?
  /// Opt-in CPU and memory readout on cards (default false, enabled automatically when sorting by CPU/memory).
  var showResources = false
  /// Optional explicit nesting depth override; nil resolves depth against the live `HostStore` (TAM-246).
  var hierarchyDepth: Int?

  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(HostStore.self) private var host: HostStore?

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.session == rhs.session && lhs.activityTime == rhs.activityTime && lhs.isPinned == rhs.isPinned
      && lhs.hostName == rhs.hostName && lhs.connection === rhs.connection
      && lhs.showResources == rhs.showResources && lhs.hierarchyDepth == rhs.hierarchyDepth
  }

  /// Depth 1..2 only when `parentSessionId` points to a live parent session on the same host (or explicit override).
  /// Always 0 when `parentSessionId == nil`, keeping default row rendering byte-for-byte identical.
  var effectiveHierarchyDepth: Int {
    Self.resolvedDepth(
      for: session, explicitDepth: hierarchyDepth, visibleSessionIDs: host.map { Set($0.sessions.keys) }
    )
  }

  nonisolated static func resolvedDepth(
    for session: SessionSummary,
    explicitDepth: Int? = nil,
    visibleSessionIDs: Set<String>? = nil
  ) -> Int {
    if let explicitDepth {
      return max(0, min(explicitDepth, 2))
    }
    guard let visibleSessionIDs, let rawParent = session.parentSessionId, !rawParent.isEmpty else {
      return 0
    }
    if SessionHierarchy.resolvedParentID(for: session, visibleIDs: visibleSessionIDs) != nil {
      return 1
    }
    // `HostStore.sessions.keys` holds raw host-local IDs while merged rows carry `HostSessionKey` IDs.
    if let key = HostSessionKey(session.id), rawParent != key.sessionId, visibleSessionIDs.contains(rawParent) {
      return 1
    }
    return 0
  }

  var body: some View {
    let depth = effectiveHierarchyDepth
    if depth > 0 {
      HStack(alignment: .top, spacing: 6) {
        Text("↳")
          .font(.mono(.caption, weight: .semibold))
          .foregroundStyle(Palette.inkTertiary)
          .padding(.top, 14)
          .accessibilityHidden(true)
        card
      }
      .padding(.leading, CGFloat(depth) * 14)
      .accessibilityHint("Nested worker session")
    } else {
      card
    }
  }

  /// Backend multiplexer plumbing (`keeper`, `hook`, `zmx`, `tmux`, `herdr`, …) stays in session detail, not on
  /// home cards, keeping each inbox card focused on the agent's work.
  nonisolated static func visibleSource(_: String) -> String? {
    nil
  }

  static func detailLine(for session: SessionSummary) -> String? {
    guard let repo = SessionFormatting.repoLine(session), !repo.isEmpty else { return nil }
    return repo
  }

  /// Short model tag for line 2 (e.g. `claude-opus-4-6` → `opus-4-6`), omitting redundant vendor prefixes.
  nonisolated static func compactModelTag(for session: SessionSummary) -> String? {
    guard let raw = AgentIdentity(session: session).model?.trimmingCharacters(in: .whitespacesAndNewlines),
          !raw.isEmpty
    else { return nil }
    let lowered = raw.lowercased()
    for prefix in ["claude-", "anthropic/", "openai/", "google/"] where lowered.hasPrefix(prefix) {
      let stripped = String(raw.dropFirst(prefix.count))
      if !stripped.isEmpty {
        return stripped
      }
    }
    return raw
  }

  /// Drops redundant preview text that simply repeats the session title or the live activity line.
  nonisolated static func distinctPreview(for session: SessionSummary) -> String? {
    guard let raw = session.preview, !raw.isEmpty else { return nil }
    let cleaned = PlainText.preview(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty else { return nil }
    let normPreview = cleaned.lowercased()
    let normTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if normPreview == normTitle {
      return nil
    }
    if let activity = session.inboxRow?.activityLine {
      let normActivity = PlainText.preview(activity).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if normPreview == normActivity || normActivity.hasSuffix(normPreview) {
        return nil
      }
    }
    return cleaned
  }

  private var card: some View {
    let identity = AgentIdentity(session: session)
    let hasActivity = session.inboxRow?.activityLine?.isEmpty == false
    let preview = Self.distinctPreview(for: session)
    let modelTag = Self.compactModelTag(for: session)
    return VStack(alignment: .leading, spacing: 3) {
      HStack(alignment: .center, spacing: 7) {
        agentMark(identity, namedWithModel: modelTag != nil)
        Text(verbatim: session.title)
          .font(.hanken(.callout, weight: .bold))
          .foregroundStyle(Palette.ink)
          .lineLimit(1)
        Spacer(minLength: 6)
        if isPinned {
          Image(systemName: "pin.fill")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Palette.inkSecondary)
            .accessibilityLabel("Pinned")
            .accessibilityIdentifier("pinned-\(session.id)")
        }
        Text(verbatim: activityTime)
          .font(.mono(.caption2, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("time-\(session.id)")
        Image(systemName: "chevron.right")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(Palette.inkTertiary)
          .accessibilityHidden(true)
      }
      compactSummaryRow(modelTag: modelTag.map { spokenModelTag($0, identity: identity) })
      if hasAccessories {
        accessoryBadges.padding(.top, 1)
      }
      if let line = session.inboxRow?.activityLine, !line.isEmpty {
        ActivityLineView(sessionId: session.id, line: line, state: session.state)
          .padding(.top, 1)
      }
      if let preview {
        Text(verbatim: preview)
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.inkSecondary)
          .lineLimit(hasActivity ? 1 : 2)
          .truncationMode(.tail)
          .padding(.top, hasActivity ? 0 : 1)
      }
    }
    .multilineTextAlignment(.leading)
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassSurface(edge: StatusEdge.color(for: session.state), pulseEdge: session.state == .working)
    .accessibilityElement(children: .contain)
  }

  /// On screen the mark alone says which agent this is. VoiceOver hears the name with the model on the next line, or
  /// here when the model is unknown.
  private func agentMark(_ identity: AgentIdentity, namedWithModel: Bool) -> some View {
    AgentMarkImage(mark: identity.mark, installed: host?.agentMarks[identity.mark], size: 17)
      .accessibilityElement()
      .accessibilityLabel(identity.name)
      .accessibilityHidden(namedWithModel)
  }

  private func spokenModelTag(_ tag: String, identity: AgentIdentity) -> some View {
    Text(verbatim: tag)
      .font(.mono(.caption2))
      .foregroundStyle(Palette.inkTertiary)
      .accessibilityLabel(identity.label)
  }

  private var hasAccessories: Bool {
    hostName != nil || session.runningSubagentCount > 0 || session.inboxRow?.pullRequest != nil
  }

  @ViewBuilder private func compactSummaryRow(modelTag: (some View)?) -> some View {
    let detail = Self.detailLine(for: session)
    if typeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: 2) {
        if let detail {
          Text(verbatim: detail)
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
            .lineLimit(2)
        }
        statusCluster
        if let modelTag {
          modelTag
        }
        if showResources, let host {
          SessionRowResources(sessionId: session.id, entry: host.resources.entry(for: session.id))
        }
      }
    } else {
      HStack(spacing: 4) {
        if let detail {
          Text(verbatim: detail)
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
          Text(verbatim: "·")
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkTertiary)
            .accessibilityHidden(true)
        }
        statusCluster
          .layoutPriority(2)
        if let modelTag {
          Text(verbatim: "·")
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkTertiary)
            .accessibilityHidden(true)
          modelTag
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutPriority(1)
        }
        if showResources, let host {
          SessionRowResources(sessionId: session.id, entry: host.resources.entry(for: session.id), inline: true)
            .layoutPriority(1)
        }
      }
    }
  }

  private var statusCluster: some View {
    HStack(spacing: 3) {
      Image(systemName: StatusStyle.symbol(for: session.state))
      Text(StatusStyle.label(for: session.state))
      if StatusStyle.isUncertain(session.statusSource) {
        Image(systemName: "questionmark.circle")
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityLabel("Status uncertain")
          .accessibilityIdentifier("uncertain-\(session.id)")
      }
    }
    .font(.hanken(.caption, weight: .semibold))
    .foregroundStyle(StatusStyle.color(for: session.state))
    .lineLimit(1)
    .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
  }

  private var accessoryBadges: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 6))
    return layout {
      if let hostName {
        HostBadge(name: hostName)
      }
      let running = session.runningSubagentCount
      if running > 0 {
        SubagentBadge(sessionId: session.id, running: running)
      }
      if let badge = session.inboxRow?.pullRequest {
        PullRequestBadgeView(sessionId: session.id, badge: badge, opensSheet: true) {
          try await connection?.readPullRequest(sessionId: session.id)
        }
      }
    }
  }
}

/// Which machine a row's session runs on (TAM-55): the machine's name in a quiet capsule. Text, not colour, carries
/// it, so it stays readable in both moods and with every colour vision.
struct HostBadge: View {
  let name: String

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: "desktopcomputer")
        .font(.system(size: 9, weight: .semibold))
        .accessibilityHidden(true)
      Text(verbatim: name)
        .font(.mono(.caption2, weight: .medium))
        .lineLimit(1)
        .truncationMode(.middle)
    }
    .foregroundStyle(Palette.inkSecondary)
    .padding(.horizontal, 7)
    .padding(.vertical, 2)
    .background(Palette.card.opacity(0.8), in: .capsule)
    .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
    .layoutPriority(1)
    .accessibilityLabel("on \(name)")
    .accessibilityIdentifier("host-badge")
  }
}
