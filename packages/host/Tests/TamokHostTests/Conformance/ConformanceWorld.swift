import Foundation
@testable import TamokHost
import TamokProtocol

/// Bytes that reached one pane's program, decoded from the calls an adapter made with its tool's documented
/// semantics (zmx `send` stdin, tmux `paste-buffer -p`, herdr `agent.prompt` …; see each `*Conformance.swift`).
struct PtyWrite: Equatable, Sendable, CustomStringConvertible {
  var target: String
  var bytes: String

  var description: String {
    "\(target) ← \(bytes.debugDescription)"
  }
}

/// One session the world's fixtures contain, and what the adapter must report for it.
struct ExpectedSession: Sendable {
  /// The id as `discover()` reports it.
  var id: String
  var agent: String
  var state: SessionState
  var statusSource: StatusSource
  /// Where writes for this session must land (zmx session name, tmux pane id, herdr pane id).
  var target: String
  var capabilities: SessionCapabilities
}

/// What the fixture returns on the transport and what should reach the client after capture.
struct ScreenCaptureFixture {
  var input: String
  var expected: String
  var size: (columns: Int, rows: Int)?
}

/// A production adapter wired to disposable fixtures.
struct ConformanceWorld: Sendable {
  var source: any SessionSource
  /// The sessions the fixture registers, with their independently expected capabilities.
  var expected: [ExpectedSession]
  /// Everything that reached a pane so far, in order.
  var received: @Sendable () -> [PtyWrite]
  /// Every external call so far, as "<tool> <verb>" (for example "tmux list-panes", "herdr pane.list").
  var calls: @Sendable () -> [String]
  /// The calls an adapter may make while its tool is not running: short read-only probes that cannot start
  /// a server or leave a process behind.
  var probesWhenNotRunning: Set<String>
  var cleanup: @Sendable () -> Void

  /// A socket fixture answers the one-shot request while the production adapter reads it.
  var replyToScreen: (@Sendable () throws -> Void)?

  /// Bytes received per target, concatenated (adapters may split one write over several calls).
  func bytes(for target: String) -> String {
    received().filter { $0.target == target }.map(\.bytes).joined()
  }

  func screen(sessionID: String) async throws -> ScreenSnapshot? {
    async let snapshot = source.screen(sessionID: sessionID)
    try replyToScreen?()
    return try await snapshot
  }
}

/// The adapters under the suite. A new multiplexer is done when it is added here and passes.
enum AdapterUnderTest: String, CaseIterable, Sendable, CustomStringConvertible {
  case zmx
  case zmx1
  case herdr
  case tmux
  case zellij
  case wezterm
  case kitty
  case cmux
  case rex
  case paradev
  case t3code
  case orca
  case terminal
  case keeper
  case pi
  case opencode

  var description: String {
    rawValue
  }

  var inputRefusal: SourceError {
    switch self {
    case .terminal: .readOnly(PlainTerminalSource.writeRefusal)
    case .orca: .readOnly(OrcaSource.refusal)
    case .paradev: .readOnly(ParadevSource.writeRefusal)
    case .t3code: .readOnly(T3CodeSource.writeRefusal)
    default: .notSupported
    }
  }

  var screenCapture: ScreenCaptureFixture {
    switch self {
    case .keeper:
      // The keeper sends one already-bounded active grid with its own geometry.
      let grid = "\u{1B}[Hcurrent 界\r\nrow two"
      return ScreenCaptureFixture(input: grid, expected: grid, size: (91, 27))
    case .zmx, .zmx1, .herdr, .tmux, .zellij, .wezterm, .kitty, .cmux, .rex, .paradev, .t3code, .orca, .terminal, .pi,
         .opencode:
      // The wire cap cuts a three-byte character. Only complete characters may survive.
      let limit = WireLimits.maxScreenBytes
      return ScreenCaptureFixture(
        input: "x" + String(repeating: "✳", count: limit / 2),
        expected: "x" + String(repeating: "✳", count: (limit - 1) / 3)
      )
    }
  }

  private func stateWorld(running: Bool, screen: String) throws -> ConformanceWorld {
    switch self {
    case .opencode:
      OpenCodeConformance.world(running: running)
    case .pi:
      try PiConformance.world(withHistory: running)
    case .paradev:
      try ParadevConformance.world(running: running)
    case .t3code:
      try T3CodeConformance.world(running: running)
    default:
      try OrcaConformance.world(running: running, screen: screen)
    }
  }

