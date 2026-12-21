import Foundation
import TamokClient
import TamokProtocol

struct WorkspaceUsage {
  enum Level { case normal, warning, critical }

  struct Reading: Identifiable {
    let window: UsageWindow
    let observation: UsageWindow.Observation

    var id: String {
      window.id
    }

    var provider: AgentIdentity {
      AgentIdentity(program: window.agent)
    }

    var level: Level {
      guard case let .current(value) = observation else { return .normal }
      if value > 95 {
        return .critical
      }
      return value > 80 ? .warning : .normal
    }

    /// Status bar capsule tint threshold: warning at `>= 75%`, critical at `>= 90%`.
    var statusBarLevel: Level {
      guard case let .current(value) = observation else { return .normal }
      if value >= 90 {
        return .critical
      }
      return value >= 75 ? .warning : .normal
    }

    var progressFraction: Double? {
      guard let percent = observation.percent, percent.isFinite else { return nil }
      return min(1, max(0, percent / 100))
    }

    var shortPeriodLabel: String {
      let parts = [periodLabel, window.model, window.plan].compactMap(\.self)
      return parts.isEmpty ? "Quota" : parts.joined(separator: " · ")
    }

    func value(locale: Locale) -> String {
      switch observation {
      case let .current(percent): Self.percent(percent, locale: locale)
      case let .lastKnown(percent, _): "Last " + Self.percent(percent, locale: locale)
      case .reset: "Reset"
      case .unknown: "Unknown"
      }
    }

    /// The status bar's value: a quiet "…" instead of "Unknown" until the launch's first probe has answered, so
    /// "Unknown" only shows once a probe answered without a reading.
    func statusValue(locale: Locale, firstProbePending: Bool) -> String {
      firstProbePending && observation == .unknown ? "…" : value(locale: locale)
    }

    private static func percent(_ value: Double, locale: Locale) -> String {
      (value / 100).formatted(.percent.locale(locale).precision(.fractionLength(0)))
    }

    var reset: String {
      guard let date = window.resetsAt else { return "Reset time unknown" }
      let time = WorkspaceLocale.abbreviatedDateTime(date)
      return observation == .reset ? "Reset \(time)" : "Resets \(time)"
    }

    func resetCountdown(from now: Date) -> String {
      guard let date = window.resetsAt else { return "Reset time unknown" }
      let interval = date.timeIntervalSince(now)
      if interval <= 0 || observation == .reset {
        return "Reset \(WorkspaceLocale.abbreviatedDateTime(date))"
      }
      let totalMinutes = Int((interval / 60).rounded(.up))
      let days = totalMinutes / 1440
      let hours = (totalMinutes % 1440) / 60
      let minutes = totalMinutes % 60
      let relative: String = if days > 0 {
        hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
      } else if hours > 0 {
        minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
      } else {
        "\(max(1, minutes))m"
      }
      return "Resets in \(relative) · \(WorkspaceLocale.abbreviatedDateTime(date))"
    }

    func popoverSubtitle(from now: Date) -> String {
      switch observation {
      case .unknown:
        if window.agent == "claude" {
          return "No live reading — run /usage in Claude Code"
        }
        return window.resetsAt != nil ? resetCountdown(from: now) : "No live reading yet"
      case .reset, .current, .lastKnown:
        return resetCountdown(from: now)
      }
    }

    var title: String {
      [provider.name, periodLabel, window.model, window.plan].compactMap(\.self).joined(separator: " · ")
    }

    private var periodLabel: String? {
      window.windowMinutes.map { minutes in
        if minutes == 10080 {
          return "Weekly"
        }
        if minutes.isMultiple(of: 1440) {
          return "\(minutes / 1440)-day"
        }
        if minutes.isMultiple(of: 60) {
          return "\(minutes / 60)-hour"
        }
        return "\(minutes)-minute"
      }
    }

    /// A current window always wins over a stale one, then the highest percentage wins.
    fileprivate var rank: Double {
      switch observation {
      case let .current(value): 101 + value
      case let .lastKnown(value, _): value
      case .unknown, .reset: -1
      }
    }
  }

  struct ProviderSection: Identifiable {
    let provider: AgentIdentity
    let windows: [Reading]

    var id: String {
      provider.name
    }
  }

  let windows: [Reading]
  let providers: [Reading]
  /// All known providers present in `windows`, including `.reset` or `.unknown` entries so providers like Claude
  /// stay visible in the status bar while awaiting a live `/usage` reading.
  let statusBarProviders: [Reading]

  var providerSections: [ProviderSection] {
    var order: [String] = []
    var grouped: [String: [Reading]] = [:]
    for reading in windows {
      let name = reading.provider.name
      if grouped[name] == nil {
        order.append(name)
      }
      grouped[name, default: []].append(reading)
    }
    return order.compactMap { name in
      guard let items = grouped[name], let first = items.first else { return nil }
      let sorted = items.sorted { lhs, rhs in
        let left = lhs.window.windowMinutes ?? Int.max
        let right = rhs.window.windowMinutes ?? Int.max
        return left != right ? left < right : lhs.id < rhs.id
      }
      return ProviderSection(provider: first.provider, windows: sorted)
    }
  }

  init(limits: UsageLimits?, now: Date) {
    windows = (limits?.windows ?? []).map { Reading(window: $0, observation: $0.observation(at: now)) }
    let numericGroups = Dictionary(grouping: windows.filter { $0.observation.percent != nil }, by: \.provider.name)
    providers = numericGroups.keys.sorted().compactMap { numericGroups[$0]?.max { $0.rank < $1.rank } }
    let allGroups = Dictionary(grouping: windows, by: \.provider.name)
    statusBarProviders = allGroups.keys.sorted().compactMap { allGroups[$0]?.max { $0.rank < $1.rank } }
  }
}

extension Workspace {
  func usage(at date: Date, localLimits: UsageLimits? = nil) -> WorkspaceUsage {
    var sources = hosts.map(\.store.usageLimits)
    if let localLimits {
      sources.append(localLimits)
    }
    return WorkspaceUsage(limits: UsageLimitsMerge.merged(sources, now: date), now: date)
  }

  func refreshUsage() async {
    for host in hosts where host.enabled && host.store.usageLimits != nil {
      if let connection = host.connection {
        await ConnectionHostClient(connection: connection).refresh()
      }
    }
  }
}
