import AppKit
import ApplicationServices
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

extension NativeRestoreTests {
  @Test(.reservedDesktop, .enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_SIZE_KEEPER"] != nil &&
      ProcessInfo.processInfo.environment["TAMOK_TEST_WORKSPACE"] != nil), arguments: [false, true])
  func takeApplyAndReleaseOnSelectedPane(historyEnabled: Bool) async throws {
    guard AXIsProcessTrusted() else { throw Failure(step: "Accessibility unavailable") }
    let env = ProcessInfo.processInfo.environment
    let bundle = try URL(filePath: #require(env["TAMOK_TEST_WORKSPACE"]), directoryHint: .isDirectory)
    let host = try DisposableHost(binary: URL(filePath: #require(env["TAMOK_TEST_SIGNED_HOST"])), name: "Geometry")
    defer { try? host.remove() }
    let keepers = URL(filePath: "/private/tmp").appending(path: "size-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: keepers) }
    let history = URL(filePath: "/private/tmp").appending(path: "size-history-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: history,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: history) }
    let keeper = try launchShell(
      #require(env["TAMOK_TEST_SIZE_KEEPER"]),
      in: keepers,
      history: historyEnabled ? history : nil
    )
    defer {
      if keeper.isRunning {
        keeper.terminate()
        keeper.waitUntilExit()
      }
    }
    try await host.start(keepers: keepers, prepareShell: true)
    let storage = try DisposableWorkspaceKeychain()
    defer { try? storage.remove() }
    let app = try await launch(bundle.standardizedFileURL, storage.id, home: storage.directory)
    defer {
      if !app.isTerminated {
        app.forceTerminate()
      }
    }
    let ui = AXUIElementCreateApplication(app.processIdentifier)
    try await pair(address: host.address, code: host.pairingCode(), mode: .temporary, in: ui)
    try await verifyPairedResize(host, keepers: keepers, app: app)
    try verifyAudit(host)
    try verifyHistory(keeper, directory: history, enabled: historyEnabled)
  }

  private func verifyHistory(_ keeper: Process, directory: URL, enabled: Bool) throws {
    let reader = Process()
    let pipe = ProcessLaunch.pipe()
    reader.executableURL = keeper.executableURL
    reader.arguments = ["--read-history", String(keeper.processIdentifier)]
    reader.environment = ["TAMOK_KEEPER_HISTORY_ROOT": directory.path]
    reader.standardOutput = pipe
    try reader.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    reader.waitUntilExit()
    #expect(reader.terminationStatus == (enabled ? 0 : 1))
    if enabled {
      let suffix = String(repeating: "0", count: 96)
      let marker = Data("size-history-row-010-\(suffix)\nsize-history-row-011-\(suffix)\n".utf8)
      #expect((16385 ... 131_072).contains(data.count))
      let containsRows = data.range(of: marker) != nil
      #expect(containsRows)
    } else {
      #expect(data.isEmpty)
      let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      #expect(entries.isEmpty)
    }
  }

  private func verifyPairedResize(_ host: DisposableHost, keepers: URL, app: NSRunningApplication) async throws {
    let ui = AXUIElementCreateApplication(app.processIdentifier)
    let endpoint = try HostEndpoint(userInput: host.address)
    let network = WorkspaceNetwork.makeSession()
    defer { network.invalidateAndCancel() }
    let ids = try host.pairedIDs()
    let controller = try #require(ids.count == 1 ? ids.first : nil)
    let paired = try await PairingClient(session: network).pair(
      endpoint: endpoint,
      code: host.pairingCode(),
      deviceName: "Viewer"
    )
    let genericPreview = paired.pushKey == nil
    #expect(genericPreview)
    let originalIDs = Set([controller, paired.deviceId])
    #expect(originalIDs.count == 2)
    let store = HostStore()
    let observer = HostConnection(store: store, deviceId: paired.deviceId) {
      WorkspaceTransport(endpoint: endpoint, token: paired.token, session: network)
    }
    let shell = keepers.appending(path: "geometry")
    do {
      try await prepareWitness(shell, observer: observer, store: store)
      host.stop()
      try await host.start(keepers: keepers, sizeDevice: controller)
      #expect(try Set(host.pairedIDs()) == originalIDs)
      try await subscribeAfterDiscovery(observer, store: store)
      try await observe(store, columns: 120, rows: 40, step: "initial geometry")
      try await select("Geometry", session: "geometry", in: ui)
      try await exercisePaneActions(in: ui)
      try await observe(store, columns: 80, rows: 24, step: "live resized geometry")
      try await quit(app)
      // Require a fresh paired snapshot after controller loss, even if its dimensions have not changed.
      await observer.stop()
      store.reset()
      try await subscribeAfterDiscovery(observer, store: store)
      try await observe(store, columns: 80, rows: 24, step: "fresh geometry after app quit")
      try Data().write(to: shell.appending(path: "finish"))
      let _: Bool = try await wait("shell retained 80 × 24 and received zero bytes") {
        (try? String(contentsOf: shell.appending(path: "result"), encoding: .utf8)) == "24 80\n0\n"
          ? true : nil
      }
    } catch {
      await observer.stop()
      throw error
    }
    await observer.stop()
  }

  /// The only setup Send starts a Bash witness before the resize-only host or any reader action.
  /// Each bounded read counts bytes without recording them. Bash samples its own PTY with stty.
  private func prepareWitness(_ shell: URL, observer: HostConnection, store: HostStore) async throws {
    let script = #"""
    for ((i=0; i<200; i++)); do printf 'size-history-row-%03d-%096d\n' "$i" 0; done
    stty raw -echo min 0 time 1
    printf '\033[2J\033[HMeasuring geometry'
    total=0
    while :; do
      n=$(dd bs=1024 count=1 2>/dev/null | wc -c)
      total=$((total + n))
      { stty size; echo "$total"; } > current
      if [ -f finish ]; then mv current result; break; fi
      mv current sample
    done
    stty sane
    """#
    try script.write(to: shell.appending(path: "witness"), atomically: true, encoding: .utf8)
    await observer.start()
    let _: Bool = try await wait("fixture setup Send enabled") {
      store.sessions["keeper:geometry"]?.capabilities.contains(.sendText) == true ? true : nil
    }
    try await observer.sendText(". ./witness", sessionId: "keeper:geometry")
    let _: Bool = try await wait("shell witness active") {
      (try? String(contentsOf: shell.appending(path: "sample"), encoding: .utf8)) == "40 120\n0\n" ? true : nil
    }
    await observer.stop()
    store.reset()
  }

  private func launchShell(_ executable: String, in keepers: URL, history: URL?) throws -> Process {
    let shell = keepers.appending(path: "geometry")
    for dir in [keepers, shell] {
      try FileManager.default.createDirectory(
        at: dir,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
      )
    }
    let keeper = Process()
    keeper.executableURL = URL(filePath: executable)
    keeper.currentDirectoryURL = shell
    keeper.environment = history.map { ["TAMOK_KEEPER_HISTORY_ROOT": $0.path] } ?? [:]
    keeper.arguments = ["--managed-shell", "--size-control"]
    try keeper.run()
    return keeper
  }

  private func subscribeAfterDiscovery(_ observer: HostConnection, store: HostStore) async throws {
    await observer.start()
    let _: Bool = try await wait("keeper advertises the resize-only session") {
      store.sessions["keeper:geometry"]?.capabilities
        .subtracting(.readTerminalHistory) == [.readScreen, .resize] ? true : nil
    }
    await observer.subscribe(sessionId: "keeper:geometry", transcript: false, screen: true)
  }

  private func observe(_ store: HostStore, columns: Int, rows: Int, step: String) async throws {
    do {
      let _: Bool = try await wait(step) {
        guard let screen = store.screens["keeper:geometry"], screen.columns == columns, screen.rows == rows,
              store.sizeEpoch == nil,
              store.sessions["keeper:geometry"]?.capabilities
                .subtracting(.readTerminalHistory) == [.readScreen, .resize] else { return nil }
        return true
      }
    } catch {
      let screen = store.screens["keeper:geometry"]
      throw Failure(step: "\(step), last grid \(screen?.columns ?? 0) × \(screen?.rows ?? 0)")
    }
  }

  private func verifyAudit(_ host: DisposableHost) throws {
    // The geometry fixture enables resize only. Opening, splitting and quitting must never submit input.
    struct Entry: Decodable { let kind: String; let result: String }
    let audit = try Data(contentsOf: host.directory.appending(path: "audit.jsonl"))
    let entries = try audit.split(separator: 10).map { try JSONDecoder().decode(Entry.self, from: $0) }
    // The text's intent ("requested") comes before its outcome; size control records outcomes only.
    try #require(entries.prefix(2).map(\.kind) == ["sendText", "sendText"])
    try #require(entries.prefix(2).map(\.result) == ["requested", "ok"])
    let measured = entries.dropFirst(2)
    #expect(measured.filter { $0.kind == "takeSize" }.map(\.result) == ["ok", "refused", "ok", "ok", "ok"])
    #expect(measured.filter { $0.kind == "resize" }.map(\.result) == ["ok"])
    #expect(measured.allSatisfy { ["takeSize", "resize", "releaseSize"].contains($0.kind) })
  }

  private func exercisePaneActions(in ui: AXUIElement) async throws {
    let original: String = try await wait("original reader") {
      elements(ui).map { text($0, "AXIdentifier") }.first { $0.hasPrefix("reader.tab.") }
    }
    try await click("Split Reader", in: ui)
    try await dimensions("120 columns × 40 rows", count: 2, in: ui)
    try await click("Take Size Control", in: ui)
    try await click("Apply Size", in: ui)
    try await dimensions("80 columns × 24 rows", count: 2, in: ui)
    try await click(original, in: ui)
    try await click("Take Size Control", in: ui)
    let _: Bool = try await wait("busy pane") {
      elements(ui).contains { text($0, "AXValue").contains("Another pane controls") } ? true : nil
    }
    let controlling: String = try await wait("split reader") {
      elements(ui).map { text($0, "AXIdentifier") }.first { $0.hasPrefix("reader.tab.") && $0 != original }
    }
    try await click(controlling, in: ui)
    try await click("Release Size Control", in: ui)
    try await click(original, in: ui)
    try await click("Take Size Control", in: ui)
    _ = try await control("Apply Size", in: ui)
    try await click("reader.newTab", in: ui)
    try await click("Close Tab", in: ui)
    try await dimensions("80 columns × 24 rows", count: 2, in: ui)
    try await click("Take Size Control", in: ui)
    _ = try await control("Apply Size", in: ui)
    let close = original.replacingOccurrences(of: "reader.tab.", with: "reader.close.")
    try await click(close, in: ui)
    try await dimensions("80 columns × 24 rows", count: 1, in: ui)
    try await click("Take Size Control", in: ui)
    _ = try await control("Apply Size", in: ui)
  }

  private func dimensions(_ size: String, count: Int, in root: AXUIElement) async throws {
    let _: Bool = try await wait("reader dimensions " + size) {
      elements(root).filter { text($0, "AXValue") == size }.count == count ? true : nil
    }
  }
}
