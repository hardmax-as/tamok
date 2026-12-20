import AppKit
import Foundation

/// Runs the selected suites against one app bundle and writes one report.
@MainActor
final class Bench {
  let options: Options
  let profile: AppProfile
  let url: URL
  var report: Report

  init(options: Options) throws {
    guard let url = options.app else { throw BenchError("--app is required") }
    guard FileManager.default.isExecutableFile(atPath: options.fixture) else {
      throw BenchError("the fixture shell is missing; run through the bench script")
    }
    self.options = options
    self.url = url
    profile = try AppProfile.named(options)
    var manifest = Manifest.current()
    manifest.app = try AppIdentity(url)
    report = Report(label: options.label, profile: profile.name, manifest: manifest, comparable: manifest.quiet)
  }

  func run() async throws -> URL {
    try refuseForeignInstances()
    if options.suites.contains("launch") {
      try await launchSuite()
    }
    if options.suites.contains("idle") {
      try await idleSuite()
      report.memory = MemoryCheck(report.idle, limits: options.maxFootprint)
    }
    let interactive = options.suites.intersection(["keys", "switch", "flood", "burst"])
    if !interactive.isEmpty {
      try await interactiveSuites(interactive)
    }
    report.comparable = report.comparable && Manifest.current().quiet
    return try report.write(to: options.output)
  }

  /// The harness only drives instances it launched. An instance someone else started, such as
  /// the user's own copy of the app, is never sent input, quit or reconfigured. Preferences are
  /// per bundle identifier and user, so an app this user already set up is refused as well:
  /// a measured instance would read and change the user's own settings.
  private func refuseForeignInstances() throws {
    let id = report.manifest.app?.bundleID ?? ""
    let preferences = FileManager.default.homeDirectoryForCurrentUser
      .appending(path: "Library/Preferences/\(id).plist")
    // Builds made for the benchmark (`build-tamok`, or a source build given a `local.benchmark.`
    // identifier) own their preferences.
    let ownBuild = id == "local.tamok.benchmark-workspace" || id.hasPrefix("local.benchmark.")
    if !ownBuild, FileManager.default.fileExists(atPath: preferences.path),
       !options.allowSharedPreferences
    {
      throw BenchError("""
      \(id) already has preferences for this user. Measure it from a dedicated macOS account, or pass \
      --allow-shared-preferences if those preferences are disposable.
      """)
    }
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
    guard running.isEmpty || options.allowRunningInstance else {
      throw BenchError("""
      \(id) is already running (pid \(running.map { String($0.processIdentifier) }.joined(separator: ", "))). \
      Quit it or measure a copy with another bundle identifier. --allow-running-instance launches a second \
      instance beside it; the harness still sends input only to its own instance.
      """)
    }
  }

  func note(_ text: String) {
    report.notes.append(text)
    print("note: " + text)
  }

  // MARK: Launch

  private func launchSuite() async throws {
    for index in 0 ..< options.launches {
      let session = try await Session.start(url, profile: profile, options: options)
      var sample = LaunchSample(index: index)
      let start = session.app.launched
      if let window = await session.app.window() {
        sample.windowMs = BenchClock.milliseconds(start, window)
      }
      if options.foreground, let front = await session.app.frontmost() {
        sample.frontmostMs = BenchClock.milliseconds(start, front)
        // Setup after the launch times, so an after-launch command never counts toward them.
        do {
          try await session.prepare()
          if let first = await typing(session, into: &sample) {
            await secondTab(session, besides: [first], into: &sample)
          }
        } catch {
          note("launch \(index): \(error)")
        }
      }
      report.launches.append(sample)
      print(String(
        format: "launch %d: window %.1f ms, typing %.1f ms, tab to typing %.1f ms, second tab %.1f ms",
        index,
        sample.windowMs ?? -1,
        sample.typingMs ?? -1,
        sample.tabToTypingMs ?? -1,
        sample.secondTabToTypingMs ?? -1
      ))
      await session.end()
      await BenchClock.pause(2000)
    }
    summarizeLaunches()
  }

