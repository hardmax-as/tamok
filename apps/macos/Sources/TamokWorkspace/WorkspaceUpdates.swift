import Foundation
import Observation
import Sparkle
import SwiftUI

/// Sparkle owns the update preferences and presents release notes when the user opens an update.
@Observable
final class WorkspaceUpdates {
  /// Created at launch, so scheduled checks start with the app.
  static let shared = WorkspaceUpdates(info: Bundle.main.infoDictionary ?? [:])

  /// A feed Sparkle can download (http or https; Sparkle refuses other schemes) and a 32-byte Ed25519 public key.
  nonisolated static func isConfigured(_ info: [String: Any]) -> Bool {
    guard let feed = (info["SUFeedURL"] as? String).flatMap(URL.init(string:)), feed.host() != nil,
          ["https", "http"].contains(feed.scheme?.lowercased() ?? ""),
          let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32
    else { return false }
    return true
  }

  let notice = WorkspaceUpdateNotice()
  private let controller: SPUStandardUpdaterController

  init?(info: [String: Any]) {
    guard Self.isConfigured(info) else { return nil }
    controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: notice)
    controller.updater.sendsSystemProfile = false
    controller.startUpdater()
  }

  /// Default on through `SUEnableAutomaticChecks` in the build's Info.plist; Sparkle keeps the choice in defaults.
  var checksAutomatically: Bool {
    get {
      access(keyPath: \.checksAutomatically)
      return controller.updater.automaticallyChecksForUpdates
    }
    set {
      withMutation(keyPath: \.checksAutomatically) { controller.updater.automaticallyChecksForUpdates = newValue }
    }
  }

  /// Default off through `SUAutomaticallyUpdate`.
  var downloadsAutomatically: Bool {
    get {
      access(keyPath: \.downloadsAutomatically)
      return controller.updater.automaticallyDownloadsUpdates
    }
    set {
      withMutation(keyPath: \.downloadsAutomatically) { controller.updater.automaticallyDownloadsUpdates = newValue }
    }
  }

  func checkForUpdates() {
    controller.checkForUpdates(nil)
  }
}

/// Scheduled checks show a version in the workspace. A user-initiated check opens Sparkle's standard window.
@Observable
final class WorkspaceUpdateNotice: NSObject, SPUStandardUserDriverDelegate {
  private(set) var version: String?

  var supportsGentleScheduledUpdateReminders: Bool {
    true
  }

  func standardUserDriverShouldHandleShowingScheduledUpdate(_: SUAppcastItem, andInImmediateFocus _: Bool) -> Bool {
    false
  }

  func standardUserDriverWillHandleShowingUpdate(
    _ handleShowingUpdate: Bool,
    forUpdate update: SUAppcastItem,
    state _: SPUUserUpdateState
  ) {
    version = handleShowingUpdate ? nil : update.displayVersionString
  }

  func standardUserDriverDidReceiveUserAttention(forUpdate _: SUAppcastItem) {
    version = nil
  }

  func standardUserDriverWillFinishUpdateSession() {
    version = nil
  }
}

struct UpdateReminder: View {
  let updates: WorkspaceUpdates

  var body: some View {
    if let version = updates.notice.version {
      HStack {
        Text("Workspace \(version) is available.")
        Spacer()
        Button("View Update…") { updates.checkForUpdates() }
      }
      .padding(8)
    }
  }
}

struct UpdateSettings: View {
  @Bindable var updates: WorkspaceUpdates

  var body: some View {
    Toggle("Check for updates automatically", isOn: $updates.checksAutomatically)
    Toggle("Download updates automatically", isOn: $updates.downloadsAutomatically)
      .disabled(!updates.checksAutomatically)
  }
}
