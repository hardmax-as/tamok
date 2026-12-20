import AppKit
import ApplicationServices
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

extension NativeRestoreTests {
  @Test(
    .enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_ZMX_WORKSPACE"] != nil && KeyboardFixture
      .keeper == nil),
    .reservedDesktop
  )
  func signedWorkspaceTypesIntoOneDisposableZmx() async throws {
    try await runSignedKeyboardWorkspace()
  }

  @Test(.reservedDesktop, .enabled(if: KeyboardFixture.keeper != nil &&
      ProcessInfo.processInfo.environment["TAMOK_TEST_KEYBOARD_WORKSPACE"] != nil))
  func signedWorkspaceTypesIntoOneDisposableKeeper() async throws {
    try await runSignedKeyboardWorkspace()
  }

  private func runSignedKeyboardWorkspace() async throws {
    guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else { throw Failure(step: "fixture window access") }
    let env = ProcessInfo.processInfo.environment
    let bundle = try URL(filePath: #require(env["TAMOK_TEST_KEYBOARD_WORKSPACE"] ?? env["TAMOK_TEST_ZMX_WORKSPACE"]))
      .standardizedFileURL
    try await withPrivateTerminals(native: true) { host, root, sockets in
      let storage = try DisposableWorkspaceKeychain()
      defer { try? storage.remove() }
      let app = try await launch(bundle, storage.id, home: storage.directory)
      defer {
        if !app.isTerminated {
          app.forceTerminate()
        }
      }
      let run = InteractiveRun(bundle: bundle, app: app, root: root, storage: storage)
      let ui = AXUIElementCreateApplication(app.processIdentifier)
      try await pair(address: host.address, code: host.pairingCode(), mode: .remember, in: ui)
      let savedInPrivateKeychain = try storage.store.load().count == 1
      try #require(savedInPrivateKeychain)
      if KeyboardFixture.matched, !KeyboardFixture.preflight {
        try await withKeyboardLoad(ui: ui) {
          try await verifyPairedWorkspace(host, run: run, sockets: sockets)
        }
      } else {
        try await verifyPairedWorkspace(host, run: run, sockets: sockets)
      }
    }
  }

  private struct InteractiveRun {
    let bundle: URL
    let app: NSRunningApplication
    let root: URL
    let storage: DisposableWorkspaceKeychain
  }

  private func verifyPairedWorkspace(_ host: DisposableHost, run: InteractiveRun, sockets: URL) async throws {
    let controller = try #require(host.pairedIDs().first)
    let network = WorkspaceNetwork.makeSession()
    defer { network.invalidateAndCancel() }
    let endpoint = try HostEndpoint(userInput: host.address)
    let phone = try await PairingClient(session: network).pair(
      endpoint: endpoint,
      code: host.pairingCode(),
      deviceName: "Passive viewer"
    )
    host.stop()
    try await KeyboardFixture.start(host, sockets: sockets, device: controller)
    let store = HostStore()
    let observer = HostConnection(store: store, deviceId: phone.deviceId) {
      WorkspaceTransport(endpoint: endpoint, token: phone.token, session: network)
    }
    await observer.start()
    let north: String = try await wait("isolated two-session registry") {
      guard store.sessions.count == 2, KeyboardFixture.session("south", in: store.sessions.keys) != nil else {
        return nil
      }
      return KeyboardFixture.session("north", in: store.sessions.keys)
    }
    await observer.subscribe(sessionId: north, transcript: false, screen: true)
    do {
      try await exerciseWorkspace(run, store: store, observer: observer, north: north)
    } catch {
      await observer.stop()
      throw error
    }
    await observer.stop()
    try verifyInputAudit(host, device: controller, north: north)
  }

  private func exerciseWorkspace(
    _ run: InteractiveRun,
    store: HostStore,
    observer: HostConnection,
    north: String
  ) async throws {
    let (app, root, storage) = (run.app, run.root, run.storage)
    _ = try await openKeyboardSplit(app)
    try post(app, text: "g")
    try post(app, text: "o")
    try post(app, key: 36)
    let before: [Int] = try await wait("Bash started the foreground terminal fixture") { sample(root, "north") }
    try check(before, rows: KeyboardFixture.rows, cols: KeyboardFixture.columns, bytes: 0)
    let pane = try await exerciseModes(app, storage: storage, root: root)
    try await measureEcho(app, pane: pane, root: root)
    let final = try #require(sample(root, "north"))
    let screen: ScreenSnapshot = try await wait("phone observes final grid and cursor") {
      guard let screen = store.screens[north], screen.columns == KeyboardFixture.columns,
            screen.rows == KeyboardFixture.rows,
            screen.vt.contains(String(repeating: "b", count: 12)) else { return nil }
      return screen
    }
    try await checkCursor(in: pane.reader)
    try await quit(app)
    try await verifyReopen(run.bundle, storage: storage, root: root, final: final, before: before)
    await observer.unsubscribe(sessionId: north)
    await observer.stop()
    store.reset()
    await observer.start()
    await observer.subscribe(sessionId: north, transcript: false, screen: true)
    let _: Bool = try await wait("fresh identical screen including cursor after relaunch") {
      store.screens[north]?.vt == screen.vt ? true : nil
    }
    try check(#require(sample(root, "south")), rows: KeyboardFixture.rows, cols: KeyboardFixture.columns, bytes: 0)
  }

  private func verifyInputAudit(_ host: DisposableHost, device: String, north: String) throws {
    struct Entry: Decodable { let deviceId, sessionId, kind, result: String; let byteCount: Int }
    let data = try Data(contentsOf: host.directory.appending(path: "audit.jsonl"))
    let entries = try data.split(separator: 10).map { try JSONDecoder().decode(Entry.self, from: $0) }
    let scoped = entries.allSatisfy {
      $0.deviceId == device && $0.sessionId == north && $0.kind == "terminalInput"
    }
    #expect(scoped)
    // Each input records its intent ("requested") before its outcome, and every outcome is "ok".
    let outcomes = entries.filter { $0.result != "requested" }
    #expect(outcomes.allSatisfy { $0.result == "ok" })
    #expect(outcomes.map(\.byteCount).reduce(0, +) == 34 + KeyboardFixture.keyCount)
    #expect(entries.filter { $0.result == "requested" }.map(\.byteCount) == outcomes.map(\.byteCount))
  }

  private func verifyReopen(
    _ bundle: URL,
    storage: DisposableWorkspaceKeychain,
    root: URL,
    final: [Int],
    before: [Int]
  ) async throws {
    let reopened = try await launch(bundle, storage.id, home: storage.directory)
    defer {
      if !reopened.isTerminated {
        reopened.forceTerminate()
      }
    }
    let next = AXUIElementCreateApplication(reopened.processIdentifier)
    try await waitForKeyboard(reopened)
    _ = try await keyboardReader("north", in: next)
    let restoredReadOnly = !elements(next).contains { text($0, "AXIdentifier") == "terminal.keyboard" }
    try #require(restoredReadOnly)
    let pane = try await enterNorth(reopened)
    try await requireColor(.green, capture: echoCapture(reopened, pane: pane))
    try await checkCursor(in: pane.reader)
    let restored = try #require(sample(root, "north"))
    #expect(restored == final)
    #expect(restored.prefix(2) == before.prefix(2))
    try await click("Detach", in: pane.reader)
    try await quit(reopened)
  }

  private func checkCursor(in root: AXUIElement) async throws {
    let _: Bool = try await wait("rendered cursor at row two, column sixteen") {
      elements(root).contains { text($0, "AXIdentifier") == "terminal.keyboard" &&
        text($0, "AXValue") == "Cursor row 2, column 16"
      } ? true : nil
    }
  }

  func sample(_ root: URL, _ name: String) -> [Int]? {
    guard let data = try? String(contentsOf: root.appending(path: name + "/sample"), encoding: .utf8)
    else { return nil }
    let fields = data.split(separator: " ").compactMap { Int($0) }
    return fields.count == 6 ? fields : nil
  }

  private func check(_ sample: [Int], rows: Int, cols: Int, bytes: Int) throws {
    guard sample.count == 6, sample[2] == rows, sample[3] == cols, sample[4] == bytes else {
      throw Failure(step: "fixture geometry or byte count")
    }
  }

  func waitForKeyboard(_ app: NSRunningApplication) async throws {
    app.activate()
    let _: Bool = try await wait("fixture window active") { app.isActive ? true : nil }
    try await Task.sleep(for: .milliseconds(200))
  }

  private func exerciseModes(
    _ app: NSRunningApplication,
    storage: DisposableWorkspaceKeychain,
    root: URL
  ) async throws -> KeyboardPane {
    try await Task.sleep(for: .milliseconds(150))
    try post(app, text: "ø")
    try await requirePrefix(2, root: root, mode: "Unicode")
    try post(app, key: 126)
    try await requirePrefix(5, root: root, mode: "application cursor")
    try post(app, key: 8, flags: .maskControl)
    try await requirePrefix(6, root: root, mode: "control")
    let board = NSPasteboard(name: .init("local.tamok.test." + storage.id))
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("雪\nabc", forType: .string)
    try post(app, key: 9, flags: .maskCommand)
    try await requirePrefix(25, root: root, mode: "bracketed paste")
    let ui = AXUIElementCreateApplication(app.processIdentifier)
    try await visitOtherReaderAndTab(app, in: ui)
    let pane = try await enterNorth(app)
    try post(app, key: 126)
    try await requirePrefix(28, root: root, mode: "normal cursor")
    board.clearContents()
    board.setString("布", forType: .string)
    try post(app, key: 9, flags: .maskCommand)
    try await requirePrefix(31, root: root, mode: "ordinary paste")
    return pane
  }

  private func visitOtherReaderAndTab(_ app: NSRunningApplication, in ui: AXUIElement) async throws {
    let north = try await keyboardReader("north", in: ui)
    try await focusHeading(in: keyboardReader("south", in: ui), app: app)
    let _: Bool = try await wait("north released keyboard after focusing south") {
      elements(north).contains { text($0, "AXIdentifier") == "terminal.keyboard" } ? nil : true
    }
    try await click("reader.newTab", in: ui)
    let closeID: String = try await wait("empty tab before closing it") {
      let tabs = elements(ui).filter {
        text($0, "AXIdentifier").hasPrefix("reader.tab.") &&
          (text($0, "AXTitle") + text($0, "AXDescription")).contains("New Tab")
      }
      guard tabs.count == 1, let tab = tabs.first else { return nil }
      return "reader.close." + text(tab, "AXIdentifier").dropFirst("reader.tab.".count)
    }
    try await click(closeID, in: ui)
  }

  private func requirePrefix(_ bytes: Int, root: URL, mode: String) async throws {
    do {
      let _: Bool = try await wait(mode) {
        guard let witness = sample(root, "north"), witness[4] == bytes, witness[5] == 1 else { return nil }
        return true
      }
    } catch {
      let witness = sample(root, "north")
      throw Failure(
        step: "\(mode), expected \(bytes) bytes, received \(witness?[4] ?? -1), prefix match \(witness?[5] ?? -1)"
      )
    }
  }

  private func post(
    _ app: NSRunningApplication,
    key: CGKeyCode = 0,
    text: String? = nil,
    flags: CGEventFlags = []
  ) throws {
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else {
        throw Failure(step: "native key event")
      }
      event.flags = flags
      if let text {
        let units = Array(text.utf16)
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      }
      event.postToPid(app.processIdentifier)
    }
  }
}

