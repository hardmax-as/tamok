import Darwin
import Foundation

/// All timestamps use CLOCK_UPTIME_RAW in nanoseconds, the same clock the fixture shell writes.
enum BenchClock {
  static func now() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
  }

  /// ScreenCaptureKit display times and rusage CPU times are Mach ticks.
  static func nanoseconds(ticks: UInt64) -> UInt64 {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return ticks * UInt64(info.numer) / UInt64(info.denom)
  }

  static func milliseconds(_ from: UInt64, _ to: UInt64) -> Double {
    to >= from ? Double(to - from) / 1e6 : -Double(from - to) / 1e6
  }

  static func pause(_ milliseconds: Double) async {
    try? await Task.sleep(nanoseconds: UInt64(max(0, milliseconds) * 1e6))
  }

  /// Polls `check` every `interval` milliseconds until it returns a value or the timeout passes.
  static func poll<T>(
    timeout seconds: Double, interval: Double = 2, _ check: () async -> T?
  ) async -> T? {
    let deadline = now() + UInt64(seconds * 1e9)
    repeat {
      if let value = await check() {
        return value
      }
      await pause(interval)
    } while now() < deadline
    return nil
  }
}

/// Nearest-rank percentiles, as in the earlier keeper probes.
struct Distribution: Codable {
  let count: Int
  let p50: Double
  let p95: Double
  let p99: Double
  let max: Double
  let mean: Double

  init?(_ values: [Double]) {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    func rank(_ fraction: Double) -> Double {
      sorted[Swift.max(0, Int((fraction * Double(sorted.count)).rounded(.up)) - 1)]
    }
    count = sorted.count
    p50 = rank(0.5)
    p95 = rank(0.95)
    p99 = rank(0.99)
    max = sorted[sorted.count - 1]
    mean = sorted.reduce(0, +) / Double(sorted.count)
  }

  var line: String {
    String(format: "n=%d p50=%.1f p95=%.1f p99=%.1f max=%.1f", count, p50, p95, p99, max)
  }
}

struct BenchError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) {
    self.description = description
  }
}
