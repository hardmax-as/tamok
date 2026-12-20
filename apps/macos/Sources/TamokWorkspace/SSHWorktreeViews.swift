import SwiftUI

/// Sidebar section listing configured direct SSH repositories and their discovered remote worktrees.
/// Clicking any worktree launches an interactive `ssh -t` session inside a local Tamok Rosta tab.
struct SSHWorktreesSidebarSection: View {
  let workspace: Workspace
  var searchQuery = SidebarSearchQuery("")
  @State private var expanded: Set<UUID> = []
  @State private var showingAddSheet = false
  @State private var store = SSHWorktreeStore.shared

  private var visibleTargets: [SSHWorktreeTarget] {
    guard !searchQuery.isEmpty else { return store.targets }
    return store.targets.filter { target in
      if searchQuery.matches(fields: [target.displayTitle, target.host, target.remotePath]) {
        return true
      }
      return (store.worktreesByTarget[target.id] ?? []).contains {
        searchQuery.matches(fields: [$0.displayName, $0.path])
      }
    }
  }

  var body: some View {
    if !visibleTargets.isEmpty || searchQuery.isEmpty {
      Section {
        ForEach(visibleTargets) { target in
          targetRow(target)
        }
      } header: {
        HStack(spacing: 6) {
          Text("SSH Worktrees")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          Spacer(minLength: 4)
          Button {
            showingAddSheet = true
          } label: {
            Image(systemName: "plus")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .help("Add SSH Repository…")
          .accessibilityLabel("Add SSH Repository")
          .accessibilityIdentifier("sidebar.ssh.add")
        }
      }
      .sheet(isPresented: $showingAddSheet) {
        AddSSHWorktreeSheet(
          configuredHosts: store.loadConfiguredSSHHosts(),
          onCancel: { showingAddSheet = false },
          onAdd: { target in
            try store.add(target)
            expanded.insert(target.id)
            showingAddSheet = false
            Task { await store.refresh(target: target) }
          }
        )
      }
    }
  }

  @ViewBuilder
  private func targetRow(_ target: SSHWorktreeTarget) -> some View {
    let isExpanded = !searchQuery.isEmpty || expanded.contains(target.id)
    let isLoading = store.loadingTargets.contains(target.id)
    VStack(alignment: .leading, spacing: 2) {
      targetHeader(target, isExpanded: isExpanded, isLoading: isLoading)
      if isExpanded {
        targetChildren(target, isLoading: isLoading)
      }
    }
    .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6))
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
    .selectionDisabled()
  }

  private func targetHeader(_ target: SSHWorktreeTarget, isExpanded: Bool, isLoading: Bool) -> some View {
    HStack(spacing: 6) {
      Button {
        toggleExpanded(target)
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "server.rack")
            .font(.caption)
            .foregroundStyle(.secondary)
          Text(verbatim: target.displayTitle)
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .truncationMode(.middle)
          Spacer(minLength: 4)
          if isLoading {
            ProgressView().controlSize(.mini)
          } else {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.tertiary)
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 4)
    .contextMenu {
      Button("Refresh Worktrees") { Task { await store.refresh(target: target) } }
      Button("Open SSH Shell Here") { openSSH(target: target, path: target.remotePath) }
      Divider()
      Button("Remove SSH Repo", role: .destructive) { store.remove(id: target.id) }
    }
  }

  @ViewBuilder
  private func targetChildren(_ target: SSHWorktreeTarget, isLoading: Bool) -> some View {
    let worktrees = store.worktreesByTarget[target.id] ?? []
    if let error = store.errorsByTarget[target.id] {
      Text(verbatim: error)
        .font(.caption2)
        .foregroundStyle(.red)
        .padding(.leading, 22)
        .padding(.vertical, 2)
    } else if worktrees.isEmpty, !isLoading {
      Button {
        openSSH(target: target, path: target.remotePath)
      } label: {
        Label("Open \(target.remotePath)", systemImage: "terminal")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      .padding(.leading, 22)
      .padding(.vertical, 3)
    } else {
      ForEach(worktrees) { worktree in
        Button {
          openSSH(target: target, path: worktree.path)
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch")
              .font(.caption2)
              .foregroundStyle(.secondary)
            Text(verbatim: worktree.displayName)
              .font(.callout)
              .lineLimit(1)
              .truncationMode(.middle)
            Spacer(minLength: 4)
          }
          .padding(.leading, 22)
          .padding(.trailing, 6)
          .padding(.vertical, 3)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open SSH terminal in \(target.host):\(worktree.path)")
      }
    }
  }

  private func toggleExpanded(_ target: SSHWorktreeTarget) {
    if expanded.contains(target.id) {
      expanded.remove(target.id)
    } else {
      expanded.insert(target.id)
      if store.worktreesByTarget[target.id] == nil {
        Task { await store.refresh(target: target) }
      }
    }
  }

  private func openSSH(target: SSHWorktreeTarget, path: String) {
    guard let script = try? SSHWorktreeCommand.interactiveShellScript(target: target, worktreePath: path) else {
      return
    }
    workspace.newTerminal(script: script)
  }
}