extension NativeRestoreTests {
  private func measureEcho(_ app: NSRunningApplication, pane: KeyboardPane, root: URL) async throws {
    let capture = try await echoCapture(app, pane: pane)
    let initial = try #require(sample(root, "north"))
    var times: [Double] = []
    do {
      for index in 0 ..< KeyboardFixture.keyCount {
        guard gridHasFocus(pane.grid, in: app) else {
          throw Failure(step: "north focus lost before echo \(index), " + keyboardState(pane.reader))
        }
        let start = ContinuousClock.now
        try post(app, text: index.isMultiple(of: 2) ? "a" : "b")
        do {
          try await requireColor(index.isMultiple(of: 2) ? .red : .green, capture: capture)
        } catch {
          let total = sample(root, "north")?[4] ?? -1
          let focused = gridHasFocus(pane.grid, in: app)
          throw Failure(
            step: "north echo \(index), bytes \(total), focused \(focused), \(keyboardState(pane.reader)), \(error)"
          )
        }
        let duration = start.duration(to: .now).components
        times.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
        try await Task.sleep(for: .milliseconds(25))
      }
      let measured = try #require(sample(root, "north"))
      try check(measured, rows: KeyboardFixture.rows, cols: KeyboardFixture.columns, bytes: initial[4] + times.count)
    } catch {
      if KeyboardFixture.matched, !KeyboardFixture.preflight, !times.isEmpty {
        try saveEcho(times, suffix: "-echo-partial-ms.json")
      }
      throw error
    }
    if KeyboardFixture.preflight {
      print("Preflight observed \(times.count) alternating echoes in the focused \(KeyboardFixture.adapter) grid.")
    } else {
      try reportEcho(times)
    }
  }

  private func saveEcho(_ times: [Double], suffix: String) throws {
    let directory = try URL(filePath: #require(ProcessInfo.processInfo.environment["TAMOK_KEYBOARD_RESULTS"]))
    try JSONEncoder().encode(times).write(
      to: directory.appending(path: KeyboardFixture.adapter + suffix),
      options: .atomic
    )
  }

  private func reportEcho(_ observations: [Double]) throws {
    var times = observations
    if KeyboardFixture.matched {
      try saveEcho(times, suffix: "-echo-ms.json")
    }
    times.sort()
    func rank(_ p: Double) -> Double {
      times[Int(ceil(p * Double(times.count))) - 1]
    }
    print(String(
      format: "Visible echo upper bound %@ n=%d p50=%.1f p95=%.1f p99=%.1f ms",
      KeyboardFixture.adapter,
      times.count,
      rank(0.50),
      rank(0.95),
      rank(0.99)
    ))
  }
}
