import AppKit
import Foundation

/// One launch of the app under test in its own run directory, with the fixture shells it opened.
@MainActor
final class Session {
  let run: RunDirectory
  let app: LaunchedApp
  let profile: AppProfile
  let url: URL
  let registry: ShellRegistry
  private(set) var shells: [FixtureShell] = []

  private init(run: RunDirectory, app: LaunchedApp, profile: AppProfile, url: URL) {
    self.run = run
    self.app = app
    self.profile = profile
    self.url = url
    registry = ShellRegistry(directory: run.shells)
  }

  /// `readsFrames: false` is for a suite that reads only process counters, such as idle. An alert over its window is
  /// reported instead of ending the session, since the alert changes no counter the suite reads.
  static func start(
    _ url: URL, profile: AppProfile, options: Options, readsFrames: Bool = true
  ) async throws -> Session {
    let run = try RunDirectory(fixture: options.fixture)
    // Each launch of a benchmark build starts from fresh preferences. Those domains are its own.
    if let id = Self.ownDomain(url) {
      UserDefaults.standard.removePersistentDomain(forName: id)
    }
    // The disposable Tamok workspace lists <its home>/development. Other apps get the same
    // repositories in the run's home, for an after-launch command to add.
    let development = (profile.name == "tamok" ? run.disposableHome : run.home).appending(path: "development")
    if options.repositories > 0 {
      try FixtureRepositories.create(
        in: development, repositories: options.repositories, worktrees: options.worktrees
      )
    }
    let app = try await LaunchedApp.open(
      url, profile: profile, run: run, activate: options.foreground, extra: options.appEnvironment
    )
    // Profilers attach to this pid. Another process with the same name may belong to the user.
    print("launched pid \(app.pid) run \(run.root.path)")
    let session = Session(run: run, app: app, profile: profile, url: url)
    session.development = development
    session.setup = Setup(
      command: options.afterLaunch, windowSize: options.windowSize, origin: options.windowOrigin,
      nextTab: options.switchPattern == "cycle" ? options.nextTabMenu.map { UIAction.menu($0) } : nil,
      readsFrames: readsFrames
    )
    return session
  }

  /// What `prepare` does once the window is up, before any measurement that needs it.
  struct Setup {
    var command: String?
    var windowSize: CGSize?
    var origin = CGPoint(x: 80, y: 60)
    /// For apps whose tabs have only a Next Tab item: selecting tab N presses it until N is selected.
    var nextTab: UIAction?
    /// False when the suite reads no frames, so an alert over the window does not end it.
    var readsFrames = true
  }

  /// The selected tab, 1-based, as far as the harness knows: a new tab is selected when it opens.
  var selectedTab = 0

  private(set) var development = URL(filePath: "/")
  private(set) var setup = Setup()
  private(set) var windowWarning: String?

