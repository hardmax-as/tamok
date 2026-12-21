import Foundation
import TamokProtocol

/// The last-activity label on an inbox row (TAM-39): "now" while the agent works
/// or waits for you, then "12 min", "07:02", "yesterday 22:14", "25 Nov", "24 Oct 2025".
public nonisolated enum ActivityTimeFormat {
  public static func label(
    lastActivity: Date,
    state: SessionState,
    now: Date,
    calendar: Calendar = .current
  ) -> String {
    switch state {
    case .working, .needsYou: return "now"
    case .idle, .done, .failed, .unknown: break
    }
    let seconds = now.timeIntervalSince(lastActivity)
    if seconds < 60 {
      return "now"
    }
    if seconds < 3600 {
      return "\(Int(seconds / 60)) min"
    }
    let clock = String(
      format: "%02d:%02d",
      calendar.component(.hour, from: lastActivity),
      calendar.component(.minute, from: lastActivity)
    )
    if calendar.isDate(lastActivity, inSameDayAs: now) {
      return clock
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(lastActivity, inSameDayAs: yesterday)
    {
      return "yesterday \(clock)"
    }
    let day = calendar.component(.day, from: lastActivity)
    let month = monthNames[max(0, min(11, calendar.component(.month, from: lastActivity) - 1))]
    let year = calendar.component(.year, from: lastActivity)
    return year == calendar.component(.year, from: now) ? "\(day) \(month)" : "\(day) \(month) \(year)"
  }

  /// English month abbreviations, fixed so the label does not change with the phone's region.
  static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

  /// The time a row shows: the host's last real activity, else (older hosts) the session's `updatedAt`.
  public static func lastActivity(of session: SessionSummary) -> Date {
    session.inboxRow?.lastActivityAt ?? session.updatedAt
  }
}

/// What the connection pill shows (TAM-21): which Mac, whether it is live, the round trip and the Mac's
/// power. A dropped host gets its own tone, the time it was lost and a retry, so stale rows are never
/// mistaken for live ones.
public nonisolated struct ConnectionPill: Equatable, Sendable {
  public enum Tone: Equatable, Sendable {
    case live
    case connecting
    case dropped
  }

  public var tone: Tone
  /// The Mac's name: the host's current name when it sent one, else the name stored at pairing.
  public var title: String
  public var status: String
  public var quality: HostLinkQuality = .unknown
  public var latency: String?
  public var power: String?
  /// An SF Symbol for `power`.
  public var powerSymbol: String?
  /// Compact battery indicator shown on the home screen only while on battery or below 35 %.
  public var compactPower: String?
  public var compactPowerSymbol: String?
  public var keepAwakeActive = false
  public var note: String?
  public var showsRetry: Bool
  /// An attempt runs and is not slow yet: Retry shows "Connecting…" instead.
  public var isConnecting = false

  /// Removes mDNS collision suffixes such as `" (5)"` from displayed machine names without altering host IDs.
  public static func cleanedHostName(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "("), open > trimmed.startIndex else {
      return trimmed
    }
    let inner = trimmed[trimmed.index(after: open) ..< trimmed.index(before: trimmed.endIndex)]
    guard !inner.isEmpty, inner.allSatisfy(\.isNumber) else { return trimmed }
    let prefix = trimmed[..<open].trimmingCharacters(in: .whitespaces)
    return prefix.isEmpty ? trimmed : prefix
  }

  public var accessibilityLabel: String {
    let extras: [String?] = [quality.label, latency, power, keepAwakeActive ? "Keep awake" : nil, note]
    return ([title, status] + extras.compactMap(\.self)).joined(separator: ", ")
  }

  public static func make(
    state: ConnectionState,
    pairedName: String,
    hostStatus: HostStatus?,
    latency: Duration?,
    isDemo: Bool,
    quality: HostLinkQuality = .unknown,
    attempt: ConnectionAttempt = .none,
    now: Date = Date()
  ) -> ConnectionPill {
    let rawTitle = hostStatus?.hostName.isEmpty == false ? hostStatus?.hostName ?? pairedName : pairedName
    let title = cleanedHostName(rawTitle)
    var pill = ConnectionPill(
      tone: .connecting, title: title, status: "", latency: nil, power: nil, powerSymbol: nil,
      compactPower: nil, compactPowerSymbol: nil, note: nil, showsRetry: false
    )
    pill.isConnecting = attempt.isRunning && !attempt.isSlow(at: now)
    let progress = attempt.nextStep(at: now).map { next in
      [attempt.failure, next].compactMap(\.self).joined(separator: " ")
    }
    switch state {
    case .live:
      pill.quality = quality
      pill.tone = .live
      pill.status = isDemo ? "Live · demo" : "Live"
      pill.latency = latency.map(latencyText)
      (pill.power, pill.powerSymbol) = powerText(hostStatus?.power)
      (pill.compactPower, pill.compactPowerSymbol) = compactPowerText(hostStatus?.power)
      pill.keepAwakeActive = hostStatus?.keepAwakeActive == true
      pill.note = isDemo ? "Simulated host on this phone. Nothing is sent anywhere." : nil
    case .connecting:
      pill.status = "Connecting…"
      if attempt.isSlow(at: now) {
        pill.note = progress
        pill.showsRetry = true
      }
    case .idle:
      pill.tone = .dropped
      pill.status = "Not connected"
      pill.showsRetry = true
    case .reconnecting:
      pill.tone = .dropped
      // "Reconnecting…" only while it is true; between two attempts the machine is out of reach.
      pill.status = attempt.isWaiting ? "Can't reach" : "Reconnecting…"
      pill.note = progress ?? "Showing the last known state."
      pill.showsRetry = attempt != .noNetwork
    case let .offline(since, reason):
      pill.tone = .dropped
      pill.status = "Lost since \(since.formatted(date: .omitted, time: .shortened))"
      let sentence = reason.hasSuffix(".") || reason.isEmpty ? reason : reason + "."
      pill.note = progress ?? "\(sentence) Showing the last known state.".trimmingCharacters(in: .whitespaces)
      pill.showsRetry = attempt != .noNetwork
    case .unauthorized:
      pill.tone = .dropped
      pill.status = "Not paired"
      pill.note = "This Mac no longer accepts this device. Pair again in Settings."
    }
    return pill
  }

  public static func latencyText(_ latency: Duration) -> String {
    let milliseconds = Double(latency.components.seconds) * 1000 + Double(latency.components.attoseconds) / 1e15
    if milliseconds < 1 {
      return "<1 ms"
    }
    if milliseconds < 1000 {
      return "\(Int(milliseconds.rounded())) ms"
    }
    let tenths = (milliseconds / 100).rounded(.down) / 10
    return "\(tenths.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US_POSIX")))) s"
  }

  static func powerText(_ power: HostPower?) -> (String?, String?) {
    guard let power else { return (nil, nil) }
    let percent = power.batteryPercent.map { "\($0) %" }
    if power.charging == true, let percent {
      return ("Charging \(percent)", "battery.100percent.bolt")
    }
    if power.onACPower {
      return (percent.map { "Power adapter · \($0)" } ?? "Power adapter", "powerplug.fill")
    }
    guard let level = power.batteryPercent, let percent else { return ("Battery", "battery.50percent") }
    let symbol = switch level {
    case ..<13: "battery.0percent"
    case ..<38: "battery.25percent"
    case ..<63: "battery.50percent"
    case ..<88: "battery.75percent"
    default: "battery.100percent"
    }
    return ("Battery \(percent)", symbol)
  }

  /// Shows a terse battery readout on the home header only when running on battery or below 35 %.
  static func compactPowerText(_ power: HostPower?) -> (String?, String?) {
    guard let power, let level = power.batteryPercent, !power.onACPower || level < 35 else { return (nil, nil) }
    let symbol = if power.charging == true {
      "battery.100percent.bolt"
    } else {
      switch level {
      case ..<13: "battery.0percent"
      case ..<38: "battery.25percent"
      case ..<63: "battery.50percent"
      case ..<88: "battery.75percent"
      default: "battery.100percent"
      }
    }
    return ("\(level)%", symbol)
  }
}
