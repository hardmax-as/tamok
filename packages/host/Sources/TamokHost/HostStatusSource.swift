import Foundation
import TamokProtocol

/// `pmset -g batt` → `HostPower` (TAM-21). Untrusted text, capped by the caller; nothing is executed.
///
///     Now drawing from 'AC Power'
///      -InternalBattery-0 (id=…)	100%; charged; 0:00 remaining present: true
///
/// A Mac without a battery prints only the first line.
public enum HostPowerParser {
  public static func parse(_ text: String) -> HostPower? {
    let lines = text.split(whereSeparator: \.isNewline).prefix(20)
    guard let source = lines.first(where: { $0.contains("drawing from") }) else { return nil }
    let onAC = source.contains("'AC Power'")
    guard onAC || source.contains("'Battery Power'") || source.contains("'UPS Power'") else { return nil }
    guard let battery = lines.first(where: { $0.contains("InternalBattery") }) else {
      return HostPower(onACPower: onAC, batteryPercent: nil, charging: nil)
    }
    var percent: Int?
    if let match = battery.firstMatch(of: /(\d{1,3})%/), let value = Int(match.1), (0 ... 100).contains(value) {
      percent = value
    }
    // "charging" but not "discharging"; "charged", "finishing charge" and "AC attached" are not charging.
    let charging = battery.firstMatch(of: /;\s*charging\s*;/) != nil
    return HostPower(onACPower: onAC, batteryPercent: percent, charging: charging)
  }
}

public extension HostConfig {
  /// The Mac's user-visible name, the value `scutil --get ComputerName` prints ("Alex's MacBook Pro"),
  /// read through SystemConfiguration so no process is started. Nil when unset.
  static func computerName() -> String? {
    LocalHostNames.system.computerName()
  }

  /// The ComputerName when set, else the hostname without `.local`; at most 64 characters.
  static func preferredHostName(computerName: String?, hostName: String) -> String {
    let computer = computerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let name = computer.isEmpty ? (hostName.hasSuffix(".local") ? String(hostName.dropLast(6)) : hostName) : computer
    return String(name.prefix(64))
  }
}

/// A connection's view of the host status: the current value and every later change.
public struct HostStatusSubscription: Sendable {
  public let id: UUID
  public let current: HostStatus
  public let stream: AsyncStream<HostStatus>
}

/// Polls the Mac's power every `pollInterval` and fans `HostStatus` out to connected clients, the same
/// way `EarningsSource` does. Publishes only when the name or power changes.
public actor HostStatusSource {
  public typealias PowerReader = @Sendable () async -> HostPower?

  private var hostName: String
  private var keepAwakeActive: Bool?
  private let readPower: PowerReader
  private let pollInterval: Duration
  private let now: @Sendable () -> Date
  private var subscribers: [UUID: AsyncStream<HostStatus>.Continuation] = [:]
  private var pollTask: Task<Void, Never>?
  public private(set) var latest: HostStatus

  public init(
    hostName: String,
    pollInterval: Duration = .seconds(60),
    now: @escaping @Sendable () -> Date = { Date() },
    power: @escaping PowerReader = { await HostStatusSource.readPower(runner: ProcessCommandRunner()) }
  ) {
    self.hostName = hostName
    readPower = power
    self.pollInterval = pollInterval
    self.now = now
    latest = HostStatus(hostName: hostName, power: nil, asOf: now())
  }

  /// One `pmset -g batt` on macOS, or `/sys/class/power_supply/*` on Linux.
  public static func readPower(runner: any CommandRunner) async -> HostPower? {
    #if os(macOS)
      let request = CommandRequest("/usr/bin/pmset", ["-g", "batt"], timeout: .seconds(3), maxOutputBytes: 16 * 1024)
      guard let result = try? await runner.run(request), result.status == 0 else { return nil }
      return HostPowerParser.parse(result.stdoutString)
    #elseif os(Linux)
      _ = runner
      return LinuxPowerSupply.read()
    #else
      _ = runner
      return nil
    #endif
  }

  public func start() {
    guard pollTask == nil else { return }
    let interval = pollInterval
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.poll()
        try? await Task.sleep(for: interval)
      }
    }
  }

  public func stop() {
    pollTask?.cancel()
    pollTask = nil
    subscribers.values.forEach { $0.finish() }
    subscribers.removeAll()
  }

  public func subscribe() -> HostStatusSubscription {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: HostStatus.self, bufferingPolicy: .bufferingNewest(2))
    subscribers[id] = continuation
    return HostStatusSubscription(id: id, current: latest, stream: stream)
  }

  public func unsubscribe(_ id: UUID) {
    subscribers.removeValue(forKey: id)?.finish()
  }

  /// Replaces the name only while it is still `expected`, for a late default that must not undo a rename (TAM-207).
  public func setHostName(_ name: String, ifStill expected: String) {
    if hostName == expected {
      setHostName(name)
    }
  }

  /// The host name changed on the phone (TAM-50): connected clients get it at once.
  public func setHostName(_ name: String) {
    guard name != hostName else { return }
    hostName = name
    latest = HostStatus(hostName: name, power: latest.power, asOf: now(), keepAwakeActive: keepAwakeActive)
    for continuation in subscribers.values {
      continuation.yield(latest)
    }
  }

  /// Keep Awake assertion state changed (TAM-243): connected clients get it at once.
  public func setKeepAwakeActive(_ active: Bool) {
    guard keepAwakeActive != active else { return }
    keepAwakeActive = active
    latest = HostStatus(hostName: hostName, power: latest.power, asOf: now(), keepAwakeActive: active)
    for continuation in subscribers.values {
      continuation.yield(latest)
    }
  }

  public func poll() async {
    let power = await readPower()
    let next = HostStatus(hostName: hostName, power: power, asOf: now(), keepAwakeActive: keepAwakeActive)
    let changed = next.hostName != latest.hostName || next.power != latest.power
      || next.keepAwakeActive != latest.keepAwakeActive
    latest = next
    guard changed else { return }
    for continuation in subscribers.values {
      continuation.yield(next)
    }
  }
}
