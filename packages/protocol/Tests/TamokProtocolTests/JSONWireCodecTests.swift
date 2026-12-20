import Foundation
import TamokProtocol
import Testing

/// Opt in by exporting the scrubbed corpus into the test bundle before the Release build.
@Suite(.timeLimit(.minutes(5)))
struct JSONWireCodecTests {
  private static let directory: URL? = {
    #if os(macOS)
      if let path = ProcessInfo.processInfo.environment["TAMOK_WIRE_CORPUS"] {
        return URL(filePath: path)
      }
    #endif
    return Bundle.module.url(forResource: "WireBenchCorpus", withExtension: nil)
  }()

  private static let available = directory.map {
    FileManager.default.fileExists(atPath: $0.appending(path: "transcript-largest.json").path)
  } ?? false

  @Test(.enabled(if: Self.available)) func measureWireCodec() throws {
    let directory = try #require(Self.directory)
    func frame(_ name: String) throws -> Data {
      try Data(contentsOf: directory.appending(path: name + ".json"))
    }
    let decoder = WireCoding.decoder()
    for name in ["hello", "hello-resume", "subscribe"] {
      try measure(name, value: decoder.decode(ClientFrame.self, from: frame(name)))
    }
    for size in [20, 128] {
      let frames = try decoder.decode([ServerFrame].self, from: frame("sideband-\(size)"))
      for (index, value) in frames.enumerated() {
        try measure("sideband-\(size)-\(index)", value: value)
      }
    }
    for name in [
      "snapshot-20",
      "snapshot-128",
      "resume-delta",
      "transcript-first",
      "transcript-largest", "transcript-limit",
      "screen-fixture",
      "screen-rosta",
      "screen-limit",
    ] {
      try measure(name, value: decoder.decode(ServerFrame.self, from: frame(name)))
    }

    // /v1/terminal sends binary WebSocket messages whose contents are JSON. Opaque grid and input Data use base64.
    guard case let .screen(screen) = try decoder.decode(ServerFrame.self, from: frame("screen-rosta")) else {
      Issue.record("expected a Rosta screen")
      return
    }
    let ticket = UUID()
    let grid = TerminalGrid(columns: screen.columns ?? 80, rows: screen.rows ?? 24, vt: Data(screen.vt.utf8))
    try measure("terminal-selection", value: TerminalSelection(
      window: UUID(), pane: UUID(), session: "keeper:wire-fixture", instance: UUID(), push: true
    ), terminal: true)
    for size in [0, 1, TerminalTurn.inputLimit] {
      try measure(
        "terminal-turn-\(size)",
        value: TerminalTurn(ticket: ticket, input: Data(repeating: 65, count: size)),
        terminal: true
      )
    }
    try measure("terminal-unchanged", value: TerminalUpdate(ticket: ticket, grid: nil, push: true), terminal: true)
    try measure("terminal-grid", value: TerminalUpdate(ticket: ticket, grid: grid, push: true), terminal: true)
    let large = TerminalGrid(columns: 240, rows: 100, vt: Data(repeating: 65, count: TerminalGrid.byteLimit))
    try measure("terminal-grid-limit", value: TerminalUpdate(ticket: ticket, grid: large, push: true), terminal: true)
  }

  private func measure<T: Codable>(_ name: String, value: T, terminal: Bool = false) throws {
    let wire = try WireCoding.wireEncoder().encode(value)
    var encoding: [Double] = [], decoding: [Double] = []
    for run in 0 ..< 106 {
      let start = ContinuousClock.now
      let bytes = try WireCoding.wireEncoder().encode(value)
      let encoded = ContinuousClock.now
      let decoded = try (terminal ? JSONDecoder() : WireCoding.decoder()).decode(T.self, from: wire)
      let end = ContinuousClock.now
      withExtendedLifetime((bytes, decoded)) {}
      #expect(bytes.count == wire.count)
      if run >= 5 {
        encoding.append(milliseconds(start.duration(to: encoded)))
        decoding.append(milliseconds(encoded.duration(to: end)))
      }
    }
    let enc = encoding.sorted(), dec = decoding.sorted()
    print("WIRE_CODEC \(name) bytes=\(wire.count) n=101 enc50=\(enc[50]) enc95=\(enc[95]) "
      + "dec50=\(dec[50]) dec95=\(dec[95])")
  }

  private func milliseconds(_ duration: Duration) -> Double {
    let value = duration.components
    return Double(value.seconds) * 1000 + Double(value.attoseconds) / 1e15
  }
}
