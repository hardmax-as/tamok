import SwiftUI
import TamokClient

/// Opens the app's page in the App Store.
struct AppUpdateButton: View {
  @Environment(\.openURL) private var openURL

  var body: some View {
    Button("Update") {
      if let page = AppUpdateClient.storePage {
        openURL(page)
      }
    }
    .accessibilityLabel("Update Tamok")
    .accessibilityHint("Opens the App Store")
  }
}

/// The inbox's line about the app's own version. A new version is one quiet line with Update and a close button; a
/// required one says what is blocked and stays. The inbox shows it only when no machine has a connection problem.
struct AppUpdateLine: View {
  let notice: AppUpdateNotice
  let dismiss: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    // At the accessibility sizes the buttons go below the text, which needs the whole width.
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
    layout {
      text
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 4) {
        AppUpdateButton()
          .buttonStyle(.chip)
          .accessibilityIdentifier("app-update-open")
        if notice.requiredVersion == nil {
          Button(action: dismiss) {
            Image(systemName: "xmark")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(Palette.inkSecondary)
              .frame(width: 44, height: 44)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Hide this update")
          .accessibilityIdentifier("app-update-dismiss")
        }
      }
    }
    .padding(.leading, 12)
    .padding(.trailing, notice.requiredVersion == nil && !typeSize.isAccessibilitySize ? 0 : 12)
    .padding(.vertical, notice.requiredVersion == nil && !typeSize.isAccessibilitySize ? 0 : 9)
    .glassSurface(radius: 18, edge: notice.requiredVersion == nil ? nil : Palette.edgeNeedsYou)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("app-update-line")
  }

  @ViewBuilder private var text: some View {
    switch notice {
    case let .available(version):
      Text(verbatim: "Tamok \(version) is available")
        .font(.hanken(.footnote, weight: .medium))
        .foregroundStyle(Palette.ink)
    case let .required(version):
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: "Tamok \(version) is required")
          .font(.hanken(.footnote, weight: .semibold))
          .foregroundStyle(Palette.ink)
        Text("Update to send, approve and start agents. You can still read everything and stop an agent.")
          .font(.hanken(.caption))
          .foregroundStyle(Palette.inkSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityElement(children: .combine)
    }
  }
}

/// Stands where the user would write (the composer, the commit box, the start sheet) while an update is required:
/// why, Update, and Stop while the agent works.
struct UpdateRequiredBar: View {
  let version: AppVersion
  var stop: (() -> Void)?
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
    layout {
      VStack(alignment: .leading, spacing: 2) {
        Text("Update Tamok to continue")
          .font(.hanken(.subheadline, weight: .semibold))
          .foregroundStyle(Palette.ink)
        Text(verbatim: "Version \(version) is required to send from this phone. Reading still works.")
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.inkSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityElement(children: .combine)
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 4) {
        if let stop {
          Button(action: stop) {
            ComposerRoundGlyph(symbol: "stop.fill", fill: Palette.failed)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Stop the agent")
          .accessibilityIdentifier("composer-stop")
        }
        AppUpdateButton()
          .buttonStyle(.chip)
          .accessibilityIdentifier("update-required-open")
      }
    }
    .padding(12)
    .glassSurface(radius: 18, edge: Palette.edgeNeedsYou)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("update-required")
  }
}

/// Settings → About → Check for updates.
struct AppUpdateSettingsRow: View {
  static let explanation = "Asks Apple for the newest version and tamok.dev for the oldest one that still works, at "
    + "most once a day. Sends nothing about you, your sessions or your machines."

  @Bindable var updates: AppUpdates

  var body: some View {
    Toggle(isOn: $updates.checksEnabled) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Check for updates")
        Text(Self.explanation)
          .font(.hanken(.footnote))
          .foregroundStyle(.secondary)
      }
    }
    .accessibilityIdentifier("settings-update-checks")
  }
}
