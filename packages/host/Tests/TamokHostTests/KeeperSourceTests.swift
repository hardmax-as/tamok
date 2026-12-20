import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct KeeperSourceTests {
  @Test func optsInExplicitlyAndUsesExistingRegistration() throws {
    let config = try HostConfig.load(environment: ["TAMOK_DATA_DIR": "/nonexistent", "TAMOK_KEEPER_ONLY_DIRECTORY": ""])
    #expect(SourceRegistration.probes(for: config).map(\.id) == ["keeper"])
    let additive = try HostConfig.load(environment: [
      "TAMOK_DATA_DIR": "/nonexistent",
      "TAMOK_KEEPER_DIRECTORY": "/private/example",
    ])
    #expect(SourceRegistration.probes(for: additive).map(\.id) == SourceRegistration.probes().map(\.id) + ["keeper"])
    #expect(SourceRegistration.probes().map(\.id).contains("zmx"))
    #expect(!SourceRegistration.probes().map(\.id).contains("keeper"))
    #expect(KeeperDirectory(path: "").endpoints().isEmpty)
  }

  @Test func preservesUnicodeWithinByteLimitsAndDropsUnsafeFields() throws {
    let title = String(repeating: "界", count: 64)
    let msg = String(repeating: "🌱", count: 512)
    let text = "blocked\tquestion\t100\tapp-1\t" + title + "\t" + msg
    let row = try KeeperRow(bytes: Array(text.utf8)).session(id: "one", previous: nil, now: Date())
    #expect(row.title == title && row.preview == msg && row.agent == "app-1")
    #expect(row.state == .needsYou(reason: .question) && row.capabilities.isEmpty && row.pendingPermission == nil)
    for bad in [
      text + "x",
      text.replacingOccurrences(of: title, with: title + "x"),
      "blocked\tbogus\t\t\t\t",
      "working\t\t101\t\t\t",
      "idle\t\t\tx/y\t\t",
      "working\t\t\t\t\tbad\u{0085}",
      "done\t\t\t\t\tbad\u{2028}",
      "clear",
      "none\t",
      "a\tb\tc\td\te\tf\tg",
    ] {
      #expect(throws: KeeperRow.Invalid.self) { try KeeperRow(bytes: Array(bad.utf8)) }
    }
    #expect(throws: KeeperRow.Invalid.self) { try KeeperRow(bytes: Array("idle\t\t\t\t\t".utf8) + [0xC0]) }
    let clean = try KeeperRow(bytes: Array("working\t\t\t\t作業\tA\u{200d}B\u{202e}e\u{301}👩🏽‍💻".utf8))
      .session(id: "one", previous: row, now: Date())
    #expect(clean.inboxRow?.activityLine == "ABe\u{301}👩🏽‍💻")
    let cleared = try KeeperRow(bytes: Array("none".utf8)).session(id: "one", previous: row, now: Date())
    #expect(cleared.state == .unknown && cleared.title == "one" && cleared.inboxRow == nil && cleared.preview == nil)
  }

  @Test func aKeeperNameCannotClaimAnUnrelatedHookOrPermission() async throws {
    let row = try KeeperRow(bytes: Array("working\t\t\tclaude\t\t".utf8))
      .session(id: "keeper:demo", previous: nil, now: Date())
    let registry = SessionRegistry()
    let match = await registry.match(
      agent: .claude, agentSessionID: row.id, zmxSession: "demo", cwd: nil, in: [row.id: row]
    )
    #expect(match == nil)
  }

  @Test func validatesPrivatePathComponentsSocketTypeModeAndIdentity() throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    let dir = root.appending(path: "one")
    try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let socket = dir.appending(path: "keeper.v1")
    let listener = try keeperListener(socket)
    defer { try? listener.close() }
    let source = KeeperDirectory(path: root.path)
    let endpoint = try #require(source.endpoints()["one"])
    try fm.createSymbolicLink(at: root.appending(path: "alias"), withDestinationURL: dir)
    #expect(Array(source.endpoints().keys) == ["one"])
    #if os(macOS)
      #expect(KeeperDirectory(path: "/tmp/" + root.lastPathComponent).endpoints().isEmpty)
    #endif
    try #require(chmod(socket.path, 0o660) == 0)
    #expect(source.endpoints().isEmpty)
    try #require(chmod(socket.path, 0o600) == 0 && chmod(dir.path, 0o750) == 0)
    #expect(source.endpoints().isEmpty)
    try #require(chmod(dir.path, 0o700) == 0 && chmod(root.path, 0o755) == 0)
    #expect(source.endpoints().isEmpty)
    try #require(chmod(root.path, 0o700) == 0)
    let watch = try #require(source.connect(endpoint, name: "one", request: .watch))
    defer { try? watch.close() }
    let token = try #require(KeeperDirectory.peerToken(watch))
    // This listener lives in the test process, whose cwd differs from the selected session directory.
    #expect(source.connect(endpoint, name: "one", request: .claim(length: 1, peer: token)) == nil)
    let moved = dir.appending(path: "original")
    try fm.moveItem(at: socket, to: moved)
    try fm.createSymbolicLink(at: socket, withDestinationURL: moved)
    #expect(source.endpoints().isEmpty)
    try fm.removeItem(at: socket)
    let replacement = try keeperListener(socket)
    defer { try? replacement.close() }
    #expect(source.connect(endpoint, name: "one", request: .screen) == nil)
  }

  @Test func keyboardProbeFallsBackToTheExistingSizeSendAndPreviewRequests() throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let dir = root.appending(path: "old")
    try SecureFile.ensureDirectory(dir)
    let listener = try keeperListener(dir.appending(path: "keeper.v1"))
    var monitor = KeeperMonitor(
      directory: KeeperDirectory(path: root.path),
      managedSend: true,
      managedSize: true,
      keyboard: true
    )
    _ = monitor.pollSessions()
    for flag: UInt8 in [4, 3, 2, 1, 0] {
      let peer = try acceptKeeperTestPeer(listener)
      #expect(try peer.read(upToCount: 4) == Data([1, 0x57, 1, flag]))
      try peer.write(contentsOf: Data((flag == 0 ? "screen-v1\nnone\n" : "none\n").utf8))
      let rows = monitor.pollSessions()
      if flag == 0 {
        #expect(rows.first?.capabilities == [.readScreen])
        #expect(rows.first?.terminalInstance == nil)
      } else {
        #expect(rows.isEmpty)
      }
      try peer.close()
    }
  }

  @Test func onlyANotifyingKeeperOffersAChangeWatch() throws {
    for (reply, notices) in [("screen-notify-v1\nnone\n", true), ("screen-v1\nnone\n", false)] {
      let root = try keeperScratch()
      defer { try? FileManager.default.removeItem(at: root) }
      let dir = root.appending(path: "shell")
      try SecureFile.ensureDirectory(dir)
      let listener = try keeperListener(dir.appending(path: "keeper.v1"))
      var monitor = KeeperMonitor(directory: KeeperDirectory(path: root.path), keyboard: true)
      _ = monitor.pollSessions()
      let peer = try acceptKeeperTestPeer(listener)
      #expect(try peer.read(upToCount: 4) == Data([1, 0x57, 1, 4]))
      try peer.write(contentsOf: Data(reply.utf8))
      try #require(monitor.pollSessions().first?.capabilities == [.readScreen])
      #expect((monitor.changeEndpoint(for: "shell") != nil) == notices)
      // An untrusted peer has no keyboard grant either way.
      #expect(monitor.keyboardTarget(for: "shell", instance: UUID()) == nil)
    }
  }

  @Test func fragmentedRowsDisconnectAndReconnectAreIsolated() throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    var listeners: [FileHandle] = []
    for name in ["first", "second"] {
      let dir = root.appending(path: name)
      try FileManager.default.createDirectory(
        at: dir,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
      )
      try listeners.append(keeperListener(dir.appending(path: "keeper.v1")))
    }
    var monitor = KeeperMonitor(directory: KeeperDirectory(path: root.path))
    #expect(monitor.pollSessions().isEmpty)
    let first = try acceptKeeperTestPeer(listeners[0])
    let second = try acceptKeeperTestPeer(listeners[1])
    for peer in [first, second] {
      #expect(try peer.read(upToCount: 4) == Data([1, 0x57, 1, 0]))
    }
    let bytes = Data("blocked\tpermission\t\talpha\t\t確認".utf8)
    try first.write(contentsOf: Data("screen-".utf8))
    #expect(monitor.pollSessions().isEmpty)
    try first.write(contentsOf: Data("v1\n".utf8) + bytes.dropLast())
    try second.write(contentsOf: Data("working\t\t\tbeta\t\tsecond\n".utf8))
    #expect(monitor.pollSessions().map(\.id) == ["second"])
    try first.write(contentsOf: bytes.suffix(1) + [10])
    let both = monitor.pollSessions()
    #expect(both.map(\.id) == ["first", "second"] && both.first?.preview == "確認")
    #expect(both.map(\.capabilities) == [[.readScreen], []])
    #expect(monitor.screenEndpoint(for: "first") != nil && monitor.screenEndpoint(for: "second") == nil)
    try first.close()
    #expect(monitor.pollSessions().map(\.id) == ["second"])
    let deadline = ContinuousClock.now + .seconds(3)
    var ready = pollfd(fd: listeners[0].fileDescriptor, events: Int16(POLLIN), revents: 0)
    while poll(&ready, 1, 0) == 0, ContinuousClock.now < deadline {
      _ = monitor.pollSessions()
    }
    let reconnected = try acceptKeeperTestPeer(listeners[0])
    try reconnected.write(contentsOf: Data("none\n".utf8))
    #expect(monitor.pollSessions().map(\.state) == [.unknown, .working])
    #expect(monitor.screenEndpoint(for: "first") == nil)
    try reconnected.write(contentsOf: Data(repeating: 0x61, count: KeeperRow.maxBytes))
    #expect(monitor.pollSessions().map(\.id) == ["second"])
  }

  @Test func discoversMoreThanSixteenKeepersAndPreservesBoundedSessionsOnOverflow() throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    var listeners: [FileHandle] = []
    defer { for listener in listeners {
      try? listener.close()
    } }
    for index in 1 ... 24 {
      let dir = root.appending(path: String(format: "s-%02d", index))
      try SecureFile.ensureDirectory(dir)
      try listeners.append(keeperListener(dir.appending(path: "keeper.v1")))
    }
    let directory = KeeperDirectory(path: root.path)
    // Regression check: previously default maxEndpoints == 16 returned nil and dropped all keepers.
    let all = try #require(directory.scan())
    #expect(all.count == 24)
    let boundedFull = try #require(directory.scanBounded())
    #expect(boundedFull.endpoints.count == 24 && boundedFull.complete)

    // When a tighter explicit cap is exceeded, strict scan returns nil while scanBounded keeps the capped subset
    // so KeeperMonitor never wipes out every watched session on the host.
    #expect(directory.scan(maxEndpoints: 4) == nil)
    let overflow = try #require(directory.scanBounded(maxEndpoints: 4))
    #expect(overflow.endpoints.count == 4 && !overflow.complete)
  }
}
