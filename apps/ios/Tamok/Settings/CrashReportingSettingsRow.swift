import SwiftUI

/// Settings row for opt-in crash reporting (TAM-257): off until the user turns it on.
/// Shows an interactive toggle only when a Sentry DSN is compiled in; local/self-built builds stay offline.
struct CrashReportingSettingsRow: View {
  static let explanation = "Off by default. When enabled, sends scrubbed crash reports to Hardmax AS’s EU Sentry "
    + "instance. Never includes prompts, transcripts, diffs, or terminal output."

  let isConfigured: Bool
  let defaults: UserDefaults
  @State private var enabled: Bool

  init(isConfigured: Bool = CrashReporting.isConfigured, defaults: UserDefaults = .standard) {
    self.isConfigured = isConfigured
    self.defaults = defaults
    _enabled = State(initialValue: CrashReporting.isPreferenceEnabled(defaults: defaults))
  }

  var body: some View {
    if isConfigured {
      Toggle(isOn: Binding(
        get: { enabled },
        set: { value in
          enabled = value
          CrashReporting.setEnabled(value, defaults: defaults)
        }
      )) {
        VStack(alignment: .leading, spacing: 4) {
          Text("Crash reports")
          Text(Self.explanation)
            .font(.hanken(.footnote))
            .foregroundStyle(.secondary)
        }
      }
      .accessibilityIdentifier("settings-crash-reports")
    } else {
      LabeledContent("Crash reports", value: "Unavailable in local builds")
        .accessibilityIdentifier("settings-crash-reports-unavailable")
    }
  }
}
