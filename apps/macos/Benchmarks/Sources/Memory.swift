import Foundation

/// The idle suite's footprint per tab count, set against the same run with no tabs (docs/MAC-APP.md measures the
/// increment per attached terminal against a warm baseline and reports multiplexer processes apart).
struct MemoryCheck: Codable {
  struct Row: Codable {
    let tabs: Int
    /// Mean physical footprint of the app over the idle window.
    let appMiB: Double?
    /// The app's increment per terminal against the run with no tabs; nil for that run or without one.
    let appPerTerminalMiB: Double?
    /// The same for helpers, such as multiplexer processes, which the budget reports apart.
    let helpersPerTerminalMiB: Double?
    /// The `--max-footprint` limit for this tab count, if one was given.
    let limitMiB: Double?

    var failed: Bool {
      guard let limitMiB else { return false }
      guard let appMiB else { return true }
      return appMiB > limitMiB
    }
  }

  let rows: [Row]

  /// Limited tab counts with a missing or incomplete app measurement.
  let unchecked: [Int]

  var failed: Bool {
    rows.contains(where: \.failed) || !unchecked.isEmpty
  }

  init(_ samples: [IdleSample], limits: [Int: Double]) {
    func mean(_ sample: IdleSample, _ role: Role) -> Double? {
      sample.usage.roles[role.rawValue]?.footprintMiB
    }
    let base = samples.first { $0.tabs == 0 }
    rows = samples.map { sample in
      let perTerminal = { (role: Role) -> Double? in
        guard let base, sample.tabs > 0, let current = mean(sample, role), let baseline = mean(base, role) else {
          return nil
        }
        return (current - baseline) / Double(sample.tabs)
      }
      return Row(
        tabs: sample.tabs, appMiB: mean(sample, .app), appPerTerminalMiB: perTerminal(.app),
        helpersPerTerminalMiB: perTerminal(.helpers), limitMiB: limits[sample.tabs]
      )
    }
    let complete = Set(rows.filter { $0.appMiB != nil }.map(\.tabs))
    let incomplete = Set(rows.filter { $0.appMiB == nil }.map(\.tabs))
    unchecked = limits.keys.filter { !complete.contains($0) || incomplete.contains($0) }.sorted()
  }

  var line: String {
    let parts = rows.map { row in
      guard let appMiB = row.appMiB else { return "\(row.tabs) tabs: incomplete app footprint" }
      var text = String(format: "%d tabs %.1f", row.tabs, appMiB)
      if let app = row.appPerTerminalMiB {
        text += String(format: " (%+.1f/terminal, helpers %+.1f)", app, row.helpersPerTerminalMiB ?? 0)
      }
      if let limit = row.limitMiB {
        text += String(format: row.failed ? " OVER %.1f" : " ≤ %.1f", limit)
      }
      return text
    }
    let missing = unchecked.isEmpty ? "" : "; no complete sample for limited tab counts \(unchecked)"
    return "memory app MiB: " + parts.joined(separator: " | ") + missing
  }

  /// `0=60,4=80,16=90`: tab count and the most app footprint, in MiB, its idle window may average.
  static func limits(_ value: String) throws -> [Int: Double] {
    var limits: [Int: Double] = [:]
    for pair in value.split(separator: ",", omittingEmptySubsequences: false) {
      let parts = pair.split(separator: "=", omittingEmptySubsequences: false)
      guard parts.count == 2, let tabs = Int(parts[0]), tabs >= 0,
            let limit = Double(parts[1]), limit.isFinite, limit > 0
      else {
        throw BenchError("--max-footprint needs TABS=MIB pairs, such as 0=60,4=80")
      }
      limits[tabs] = limit
    }
    return limits
  }
}
