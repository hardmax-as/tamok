import Foundation

/// The newest version on the App Store.
public nonisolated struct AppStoreRelease: Codable, Equatable, Sendable {
  public var version: AppVersion
  public var releasedAt: Date
  /// The iOS version it needs. A phone below it cannot install the update, so it is never told about it.
  public var minimumOS: AppVersion

  public init(version: AppVersion, releasedAt: Date, minimumOS: AppVersion) {
    self.version = version
    self.releasedAt = releasedAt
    self.minimumOS = minimumOS
  }
}

/// What the app tells the user about its own version.
public nonisolated enum AppUpdateNotice: Equatable, Sendable {
  /// One quiet line in the inbox. The user can close it.
  case available(AppVersion)
  /// Writing is blocked until this version is installed.
  case required(AppVersion)
}

/// The last valid answers about versions, kept on the phone, and what follows from them.
public nonisolated struct AppUpdateRecord: Codable, Equatable, Sendable {
  /// People with automatic updates have the new version within a day, so they never see the line.
  public static let quietTime: TimeInterval = 24 * 3600
  public static let checkInterval: TimeInterval = 24 * 3600
  /// How long a required version holds without being confirmed again. A week outlasts a trip without internet. After
  /// that nobody can say that the requirement still stands, or that the phone can reach the App Store at all.
  public static let requirementLifetime: TimeInterval = 7 * 24 * 3600

  /// When the last check started, whether or not it got an answer.
  public var checkedAt: Date?
  /// When both answers last arrived whole. They are only ever replaced together.
  public var confirmedAt: Date?
  public var release: AppStoreRelease?
  public var minimum: AppVersion?

  public init(
    checkedAt: Date? = nil, confirmedAt: Date? = nil, release: AppStoreRelease? = nil, minimum: AppVersion? = nil
  ) {
    self.checkedAt = checkedAt
    self.confirmedAt = confirmedAt
    self.release = release
    self.minimum = minimum
  }

  /// At most one check a day. A phone whose clock was moved back does not wait for the old date to return.
  public func isCheckDue(at now: Date) -> Bool {
    guard let checkedAt else { return true }
    return abs(now.timeIntervalSince(checkedAt)) >= Self.checkInterval
  }

  /// `dismissed`: the newest version whose line the user closed. `showsAvailable`: the Settings switch, which turns the
  /// line off but does not lift a requirement the phone already has.
  public func notice(
    current: AppVersion, system: AppVersion, now: Date, dismissed: AppVersion? = nil, showsAvailable: Bool = true
  ) -> AppUpdateNotice? {
    // A version Apple does not list or this iOS cannot run is neither announced nor required, so neither a mistake in
    // the file on tamok.dev nor an old iOS can lock anyone out. A TestFlight build is newer than the store and ends
    // here.
    guard let release, release.version > current, release.minimumOS <= system else { return nil }
    if let minimum, let confirmedAt, current < minimum, minimum <= release.version,
       abs(now.timeIntervalSince(confirmedAt)) < Self.requirementLifetime
    {
      return .required(release.version)
    }
    guard showsAvailable, now.timeIntervalSince(release.releasedAt) >= Self.quietTime else { return nil }
    if let dismissed, release.version <= dismissed {
      return nil
    }
    return .available(release.version)
  }
}
