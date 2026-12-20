import SwiftUI
import TamokClient
import TamokProtocol

/// Hierarchical repository, worktree, session, and one-shot Done sections inside `NotificationTiersView`.
extension NotificationTiersView {
  var oneShotDoneSection: some View {
    let armedIDs = preferences.notifyOnceDoneSessionIds
    return Group {
      if !armedIDs.isEmpty {
        Section {
          ForEach(armedIDs, id: \.self) { sessionId in
            let session = host.store.sessions.values.first {
              NotificationPreferences.matchesSessionIdentifier(sessionId, sessionId: $0.id)
            }
            HStack {
              VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: session?.title ?? sessionId)
                  .font(.hanken(.body))
                  .foregroundStyle(Palette.ink)
                  .lineLimit(1)
                Text("Notifies once when this agent finishes")
                  .font(.hanken(.caption))
                  .foregroundStyle(Palette.inkSecondary)
              }
              Spacer()
              Button("Cancel") {
                Task { await save(NotificationRulesEditor.togglingNotifyOnceDone(for: sessionId, in: preferences)) }
              }
              .disabled(isSaving || !host.store.connection.isLive)
            }
          }
        } header: {
          Text("Ping Once When Done")
        }
        .listRowBackground(Palette.card)
      }
    }
  }

  var sessionRulesSection: some View {
    let activeSessions = host.store.sessions.values.sorted {
      $0.title.localizedCompare($1.title) == .orderedAscending
    }
    let activeIDs = Set(activeSessions.map(\.id))
    let orphanIDs = Array(Set(
      preferences.mutedSessionIds + Array(preferences.sessionRules.keys)
    )).filter { sid in
      !activeIDs.contains { NotificationPreferences.matchesSessionIdentifier(sid, sessionId: $0) }
    }.sorted()
    return Section {
      if activeSessions.isEmpty, orphanIDs.isEmpty {
        Text("No sessions on this Mac right now.")
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.inkSecondary)
      }
      ForEach(activeSessions) { session in
        activeSessionRow(session)
      }
      ForEach(orphanIDs, id: \.self) { sessionId in
        orphanSessionRow(sessionId)
      }
    } header: {
      Text("Session & Tab Rules")
    } footer: {
      Text(
        "Overrides worktree, repository, and global defaults. "
          + "“All + Done” alerts when an agent finishes even if global Done alerts are off."
      )
    }
    .listRowBackground(Palette.card)
  }

  private func activeSessionRow(_ session: SessionSummary) -> some View {
    let current = NotificationRulesEditor.explicitSessionRule(for: session.id, in: preferences)
    let armed = NotificationRulesEditor.isNotifyOnceDoneArmed(for: session.id, in: preferences)
    return VStack(alignment: .leading, spacing: 6) {
      Picker(selection: Binding(
        get: { current },
        set: { next in
          Task { await save(NotificationRulesEditor.settingSessionRule(next, for: session.id, in: preferences)) }
        }
      )) {
        Text("Inherit").tag(NotificationScopeMode?.none)
        ForEach(NotificationScopeMode.allCases, id: \.self) { mode in
          Text(verbatim: mode.shortTitle).tag(NotificationScopeMode?.some(mode))
        }
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: session.title)
            .font(.hanken(.body))
            .foregroundStyle(Palette.ink)
            .lineLimit(1)
          Text(verbatim: session.agent)
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
        }
      }
      .disabled(isSaving || !host.store.connection.isLive)

      Button {
        Task { await save(NotificationRulesEditor.togglingNotifyOnceDone(for: session.id, in: preferences)) }
      } label: {
        Label(
          armed ? "Armed: Ping once when done" : "Ping once when done",
          systemImage: armed ? "bell.badge.fill" : "bell.badge"
        )
        .font(.hanken(.caption, weight: .semibold))
        .foregroundStyle(armed ? Palette.edgeWorking : Palette.inkSecondary)
      }
      .buttonStyle(.plain)
      .disabled(isSaving || !host.store.connection.isLive)
    }
  }

  private func orphanSessionRow(_ sessionId: String) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: sessionId)
          .font(.mono(.footnote))
          .foregroundStyle(Palette.inkSecondary)
          .lineLimit(1)
          .truncationMode(.middle)
        if let mode = NotificationRulesEditor.explicitSessionRule(for: sessionId, in: preferences) {
          Text(verbatim: mode.title)
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
        }
      }
      Spacer()
      Button("Reset") {
        Task { await save(NotificationRulesEditor.settingSessionRule(nil, for: sessionId, in: preferences)) }
      }
      .disabled(isSaving || !host.store.connection.isLive)
    }
  }

  var worktreeRulesSection: some View {
    let knownWorktrees = (host.store.repoCatalog?.repos ?? []).flatMap { repo in
      (repo.worktrees ?? []).map { NotificationPreferences.normalizedRepoPath($0.path) }
    }
    let allWorktrees = Array(Set(knownWorktrees + Array(preferences.worktreeRules.keys))).sorted()
    return Group {
      if !allWorktrees.isEmpty {
        Section {
          ForEach(allWorktrees, id: \.self) { path in
            scopePathPickerRow(
              path: path,
              current: NotificationRulesEditor.explicitWorktreeRule(for: path, in: preferences)
            ) { next in
              Task { await save(NotificationRulesEditor.settingWorktreeRule(next, for: path, in: preferences)) }
            }
          }
        } header: {
          Text("Worktree Rules")
        }
        .listRowBackground(Palette.card)
      }
    }
  }

  var repoRulesSection: some View {
    let knownRepos = (host.store.repoCatalog?.repos ?? []).map {
      NotificationPreferences.normalizedRepoPath($0.id)
    }
    let allRepos = Array(Set(knownRepos + preferences.mutedRepoPaths + Array(preferences.repoRules.keys))).sorted()
    return Section {
      if allRepos.isEmpty {
        Text("No repositories reported by this Mac yet.")
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.inkSecondary)
      }
      ForEach(allRepos, id: \.self) { path in
        scopePathPickerRow(
          path: path,
          current: NotificationRulesEditor.explicitRepoRule(for: path, in: preferences)
        ) { next in
          Task { await save(NotificationRulesEditor.settingRepoRule(next, for: path, in: preferences)) }
        }
      }
    } header: {
      Text("Repository Rules")
    }
    .listRowBackground(Palette.card)
  }

  private func scopePathPickerRow(
    path: String,
    current: NotificationScopeMode?,
    onChange: @escaping @MainActor (NotificationScopeMode?) -> Void
  ) -> some View {
    Picker(selection: Binding(get: { current }, set: onChange)) {
      Text("Inherit").tag(NotificationScopeMode?.none)
      ForEach(NotificationScopeMode.allCases, id: \.self) { mode in
        Text(verbatim: mode.shortTitle).tag(NotificationScopeMode?.some(mode))
      }
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: NotificationRulesEditor.repoDisplayName(path))
          .font(.hanken(.body))
          .foregroundStyle(Palette.ink)
          .lineLimit(1)
        Text(verbatim: path)
          .font(.mono(.caption))
          .foregroundStyle(Palette.inkSecondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
    }
    .disabled(isSaving || !host.store.connection.isLive)
  }
}
