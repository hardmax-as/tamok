import Darwin
import Foundation
import SwiftTerm
import Synchronization
@testable import TamokWorkspace
import Testing

/// A keeper drops a viewer while it and its child run on: one that falls a full FIFO behind during a burst of redraw,
/// or one `rosta detach` releases. Workspace then reattaches the same view instead of showing "Terminal disconnected".
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct LocalRostaReattachTests {
  private let root = URL(filePath: "/private/tmp/rosta-ra-" + String(UUID().uuidString.prefix(8)))
  private let domain = "local.tamok.rosta-ra." + UUID().uuidString
  private static let disconnected =
    "Terminal disconnected. Choose Resume Terminal to reconnect if the child is still running."

  private func cleanUp(_ defaults: UserDefaults?) {
    defaults?.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: root)
  }

  private struct Fixture {
    let local: LocalWorkspace
    let shell: LocalShell
    let socketPath: String
    let listenFD: Int32
  }

  /// A restored rosta tab whose keeper socket is a test listener.
  private func restoredTab(_ defaults: UserDefaults) throws -> Fixture {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let work = root.appending(path: "work", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
    try RostaTestFiles.makeExecutable("#!/bin/sh\nexit 0\n", at: root.appending(path: ".local/bin/tamok-keeper"))
    try RostaTestFiles.makeExecutable("#!/bin/sh\nexit 1\n", at: root.appending(path: ".local/bin/tamok-host"))
    let sessions = root.appending(path: "rosta", directoryHint: .isDirectory)
    var shell = LocalShell(id: UUID(), folder: work.path, backend: .rosta)
    let directory = try LocalRosta.reserveSessionDirectory(named: shell.name, in: sessions)
    let socketPath = directory.appending(path: "keeper.v1").path
    let listenFD = try RostaTestFiles.listen(at: socketPath)
    shell.socket = try #require(SocketIdentity(socketPath) as SocketIdentity?)
    try defaults.set(JSONEncoder().encode([shell]), forKey: "local.sessions")
    let env = ["TAMOK_DATA_DIR": root.path, "TAMOK_KEEPER_DIRECTORY": sessions.path]
    let local = LocalWorkspace(
      defaults: defaults, home: root, environment: env, loginShell: "/bin/zsh", zmxCandidates: [], bundledHost: nil
    )
    return Fixture(local: local, shell: shell, socketPath: socketPath, listenFD: listenFD)
  }

  private func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + Readiness.deadline
    while !condition(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }

  private func screen(_ view: LocalTerminal) -> String {
    view.renderer.visibleRowsText(0 ..< view.renderer.terminalDimensions.rows).joined(separator: "\n")
  }

  @Test func viewerDroppedByALiveKeeperReattachesTheSameViewWithItsScreen() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    let tab = try restoredTab(defaults)
    defer { close(tab.listenFD) }
    let keeper = ScriptedKeeper(listenFD: tab.listenFD, script: [.grantThenDrop("FIRST"), .grant("RESTORED")])
    defer { keeper.stop() }
    defer { tab.local.detach() }
    await tab.local.refresh()
    tab.local.display(visible: [tab.shell.id], focused: tab.shell.id)
    let view = try #require(tab.local.attachment(for: tab.shell.id))

    #expect(await eventually { keeper.claims == 2 })
    #expect(await eventually { screen(view).contains("RESTORED") })
    #expect(tab.local.attachment(for: tab.shell.id) === view)
    #expect(tab.local.activeID == tab.shell.id && tab.local.terminal === view)
    #expect(tab.local.message == nil && !tab.local.waitingForResume.contains(tab.shell.id))
  }

  /// The keeper cuts a dropped stream at any byte, and its grid only turns modes on. The reattached view must not stay
  /// inside a half-sent sequence, on the alternate screen, or with mouse reporting or bracketed paste on.
  @Test func reattachedViewForgetsModesTheDroppedStreamLeftOn() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    let tab = try restoredTab(defaults)
    defer { close(tab.listenFD) }
    let cut = "\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?2004h\u{1B}[?1h\u{1B}[?1004hFIRST\u{1B}]0;half a tit"
    let keeper = ScriptedKeeper(listenFD: tab.listenFD, script: [.grantThenDrop(cut), .grant("RESTORED")])
    defer { keeper.stop() }
    defer { tab.local.detach() }
    await tab.local.refresh()
    tab.local.display(visible: [tab.shell.id], focused: tab.shell.id)
    let view = try #require(tab.local.attachment(for: tab.shell.id))

    #expect(await eventually { screen(view).contains("RESTORED") })
    let modes = try #require(view.renderer.terminalInputStateSnapshot())
    #expect(!modes.isAlternateBuffer && modes.mouseMode == .off && !modes.bracketedPasteMode)
    #expect(!modes.applicationCursor && !modes.focusReportingEnabled)
  }

  @Test func viewerReleasedByRostaDetachStaysDetached() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    let tab = try restoredTab(defaults)
    defer { close(tab.listenFD) }
    let keeper = ScriptedKeeper(listenFD: tab.listenFD, script: [.grantThenRelease("FIRST"), .grant("TOO SOON")])
    defer { keeper.stop() }
    defer { tab.local.detach() }
    await tab.local.refresh()
    tab.local.display(visible: [tab.shell.id], focused: tab.shell.id)

    #expect(await eventually { tab.local.message?.contains("rosta detach released this terminal") == true })
    #expect(tab.local.attachment(for: tab.shell.id) == nil && tab.local.waitingForResume.contains(tab.shell.id))
    try await Task.sleep(for: .milliseconds(300))
    #expect(keeper.claims == 1)
  }

  @Test func viewerOfAKeeperThatIsGoneShowsTheDisconnectedState() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    let tab = try restoredTab(defaults)
    let keeper = ScriptedKeeper(listenFD: tab.listenFD, script: [.grantThenVanish("LAST", socketPath: tab.socketPath)])
    defer { keeper.stop() }
    defer { tab.local.detach() }
    await tab.local.refresh()
    tab.local.display(visible: [tab.shell.id], focused: tab.shell.id)

    #expect(await eventually { tab.local.message == Self.disconnected })
    #expect(tab.local.attachment(for: tab.shell.id) == nil && tab.local.waitingForResume.contains(tab.shell.id))
    #expect(keeper.claims == 1)
  }

  @Test func reattachingStopsAfterAFewTriesWhenTheKeeperKeepsDroppingTheViewer() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    let tab = try restoredTab(defaults)
    defer { close(tab.listenFD) }
    let keeper = ScriptedKeeper(listenFD: tab.listenFD, script: Array(repeating: .grantThenDrop("AGAIN"), count: 12))
    defer { keeper.stop() }
    defer { tab.local.detach() }
    await tab.local.refresh()
    tab.local.display(visible: [tab.shell.id], focused: tab.shell.id)

    #expect(await eventually { tab.local.message == Self.disconnected })
    #expect(tab.local.attachment(for: tab.shell.id) == nil && tab.local.waitingForResume.contains(tab.shell.id))
    #expect(keeper.claims == 1 + LocalRostaReattach.delays.count)
  }

  /// A keeper that refuses Workspace's direct attach gets the `rosta attach` fallback. When that ends while the keeper
  /// still runs, the tab says rosta refused and names `rosta attach` instead of reattaching, which would only cycle
  /// through the same refusal.
  @Test func refusedAttachWhoseFallbackEndsDoesNotReattach() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    let tab = try restoredTab(defaults)
    defer { close(tab.listenFD) }
    let keeper = ScriptedKeeper(listenFD: tab.listenFD, script: [.refuse, .refuse, .grant("NEVER")])
    defer { keeper.stop() }
    defer { tab.local.detach() }
    await tab.local.refresh()
    tab.local.display(visible: [tab.shell.id], focused: tab.shell.id)

    #expect(await eventually { tab.local.message?.hasPrefix("rosta refused to attach this session") == true })
    #expect(tab.local.message?.hasSuffix("rosta attach \(tab.shell.name).") == true)
    #expect(tab.local.waitingForResume.contains(tab.shell.id))
    try await Task.sleep(for: .milliseconds(300))
    #expect(keeper.claims == 2)
  }

  /// The keeper reads nothing from a controller while it holds a keystroke the program will not take. Input piling
  /// up past the transport's bound is dropped, and the tab says so instead of quietly reattaching.
  @Test func inputThatOutgrowsTheQueueEndsWithItsOwnMessageAndNoReattach() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    let tab = try restoredTab(defaults)
    defer { close(tab.listenFD) }
    let keeper = ScriptedKeeper(listenFD: tab.listenFD, script: [.grant("BUSY PROGRAM"), .grant("TOO SOON")])
    defer { keeper.stop() }
    defer { tab.local.detach() }
    await tab.local.refresh()
    tab.local.display(visible: [tab.shell.id], focused: tab.shell.id)
    let view = try #require(tab.local.attachment(for: tab.shell.id))
    #expect(await eventually { screen(view).contains("BUSY PROGRAM") })

    for _ in 0 ..< 10 {
      view.sendTransportBytes([UInt8](repeating: UInt8(ascii: "x"), count: 8000))
    }
    #expect(await eventually { tab.local.message?.contains("stopped reading input") == true })
    #expect(tab.local.attachment(for: tab.shell.id) == nil && keeper.claims == 1)
  }

  @Test func anotherControllerTakingOverStopsReattachingWithItsOwnMessage() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    let tab = try restoredTab(defaults)
    defer { close(tab.listenFD) }
    let keeper = ScriptedKeeper(listenFD: tab.listenFD, script: [.grantThenDrop("FIRST"), .busy, .busy, .busy])
    defer { keeper.stop() }
    defer { tab.local.detach() }
    await tab.local.refresh()
    tab.local.display(visible: [tab.shell.id], focused: tab.shell.id)

    #expect(await eventually { tab.local.message?.contains("Another viewer controls this terminal") == true })
    #expect(tab.local.attachment(for: tab.shell.id) == nil && tab.local.waitingForResume.contains(tab.shell.id))
    #expect(keeper.claims == 2)
  }
}