  /// Sizes the window and runs the after-launch command with the app's pid and the fixture
  /// repositories in its environment. A failing command ends the session.
  func prepare() async throws {
    if setup.windowSize != nil {
      // A busy main thread answers no Accessibility request. Wait for it and report the wait
      // (5 Dec 2026: Workspace start-up stalled about 35 s in a Launch Services icon lookup).
      let start = BenchClock.now()
      let ready = await BenchClock.poll(timeout: 90, interval: 100) { app.ui.responds() ? true : nil }
      print(String(
        format: "accessibility ready after %.0f ms%@",
        BenchClock.milliseconds(start, BenchClock.now()),
        ready == nil ? " (gave up)" : ""
      ))
    }
    if let size = setup.windowSize {
      // Some apps lay their window out again after they first answer Accessibility. Retry until the
      // window really has the requested frame.
      let wanted = CGRect(origin: setup.origin, size: size)
      let placed = await BenchClock.poll(timeout: 3, interval: 300) { () -> Bool? in
        guard app.ui.resizeWindow(to: size, origin: setup.origin),
              let frame = Windows.onscreen(pid: app.pid) else { return nil }
        return abs(frame.minX - wanted.minX) <= 2 && abs(frame.minY - wanted.minY) <= 2
          && abs(frame.width - wanted.width) <= 24 && abs(frame.height - wanted.height) <= 24 ? true : nil
      }
      if placed == nil {
        throw BenchError(
          "could not place the window at \(wanted); it is at \(Windows.onscreen(pid: app.pid).map { "\($0)" } ?? "?")"
        )
      }
    }
    // A system alert floats above every app. A window whose frames are measured must not lie under one.
    if let window = Windows.onscreen(pid: app.pid),
       let alert = Windows.alerts().first(where: { $0.intersects(window) })
    {
      let text = "an alert window at \(alert) overlaps the measured window at \(window)"
      guard !setup.readsFrames else { throw BenchError(text) }
      windowWarning = "\(text); this suite reads no frames and continues"
    }
    guard let command = setup.command else { return }
    let process = Process()
    process.executableURL = URL(filePath: command)
    process.environment = ProcessInfo.processInfo.environment.merging([
      "TB_APP_PID": String(app.pid), "TB_DEVELOPMENT": development.path, "TB_RUN": run.root.path,
    ]) { $1 }
    try process.run()
    let finished = await BenchClock.poll(timeout: 180, interval: 50) { process.isRunning ? nil : true }
    guard finished != nil, process.terminationStatus == 0 else {
      process.terminate()
      throw BenchError("after-launch command failed: \(command)")
    }
  }

  var groups: ProcessGroups {
    ProcessGroups(app: app.pid, tag: run.tag, bundle: nil)
  }

  /// Waits for the window and, in foreground runs, for keyboard focus and the launch terminal.
  func ready(foreground: Bool) async throws {
    guard await app.window() != nil else { throw BenchError("no window within 30 s") }
    if foreground, await app.frontmost() == nil {
      throw BenchError("the app did not come to the front")
    }
    try await prepare()
    guard foreground else { return }
    if profile.opensTerminalOnLaunch, shells.isEmpty,
       let shell = await registry.waitForNew(besides: [], timeout: 15)
    {
      shells.append(shell)
      selectedTab = 1
    }
  }

  /// Chooses New Tab and waits for the new tab's fixture shell. Retries twice.
  @discardableResult
  func openTab() async -> FixtureShell? {
    let known = Set(registry.current())
    for _ in 0 ..< 3 {
      _ = app.ui.perform(shells.isEmpty ? profile.firstTab ?? profile.newTab : profile.newTab)
      if let shell = await registry.waitForNew(besides: known, timeout: 5) {
        shells.append(shell)
        selectedTab = shells.count
        return shell
      }
    }
    return nil
  }

  func openTabs(upTo count: Int) async throws {
    while shells.count < count {
      guard await openTab() != nil else {
        let action = shells.isEmpty ? profile.firstTab ?? profile.newTab : profile.newTab
        let found = app.ui.perform(action) ? "found" : "did not find"
        throw BenchError(
          "tab \(shells.count + 1) did not start the fixture (a final press \(found) an enabled control)"
        )
      }
    }
  }

  func select(tab number: Int) async {
    if let next = setup.nextTab, selectedTab > 0, !shells.isEmpty {
      for _ in 0 ..< (number - selectedTab + shells.count) % shells.count {
        _ = app.ui.perform(next)
        await BenchClock.pause(200)
      }
    } else {
      _ = app.ui.perform(profile.selectTab(number))
    }
    selectedTab = number
    await BenchClock.pause(400)
  }

  func end() async {
    await app.quit(run: run)
    run.remove()
    if let id = Self.ownDomain(url) {
      UserDefaults.standard.removePersistentDomain(forName: id)
    }
  }

  /// The preferences domain of a build made for the benchmark, which the harness may clear.
  static func ownDomain(_ url: URL) -> String? {
    guard let id = Bundle(url: url)?.bundleIdentifier,
          id == "local.tamok.benchmark-workspace" || id.hasPrefix("local.benchmark.") else { return nil }
    return id
  }
}
