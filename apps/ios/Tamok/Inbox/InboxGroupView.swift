import SwiftUI
import TamokClient
import TamokProtocol

/// One collapsible inbox group (TAM-22): a header with the repo logo or monogram, the title, the counts ("1 waiting ·
/// 3 working · 5 agents") and a favourite star for repos; then rows by worktree (or by multiplexer session in the
/// machine view, TAM-55), or idle repos as entry points. Rows show each session as its machine sent it
/// (`MergedInbox.origin`) and link by its `HostSessionKey`.
struct InboxGroupView: View {
  @Environment(\.folderGroupActions) private var groupActions
  let group: InboxGroup
  let collapsed: Bool
  let now: Date
  let merged: MergedInbox
  let pinned: Set<String>
  var openSession: (String) -> Void = { _ in }
  var onCloseTarget: ((CloseTarget) -> Void)?
  let openStart: (String) -> Void
  let toggleCollapsed: () -> Void
  let toggleFavourite: (String) -> Void
  let togglePin: (String) -> Void
  var showRowResources = false
  var moves: InboxMoveControls?
  @Environment(AppModel.self) private var model
  @State private var snoozing: SnoozeTarget?
  @State private var archiving: ArchiveTarget?
  @State private var renaming: RenameTarget?
  @State private var handoffDraft: SessionHandoffDraft?

  var body: some View {
    Section {
      if !collapsed {
        ForEach(group.sections) { section in
          if let title = section.title {
            WorktreeLabel(
              title: title, symbol: group.kind == .machine ? "terminal" : (section.isMain ? "house" : nil),
              id: section.id
            )
          }
          ForEach(section.sessions) { session in
            if group.kind == .parked, let parking = session.parking {
              VStack(alignment: .leading, spacing: 4) {
                row(session)
                Text(verbatim: ParkingLabel.text(parking, now: now))
                  .font(.mono(.caption2, weight: .medium))
                  .foregroundStyle(Palette.inkSecondary)
                  .padding(.horizontal, 6)
                  .accessibilityIdentifier("parking-\(session.id)")
              }
            } else {
              row(session)
            }
          }
        }
        if !group.idleEntries.isEmpty {
          ForEach(group.idleEntries) { entry in
            let source = logoSource(entry.repo)
            IdleRepoRow(
              entry: entry, startButton: startButton(for: entry.repo, id: "idle-start-\(entry.repo.id)"),
              logoRepo: source.repo, store: source.host?.store, showsLogo: group.kind != .repo
            )
            .environment(\.hostClient, source.host?.client)
            .folderMoveActions(entry.id, actions: groupActions)
          }
          Text("Choose a folder to start an agent or resume a conversation.")
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
            .padding(.horizontal, 4)
            .accessibilityIdentifier("idle-start-hint")
        }
      }
    } header: {
      header.folderMoveActions(group.repo?.id, actions: groupActions)
    }
    .sheet(item: $snoozing) { target in
      SnoozeTimeSheet(target: target) { until in
        park(target.sessionId, hostId: target.hostId, until: until)
      }
    }
    .sheet(item: $archiving) { target in
      ArchiveSessionSheet(target: target, archive: { await archive(target) })
    }
    .sheet(item: $renaming) { target in
      RenameSessionSheet(target: target, rename: { title in await rename(target, title: title) })
    }
    .sheet(item: $handoffDraft) { draft in
      SessionHandoffSheet(coordinator: draft.coordinator)
    }
  }

  /// The archive sheet's write; the host's refusal in words, or nil when it succeeded.
  private func archive(_ target: ArchiveTarget) async -> String? {
    guard let client = model.host(id: target.hostId)?.client else { return ConnectionError.notConnected.message }
    do {
      try await client.archive(sessionId: target.session.id)
      return nil
    } catch {
      return error.message
    }
  }

  private func rename(_ target: RenameTarget, title: String?) async -> String? {
    guard let client = model.host(id: target.hostId)?.client else { return ConnectionError.notConnected.message }
    do {
      try await client.rename(sessionId: target.session.id, title: title)
      return nil
    } catch {
      return error.message
    }
  }

  /// Parking is host state for every paired device; the row moves when the host's update arrives.
  private func park(_ sessionId: String, hostId: String, until: Date?) {
    guard let client = model.host(id: hostId)?.client else { return }
    Task { try? await client.park(sessionId: sessionId, until: until) }
  }

