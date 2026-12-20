import SwiftUI
import TamokClient
import TamokProtocol

/// One host setting as a toggle (TAM-50). Saved on the Mac at once; shows progress while it is saved.
struct HostSettingToggle: View {
  let model: HostSettingsModel
  let key: String
  let title: String
  var subtitle: String?

  var body: some View {
    let value = model.settings?.bool(key) ?? false
    Toggle(isOn: Binding(get: { value }, set: { on in Task { await model.set(key, on) } })) {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(verbatim: title)
            .font(.hanken(.body))
            .foregroundStyle(Palette.ink)
          if model.saving.contains(key) {
            ProgressView().controlSize(.mini)
          }
        }
        if let subtitle {
          Text(verbatim: subtitle)
            .font(.hanken(.footnote))
            .foregroundStyle(Palette.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .disabled(model.settings == nil || model.saving.contains(key))
    .accessibilityIdentifier("setting-\(key)")
  }
}

/// The four notification settings on the Mac, in the order the onboarding explains them.
struct HostNotificationToggles: View {
  let model: HostSettingsModel

  var body: some View {
    HostSettingToggle(
      model: model, key: HostSettingKey.pushEnabled, title: "Notifications from this Mac",
      subtitle: "The Mac sends them through Apple. Off by default."
    )
    HostSettingToggle(
      model: model, key: HostSettingKey.pushPreview, title: "Preview text",
      subtitle: "End-to-end encrypted to this phone: Apple sees only ciphertext."
    )
    HostSettingToggle(
      model: model, key: HostSettingKey.pushDone, title: "When an agent is done",
      subtitle: "After at least 10 seconds of work."
    )
    if model.settings?.pushCI != nil {
      HostSettingToggle(
        model: model, key: HostSettingKey.pushCI, title: "CI failures and recoveries",
        subtitle: "When a pull request's checks fail or pass again."
      )
    }
    HostSettingToggle(
      model: model, key: HostSettingKey.pushLimits, title: "Usage limits",
      subtitle: "At 80 % and 95 % of a Claude Code or Codex window, and when it resets."
    )
    if let settings = model.settings, settings.pushRelay != nil {
      HostSettingToggle(
        model: model, key: HostSettingKey.pushRelay, title: "Through the Tamok push relay",
        subtitle: Self.relaySubtitle(settings)
      )
    }
  }

  /// docs/PUSH-RELAY.md, "Setup screen wording".
  static func relaySubtitle(_ settings: HostSettings) -> String {
    let why = settings.pushDirectAvailable == false
      ? "This Mac has no Apple push key, so its notifications need the relay. "
      : "For a Mac without Apple's push key. "
    return why + "Hardmax AS runs the relay on Cloudflare. It gets this iPhone's push token and a generic alert "
      + "such as \"Claude needs you\"; the message itself stays end-to-end encrypted to this iPhone. It does not "
      + "store or log message content, your IP address or anything about your sessions."
  }
}

/// One detected tool: "● Connected", or a one-line install, start or opt-in hint; hooks get Install, Njunis a
/// toggle.
struct ToolRow: View {
  let tool: DetectedTool
  let model: HostSettingsModel

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text(verbatim: tool.name)
          .font(.hanken(.body, weight: .semibold))
          .foregroundStyle(Palette.ink)
        status
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      action
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tool-\(tool.id)")
  }

  @ViewBuilder private var status: some View {
    if tool.state == .connected {
      Label {
        Text("Connected")
      } icon: {
        Circle().fill(Palette.edgeWorking).frame(width: 8, height: 8)
      }
      .labelStyle(.titleAndIcon)
      .font(.hanken(.footnote, weight: .semibold))
      .foregroundStyle(Palette.working)
      .accessibilityIdentifier("tool-\(tool.id)-connected")
    } else if tool.id == "njunis", tool.state == .notInstalled {
      // The quiet line: nothing to install from here.
      Text(verbatim: tool.hint ?? "See what your agents earn.")
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.inkTertiary)
    } else if let hint = tool.hint {
      Text(verbatim: hint)
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.inkSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("tool-\(tool.id)-hint")
    }
  }

  @ViewBuilder private var action: some View {
    switch (tool.kind, tool.state) {
    case (.agentHooks, .available), (.agentHooks, .needsUpdate):
      Button(tool.state == .needsUpdate ? "Update" : "Install") {
        Task { await model.plan(.install) }
      }
      .buttonStyle(.chip)
      .disabled(model.isPlanning || !model.canUse)
      .accessibilityIdentifier("tool-\(tool.id)-install")
    case (.integration, .off), (.integration, .connected), (.integration, .available):
      Toggle("Njunis earnings", isOn: Binding(
        get: { model.settings?.njunisEnabled ?? false },
        set: { on in Task { await model.set(HostSettingKey.njunisEnabled, on) } }
      ))
      .labelsHidden()
      .disabled(model.saving.contains(HostSettingKey.njunisEnabled))
      .accessibilityIdentifier("setting-\(HostSettingKey.njunisEnabled)")
    default:
      EmptyView()
    }
  }
}