/// A keeper socket's other end that answers each attach claim with the next scripted reply. Liveness probes, which
/// connect and close without a claim, are answered too, so they never fill the listen backlog.
private final nonisolated class ScriptedKeeper: Sendable {
  enum Reply {
    case grant(String)
    case grantThenDrop(String)
    /// As the keeper ends a controller that `rosta detach` released.
    case grantThenRelease(String)
    case grantThenVanish(String, socketPath: String)
    case busy
    /// Closes before granting, as a keeper that does not trust the peer.
    case refuse
  }

  private struct State {
    var claims = 0
    var stopped = false
  }

  private let listenFD: Int32
  private let script: [Reply]
  private let state = Mutex(State())
  private let finished = DispatchSemaphore(value: 0)

  init(listenFD: Int32, script: [Reply]) {
    self.listenFD = listenFD
    self.script = script
    DispatchQueue.global().async { [self] in serve() }
  }

  var claims: Int {
    state.withLock { $0.claims }
  }

  func stop() {
    state.withLock { $0.stopped = true }
    finished.wait()
  }

  private func serve() {
    var held: [Int32] = []
    defer {
      held.forEach { close($0) }
      finished.signal()
    }
    var listening = true
    while listening, !state.withLock({ $0.stopped }) {
      var poller = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
      guard poll(&poller, 1, 50) == 1 else { continue }
      let client = accept(listenFD, nil, nil)
      guard client >= 0 else { continue }
      guard Self.readClaim(client) else {
        close(client)
        continue
      }
      let index = state.withLock { state in
        defer { state.claims += 1 }
        return state.claims
      }
      guard index < script.count else {
        close(client)
        continue
      }
      listening = answer(script[index], on: client, holding: &held)
    }
  }

  /// Answers one claim. False once the keeper has vanished and stopped listening.
  private func answer(_ reply: Reply, on client: Int32, holding held: inout [Int32]) -> Bool {
    switch reply {
    case let .grant(text):
      Self.grant(client, text)
      held.append(client)
      return true
    case let .grantThenDrop(text):
      Self.grant(client, text)
      usleep(100_000)
    case let .grantThenRelease(text):
      Self.grant(client, text)
      var trailer = LocalRostaTransport.releasedTrailer
      _ = write(client, &trailer, trailer.count)
    case let .grantThenVanish(text, socketPath):
      Self.grant(client, text)
      usleep(100_000)
      close(listenFD)
      unlink(socketPath)
      close(client)
      return false
    case .busy:
      var busy: [UInt8] = [1, 0x42, 0, 0]
      _ = write(client, &busy, busy.count)
    case .refuse:
      break
    }
    close(client)
    return true
  }

  private static func grant(_ client: Int32, _ text: String) {
    var bytes: [UInt8] = [1, 0x47, 0, 0] + Array("\r\n\(text)\r\n".utf8)
    _ = write(client, &bytes, bytes.count)
  }

  /// The wide `N` attach claim is 8 bytes and the legacy `L` claim 4. A liveness probe closes without one.
  private static func readClaim(_ client: Int32) -> Bool {
    var timeout = timeval(tv_sec: 1, tv_usec: 0)
    _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    guard let head = readExact(client, count: 2), head[0] == 1, head[1] == 0x4E || head[1] == 0x4C else {
      return false
    }
    return readExact(client, count: head[1] == 0x4E ? 6 : 2) != nil
  }

  private static func readExact(_ fd: Int32, count: Int) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: count)
    var offset = 0
    while offset < count {
      let read = Darwin.read(fd, &bytes[offset], count - offset)
      if read > 0 {
        offset += read
      } else if read < 0, errno == EINTR {
        continue
      } else {
        return nil
      }
    }
    return bytes
  }
}
