import AppKit
import Foundation
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct MacPolishTests {
  @Test func modalSheetStateGatesReaderWorkspaceForSidebarAndWindowSheets() throws {
    let domain = "tamok.test.modal-sheets." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let workspace = Workspace(defaults: defaults)
    let state = WorkspaceModalSheetState()

    #expect(!state.isAnySheetPresented)
    #expect(state.readerWorkspace(workspace, blocked: false) === workspace)
    #expect(state.readerWorkspace(workspace, blocked: true) == nil)

    // Sidebar-presented sheets (Customize Appearance, Repository Settings) gate readerWorkspace.
    state.setPresented("placeGroup.appearance", true)
    #expect(state.isAnySheetPresented)
    #expect(state.readerWorkspace(workspace, blocked: false) == nil)

    state.setPresented("placeGroup.repositorySettings", true)
    state.setPresented("placeGroup.appearance", false)
    #expect(state.isAnySheetPresented)
    #expect(state.readerWorkspace(workspace, blocked: false) == nil)

    state.setPresented("placeGroup.repositorySettings", false)
    #expect(!state.isAnySheetPresented)
    #expect(state.readerWorkspace(workspace, blocked: false) === workspace)

    // Window-level AppKit/SwiftUI sheets (Automations, Worktree Cleanup, SupaCode Import) also gate shortcuts.
    state.beginWindowSheet()
    state.beginWindowSheet()
    #expect(state.windowSheetDepth == 2)
    #expect(state.readerWorkspace(workspace, blocked: false) == nil)

    state.endWindowSheet()
    #expect(state.windowSheetDepth == 1)
    #expect(state.readerWorkspace(workspace, blocked: false) == nil)

    state.endWindowSheet()
    state.endWindowSheet() // Clamps safely at zero.
    #expect(state.windowSheetDepth == 0)
    #expect(state.readerWorkspace(workspace, blocked: false) === workspace)
  }

  @Test func activeForwardsPopoverStatusColorsAndEndpointErrorContract() {
    #expect(ActiveForwardsPopover.statusColor(for: .active) == .green)
    #expect(ActiveForwardsPopover.statusColor(for: .connecting) == .orange)
    #expect(ActiveForwardsPopover.statusColor(for: .failed("refused")) == .red)
    #expect(ActiveForwardsPopover.statusColor(for: .closed) == .secondary)
    #expect(!ListeningPortChips.missingEndpointMessage.isEmpty)
  }

  @Test func listeningPortChipsStateSetsAndClearsEndpointError() {
    let state = ListeningPortChipsState()
    let port3000 = ListeningPort(port: 3000, host: "127.0.0.1", processName: "node")

    state.handleClick(
      port3000, isLocalSession: false, openURL: { _ in true }, resolveEndpoint: { nil }, openForward: { _ in }
    )
    #expect(state.showsPopover)
    #expect(state.endpointError == ListeningPortChips.missingEndpointMessage)
    #expect(state.openingPorts.isEmpty)

    state.popoverDismissed()
    #expect(!state.showsPopover)
    #expect(state.endpointError == nil)
  }

  @Test func listeningPortChipsStateDedupsConcurrentMultiPortOpens() async throws {
    let state = ListeningPortChipsState()
    let port3000 = ListeningPort(port: 3000, host: "127.0.0.1", processName: "node")
    let port5173 = ListeningPort(port: 5173, host: "127.0.0.1", processName: "vite")
    let tunnelURL = try #require(URL(string: "ws://127.0.0.1:9999/tunnel"))
    let endpoint = PortForwardEndpoint(hostId: "host-1", hostName: "mac-mini", tunnelURL: tunnelURL, token: "tok")

    var openedPorts: [Int] = []
    var continuations: [Int: CheckedContinuation<Void, Never>] = [:]
    let clickPort: (ListeningPort) -> Void = { port in
      state.handleClick(
        port, isLocalSession: false, openURL: { _ in true }, resolveEndpoint: { endpoint },
        openForward: { _ in
          openedPorts.append(port.port)
          await withCheckedContinuation { continuations[port.port] = $0 }
        }
      )
    }

    clickPort(port3000)
    clickPort(port3000) // Duplicate click while 3000 is opening must be ignored.
    clickPort(port5173)
    while continuations.count < 2 {
      await Task.yield()
    }
    #expect(openedPorts == [3000, 5173])
    #expect(state.isOpening(3000))
    #expect(state.isOpening(5173))

    // Finishing 3000 must leave 5173 disabled until 5173 also finishes.
    continuations.removeValue(forKey: 3000)?.resume()
    while state.isOpening(3000) {
      await Task.yield()
    }
    #expect(!state.isOpening(3000))
    #expect(state.isOpening(5173))

    continuations.removeValue(forKey: 5173)?.resume()
    while state.isOpening(5173) {
      await Task.yield()
    }
    #expect(state.openingPorts.isEmpty)
    #expect(state.showsPopover)
  }

  @Test func localTerminalTitleSkipsOccludedPollingAndWakesImmediatelyOnVisibility() async {
    var visible = false
    var samples = 0
    var alive = true
    var waitCalls = 0
    var resumeVisible: CheckedContinuation<Void, Never>?

    let titles = LocalTerminalTitle(
      signals: LocalTerminalSignals(),
      isVisible: { visible },
      waitUntilVisible: {
        waitCalls += 1
        await withCheckedContinuation { resumeVisible = $0 }
      },
      pollInterval: .milliseconds(20)
    )

    let loop = Task {
      await titles.runPollLoop(isAlive: { alive }, sample: {
        samples += 1
        if samples >= 2 {
          alive = false
        }
      })
    }

    // Initial sample runs once, then the occluded loop suspends in waitUntilVisible without re-sampling.
    while resumeVisible == nil {
      await Task.yield()
    }
    #expect(samples == 1)
    #expect(waitCalls == 1)

    // Becoming visible wakes the loop immediately for a fresh sample.
    visible = true
    resumeVisible?.resume()
    resumeVisible = nil
    await loop.value
    #expect(samples == 2)
  }

  @Test func interactivePaneConnectionBacksOffLegacyPollOnlyWhenIdleAndOccluded() {
    #expect(InteractivePaneConnection.legacyPollInterval(hasQueuedInput: false, visible: true) == .milliseconds(16))
    #expect(InteractivePaneConnection.legacyPollInterval(hasQueuedInput: true, visible: true) == .milliseconds(16))
    #expect(InteractivePaneConnection.legacyPollInterval(hasQueuedInput: true, visible: false) == .milliseconds(16))
    #expect(InteractivePaneConnection.legacyPollInterval(hasQueuedInput: false, visible: false) == .milliseconds(250))
  }
}
