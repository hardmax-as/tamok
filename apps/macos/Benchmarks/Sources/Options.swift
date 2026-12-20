import CoreGraphics
import Foundation

/// Command-line options. Every timed default follows docs/MAC-APP.md's acceptance workloads.
struct Options {
  var command = "help"
  var app: URL?
  var profile = "generic"
  var label = "run"
  var output = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "benchmark-results")
  var suites: Set<String> = ["launch", "idle", "keys", "switch", "flood", "burst"]
  var launches = 10
  var tabCounts = [0, 4, 16]
  var settle = 20.0
  var idleSeconds = 60.0
  var keys = 1000
  var switches = 100
  var floodSeconds = 60.0
  var floodRate = 100
  var floodTabs = 4
  var burstBytes = 10 * 1_048_576
  var repositories = 10
  var worktrees = 3
  var foreground = ProcessInfo.processInfo.environment["TB_ALLOW_FOREGROUND"] == "1"
  var allowRunningInstance = false
  var allowSharedPreferences = false
  /// The generic profile's app opens a terminal by itself on launch.
  var terminalOnLaunch = false
  /// Run after the window appears, with TB_APP_PID, TB_DEVELOPMENT and TB_RUN set.
  var afterLaunch: String?
  /// Window size in points, applied through Accessibility before measuring.
  var windowSize: CGSize?
  /// Top-left corner of the measured window, `--window-origin X,Y` in points. Keeps it clear of an alert.
  var windowOrigin = CGPoint(x: 80, y: 60)
  /// Arguments for a generic app, from repeated `--app-arg VALUE`.
  var appArguments: [String] = []
  var pid: pid_t?
  var bundleID: String?
  var seconds = 60.0
  var fixture = ""
  /// Menu paths for the generic profile, separated by ">". `%d` stands for the tab number.
  var newTabMenu = ["File", "New Tab"]
  var selectTabMenu = ["Window", "Select Tab %d"]
  /// `--select-tab-key cmd+%d`: select tabs with a key instead of a menu item.
  var selectTabKey: String?
  /// `--capture region`: film the window's area of the display instead of the window. For apps whose tabs are
  /// separate windows in the same frame.
  var captureRegion = false
  /// `--switch-pattern cycle`: every switch goes to the next tab instead of a random other one.
  var switchPattern = "random"
  /// `--next-tab-menu "Window>Show Next Tab"`: the switch action in the cycle pattern.
  var nextTabMenu: [String]?
  /// A button that opens the first terminal, for an app whose New Tab menu item stays disabled
  /// until a terminal has focus. Matched by title or accessibility description.
  var firstTabButton: String?
  /// Extra variables for the app under test, from repeated `--app-env KEY=VALUE`. The harness's own
  /// run variables win over a key given here.
  var appEnvironment: [String: String] = [:]
  /// `--max-footprint 0=60,4=80`: the most app footprint, in MiB, the idle suite may average at each tab count.
  /// A run over a limit, or without a sample for a limited count, exits with status 2.
  var maxFootprint: [Int: Double] = [:]

  init(_ arguments: [String]) throws {
    var queue = arguments[...]
    if let first = queue.first, !first.hasPrefix("-") {
      command = first
      queue = queue.dropFirst()
    }
    while let flag = queue.popFirst() {
      if let path = Self.switches[flag] {
        self[keyPath: path] = true
        continue
      }
      guard let value = queue.popFirst() else { throw BenchError("\(flag) needs a value") }
      try apply(flag, value)
    }
  }

  private static let texts: [String: WritableKeyPath<Options, String>] = [
    "--profile": \.profile, "--label": \.label, "--fixture": \.fixture,
  ]

  private static let optionalTexts: [String: WritableKeyPath<Options, String?>] = [
    "--bundle-id": \.bundleID, "--after-launch": \.afterLaunch, "--first-tab-button": \.firstTabButton,
    "--select-tab-key": \.selectTabKey,
  ]

  private static let menuPaths: [String: WritableKeyPath<Options, [String]>] = [
    "--new-tab-menu": \.newTabMenu, "--select-tab-menu": \.selectTabMenu,
  ]

  private static let optionalMenuPaths: [String: WritableKeyPath<Options, [String]?>] = [
    "--next-tab-menu": \.nextTabMenu,
  ]

  private mutating func apply(_ flag: String, _ value: String) throws {
    if let path = Self.texts[flag] {
      self[keyPath: path] = value
      return
    }
    if let path = Self.optionalTexts[flag] {
      self[keyPath: path] = value
      return
    }
    if let path = Self.menuPaths[flag] {
      self[keyPath: path] = value.split(separator: ">").map(String.init)
      return
    }
    if let path = Self.optionalMenuPaths[flag] {
      self[keyPath: path] = value.split(separator: ">").map(String.init)
      return
    }
    switch flag {
    case "--app": app = URL(filePath: value)
    case "--out": output = URL(filePath: value)
    case "--suites": suites = Set(value.split(separator: ",").map(String.init))
    case "--tabs": tabCounts = value.split(separator: ",").compactMap { Int($0) }.sorted()
    case "--window-size": windowSize = try Self.size(value)
    default: try applyAppSetting(flag, value)
    }
  }

  /// The app's environment and arguments, window placement, the switch pattern and the capture source.
  private mutating func applyAppSetting(_ flag: String, _ value: String) throws {
    switch flag {
    case "--app-env": try addAppEnvironment(value)
    case "--window-origin":
      let parts = value.split(separator: ",").compactMap { Double($0) }
      guard parts.count == 2 else { throw BenchError("--window-origin needs X,Y") }
      windowOrigin = CGPoint(x: parts[0], y: parts[1])
    case "--app-arg": appArguments.append(value)
    case "--max-footprint": maxFootprint = try MemoryCheck.limits(value)
    case "--switch-pattern":
      guard value == "random" || value == "cycle" else { throw BenchError("--switch-pattern is random or cycle") }
      switchPattern = value
    case "--capture":
      guard value == "window" || value == "region" else { throw BenchError("--capture is window or region") }
      captureRegion = value == "region"
    default: try applyNumber(flag, value)
    }
  }

  private mutating func addAppEnvironment(_ value: String) throws {
    guard let equals = value.firstIndex(of: "="), equals != value.startIndex else {
      throw BenchError("--app-env needs KEY=VALUE")
    }
    appEnvironment[String(value[..<equals])] = String(value[value.index(after: equals)...])
  }

  private static let switches: [String: WritableKeyPath<Options, Bool>] = [
    "--foreground": \.foreground, "--allow-running-instance": \.allowRunningInstance,
    "--allow-shared-preferences": \.allowSharedPreferences, "--terminal-on-launch": \.terminalOnLaunch,
  ]

  private static func size(_ value: String) throws -> CGSize {
    let parts = value.split(separator: "x").compactMap { Double($0) }
    guard parts.count == 2 else { throw BenchError("--window-size needs WIDTHxHEIGHT") }
    return CGSize(width: parts[0], height: parts[1])
  }

  private static let integers: [String: WritableKeyPath<Options, Int>] = [
    "--launches": \.launches, "--keys": \.keys, "--switches": \.switches, "--flood-rate": \.floodRate,
    "--flood-tabs": \.floodTabs, "--burst-bytes": \.burstBytes, "--repos": \.repositories,
    "--worktrees": \.worktrees,
  ]

  private static let reals: [String: WritableKeyPath<Options, Double>] = [
    "--settle": \.settle, "--idle": \.idleSeconds, "--flood-seconds": \.floodSeconds, "--seconds": \.seconds,
  ]

  private mutating func applyNumber(_ flag: String, _ value: String) throws {
    guard let number = Double(value), number >= 0 else { throw BenchError("\(flag) needs a number") }
    if let path = Self.integers[flag] {
      self[keyPath: path] = Int(number)
    } else if let path = Self.reals[flag] {
      self[keyPath: path] = number
    } else if flag == "--pid" {
      pid = pid_t(number)
    } else {
      throw BenchError("unknown option \(flag)")
    }
  }

  static let usage = """
  usage: bench run --app PATH --profile tamok|generic [--label NAME] [--out DIR] [--foreground]
                   [--allow-running-instance] [--allow-shared-preferences]
                   [--new-tab-menu "File>New Tab"] [--select-tab-menu "Window>Select Tab %d"]
                   [--select-tab-key cmd+%d] [--switch-pattern random|cycle] [--next-tab-menu "Window>Show Next Tab"]
                   [--terminal-on-launch] [--after-launch PATH] [--window-size 1080x620] [--window-origin 80,60]
                   [--app-env KEY=VALUE] [--app-arg VALUE] [--capture window|region]
                   [--suites launch,idle,keys,switch,flood,burst] [--launches N] [--tabs 0,4,16]
                   [--settle S] [--idle S] [--keys N] [--switches N] [--flood-seconds S]
                   [--flood-rate N] [--flood-tabs N] [--burst-bytes N] [--repos N] [--worktrees N]
                   [--max-footprint 0=60,4=80]
         bench passive (--pid N | --bundle-id ID) [--seconds S] [--label NAME] [--out DIR]
         bench manifest
  Tests that open tabs or type take keyboard focus and need --foreground or TB_ALLOW_FOREGROUND=1.
  """
}
