import Foundation

// MARK: - Host status (TAM-21)

/// The host machine itself, for the app's connection pill: its display name and power. Sent after the
/// snapshot and whenever it changes. Added in v1 without a version bump: older apps cannot decode the
/// `hostStatus` frame and skip it as an unknown frame (`HostTransport.receive`).
public struct HostStatus: Codable, Equatable, Hashable, Sendable {
  /// The Mac's name as the user set it ("Alex's MacBook Pro"), or the host's `hostName` override.
  public var hostName: String
  /// Advertises the readLocalModels request. Absent on older hosts.
  public var localModelsVersion: Int?
  /// Nil when the host cannot tell (no `pmset`, unreadable output).
  public var power: HostPower?
  /// True while this host currently holds a Keep Awake system sleep assertion (TAM-243). Absent on older hosts.
  public var keepAwakeActive: Bool?
  public var asOf: Date

  public init(hostName: String, power: HostPower?, asOf: Date, keepAwakeActive: Bool? = nil) {
    self.hostName = hostName
    self.power = power
    self.keepAwakeActive = keepAwakeActive
    self.asOf = asOf
  }
}

/// From `pmset -g batt` on the host.
public struct HostPower: Codable, Equatable, Hashable, Sendable {
  /// Drawing from a power adapter (`'AC Power'`), as opposed to the battery.
  public var onACPower: Bool
  /// 0…100, nil on a Mac without a battery.
  public var batteryPercent: Int?
  /// True while charging, false while discharging or full, nil without a battery.
  public var charging: Bool?

  public init(onACPower: Bool, batteryPercent: Int?, charging: Bool?) {
    self.onACPower = onACPower
    self.batteryPercent = batteryPercent
    self.charging = charging
  }
}
