import Foundation
import ScreenCaptureKit

/// Suites that need keyboard focus and a visible window: typing, tab switching and output.
extension Bench {
  func interactiveSuites(_ names: Set<String>) async throws {
    guard options.foreground else {
      return note("\(names.sorted().joined(separator: ", ")) skipped: typing and switching need --foreground")
    }
    let session = try await Session.start(url, profile: profile, options: options)
    do {
      try await session.ready(foreground: true)
      let tabs = max(names.contains("switch") ? 4 : 1, names.contains("flood") ? options.floodTabs : 1)
      try await session.openTabs(upTo: tabs)
      await session.select(tab: 1)
      if names.contains("keys") {
        report.keys = try await keys(session)
      }
      if names.contains("switch") {
        report.switching = try await switching(session)
      }
      if names.contains("flood") {
        report.flood = try await flood(session)
      }
      if names.contains("burst") {
        report.burst = try await burst(session)
      }
    } catch {
      note("interactive: \(error)")
    }
    await session.end()
  }

  private var refresh: Double {
    report.manifest.displayHz > 0 ? report.manifest.displayHz : 60
  }

  /// Captures only the witness block of tab 1, located by painting it in a known color.
  private func witnessCapture(_ session: Session, colors: [WitnessColor]) async throws -> WindowCapture {
    guard let shell = session.shells.first else { throw BenchError("no fixture tab") }
    await session.select(tab: 1)
    let window = try await Windows.shareable(pid: session.app.pid)
    shell.send(WitnessColor.locate.paint)
    await BenchClock.pause(300)
    let region = try await Windows.locate(.locate, in: window).insetBy(dx: 1, dy: 1)
    shell.send(WitnessColor.idle.paint)
    let display = options.captureRegion ? try await Windows.display(for: window) : nil
    let capture = try WindowCapture(window: window, region: region, colors: colors, refresh: refresh, display: display)
    try await capture.start()
    await BenchClock.pause(300)
    return capture
  }

  private func keys(_ session: Session) async throws -> KeysResult {
    guard let shell = session.shells.first else { throw BenchError("no fixture tab") }
    let capture = try await witnessCapture(session, colors: [.keyA, .keyB])
    shell.send("clear")
    var dispatched: [UInt64] = [], shown: [UInt64?] = []
    for index in 0 ..< options.keys {
      capture.clear()
      guard session.app.keys.frontmostIsOurs() else {
        throw BenchError("keys: the measured instance is not frontmost; key burst aborted at key \(index)")
      }
      let start = BenchClock.now()
      session.app.keys.press(index % 2 == 0 ? "a" : "b")
      await shown.append(capture.firstFrame(color: index % 2, fraction: 0.3, after: start, timeout: 1))
      dispatched.append(start)
      await BenchClock.pause(Double.random(in: 25 ... 50))
    }
    await capture.stop()
    let log = await shell.keys().filter { $0.byte == 97 || $0.byte == 98 }
    if log.count != dispatched.count {
      note("keys: the fixture read \(log.count) of \(dispatched.count) keys; input and output legs omitted")
    }
    return keysResult(dispatched: dispatched, shown: shown, log: log.count == dispatched.count ? log : [])
  }

  private func keysResult(dispatched: [UInt64], shown: [UInt64?], log: [KeyRecord]) -> KeysResult {
    var total: [Double] = [], input: [Double] = [], output: [Double] = [], samples: [[Double]] = []
    for (index, start) in dispatched.enumerated() {
      guard let frame = shown[index] else { continue }
      total.append(BenchClock.milliseconds(start, frame))
      var row = [total[total.count - 1]]
      if index < log.count {
        input.append(BenchClock.milliseconds(start, log[index].read))
        output.append(BenchClock.milliseconds(log[index].written, frame))
        row += [input[input.count - 1], output[output.count - 1]]
      }
      samples.append(row)
    }
    return KeysResult(
      keys: dispatched.count, missed: shown.count(where: { $0 == nil }), total: Distribution(total),
      input: Distribution(input), output: Distribution(output), samples: samples
    )
  }

