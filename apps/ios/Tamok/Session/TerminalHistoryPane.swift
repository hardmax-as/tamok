import SwiftUI
import TamokClient
import TamokProtocol

struct TerminalHistoryPane: View {
  /// The bar's tint: near white on the terminal's black, never cyan or the system accent (TAM-175). The Workspace
  /// uses the same white for its selection. The bar's white foreground still colours its status and button labels.
  static let controlTint = Color(white: 0.92)
  /// The caption under the bar.
  static let captionInk = Color(white: 0.62)

  var shared: SessionReadingPosition?
  let snapshot: ScreenSnapshot
  let instance: UUID?
  let connectionID: UUID?
  var connection: ConnectionState = .live
  let capabilities: SessionCapabilities
  let client: (any HostClient)?
  let caption: (ScreenSnapshot) -> String
  let openChat: () -> Void
  let userScrolled: (CGFloat, CGFloat) -> Void
  var hasKeyboard = false
  var openKeys: () -> Void = {}
  var reconnect: () -> Void = {}
  @Environment(\.scenePhase) private var scenePhase
  @State private var observations = ObservedTerminalScreens()
  @State private var reading = TerminalHistoryReading.live
  /// Observations hold only grids received while this pane is on screen. The session's tab view keeps the pane
  /// alive behind Chat and Changes, so `onDisappear` is not the end of its life.
  @State private var visible = false
  /// The part of the terminal under the floating session header (TAM-170).
  @State private var headerInset: CGFloat = 0

  @State private var transfer: SessionReadingPosition.Transfer?
  @State private var manualHistory = false

  var body: some View {
    VStack(spacing: 0) {
      TerminalScreenView(
        snapshot: reading.frozen ?? snapshot, history: reading.page,
        shared: shared, transfer: reading.request == nil ? transfer : nil,
        readingSelection: manualHistory && reading.request == nil ? reading.frozen : nil,
        requestHistory: begin,
        requestOlderPage: { reading.loadOlder() },
        canLoadOlder: reading.page?.older != nil && reading.request == nil && connectionID != nil,
        requestNewer: { reading.moveObserved(by: 1) }, userScrolled: userScrolled, topInset: headerInset,
        liveVisible: visible && connectionID != nil && reading.frozen == nil
      )
      // The grid runs on under the floating header and the navigation bar, behind the soft scroll edge.
      .ignoresSafeArea(.container, edges: .top)
      .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { headerInset = $0 }
      VStack(spacing: 0) {
        HStack {
          Text(status)
            .accessibilityIdentifier("terminal-history-status")
          Spacer()
          if reading.frozen == nil, hasKeyboard {
            Button("Keys", systemImage: "keyboard", action: openKeys)
              .frame(minWidth: 44, minHeight: 44)
              .accessibilityIdentifier("terminal-keys")
          }
          if case let .observed(frames, index) = reading {
            Button("Older", systemImage: "chevron.up") { reading.moveObserved(by: -1) }
              .frame(minWidth: 44, minHeight: 44)
              .disabled(index == 0)
              .accessibilityIdentifier("terminal-older-screen")
            Button("Newer", systemImage: "chevron.down") { reading.moveObserved(by: 1) }
              .frame(minWidth: 44, minHeight: 44)
              .disabled(index == frames.count - 1)
              .accessibilityIdentifier("terminal-newer-screen")
          } else {
            actions
          }
        }
        if case .observed = reading {
          HStack { actions }
        }
      }
      .font(.caption)
      .padding(.horizontal)
      .foregroundStyle(.white)
      .tint(Self.controlTint)
      .frame(minHeight: 32)
      .background(Color.black)
      Text(verbatim: caption(reading.frozen ?? snapshot))
        .font(.hanken(.caption2, weight: .medium))
        .foregroundStyle(Self.captionInk)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .accessibilityIdentifier("terminal-caption")
    }
    // The black runs on under the floating composer (TAM-161). It belongs to the pane, not the caption: a caption
    // background would stretch the caption's frame under the composer, and a tap on it would land there.
    .background(Color.black, ignoresSafeAreaEdges: .bottom)
    .onChange(of: shared?.terminal, initial: true) { _, next in
      guard let next else { return }
      manualHistory = false
      transfer = next
      shared?.consumedTerminal(next.id)
      if next.anchor == .live {
        reading = .live
      } else if reading.page == nil, supported {
        reading.begin(at: snapshot, observations: observations)
      }
    }
    .onChange(of: snapshot) { _, screen in
      guard visible, scenePhase == .active, connectionID != nil else { return }
      observations.record(screen, instance: instance)
      if case .unavailable = reading, observations.screens.count > 1 {
        reading = .live
      }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .background {
        clear()
      } else {
        observations = ObservedTerminalScreens()
        if case .loading = reading {
          reading = .live
        }
        if visible, phase == .active, connectionID != nil {
          observations.record(snapshot, instance: instance)
        }
      }
    }
    .onChange(of: connectionID) {
      observations = ObservedTerminalScreens()
      // Keep an already-loaded immutable capture readable across transient mobile drops.
      if case .paused = reading {
        return
      }
      reading = .live
    }
    .onAppear {
      visible = true
      if scenePhase == .active, connectionID != nil {
        observations.record(snapshot, instance: instance)
      }
    }
    // Switching to Chat or Changes and back keeps the reader's place in a frozen capture; only the rolling
    // observations end, because grids that arrive while the pane is hidden are never seen.
    .onDisappear {
      visible = false
      observations = ObservedTerminalScreens()
    }
    .task(id: reading.request) {
      guard let id = reading.request, let session = reading.frozen?.sessionId, let client else { return }
      do throws(ConnectionError) {
        let page = try await client.readTerminalHistory(sessionId: session, before: reading.page?.older)
        guard !Task.isCancelled else { return }
        reading.receive(page, for: id)
      } catch {
        guard !Task.isCancelled, reading.request == id else { return }
        reading.fail(error, for: id)
      }
    }
  }