private struct AddSSHWorktreeSheet: View {
  let configuredHosts: [String]
  let onCancel: () -> Void
  let onAdd: (SSHWorktreeTarget) throws -> Void

  @State private var host = ""
  @State private var remotePath = ""
  @State private var label = ""
  @State private var portText = ""
  @State private var errorMessage: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Add SSH Repository")
        .font(.headline)
      Text("Uses your system ~/.ssh/config and ssh-agent. Tamok stores no passwords or keys.")
        .font(.caption)
        .foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text("SSH Host").font(.caption).foregroundStyle(.secondary)
          Spacer()
          if !configuredHosts.isEmpty {
            AnchoredMenuButton(
              title: "SSH Config Hosts",
              entries: {
                configuredHosts.map { alias in
                  .action(title: alias, checked: host == alias) { host = alias }
                }
              },
              label: {
                HStack(spacing: 3) {
                  Text("From ~/.ssh/config")
                  Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
              }
            )
            .fixedSize()
          }
        }
        TextField("devbox or user@100.64.0.10", text: $host)
          .textFieldStyle(.roundedBorder)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text("Remote Repository Path").font(.caption).foregroundStyle(.secondary)
        TextField("~/src/my-repo", text: $remotePath)
          .textFieldStyle(.roundedBorder)
      }
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 4) {
          Text("Label (Optional)").font(.caption).foregroundStyle(.secondary)
          TextField("Build Box", text: $label)
            .textFieldStyle(.roundedBorder)
        }
        VStack(alignment: .leading, spacing: 4) {
          Text("Port (Optional)").font(.caption).foregroundStyle(.secondary)
          TextField("22", text: $portText)
            .textFieldStyle(.roundedBorder)
            .frame(width: 72)
        }
      }
      if let errorMessage {
        Text(verbatim: errorMessage).font(.caption).foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
        Button("Add SSH Repo") { submit() }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty
            || remotePath.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    }
    .padding(18)
    .frame(width: 400)
  }

  private func submit() {
    let trimmedPort = portText.trimmingCharacters(in: .whitespaces)
    let port: Int?
    if trimmedPort.isEmpty {
      port = nil
    } else if let parsed = Int(trimmedPort), SSHWorktreeCommand.isValidPort(parsed) {
      port = parsed
    } else {
      errorMessage = SSHWorktreeError.invalidPort.localizedDescription
      return
    }
    let target = SSHWorktreeTarget(
      host: host.trimmingCharacters(in: .whitespaces),
      remotePath: remotePath.trimmingCharacters(in: .whitespaces),
      label: label.trimmingCharacters(in: .whitespaces).isEmpty ? nil : label.trimmingCharacters(in: .whitespaces),
      port: port
    )
    do {
      try onAdd(target)
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}