  private func unpark(_ sessionId: String, hostId: String) {
    guard let client = model.host(id: hostId)?.client else { return }
    Task { try? await client.unpark(sessionId: sessionId) }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Button(action: toggleCollapsed) {
        HStack(spacing: 10) {
          Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Palette.inkTertiary)
            .rotationEffect(.degrees(collapsed ? 0 : 90))
            .accessibilityHidden(true)
          if let repo = group.repo {
            let source = logoSource(repo)
            RepoLogoView(repo: source.repo, store: source.host?.store)
              .environment(\.hostClient, source.host?.client)
          } else if let symbol {
            Image(systemName: symbol)
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(Palette.inkSecondary)
              .frame(width: 22)
              .accessibilityHidden(true)
          }
          VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: group.title)
              .font(.hanken(.headline, weight: .bold))
              .foregroundStyle(Palette.ink)
              .lineLimit(1)
            Text(verbatim: group.counts)
              .font(.mono(.caption2, weight: .medium))
              .foregroundStyle(Palette.inkSecondary)
              .lineLimit(1)
          }
          Spacer(minLength: 0)
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
      .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
      .accessibilityIdentifier("group-\(group.id)")
      .inboxMoves(moves?.layout.folder(group.id), controls: moves)
      if let repo = group.repo {
        if !group.sections.isEmpty, merged.repoStartOrigins[repo.id] != nil {
          startButton(for: repo, id: "repo-start-\(repo.id)")
        }
        Button {
          toggleFavourite(repo.id)
        } label: {
          Image(systemName: group.isFavourite ? "star.fill" : "star")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(group.isFavourite ? Palette.needsYou : Palette.inkTertiary)
            .frame(width: 36, height: 36)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
          group.isFavourite ? "Remove \(repo.name) from favourites" : "Add \(repo.name) to favourites"
        )
        .accessibilityValue(group.isFavourite ? "Favourite" : "Not favourite")
        .accessibilityIdentifier("favourite-\(repo.id)")
      }
    }
    .padding(.top, 10)
    .padding(.horizontal, 4)
  }

  private func startButton(for repo: RepoEntry, id: String) -> some View {
    Button { openStart(repo.id) } label: {
      Label("Start", systemImage: "play.fill")
        .font(.hanken(.caption, weight: .semibold))
    }
    .buttonStyle(.chip)
    .disabled(merged.repoStartOrigins[repo.id]?.contains { model.host(id: $0.hostId)?.client != nil } != true)
    .accessibilityHint("Choose an agent, worktree and brief.")
    .accessibilityIdentifier(id)
  }

  private var symbol: String? {
    switch group.kind {
    case .pinned: "pin.fill"
    case .parked: "moon.zzz"
    case .idleRepos: "tray"
    case .otherFolders: "folder"
    case .noFolder: "questionmark.folder"
    case .machine: "desktopcomputer"
    case .status, .recent, .repo, .agent: nil
    }
  }

  /// A merged repo's logo comes from the first machine that lists it, by that machine's own entry.
  private func logoSource(_ repo: RepoEntry) -> (repo: RepoEntry, host: HostLink?) {
    guard let origin = merged.repoOrigins[repo.id] else { return (repo, nil) }
    return (origin.repo, model.host(id: origin.hostId))
  }

  /// The machine badge shows while several machines are paired, except in the machine view, whose groups say it.
  var showsHostBadge: Bool {
    merged.hosts.count > 1 && group.kind != .machine
  }
}

extension InboxGroupView {
  @ViewBuilder private func archiveAction(_ origin: MergedInbox.Origin) -> some View {
    if ArchiveSessionSheet.offers(origin.session) {
      Button {
        let hostName = merged.host(id: origin.hostId)?.name
        archiving = ArchiveTarget(hostId: origin.hostId, hostName: hostName, session: origin.session)
      } label: {
        Label("Archive…", systemImage: "archivebox")
      }
      .accessibilityIdentifier("archive-action")
    }
  }