  private func clear() {
    observations = ObservedTerminalScreens()
    reading = .live
  }

  @ViewBuilder private var actions: some View {
    if reading.page?.older != nil {
      Button("Older", systemImage: "chevron.up") { reading.loadOlder() }
        .frame(minWidth: 44, minHeight: 44)
        .disabled(reading.request != nil || connectionID == nil)
        .accessibilityIdentifier("terminal-older-page")
    }
    if reading.frozen != nil {
      Button("Return to live") {
        manualHistory = false
        reading = .live
        shared?.terminalAnchor = .live
      }
      .frame(minHeight: 44)
      .accessibilityIdentifier("terminal-return-live")
    } else if canRead {
      Button(readButtonTitle) {
        reading = .live
        begin()
      }
      .frame(minHeight: 44)
      .accessibilityIdentifier("terminal-read-history")
    } else if disconnectedWithHistory, connection != .unauthorized {
      Button("Reconnect", action: reconnect)
        .frame(minHeight: 44)
        .accessibilityIdentifier("terminal-reconnect")
    }
    if reading.offersChat(capabilities: available) {
      Button("Open chat history", action: openChat)
        .frame(minHeight: 44)
        .accessibilityIdentifier("terminal-chat-history")
    }
  }

  private var canRead: Bool {
    supported || observations.screens.count > 1
  }

  private var available: SessionCapabilities {
    client == nil || connectionID == nil ? capabilities.subtracting(.readTerminalHistory) : capabilities
  }

  private var supported: Bool {
    available.contains(.readTerminalHistory)
  }

  /// True when this session supports terminal history, but the phone is currently disconnected from the Mac.
  private var disconnectedWithHistory: Bool {
    capabilities.contains(.readTerminalHistory) && client != nil && connectionID == nil
  }

  private var readButtonTitle: String {
    switch reading {
    case .failed: "Retry"
    case .unavailable: "Check again"
    default: "Earlier output"
    }
  }

  private var status: String {
    switch reading {
    case let .observed(screens, index): "Observed screen \(index + 1) of \(screens.count)"
    case let .paused(_, _, .server(error)?) where error.code == .rateLimited: "Wait a moment before retrying."
    case let .paused(_, _, .server(
      error
    )?) where error.code == .stalePrompt: "History changed. Return to live to refresh."
    case .paused(_, _, _?): "Couldn’t load the older page."
    case .paused: "Terminal capture · paused"
    case .loading: "Loading terminal history…"
    case .unavailable: "This capture has no earlier rows."
    case let .failed(.server(error)) where error.code == .tooLarge: "This terminal capture is too large."
    case let .failed(.server(error)) where error.code == .rateLimited: "Wait a moment before retrying."
    case .failed: "Couldn’t read terminal history."
    case .live: Self.liveStatus(
        canRead: canRead,
        disconnectedWithHistory: disconnectedWithHistory,
        connection: connection
      )
    }
  }

  private func begin() {
    manualHistory = true
    transfer = nil
    if case .observed = reading {
      reading.moveObserved(by: -1)
      return
    }
    guard scenePhase == .active, canRead else { return }
    if case .failed = reading {
      reading = .live
    }
    reading.begin(at: snapshot, observations: observations, readSource: supported)
  }
}

extension TerminalHistoryPane {
  static func liveStatus(canRead: Bool, disconnectedWithHistory: Bool, connection: ConnectionState) -> String {
    if canRead {
      return "Pull down to read"
    }
    guard disconnectedWithHistory else { return "Terminal history unavailable" }
    switch connection {
    case .connecting, .reconnecting: return "Reconnecting…"
    case .offline, .idle: return "Offline"
    case .unauthorized: return "Pair again to read"
    case .live: return "Terminal history unavailable"
    }
  }
}
