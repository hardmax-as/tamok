import AppKit
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// AppKit routes these in-process events only to the supplied responder. Neither window is ordered
/// onto the desktop. The subclass supplies the single key-window fact the responder consumes.
@MainActor
final class FixtureKeyboardWindow: NSWindow {
  var fixtureIsKey = false
  override var isKeyWindow: Bool {
    fixtureIsKey
  }

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 250),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
  }

  func key(_ characters: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: flags,
      timestamp: 0,
      windowNumber: windowNumber,
      context: nil,
      characters: characters,
      charactersIgnoringModifiers: characters,
      isARepeat: false,
      keyCode: code
    ))
  }
}

extension NativeRestoreTests {
  @Test func deferredTabFocusYieldsToExplicitTerminalEntry() async throws {
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let anchor = TerminalFocusAnchor()
    window.contentView = anchor
    let heading = TabTitle.TitleButton()
    anchor.addSubview(heading)
    heading.updateFocus(token: UUID(), hasSession: true)
    let entry = try #require(TerminalEntryFocus(anchor))
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    #expect(entry.isCurrent(anchor, opening: true))
  }

  @Test func completedTurnStartsTheReplyWaitAndLateProgressCannotReviveIt() throws {
    let start = ContinuousClock.now
    let exchange = TerminalExchangeDeadline(at: start)
    try exchange.begin(.update, at: start)
    try exchange.begin(.turn, at: start)
    try exchange.begin(.update, at: start + .milliseconds(4500))
    // A valid update after 750 ms on the host side, 5.25 s after the previous update.
    try exchange.begin(.turn, at: start + .milliseconds(5250))
    #expect(throws: TerminalExchangeDeadline.Wait.turn) {
      try exchange.begin(.update, at: start + .milliseconds(10250))
    }
    #expect(exchange.deadline == start + .milliseconds(10250))
    let silent = TerminalExchangeDeadline(at: start)
    try silent.begin(.update, at: start)
    #expect(throws: TerminalExchangeDeadline.Wait.update) { try silent.check(at: start + .seconds(5)) }
  }

  @Test func pendingEntryRequiresTheOriginalWindowAndResponder() throws {
    let window = FixtureKeyboardWindow()
    let anchor = TerminalFocusAnchor()
    window.contentView = anchor
    #expect(TerminalEntryFocus(anchor) == nil)
    window.fixtureIsKey = true
    let entry = try #require(TerminalEntryFocus(anchor))
    #expect(entry.isCurrent(anchor, opening: true))
    let otherField = TerminalFocusAnchor()
    anchor.addSubview(otherField)
    try #require(window.makeFirstResponder(otherField))
    #expect(!entry.isCurrent(anchor, opening: true))
    let keyboard = MacTerminalSurface.KeyboardGrid()
    keyboard.canTakeFocus = { entry.isCurrent(anchor, opening: true) }
    anchor.addSubview(keyboard)
    #expect(window.firstResponder !== keyboard)
    window.fixtureIsKey = false
    #expect(!entry.isCurrent(anchor, opening: false))
    #expect(!window.isVisible)
  }

  @Test(.enabled(if: NativeRestoreTests.keyboardTestHost != nil))
  func onlyFocusedResponderTypesIntoThePairedDisposablePTY() async throws {
    try await withPrivateTerminals { server, root, sockets in
      let network = WorkspaceNetwork.makeSession()
      defer { network.invalidateAndCancel() }
      let endpoint = try HostEndpoint(userInput: server.address)
      let device = try await PairingClient(session: network).pair(
        endpoint: endpoint, code: server.pairingCode(), deviceName: "Offscreen Mac"
      )
      server.stop()
      try await KeyboardFixture.start(server, sockets: sockets, device: device.deviceId)
      let host = workspaceHost(endpoint, device: device, network: network)
      await host.setConnected(true)
      let observerStore = HostStore()
      let observer = try await server.pairedReader(observerStore)
      do {
        let target: String = try await wait("observed south fixture") {
          KeyboardFixture.session("south", in: observerStore.sessions.keys)
        }
        await observer.subscribe(sessionId: target, transcript: false, screen: true)
        try await verifyFocusedInput(host, root: root)
        if KeyboardFixture.keeper != nil {
          try await checkKeeperHostReplacement(
            server,
            controller: device.deviceId,
            host: host,
            observer: observerStore,
            root: root
          )
        }
      } catch {
        await observer.stop()
        await host.setConnected(false)
        throw error
      }
      await observer.stop()
      await host.setConnected(false)
    }
  }

  private func verifyFocusedInput(_ host: WorkspaceHost, root: URL) async throws {
    let session: String = try await wait("south fixture") {
      KeyboardFixture.session("south", in: host.store.sessions.keys)
    }
    let sibling: String = try await wait("north fixture") {
      KeyboardFixture.session("north", in: host.store.sessions.keys)
    }
    host.readSessions([session, sibling])
    let instance: UUID = try await wait("isolated PTY subscription") {
      guard host.store.screens[session] != nil, host.store.screens[sibling] != nil else { return nil }
      return host.store.sessions[session]?.terminalInstance
    }
    let link = InteractivePaneConnection()
    defer { link.detach() }
    let window = FixtureKeyboardWindow()
    let anchor = TerminalFocusAnchor()
    window.contentView = anchor
    window.fixtureIsKey = true
    let entry = try #require(TerminalEntryFocus(anchor))
    link.open(host: host, session: session, instance: instance, pane: UUID()) {
      entry.isCurrent(anchor, opening: link.opening)
    }
    let initial: TerminalGrid = try await wait("first grid") { link.attached ? link.grid : nil }
    let other = FixtureKeyboardWindow()
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let surface = MacTerminalSurface.KeyboardGrid(pasteboard: board)
    surface.onInput = { link.enqueue($0) }
    surface.onBlur = { link.detach() }
    surface.canTakeFocus = { entry.isCurrent(anchor, opening: true) }
    anchor.addSubview(surface)
    surface.show(initial, reduceTransparency: true)
    try #require(window.firstResponder === surface)
    window.fixtureIsKey = false
    try surface.keyDown(with: window.key("x"))
    window.fixtureIsKey = true
    try surface.keyDown(with: other.key("y"))
    try await verifyModes(window, surface: surface, board: board, link: link, root: root)
    if KeyboardFixture.keeper != nil {
      try await verifyKeeperReopen(
        window,
        surface: surface,
        link: link,
        host: host,
        root: root
      )
    }
    try verifyBlur(window, surface: surface, link: link)
    try await Task.sleep(for: .milliseconds(120))
    #expect(sample(root, "south")?[4] == (KeyboardFixture.keeper == nil ? 31 : 32))
    #expect(!window.isVisible && !other.isVisible)
  }

  private func verifyModes(
    _ window: FixtureKeyboardWindow, surface: MacTerminalSurface.KeyboardGrid, board: NSPasteboard,
    link: InteractivePaneConnection, root: URL
  ) async throws {
    let initial = try #require(link.grid)
    try surface.keyDown(with: window.key("ø"))
    try surface.keyDown(with: window.key("", code: 126))
    try surface.keyDown(with: window.key("c", code: 8, flags: .control))
    board.setString("雪\nabc", forType: .string)
    #expect(try surface.performKeyEquivalent(with: window.key("v", code: 9, flags: .command)))
    let _: Bool = try await wait("PTY saw exactly the application-mode input") {
      guard let sample = sample(root, "south") else { return nil }
      return sample[4] == 25 && sample[5] == 1 ? true : nil
    }
    let changed: TerminalGrid = try await wait("normal cursor and paste modes") {
      link.grid.flatMap { $0 != initial ? $0 : nil }
    }
    surface.show(changed, reduceTransparency: true)
    try surface.keyDown(with: window.key("", code: 126))
    board.clearContents()
    board.setString("布", forType: .string)
    surface.paste(nil)
    let _: Bool = try await wait("PTY saw exactly the normal-mode input") {
      guard let sample = sample(root, "south") else { return nil }
      return sample[4] == 31 && sample[5] == 1 ? true : nil
    }
  }

  private func verifyBlur(
    _ window: FixtureKeyboardWindow, surface: MacTerminalSurface.KeyboardGrid, link: InteractivePaneConnection
  ) throws {
    // Queue a key and move focus synchronously, before the next async transport turn.
    try surface.keyDown(with: window.key("x"))
    try #require(window.makeFirstResponder(nil))
    #expect(!link.attached)
    try surface.keyDown(with: window.key("y"))
    surface.paste(nil)
  }
}