  func row(_ session: SessionSummary) -> some View {
    let key = session.id
    let origin = merged.origin(of: key)
    let shown = origin?.session ?? session
    let isPinned = group.kind == .pinned || pinned.contains(key)
    let showsPinBadge = group.kind != .pinned && isPinned
    let hostName = showsHostBadge ? origin.flatMap { merged.host(id: $0.hostId)?.name } : nil
    let canSwipeClose = origin.map { CloseSessionSheet.offers($0.session) } ?? false
    return SwipeToCloseRow(
      enabled: canSwipeClose,
      onOpen: { openSession(key) },
      onClose: {
        if let origin {
          let hostName = model.host(id: origin.hostId)?.name
          onCloseTarget?(CloseTarget(hostId: origin.hostId, hostName: hostName, session: origin.session))
        }
      },
      content: {
        SessionRow(
          session: shown, activityTime: ActivityTimeFormat.label(
            lastActivity: ActivityTimeFormat.lastActivity(of: shown), state: shown.state, now: now
          ),
          isPinned: showsPinBadge, hostName: hostName,
          connection: origin.flatMap { model.host(id: $0.hostId)?.connection },
          showResources: showRowResources
        )
        .equatable()
        .environment(origin.flatMap { model.host(id: $0.hostId)?.store })
      }
    )
    .contextMenu {
      rowContextMenu(key: key, shown: shown, isPinned: isPinned, origin: origin)
    }
    .accessibilityActions {
      if isPinned, let groupActions {
        groupActions.voiceOverMoves(.pinnedSession(sessionId: shown.id))
      }
    }
    .groupDraggable(.pin(shown.id), actions: isPinned ? groupActions : nil)
    .accessibilityIdentifier("session-\(shown.id)")
    .accessibilityValue(isPinned ? "Pinned" : "Not pinned")
    .inboxMoves(moves?.layout.pin(key), controls: moves)
    .id("\(group.id)-\(key)")
  }

  @ViewBuilder
  private func rowContextMenu(
    key: String,
    shown: SessionSummary,
    isPinned: Bool,
    origin: MergedInbox.Origin?
  ) -> some View {
    Button {
      togglePin(key)
    } label: {
      Label(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin")
    }
    .accessibilityIdentifier("pin-action")
    if let origin {
      if RenameSessionSheet.offers(origin.session) {
        Button {
          let hostName = model.host(id: origin.hostId)?.name
          renaming = RenameTarget(hostId: origin.hostId, hostName: hostName, session: origin.session)
        } label: {
          Label("Rename…", systemImage: "pencil")
        }
        .accessibilityIdentifier("rename-action")
      }
      ParkActions(
        session: origin.session, now: now,
        needsUpdate: model.host(id: origin.hostId)?.store.writeGate.isClosed == true,
        park: { park(origin.session.id, hostId: origin.hostId, until: $0) },
        unpark: { unpark(origin.session.id, hostId: origin.hostId) },
        chooseTime: {
          snoozing = SnoozeTarget(hostId: origin.hostId, sessionId: origin.session.id, title: origin.session.title)
        }
      )
      archiveAction(origin)
      if CloseSessionSheet.offers(origin.session) {
        Button(role: .destructive) {
          let hostName = model.host(id: origin.hostId)?.name
          onCloseTarget?(CloseTarget(hostId: origin.hostId, hostName: hostName, session: origin.session))
        } label: {
          Label("Close Terminal…", systemImage: "xmark.circle")
        }
        .accessibilityIdentifier("close-action")
      }
      if model.canHandOff(from: origin.hostId) {
        Button {
          if let coordinator = model.makeHandoffCoordinator(hostId: origin.hostId, session: origin.session) {
            handoffDraft = SessionHandoffDraft(coordinator: coordinator)
          }
        } label: {
          Label("Hand Off to Another Host…", systemImage: "arrow.left.arrow.right")
        }
        .accessibilityIdentifier("handoff-action")
      }
    }
    if isPinned, let groupActions {
      groupActions.destinations(.pinnedSession(sessionId: shown.id))
    }
  }
}

/// A worktree's caption inside a repo group: the branch in the agent's mono voice; a house for the main checkout, a
/// terminal for a multiplexer session in the machine view.
private struct WorktreeLabel: View {
  let title: String
  /// Nil: the branch symbol.
  let symbol: String?
  let id: String

  var body: some View {
    HStack(spacing: 5) {
      (symbol.map { Image(systemName: $0) } ?? ElvSymbol.branch.image())
        .font(.caption2.weight(.semibold))
      Text(verbatim: title)
        .font(.mono(.caption, weight: .medium))
        .lineLimit(1)
        .truncationMode(.middle)
    }
    .foregroundStyle(Palette.inkSecondary)
    .padding(.horizontal, 6)
    .padding(.top, 2)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("worktree-\(id)")
  }
}

/// A session row's card: pressed rows dim slightly; the row itself draws the card.
struct SessionRowButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(Palette.ink)
      .opacity(configuration.isPressed ? 0.7 : 1)
      .contentShape(.rect(cornerRadius: Palette.cardRadius))
  }
}
