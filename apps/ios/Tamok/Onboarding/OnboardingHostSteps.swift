import SwiftUI
import TamokClient
import TamokProtocol
import UIKit

/// 4. Notifications: iOS permission first, then the Mac's settings (preview text, done, usage limits).
struct NotificationsStep: View {
  let push: PushCoordinator
  @State private var settings: HostSettingsModel
  @Environment(\.openURL) private var openURL

  init(store: HostStore, client: (any HostClient)?, push: PushCoordinator) {
    self.push = push
    _settings = State(initialValue: HostSettingsModel(store: store, client: client))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      StepTitle(
        title: "Notifications",
        message: "Tamok tells you when an agent needs you. The visible text says only which agent and which Mac."
      )
      permission
      VStack(alignment: .leading, spacing: 14) {
        Text("On your Mac")
          .font(.hanken(.subheadline, weight: .semibold))
          .foregroundStyle(Palette.inkSecondary)
        if settings.settings == nil {
          LoadingLine(text: "Reading the Mac's settings…")
        } else {
          HostNotificationToggles(model: settings)
          RestartNotice(model: settings)
        }
        ErrorLine(model: settings)
      }
      .padding(16)
      .cardBackground()
    }
    .task(id: settings.store.connection.isLive) {
      if settings.store.connection.isLive, settings.settings == nil {
        await settings.load()
      }
    }
  }

  private var permission: some View {
    HStack(spacing: 12) {
      Image(systemName: "bell.badge.fill")
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(Palette.onInk)
        .frame(width: 40, height: 40)
        .background(Palette.ink, in: .circle)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text("On this iPhone")
          .font(.hanken(.subheadline, weight: .semibold))
          .foregroundStyle(Palette.ink)
        Text(verbatim: NotificationSettingsSection.status(push.authorization))
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("notifications-status")
      }
      Spacer()
      switch push.authorization {
      case .unknown:
        ProgressView().controlSize(.small)
      case .notDetermined:
        Button("Allow") { Task { await push.requestAuthorization() } }
          .buttonStyle(.chip)
          .accessibilityIdentifier("notifications-allow")
      case .denied:
        Button("Settings") {
          if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
            openURL(url)
          }
        }
        .buttonStyle(.chip)
      case .allowed:
        Image(systemName: "checkmark.circle.fill")
          .foregroundStyle(Palette.working)
          .accessibilityLabel("Allowed")
      }
    }
    .padding(16)
    .cardBackground()
  }
}

/// 5. Your tools: what the paired Mac has (Tailscale, the GitHub CLI, OpenCode), then each agent's hooks and
/// terminal, connected or with one line on what to do; Njunis as an optional toggle. The host only looks.
struct ToolsStep: View {
  @State private var settings: HostSettingsModel

  init(store: HostStore, client: (any HostClient)?) {
    _settings = State(initialValue: HostSettingsModel(store: store, client: client))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      StepTitle(
        title: "Your tools",
        message: "What tamok-host found on \(settings.settings?.hostName ?? "your Mac"). With hooks, prompts reach "
          + "the phone at once."
      )
      if let tools = settings.settings?.tools {
        let agents = tools.filter { $0.kind != .integration }
        if let machine = settings.settings?.machine, !machine.isEmpty {
          ToolGroup(title: "This Mac", tools: machine, model: settings)
          ToolGroup(title: "Agents and terminals", tools: agents, model: settings)
        } else {
          ToolList(tools: agents, model: settings)
        }
        let optional = tools.filter { $0.kind == .integration }
        if !optional.isEmpty {
          ToolGroup(title: "Optional", tools: optional, model: settings)
        }
        RestartNotice(model: settings)
      } else {
        LoadingLine(text: "Looking at your Mac…")
      }
      ErrorLine(model: settings)
    }
    .task(id: settings.store.connection.isLive) {
      if settings.store.connection.isLive, settings.settings == nil {
        await settings.load()
      }
    }
    .sheet(item: $settings.shownPlan) { plan in
      HookPlanSheet(model: settings, plan: plan)
    }
  }
}

/// A titled card of tool rows.
struct ToolGroup: View {
  let title: String
  let tools: [DetectedTool]
  let model: HostSettingsModel

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(verbatim: title)
        .font(.hanken(.subheadline, weight: .semibold))
        .foregroundStyle(Palette.inkSecondary)
        .accessibilityAddTraits(.isHeader)
      ToolList(tools: tools, model: model)
    }
  }
}

/// Tool rows on one card, divided by hairlines.
struct ToolList: View {
  let tools: [DetectedTool]
  let model: HostSettingsModel

  var body: some View {
    VStack(spacing: 0) {
      ForEach(Array(tools.enumerated()), id: \.element.id) { index, tool in
        if index > 0 {
          Palette.hairline.frame(height: 1)
        }
        ToolRow(tool: tool, model: model)
          .padding(.vertical, 12)
      }
    }
    .padding(.horizontal, 16)
    .cardBackground()
  }
}

/// 6. The Today card's page, then Done.
struct TodayStep: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      StepTitle(
        title: "Your Today card",
        message: "Choose the page shown when you expand Today in the inbox."
      )
      TodayPageChoice()
    }
  }
}

struct LoadingLine: View {
  let text: String

  var body: some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.small)
      Text(verbatim: text)
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.inkSecondary)
    }
  }
}

/// The settings model's last error, dismissible.
struct ErrorLine: View {
  let model: HostSettingsModel

  var body: some View {
    if let error = model.error {
      Text(verbatim: error)
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.failed)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("settings-error")
        .onTapGesture { model.dismissError() }
    }
  }
}
