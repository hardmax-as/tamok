import AppKit
import SwiftUI
import TamokProtocol

/// Account switcher section embedded in the Usage Limits popover: shows per-account usage before you pick one.
struct AgentAccountSwitcherSection: View {
  let accountStore: AgentAccountStore
  let now: Date
  let onRefreshNeeded: () -> Void

  @State private var quotas: [AgentAccountQuota] = []
  @State private var adding = false
  @State private var newProvider: AgentAccountProvider = .claude
  @State private var newName = ""
  @State private var newDirectory = ""
  @State private var validationError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Accounts").font(.subheadline.weight(.semibold))
        Spacer()
        Button(adding ? "Cancel" : "Add Account") {
          adding.toggle()
          validationError = nil
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .accessibilityIdentifier("statusBar.accounts.addToggle")
      }
      if adding {
        addAccountForm
      }
      ForEach(AgentAccountProvider.allCases) { provider in
        let custom = accountStore.profiles(for: provider)
        if !custom.isEmpty {
          providerAccountGroup(provider, customProfiles: custom)
        }
      }
      if accountStore.profiles.isEmpty, !adding {
        Text("Using default accounts. Add a profile folder to switch accounts and compare quotas before launching.")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
    .padding(10)
    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
    .task(id: accountStore.profiles) {
      quotas = await AgentAccountUsageReader.readAll(profiles: accountStore.profiles, now: now)
    }
  }

  private func providerAccountGroup(
    _ provider: AgentAccountProvider,
    customProfiles: [AgentAccountProfile]
  ) -> some View {
    let selected = accountStore.selectedProfile(for: provider)
    return VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: provider.displayName)
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
      accountRow(
        provider: provider,
        profile: nil,
        name: "Default",
        subtitle: provider.defaultDirectoryHint,
        selected: selected == nil
      )
      ForEach(customProfiles) { profile in
        accountRow(
          provider: provider,
          profile: profile,
          name: profile.name,
          subtitle: profile.configDirectory,
          selected: selected?.id == profile.id
        )
      }
    }
  }

  private func accountRow(
    provider: AgentAccountProvider,
    profile: AgentAccountProfile?,
    name: String,
    subtitle: String,
    selected: Bool
  ) -> some View {
    let quota = quotas.first { $0.provider == provider && $0.profile?.id == profile?.id }
    let peak = quota?.peakPercent(at: now)
    return HStack(spacing: 6) {
      Button {
        accountStore.select(profile, for: provider)
      } label: {
        HStack(spacing: 6) {
          Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
          VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: name).font(.caption.weight(selected ? .semibold : .regular))
            Text(verbatim: subtitle)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
          Spacer(minLength: 4)
          if let peak {
            Text("\(Int(peak.rounded()))%")
              .font(.caption2.monospacedDigit().weight(.semibold))
              .foregroundStyle(peak >= 90 ? .red : (peak >= 75 ? .orange : .secondary))
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if let profile {
        Button {
          accountStore.remove(id: profile.id)
        } label: {
          Image(systemName: "trash")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Remove \(profile.name)")
      }
    }
  }

  private var addAccountForm: some View {
    VStack(alignment: .leading, spacing: 6) {
      Picker("Provider", selection: $newProvider) {
        ForEach(AgentAccountProvider.allCases) { provider in
          Text(verbatim: provider.displayName).tag(provider)
        }
      }
      .pickerStyle(.segmented)
      .controlSize(.small)
      TextField("Account name (e.g. Work)", text: $newName)
        .textFieldStyle(.roundedBorder)
        .controlSize(.small)
      HStack(spacing: 6) {
        TextField("Config folder (\(newProvider.environmentVariable))", text: $newDirectory)
          .textFieldStyle(.roundedBorder)
          .controlSize(.small)
        Button("Choose…") { pickFolder() }
          .controlSize(.small)
      }
      if let validationError {
        Text(verbatim: validationError).font(.caption2).foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("Save Account") { saveNewAccount() }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || newDirectory.isEmpty)
      }
    }
    .padding(8)
    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
  }

  private func pickFolder() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.showsHiddenFiles = true
    if panel.runModal() == .OK, let url = panel.url {
      newDirectory = url.path
    }
  }

  private func saveNewAccount() {
    guard accountStore.add(provider: newProvider, name: newName, configDirectory: newDirectory) != nil else {
      validationError = "Enter a valid name and an absolute directory path."
      return
    }
    newName = ""
    newDirectory = ""
    validationError = nil
    adding = false
    onRefreshNeeded()
  }
}
