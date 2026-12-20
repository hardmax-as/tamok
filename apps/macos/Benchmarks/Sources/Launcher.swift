import AppKit
import Foundation

/// A private directory per run. Its short path keeps zmx socket names under the sun_path limit.
struct RunDirectory {
  let root: URL
  let tag: String
  let fixture: String

  var home: URL {
    root.appending(path: "h")
  }

  var zdot: URL {
    root.appending(path: "zdot")
  }

  var shells: URL {
    root.appending(path: "shells")
  }

  /// The per-user temporary directory apps get from Foundation, which ignores TMPDIR.
  /// A disposable Tamok workspace keeps its home in `<this>/<tag>`.
  var appTemporary: URL {
    var buffer = [CChar](repeating: 0, count: 1024)
    guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else {
      return FileManager.default.temporaryDirectory
    }
    return URL(filePath: String(cString: buffer), directoryHint: .isDirectory)
  }

  var disposableHome: URL {
    appTemporary.appending(path: tag)
  }

  init(fixture: String) throws {
    tag = UUID().uuidString
    root = URL(filePath: "/private/tmp/tb-" + tag.prefix(6).lowercased())
    self.fixture = fixture
    let manager = FileManager.default
    for directory in [root, home, zdot, shells, root.appending(path: "z"), root.appending(path: "r")] {
      try manager.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
      )
    }
    // Only an interactive zsh inside this run's private ZDOTDIR becomes the fixture; scripts run normally.
    // Setting TB_* here allows hardened backends that sanitize child environments (such as Tamok Rosta) to run it.
    let escapedRoot = root.path.replacingOccurrences(of: "'", with: "'\\''")
    let escapedFixture = fixture.replacingOccurrences(of: "'", with: "'\\''")
    let startup = """
    if [[ -o interactive && -x '\(escapedFixture)' ]]; then
      export TB_RUN='\(escapedRoot)' TB_RUN_ID='\(tag)' TB_FIXTURE='\(escapedFixture)'
      exec '\(escapedFixture)'
    fi
    """
    try startup.write(to: zdot.appending(path: ".zshenv"), atomically: true, encoding: .utf8)
  }

  /// The launch environment. CFFIXED_USER_HOME moves Foundation's home directory, and with it
  /// files under `~`, into the run; HOME and XDG_CONFIG_HOME do the same for shells and tools.
  /// Preferences stay in the user's domain store, so the bundle identifier decides which it uses.
  func environment(_ profile: AppProfile, extra: [String: String] = [:]) -> [String: String] {
    extra.merging([
      "TB_RUN": root.path, "TB_RUN_ID": tag, "TB_FIXTURE": fixture, "ZDOTDIR": zdot.path,
      "ZMX_DIR": root.appending(path: "z").path, "TAMOK_KEEPER_DIRECTORY": root.appending(path: "r").path,
      "HOME": home.path, "CFFIXED_USER_HOME": home.path,
      "XDG_CONFIG_HOME": home.appending(path: ".config").path,
    ]) { $1 }.merging(profile.extraEnvironment(UUID(uuidString: tag) ?? UUID())) { $1 }
  }

  func remove() {
    try? FileManager.default.removeItem(at: root)
    try? FileManager.default.removeItem(at: disposableHome)
    // The disposable workspace's preferences suite is named after the run.
    UserDefaults.standard.removePersistentDomain(forName: "local.tamok.test." + tag)
  }
}

/// One instance of the app under test, launched by this harness through Launch Services.
struct LaunchedApp {
  let pid: pid_t
  let launched: UInt64
  let keys: KeyPoster
  let ui: Accessibility

  @MainActor
  static func open(
    _ url: URL, profile: AppProfile, run: RunDirectory, activate: Bool, extra: [String: String] = [:]
  ) async throws -> LaunchedApp {
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    config.activates = activate
    config.environment = run.environment(profile, extra: extra)
    config.arguments = profile.arguments
    config.addsToRecentItems = false
    config.promptsUserIfNeeded = false
    let start = BenchClock.now()
    let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
    let pid = app.processIdentifier
    return LaunchedApp(pid: pid, launched: start, keys: KeyPoster(pid: pid), ui: Accessibility(pid: pid))
  }

  func window(timeout: Double = 30) async -> UInt64? {
    await BenchClock.poll(timeout: timeout) { Windows.onscreen(pid: pid) == nil ? nil : BenchClock.now() }
  }

  func frontmost(timeout: Double = 10) async -> UInt64? {
    await BenchClock.poll(timeout: timeout) { Windows.frontmost(pid: pid) ? BenchClock.now() : nil }
  }

  /// Quits the app, then ends every process that still carries this run's tag, such as zmx
  /// daemons and fixture shells that outlive a quit by design.
  func quit(run: RunDirectory) async {
    if let app = NSRunningApplication(processIdentifier: pid) {
      app.terminate()
      if await BenchClock.poll(timeout: 8, interval: 20, { Processes.alive(pid) ? nil : true }) == nil {
        app.forceTerminate()
      }
    }
    for signal in [SIGTERM, SIGKILL] {
      for leftover in Processes.tagged(run.tag) {
        kill(leftover, signal)
      }
      await BenchClock.pause(500)
    }
  }
}

/// Git repositories with linked worktrees under the disposable workspace's development folder.
enum FixtureRepositories {
  static func create(in development: URL, repositories: Int, worktrees: Int) throws {
    try FileManager.default.createDirectory(at: development, withIntermediateDirectories: true)
    for index in 0 ..< repositories {
      let repository = development.appending(path: String(format: "fixture-%02d", index))
      try git(["init", "-q", "-b", "main", repository.path])
      try "fixture \(index)\n".write(to: repository.appending(path: "README"), atomically: true, encoding: .utf8)
      try git(["-C", repository.path, "add", "README"])
      let author = ["-c", "user.name=bench", "-c", "user.email=bench@localhost"]
      try git(["-C", repository.path] + author + ["commit", "-qm", "fixture"])
      for tree in 0 ..< worktrees {
        let path = development.appending(path: String(format: "fixture-%02d-wt%d", index, tree)).path
        try git(["-C", repository.path, "worktree", "add", "-q", "-b", "feature/w\(tree)", path])
      }
    }
  }

  private static func git(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/git")
    process.arguments = arguments
    process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "HOME": "/var/empty"]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw BenchError("git \(arguments.joined(separator: " ")) failed") }
  }
}