  /// Opens a terminal if the app does not, then types `p` until the fixture shell reads one.
  /// Returns that shell once it has read a key.
  private func typing(_ session: Session, into sample: inout LaunchSample) async -> FixtureShell? {
    let start = session.app.launched
    let requested = BenchClock.now()
    var shell: FixtureShell?
    var press: Press?
    var found = 0
    if profile.opensTerminalOnLaunch {
      shell = await session.registry.waitForNew(besides: [], timeout: 15)
    } else {
      for _ in 0 ..< 5 where shell == nil {
        sample.newTabPresses += 1
        if let done = session.app.ui.press(profile.firstTab ?? profile.newTab) {
          found += 1
          press = done
        }
        shell = await session.registry.waitForNew(besides: [], timeout: 3)
      }
    }
    guard let shell else {
      // Tells a control that was never found apart from a terminal whose shell missed the run's variables.
      note(
        "launch \(sample.index): no terminal tab started the fixture "
          + "(\(found) of \(sample.newTabPresses) presses found an enabled control)"
      )
      return nil
    }
    sample.shellMs = BenchClock.milliseconds(start, shell.started)
    sample.tabSearchMs = press.map { BenchClock.milliseconds($0.searched, $0.pressed) }
    sample.tabPressMs = press.map { BenchClock.milliseconds($0.pressed, $0.returned) }
    let probe = await firstKey(session, shell)
    sample.typingMs = probe.map { BenchClock.milliseconds(start, $0) }
    sample.tabToTypingMs = probe.map { BenchClock.milliseconds(press?.pressed ?? requested, $0) }
    return probe == nil ? nil : shell
  }

  /// Opens the next tab through the profile's menu item, the same in every app, and times it from the
  /// press. Keys posted before the new terminal has focus go to the first tab, as a user's would.
  private func secondTab(_ session: Session, besides known: Set<FixtureShell>, into sample: inout LaunchSample) async {
    guard let press = session.app.ui.press(profile.nextTab) else {
      return note("launch \(sample.index): \(profile.nextTab.label) was missing or disabled")
    }
    guard let shell = await session.registry.waitForNew(besides: known, timeout: 5) else {
      return note("launch \(sample.index): \(profile.nextTab.label) started no fixture within 5 s")
    }
    sample.secondTabShellMs = BenchClock.milliseconds(press.pressed, shell.started)
    sample.secondTabToTypingMs = await firstKey(session, shell).map { BenchClock.milliseconds(press.pressed, $0) }
  }

  /// Posts `p` every 5 ms until the shell reads one; returns when it did.
  private func firstKey(_ session: Session, _ shell: FixtureShell) async -> UInt64? {
    await BenchClock.poll(timeout: 10, interval: 5) { () -> UInt64? in
      // Never type while another app is in front: skip this poll instead.
      guard session.app.keys.frontmostIsOurs() else { return nil }
      session.app.keys.press("p")
      return shell.probe
    }
  }

  private func summarizeLaunches() {
    let paths: [(String, KeyPath<LaunchSample, Double?>)] = [
      ("window", \.windowMs), ("frontmost", \.frontmostMs), ("shell", \.shellMs), ("typing", \.typingMs),
      ("tab-to-typing", \.tabToTypingMs), ("tab-search", \.tabSearchMs), ("tab-press", \.tabPressMs),
      ("second-tab-shell", \.secondTabShellMs), ("second-tab-to-typing", \.secondTabToTypingMs),
    ]
    for (name, path) in paths {
      report.launchSummary["first-" + name] = Distribution(report.launches.prefix(1).compactMap { $0[keyPath: path] })
      report.launchSummary["later-" + name] = Distribution(report.launches.dropFirst().compactMap { $0[keyPath: path] })
    }
  }

  // MARK: Idle

  private func idleSuite() async throws {
    let session = try await Session.start(url, profile: profile, options: options, readsFrames: false)
    do {
      try await session.ready(foreground: options.foreground)
      for count in options.tabCounts {
        try await session.openTabs(upTo: count)
        await BenchClock.pause(options.settle * 1000)
        let usage = await Sampler.measure(session.groups, seconds: options.idleSeconds)
        report.idle.append(IdleSample(tabs: session.shells.count, usage: usage))
        print("idle \(session.shells.count) tabs: \(usage.line)")
      }
    } catch {
      note("idle: \(error)")
    }
    if let warning = session.windowWarning {
      note(warning)
    }
    await session.end()
  }
}
