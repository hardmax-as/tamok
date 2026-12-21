import Foundation
import Observation
import TamokClient
import UIKit

/// The app's own version: checks for a newer one at most once a day, remembers what the user closed, and closes the
/// write gate while a required update waits (`AppUpdateRecord` has the rules).
@Observable
final class AppUpdates {
  static let checksKey = "appUpdateChecks"
  static let recordKey = "appUpdateRecord"
  static let dismissedKey = "appUpdateDismissed"
  /// UI tests and screenshots (Debug): `-TamokUpdateNotice available` or `required` shows that state, in demo mode too,
  /// without asking anyone.
  static let simulationKey = "TamokUpdateNotice"

  /// What to tell the user about paired machines. `AppModel.updateNotice` leaves it out in demo mode.
  private(set) var notice: AppUpdateNotice?
  /// Shared by every paired machine's store.
  let gate = WriteGate()
  /// Settings → About → Check for updates. Off means no requests at all.
  var checksEnabled: Bool {
    didSet {
      defaults.set(checksEnabled, forKey: Self.checksKey)
      refresh()
    }
  }

  let isSimulated: Bool

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let current: AppVersion?
  @ObservationIgnored private let system: AppVersion?
  @ObservationIgnored private let now: () -> Date
  /// Nil in a build that never asks: Debug, and a build with another bundle ID, which the App Store does not update.
  @ObservationIgnored private let ask: (@Sendable () async -> AppUpdateClient.Answer?)?
  @ObservationIgnored private var record: AppUpdateRecord

  init(
    defaults: UserDefaults = .standard,
    current: AppVersion? = AppUpdates.installedVersion,
    system: AppVersion? = AppVersion(UIDevice.current.systemVersion),
    now: @escaping () -> Date = Date.init,
    ask: (@Sendable () async -> AppUpdateClient.Answer?)? = AppUpdates.storeCheck
  ) {
    self.defaults = defaults
    self.current = current
    self.system = system
    self.now = now
    checksEnabled = defaults.object(forKey: Self.checksKey) as? Bool ?? true
    if let simulated = Self.simulatedRecord(defaults: defaults, current: current, now: now()) {
      isSimulated = true
      self.ask = nil
      record = simulated
      defaults.removeObject(forKey: Self.dismissedKey)
    } else {
      isSimulated = false
      self.ask = ask
      // A build that never asks does not act on what another build stored on the same phone either.
      record = ask == nil ? AppUpdateRecord() : Self.storedRecord(in: defaults)
    }
    refresh()
  }

  /// The app came to the foreground. `isDemo`: the demo has no Mac to keep up with, so it never asks.
  func checkIfDue(isDemo: Bool) async {
    refresh()
    guard let ask, checksEnabled, !isDemo, record.isCheckDue(at: now()) else { return }
    // Stored before the requests, so a check that fails or never returns also counts as today's.
    record.checkedAt = now()
    store()
    guard let answer = await ask(), checksEnabled else { return }
    record.release = answer.release
    record.minimum = answer.minimum
    record.confirmedAt = now()
    store()
    refresh()
  }

  /// Closes the line for this version for good. A required update has no close button.
  func dismiss() {
    guard case let .available(version) = notice else { return }
    defaults.set(version.description, forKey: Self.dismissedKey)
    refresh()
  }

  private func refresh() {
    var latest: AppUpdateNotice?
    if let current, let system {
      latest = record.notice(
        current: current, system: system, now: now(),
        dismissed: defaults.string(forKey: Self.dismissedKey).flatMap(AppVersion.init), showsAvailable: checksEnabled
      )
    }
    if notice != latest {
      notice = latest
    }
    gate.require(latest?.requiredVersion)
  }

  private func store() {
    if let data = try? JSONEncoder().encode(record) {
      defaults.set(data, forKey: Self.recordKey)
    }
  }

  private static func storedRecord(in defaults: UserDefaults) -> AppUpdateRecord {
    defaults.data(forKey: recordKey).flatMap { try? JSONDecoder().decode(AppUpdateRecord.self, from: $0) }
      ?? AppUpdateRecord()
  }
}

extension AppUpdates {
  nonisolated static var installedVersion: AppVersion? {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
  }

  nonisolated static var storeCheck: (@Sendable () async -> AppUpdateClient.Answer?)? {
    guard isStoreBuild else { return nil }
    return { @Sendable in await AppUpdateClient().check() }
  }

  private nonisolated static var isStoreBuild: Bool {
    #if DEBUG
      false
    #else
      Bundle.main.bundleIdentifier == AppUpdateClient.bundleID
    #endif
  }

  private static func simulatedRecord(
    defaults: UserDefaults, current: AppVersion?, now: Date
  ) -> AppUpdateRecord? {
    #if DEBUG
      guard let wanted = defaults.string(forKey: simulationKey), ["available", "required"].contains(wanted),
            let next = current?.next, let any = AppVersion("0")
      else { return nil }
      return AppUpdateRecord(
        checkedAt: now, confirmedAt: now,
        release: AppStoreRelease(version: next, releasedAt: now - 2 * AppUpdateRecord.quietTime, minimumOS: any),
        minimum: wanted == "required" ? next : any
      )
    #else
      return nil
    #endif
  }
}

extension AppUpdateNotice {
  /// The version to install before the app may write again.
  var requiredVersion: AppVersion? {
    if case let .required(version) = self {
      return version
    }
    return nil
  }
}

#if DEBUG
  private extension AppVersion {
    /// 1.0.9 for 1.0.8.
    var next: AppVersion? {
      var fields = description.split(separator: ".").map(String.init)
      guard let last = fields.popLast().flatMap(Int.init) else { return nil }
      return AppVersion((fields + ["\(last + 1)"]).joined(separator: "."))
    }
  }
#endif