/// "Takes effect after restart", with a restart of tamok-host's own service when the host can do it.
struct RestartNotice: View {
  let model: HostSettingsModel

  var body: some View {
    if let pending = model.settings?.restartPending, !pending.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        Text(verbatim: "Takes effect after restart: " + pending.map(HostSettingsModel.title).joined(separator: ", "))
          .font(.hanken(.footnote, weight: .semibold))
          .foregroundStyle(Palette.ink)
          .fixedSize(horizontal: false, vertical: true)
        if model.settings?.canRestart == true {
          Button {
            Task { await model.restartHost() }
          } label: {
            HStack(spacing: 8) {
              Text("Restart tamok-host")
              if model.isRestarting {
                ProgressView().controlSize(.small)
              }
            }
          }
          .buttonStyle(.chip)
          .disabled(model.isRestarting)
          .accessibilityIdentifier("restart-host")
          Text("Only Tamok's own service restarts. Your agents keep running.")
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
        } else {
          Text("Restart tamok-host on the Mac to apply it.")
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("restart-notice")
    }
  }
}

/// The hook dry run: every file that would change and how, then the second tap.
struct HookPlanSheet: View {
  let model: HostSettingsModel
  let plan: HookPlan
  @Environment(\.dismiss) private var dismiss

  private var installs: Bool {
    plan.action == .install
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text(installs ? "These files on your Mac will change:" : "Tamok's hooks will be removed from:")
            .font(.hanken(.callout))
            .foregroundStyle(Palette.inkSecondary)
          ForEach(plan.files, id: \.agent) { file in
            fileCard(file)
          }
          Text(
            """
            Other tools' hooks stay as they are, and each changed file is copied to a backup first. \
            Codex asks once in /hooks before new hooks run.
            """
          )
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.inkSecondary)
          .fixedSize(horizontal: false, vertical: true)
          Button {
            Task {
              await model.applyPlan()
              dismiss()
            }
          } label: {
            HStack(spacing: 10) {
              Text(installs ? "Install hooks" : "Remove hooks")
              if model.isApplying {
                ProgressView().tint(Palette.onInk)
              }
            }
          }
          .buttonStyle(.pill(installs ? .primary : .destructive))
          .disabled(!plan.changesAnything || model.isApplying)
          .accessibilityIdentifier("hook-plan-confirm")
        }
        .padding(20)
      }
      .pageBackground()
      .navigationTitle(installs ? "Install hooks?" : "Remove hooks?")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
            .accessibilityIdentifier("hook-plan-cancel")
        }
      }
    }
    .accessibilityIdentifier("hook-plan-sheet")
  }

  private func fileCard(_ file: HookFileChange) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(verbatim: file.agent == "claude" ? "Claude Code" : "Codex")
          .font(.hanken(.subheadline, weight: .bold))
          .foregroundStyle(Palette.ink)
        Spacer()
        Text(verbatim: Self.changeTitle(file.change))
          .font(.hanken(.caption, weight: .semibold))
          .foregroundStyle(file.change == .unchanged ? Palette.inkTertiary : Palette.ink)
      }
      Text(verbatim: file.path)
        .font(.mono(.footnote))
        .foregroundStyle(Palette.ink)
      let events = file.eventsAdded.map { "+ " + $0 } + file.eventsRemoved.map { "− " + $0 }
      if !events.isEmpty {
        Text(verbatim: events.joined(separator: "\n"))
          .font(.mono(.caption))
          .foregroundStyle(Palette.inkSecondary)
      }
      if let backup = file.backupPath {
        Text(verbatim: "Backup: " + backup)
          .font(.mono(.caption2))
          .foregroundStyle(Palette.inkTertiary)
          .lineLimit(2)
          .truncationMode(.middle)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .cardBackground(radius: 14, border: Palette.hairline)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("hook-plan-file-\(file.agent)")
  }

  static func changeTitle(_ change: HookFileChange.Change) -> String {
    switch change {
    case .create: "New file"
    case .modify: "Changed"
    case .unchanged: "No change"
    }
  }
}

/// The Today card's default page: Today or Earnings (`TodayCard` remembers it).
struct TodayPageChoice: View {
  @AppStorage("todayCardPage") private var storedPage = TodayPage.today

  var body: some View {
    VStack(spacing: 10) {
      ForEach(TodayPage.allCases) { page in
        SelectableCard(isSelected: storedPage == page, action: { storedPage = page }, label: {
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: page.title)
              .font(.hanken(.body, weight: .semibold))
            Text(verbatim: Self.detail(page))
              .font(.hanken(.footnote))
              .foregroundStyle(Palette.inkSecondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        })
        .accessibilityIdentifier("today-page-\(page.rawValue)")
      }
    }
  }

  static func detail(_ page: TodayPage) -> String {
    switch page {
    case .today: "Agent time, sessions and how often they needed you."
    case .earnings: "What your agents earned, from Njunis. Shows Today until Njunis answers."
    }
  }
}
