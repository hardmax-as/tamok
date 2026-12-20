import Foundation

/// Everything one invocation measured. Raw samples sit beside the summaries.
struct Report: Codable {
  var label: String
  var profile: String
  var manifest: Manifest
  /// False when the machine was loaded during the run. Such numbers only check the harness.
  var comparable: Bool
  var notes: [String] = []
  var launches: [LaunchSample] = []
  var launchSummary: [String: Distribution] = [:]
  var idle: [IdleSample] = []
  var keys: KeysResult?
  var switching: SwitchResult?
  var flood: OutputResult?
  var burst: OutputResult?
  var passive: UsageReport?
  var memory: MemoryCheck?
}

struct LaunchSample: Codable {
  let index: Int
  var windowMs: Double?
  var frontmostMs: Double?
  var shellMs: Double?
  var typingMs: Double?
  /// From the press of the first-tab control to the first key the fixture reads. The harness's search
  /// for the control is left out. For an app that opens a terminal by itself it runs from the end of
  /// setup, which can start after the terminal did, so it does not compare across those profiles.
  var tabToTypingMs: Double?
  /// The harness's Accessibility search for the first-tab control, and the press until the app answered.
  var tabSearchMs: Double?
  var tabPressMs: Double?
  var newTabPresses = 0
  /// The next tab, opened through `AppProfile.nextTab` in every app: from the press to the fixture
  /// starting, and to the first key it reads. This pair compares like with like across apps.
  var secondTabShellMs: Double?
  var secondTabToTypingMs: Double?
}

struct IdleSample: Codable {
  let tabs: Int
  let usage: UsageReport
}

struct KeysResult: Codable {
  let keys: Int
  let missed: Int
  /// Key event dispatch to the first composited frame showing the echo.
  let total: Distribution?
  /// Dispatch to the fixture shell reading the byte: app input handling, PTY and any multiplexer.
  let input: Distribution?
  /// The fixture shell writing the echo to the frame showing it: multiplexer, parsing and drawing.
  let output: Distribution?
  let samples: [[Double]]
}

struct SwitchResult: Codable {
  let switches: Int
  let missed: Int
  /// Shortcut dispatch to the first composited frame showing the selected tab's witness color.
  let latency: Distribution?
  let samples: [Double]
}

struct OutputResult: Codable {
  let seconds: Double
  let frames: Int
  let framesPerSecond: Double
  /// Intervals between composited frames, in milliseconds.
  let intervals: Distribution?
  /// Share of intervals at most 1.5 display refresh periods long.
  let onTimeAtRefresh: Double
  /// Share of intervals at most 1.5 times the longer of the refresh and output periods.
  let onTimeAtContent: Double
  let longerThan50ms: Int
  let longerThan100ms: Int
  let usage: UsageReport
  let linesWritten: [Int]
  let writerElapsedMs: [Double]
}

extension Report {
  func write(to directory: URL) throws -> URL {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
    let file = directory.appending(path: "\(stamp)-\(label).json")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(self).write(to: file)
    return file
  }

  var summary: String {
    var lines = ["\(label) (\(profile)) — \(comparable ? "quiet machine" : "LOADED MACHINE, NOT COMPARABLE")"]
    lines.append(String(
      format: "load %.1f %.1f %.1f, %@",
      manifest.load[0],
      manifest.load[1],
      manifest.load[2],
      manifest.thermal
    ))
    for (name, value) in launchSummary.sorted(by: { $0.key < $1.key }) {
      lines.append("launch \(name) ms: \(value.line)")
    }
    for sample in idle {
      lines.append("idle \(sample.tabs) tabs: \(sample.usage.line)")
    }
    memory.map { lines.append($0.line) }
    keys.map { lines.append("keys total ms: \($0.total?.line ?? "none"), missed \($0.missed)") }
    keys?.input.map { lines.append("keys input ms: \($0.line)") }
    keys?.output.map { lines.append("keys output ms: \($0.line)") }
    switching.map { lines.append("tab switch ms: \($0.latency?.line ?? "none"), missed \($0.missed)") }
    for (name, result) in [("flood", flood), ("burst", burst)] {
      guard let result else { continue }
      lines.append(String(
        format: "%@: %.1f fps, on time %.1f%% (refresh) %.1f%% (content), >50ms %d, intervals %@",
        name, result.framesPerSecond, result.onTimeAtRefresh * 100, result.onTimeAtContent * 100,
        result.longerThan50ms, result.intervals?.line ?? "none"
      ))
      lines.append("\(name) usage: \(result.usage.line)")
    }
    passive.map { lines.append("passive: \($0.line)") }
    return (lines + notes.map { "note: " + $0 }).joined(separator: "\n")
  }
}
