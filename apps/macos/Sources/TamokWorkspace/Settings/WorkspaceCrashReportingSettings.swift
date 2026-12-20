import SwiftUI

/// Settings toggle for opt-in crash reporting in Tamok Workspace (TAM-257): off until the user turns it on.
struct WorkspaceCrashReportingSettings: View {
  static let explanation = "Off by default. When enabled, sends scrubbed crash reports to Hardmax AS’s EU Sentry "
    + "instance. Never includes prompts, transcripts, diffs, or terminal output."

  let isConfigured: Bool
  let defaults: UserDefaults
  let isFixtures: Bool
  let isDisposable: Bool
  @State private var enabled: Bool

  init(
    isConfigured: Bool = WorkspaceCrashReporting.isConfigured,
    defaults: UserDefaults = .standard,
    isFixtures: Bool = false,
    isDisposable: Bool = false
  ) {
    self.isConfigured = isConfigured
    self.defaults = defaults
    self.isFixtures = isFixtures
    self.isDisposable = isDisposable
    _enabled = State(initialValue: WorkspaceCrashReporting.isPreferenceEnabled(defaults: defaults))
  }

  var body: some View {
    if isConfigured {
      Toggle(isOn: Binding(
        get: { enabled },
        set: { value in
          enabled = value
          WorkspaceCrashReporting.setEnabled(
            value, defaults: defaults, isFixtures: isFixtures, isDisposable: isDisposable
          )
        }
      )) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Crash reports")
          Text(Self.explanation)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .accessibilityIdentifier("workspace.crashReports")
      .help(Self.explanation)
    } else {
      Text("Crash reports are unavailable in local builds.")
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("workspace.crashReports.unavailable")
    }
  }
}