  private func switching(_ session: Session) async throws -> SwitchResult {
    let tabs = Array(session.shells.prefix(4))
    for (index, shell) in tabs.enumerated() {
      shell.send(WitnessColor.tabs[index].paint)
    }
    let capture = try await witnessCapture(session, colors: Array(WitnessColor.tabs.prefix(tabs.count)))
    tabs[0].send(WitnessColor.tabs[0].paint)
    var current = 0, samples: [Double] = [], missed = 0
    for _ in 0 ..< options.switches {
      let target = options.switchPattern == "cycle"
        ? (current + 1) % tabs.count : (current + Int.random(in: 1 ..< tabs.count)) % tabs.count
      capture.clear()
      guard session.app.keys.frontmostIsOurs() else {
        throw BenchError("switch: the measured instance is not frontmost; switching aborted")
      }
      let start = BenchClock.now()
      let action = options.switchPattern == "cycle" ? options.nextTabMenu.map { UIAction.menu($0) } : nil
      guard session.app.ui.perform(action ?? session.profile.selectTab(target + 1)) else {
        missed += 1
        continue
      }
      if let frame = await capture.firstFrame(color: target, fraction: 0.3, after: start, timeout: 2) {
        samples.append(BenchClock.milliseconds(start, frame))
        current = target
        session.selectedTab = target + 1
      } else {
        missed += 1
      }
      await BenchClock.pause(Double.random(in: 150 ... 300))
    }
    await capture.stop()
    return SwitchResult(switches: options.switches, missed: missed, latency: Distribution(samples), samples: samples)
  }

  /// The first `floodTabs` shells print `floodRate` lines a second while tab 1 stays visible.
  private func flood(_ session: Session) async throws -> OutputResult {
    await session.select(tab: 1)
    let writers = Array(session.shells.prefix(options.floodTabs))
    let window = try await Windows.shareable(pid: session.app.pid)
    let capture = try WindowCapture(window: window, region: nil, colors: [], refresh: refresh)
    try await capture.start()
    writers.forEach { $0.remove("flood") }
    var usage = Sampler.begin(session.groups)
    for writer in writers {
      writer.send("flood \(options.floodRate)")
    }
    for _ in 0 ..< Int(options.floodSeconds.rounded()) {
      await BenchClock.pause(1000)
      Sampler.sampleMemory(&usage)
    }
    writers.forEach { $0.send("stop") }
    let end = BenchClock.now()
    let measured = Sampler.finish(usage)
    let results = await BenchClock.poll(timeout: 10, interval: 50) { () -> [FloodResult]? in
      let done = writers.compactMap { $0.flood() }
      return done.count == writers.count ? done : nil
    } ?? []
    await capture.stop()
    let frames = capture.frames(after: usage.start).filter { $0.display <= end }.map(\.display)
    return outputResult(frames: frames, seconds: measured.seconds, usage: measured, writers: results)
  }

  /// Tab 1 writes `burstBytes` as fast as the terminal accepts them, then paints the end marker.
  /// The result runs from the command to the first frame that shows the marker.
  private func burst(_ session: Session) async throws -> OutputResult {
    guard let writer = session.shells.first else { throw BenchError("no fixture tab") }
    let capture = try await witnessCapture(session, colors: [.locate])
    capture.clear()
    writer.remove("flood")
    var usage = Sampler.begin(session.groups)
    writer.send("burst \(options.burstBytes)")
    let shown = await capture.firstFrame(color: 0, fraction: 0.3, after: usage.start + 1_000_000, timeout: 120)
    Sampler.sampleMemory(&usage)
    let measured = Sampler.finish(usage)
    await capture.stop()
    guard let shown else { throw BenchError("the burst's end marker never appeared") }
    let frames = capture.frames(after: usage.start).filter { $0.display <= shown }.map(\.display)
    let seconds = Double(shown - usage.start) / 1e9
    return outputResult(frames: frames, seconds: seconds, usage: measured, writers: writer.flood().map { [$0] } ?? [])
  }

  private func outputResult(frames: [UInt64], seconds: Double, usage: UsageReport, writers: [FloodResult])
    -> OutputResult
  {
    let intervals = zip(frames.dropFirst(), frames).map { BenchClock.milliseconds($1, $0) }
    let refreshPeriod = 1000 / refresh
    let contentPeriod = max(refreshPeriod, 1000 / Double(options.floodRate))
    func share(_ limit: Double) -> Double {
      intervals.isEmpty ? 0 : Double(intervals.count(where: { $0 <= limit })) / Double(intervals.count)
    }
    return OutputResult(
      seconds: seconds, frames: frames.count, framesPerSecond: Double(frames.count) / max(seconds, 0.001),
      intervals: Distribution(intervals), onTimeAtRefresh: share(1.5 * refreshPeriod),
      onTimeAtContent: share(1.5 * contentPeriod), longerThan50ms: intervals.count(where: { $0 > 50 }),
      longerThan100ms: intervals.count(where: { $0 > 100 }), usage: usage, linesWritten: writers.map(\.lines),
      writerElapsedMs: writers.map { Double($0.elapsedNS) / 1e6 }
    )
  }
}
