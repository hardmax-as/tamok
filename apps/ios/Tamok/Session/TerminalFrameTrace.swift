#if DEBUG
  import Foundation
  import OSLog
  import QuartzCore
  import TamokProtocol

  /// Only the disposable echo fixture can qualify a key sample. Buffer numbers during the run
  /// and write once the live pane closes so disk latency stays outside the measured interval.
  final class TerminalFrameTrace {
    static let setting = "debugTerminalFrameTimings"
    nonisolated enum Kind: String, Sendable { case key, frame, truncated }

    nonisolated struct Event: Sendable {
      let kind: Kind
      let linked: Bool
      let time: Double
      let presentation: Double
      let renders: Int
      let sample: Int
    }

    private(set) var events: [Event] = []
    private var lastRenders: Int
    private var sequence = 0
    private var expected: String?
    private var preparedAtRenderCount: Int?
    private var keyTime: Double = 0
    private var keyLinked = false
    var awaitingEcho: Bool {
      expected != nil
    }

    init(renders: Int) {
      lastRenders = renders
    }

    func key(_ key: TerminalKey, currentRow: String?, linked: Bool, now: Double = CACurrentMediaTime()) {
      expected = nil
      preparedAtRenderCount = nil
      guard key == .one || key == .two, let currentRow = currentRow?.trimmingCharacters(in: .whitespaces),
            ["TAM188 0", "TAM188 1", "TAM188 2"].contains(currentRow) else { return }
      sequence += 1
      keyTime = now
      keyLinked = linked
      let next = "TAM188 " + key.rawValue
      expected = currentRow == next ? nil : next
      append(Event(kind: .key, linked: linked, time: now, presentation: 0, renders: 0, sample: sequence))
    }

    func prepared(row: String?, renders: Int) {
      guard let expected else { return }
      preparedAtRenderCount = row?.trimmingCharacters(in: .whitespaces) == expected ? renders : nil
    }

    func afterUpdate(renders: Int, presentation: Double, linked: Bool, now: Double = CACurrentMediaTime()) {
      if awaitingEcho, now - keyTime > 5 {
        expected = nil
        preparedAtRenderCount = nil
      }
      guard renders > lastRenders else { return }
      let delta = renders - lastRenders
      lastRenders = renders
      var sample = 0
      if let count = preparedAtRenderCount, renders > count {
        if linked == keyLinked, presentation >= keyTime {
          sample = sequence
        }
        expected = nil
        preparedAtRenderCount = nil
      }
      append(Event(kind: .frame, linked: linked, time: now, presentation: presentation, renders: delta, sample: sample))
    }

    private func append(_ event: Event) {
      if events.count < 32768 {
        events.append(event)
      } else if events.count == 32768 {
        events.append(Event(
          kind: .truncated,
          linked: event.linked,
          time: event.time,
          presentation: 0,
          renders: 0,
          sample: 0
        ))
      }
    }

    func save() {
      guard !events.isEmpty else { return }
      let samples = events
      Task(priority: .utility) { await Self.write(samples) }
    }

    @concurrent private static func write(_ samples: [Event]) async {
      do {
        let folder = URL.cachesDirectory.appending(path: "TerminalTiming", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: UUID().uuidString + ".csv")
        try csv(samples).write(to: url, atomically: true, encoding: .utf8)
      } catch {
        Logger().error("Could not save terminal frame timings.")
      }
    }

    nonisolated static func csv(_ samples: [Event]) -> String {
      var csv = "event,mode,observed_s,estimated_presentation_s,draws,sample\n"
      for event in samples {
        let mode = event.linked ? "link" : "baseline"
        csv += "\(event.kind.rawValue),\(mode),\(event.time),\(event.presentation),\(event.renders),\(event.sample)\n"
      }
      return csv
    }
  }
#endif