  private func terminalWorld(running: Bool, screen: String) async throws -> ConformanceWorld {
    switch self {
    case .wezterm:
      running ? try await WezTermConformance.running(screen: screen) : try await WezTermConformance.notRunning()
    case .kitty:
      running ? try await KittyConformance.running(screen: screen) : try await KittyConformance.notRunning()
    case .cmux:
      running ? try await CmuxConformance.running(screen: screen) : try await CmuxConformance.notRunning()
    case .rex:
      running ? try await RexConformance.running(screen: screen) : try await RexConformance.notRunning()
    default:
      running
        ? try await PlainTerminalConformance.running(screen: screen)
        : try await PlainTerminalConformance.notRunning()
    }
  }

  /// The world with its fixtures loaded; `screen` is what a screen capture returns.
  func running(screen: String = "\u{1B}[1mscreen\u{1B}[0m") async throws -> ConformanceWorld {
    switch self {
    case .zmx, .zmx1: try await ZmxConformance.running(screen: screen, abi: self == .zmx ? .packed081 : .version1)
    case .herdr: try await HerdrConformance.running(screen: screen)
    case .tmux: try await TmuxConformance.running(screen: screen)
    case .zellij: try await ZellijConformance.running(screen: screen)
    case .wezterm, .kitty, .cmux, .rex, .terminal: try await terminalWorld(running: true, screen: screen)
    case .orca, .pi, .opencode, .paradev, .t3code: try stateWorld(running: true, screen: screen)
    case .keeper: try await KeeperConformance.running(screen: screen)
    }
  }

  /// The tool is installed but its server is not running (or no agent runs, for hook-only sessions).
  func notRunning() async throws -> ConformanceWorld {
    switch self {
    case .zmx, .zmx1: try await ZmxConformance.notRunning(abi: self == .zmx ? .packed081 : .version1)
    case .herdr: try await HerdrConformance.notRunning()
    case .tmux: try await TmuxConformance.notRunning()
    case .zellij: try await ZellijConformance.notRunning()
    case .wezterm, .kitty, .cmux, .rex, .terminal: try await terminalWorld(running: false, screen: "")
    case .orca, .pi, .opencode, .paradev, .t3code: try stateWorld(running: false, screen: "")
    case .keeper: try await KeeperConformance.notRunning()
    }
  }
}

/// The bytes a terminal program reads for each key, written out independently of the adapters'
/// own tables (legacy xterm encoding, normal cursor mode).
enum CanonicalKeys {
  // swiftlint:disable:next cyclomatic_complexity
  static func bytes(_ key: TerminalKey) -> String {
    switch key {
    case .enter: "\r"
    case .escape: "\u{1B}"
    case .tab: "\t"
    case .shiftTab: "\u{1B}[Z"
    case .up: "\u{1B}[A"
    case .down: "\u{1B}[B"
    case .right: "\u{1B}[C"
    case .left: "\u{1B}[D"
    case .backspace: "\u{7F}"
    case .yes: "y"
    case .no: "n"
    case .one, .two, .three, .four, .five, .six, .seven, .eight, .nine: key.rawValue
    case .ctrlC: "\u{03}"
    case .ctrlA, .ctrlB, .ctrlD, .ctrlE, .ctrlF, .ctrlG, .ctrlH, .ctrlI, .ctrlJ, .ctrlK, .ctrlL, .ctrlM, .ctrlN,
         .ctrlO, .ctrlP, .ctrlQ, .ctrlR, .ctrlS, .ctrlT, .ctrlU, .ctrlV, .ctrlW, .ctrlX, .ctrlY, .ctrlZ:
      control(key)
    }
  }

  /// Ctrl-A is 0x01 … Ctrl-Z is 0x1A.
  private static func control(_ key: TerminalKey) -> String {
    let letter = key.rawValue.dropFirst(4).lowercased()
    guard let scalar = letter.unicodeScalars.first, letter.count == 1 else { return "<bad \(key.rawValue)>" }
    return String(UnicodeScalar(UInt8(scalar.value - 0x60)))
  }

  static let pasteStart = "\u{1B}[200~"
  static let pasteEnd = "\u{1B}[201~"

  static func bracketed(_ text: String) -> String {
    pasteStart + text + pasteEnd
  }
}
