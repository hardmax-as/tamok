import AppKit
import Observation
import SwiftUI
import TamokProtocol

/// One user action opens exactly one socket. No instance of this controller reconnects.
@Observable
final class InteractivePaneConnection {
  private(set) var grid: TerminalGrid?
  private(set) var status = "Read-only preview"
  private(set) var attached = false
  private(set) var opening = false
  @ObservationIgnored private var socket: URLSessionWebSocketTask?
  @ObservationIgnored private var loop: Task<Void, Never>?
  @ObservationIgnored private var watchdog: Task<Void, Never>?
  @ObservationIgnored private var queued = Data()
  @ObservationIgnored private var push = TerminalPushTurns()
  @ObservationIgnored private let isVisible: @MainActor () -> Bool

  init(isVisible: @escaping @MainActor () -> Bool = LocalTerminalTitle.defaultAppIsVisible) {
    self.isVisible = isVisible
  }

  static func legacyPollInterval(hasQueuedInput: Bool, visible: Bool) -> Duration {
    (!hasQueuedInput && !visible) ? .milliseconds(250) : .milliseconds(16)
  }

  func open(host: WorkspaceHost, session: String, instance: UUID, pane: UUID, selected: @escaping () -> Bool) {
    guard socket == nil, selected(), let connection = host.connection,
          let socket = host.terminalSocket?() else { return }
    self.socket = socket
    opening = true
    status = "Connecting terminal…"
    socket.resume()
    let exchange = TerminalExchangeDeadline()
    watch(socket, exchange: exchange)
    loop = Task {
      var timeout: TerminalExchangeDeadline.Wait?
      do {
        guard let window = await connection.terminalWindow, selected(), !Task.isCancelled else {
          throw CancellationError()
        }
        let selection = TerminalSelection(
          window: window, pane: pane, session: session, instance: instance, push: true
        )
        try exchange.check()
        try await socket.send(.data(WireCoding.wireEncoder().encode(selection)))
        try exchange.begin(.update)
        try await exchangeTurns(socket, exchange: exchange, selected: selected)
      } catch {
        timeout = error as? TerminalExchangeDeadline.Wait
      }
      guard self.socket === socket else { return }
      detach(selected() ? timeout?.message ?? closeMessage(socket) : "Detached · Read-only preview")
    }
  }

  /// One host update grants one turn. A slow renderer applies backpressure to the host.
  private func exchangeTurns(
    _ socket: URLSessionWebSocketTask, exchange: TerminalExchangeDeadline, selected: () -> Bool
  ) async throws {
    while !Task.isCancelled, selected() {
      guard case let .data(bytes) = try await socket.receive(), self.socket === socket, selected() else { break }
      try exchange.begin(.turn)
      let update = try JSONDecoder().decode(TerminalUpdate.self, from: bytes)
      if let next = update.grid {
        guard next.isSupported else { break }
        grid = next
      }
      guard grid != nil else { break }
      attached = true
      opening = false
      status = "Interactive terminal"
      guard push.grantsTurn(update) else {
        try exchange.begin(.update)
        continue
      }
      // A host that pushes holds an empty turn until the screen changes; an older host answers it at once.
      // Back off when idle and occluded so backgrounded legacy sessions do not spin at 60 Hz.
      if update.push != true {
        try await Task.sleep(for: Self.legacyPollInterval(hasQueuedInput: !queued.isEmpty, visible: isVisible()))
      }
      guard self.socket === socket, selected(), !Task.isCancelled else { break }
      try exchange.check()
      let turn = TerminalTurn(ticket: update.ticket, input: queued)
      queued.removeAll(keepingCapacity: true)
      try await socket.send(.data(WireCoding.wireEncoder().encode(turn)))
      try exchange.begin(.update)
      if update.push == true, turn.input.isEmpty, self.socket === socket {
        push.park(update.ticket)
        if let wakeTurn = push.wake(with: &queued) {
          // Input typed while the park was sending.
          Task {
            await Self.sendWake(wakeTurn, on: socket)
          }
        }
      }
    }
  }

  private func closeMessage(_ socket: URLSessionWebSocketTask) -> String {
    let reason = socket.closeReason.flatMap { String(bytes: $0, encoding: .utf8) }.flatMap(TerminalCloseReason.init)
    switch reason {
    case .busy: return "Another pane controls terminal input. Detach it first."
    case .expired: return "Terminal selection expired. Select the session again."
    case .rateLimited: return "Input limit reached. Enter interactive mode again."
    case .unsupported: return "Input unavailable for this terminal."
    case .timeout: return "Host timed out between terminal messages. Enter interactive mode again."
    case nil:
      return attached ? "Disconnected. Enter interactive mode again." :
        "Input unavailable. Check this Mac’s terminal authorization on the host."
    }
  }

  private func watch(_ socket: URLSessionWebSocketTask, exchange: TerminalExchangeDeadline) {
    watchdog = Task {
      while self.socket === socket {
        do { try await Task.sleep(until: exchange.deadline, clock: .continuous) } catch { return }
        guard self.socket === socket else { return }
        if ContinuousClock.now >= exchange.deadline {
          detach(exchange.wait.message)
          return
        }
      }
    }
  }

  func enqueue(_ data: Data) {
    guard attached else { return }
    guard data.count <= TerminalTurn.inputLimit - queued.count else {
      detach("Input queue full. Detached without retrying.")
      return
    }
    queued.append(data)
    guard push.parked != nil, let socket else { return }
    // Wake on the next MainActor turn: everything typed in this one goes in a single wake, the queue
    // limit applies to it as before, and a detach in this turn leaves nothing to send.
    Task { [weak self] in
      guard let self, self.socket === socket, let turn = push.wake(with: &queued) else { return }
      await Self.sendWake(turn, on: socket)
    }
  }

  private static func sendWake(_ turn: TerminalTurn, on socket: URLSessionWebSocketTask) async {
    // A failed send also ends the receive, which detaches.
    try? await socket.send(.data(WireCoding.wireEncoder().encode(turn)))
  }

  func detach(_ message: String = "Detached · Read-only preview") {
    socket?.cancel(with: .goingAway, reason: nil)
    socket = nil
    watchdog?.cancel()
    watchdog = nil
    loop?.cancel()
    loop = nil
    queued.removeAll()
    push = TerminalPushTurns()
    opening = false
    attached = false
    grid = nil
    status = message
  }
}

struct InteractivePane<Preview: View>: View {
  let host: WorkspaceHost
  let session: String
  let instance: UUID
  let pane: UUID
  let selected: () -> Bool
  @ViewBuilder let preview: () -> Preview
  @State private var link = InteractivePaneConnection()
  @State private var anchor = TerminalFocusAnchor()
  @State private var entryFocus: TerminalEntryFocus?
  @State private var attachmentDrop = RemoteAttachmentCoordinator()

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(verbatim: link.status).font(.caption).accessibilityIdentifier("terminal.status")
        Spacer()
        Button(link.opening || link.attached ? "Detach" : "Enter Interactive Mode") {
          if link.opening || link.attached {
            link.detach()
          } else {
            enterInteractiveMode()
          }
        }
        .accessibilityIdentifier("terminal.entry.\(pane)")
        .disabled(!selected() && !link.opening && !link.attached)
      }.padding(8)
      if let message = attachmentDrop.statusMessage {
        HStack(spacing: 8) {
          if attachmentDrop.isUploading {
            ProgressView().controlSize(.small)
          } else {
            Image(systemName: attachmentDrop.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
              .foregroundStyle(attachmentDrop.isError ? .orange : .green)
          }
          Text(verbatim: message).font(.caption).lineLimit(2)
          Spacer()
          if !attachmentDrop.isUploading {
            Button("Dismiss") { attachmentDrop.dismissStatus() }
              .buttonStyle(.borderless)
              .font(.caption)
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.6))
        .accessibilityIdentifier("terminal.uploadStatus")
      }
      if let grid = link.grid {
        MacTerminalSurface(
          grid: grid,
          canTakeFocus: { entryFocus?.isCurrent(anchor, opening: true) == true },
          onInput: { data in
            guard selected() else { link.detach(); return }
            link.enqueue(data)
          },
          onBlur: { link.detach() },
          onOverflow: { link.detach("Paste exceeds the input limit. Detached.") },
          onRemoteDropFiles: { urls, bracketed in
            Task {
              await attachmentDrop.handleDrop(
                urls: urls, uploader: host.connection, sessionId: session,
                acceptsInput: selected() && link.attached
              ) { formatted in
                guard selected(), link.attached else { return }
                link.enqueue(RemoteShellQuoting.encodedPasteBytes(for: formatted, bracketedPasteMode: bracketed))
              }
            }
          },
          onRemotePaste: { pasteboard, bracketed in
            attachmentDrop.handlePaste(
              pasteboard: pasteboard, uploader: host.connection, sessionId: session,
              acceptsInput: selected() && link.attached
            ) { formatted in
              guard selected(), link.attached else { return }
              link.enqueue(RemoteShellQuoting.encodedPasteBytes(for: formatted, bracketedPasteMode: bracketed))
            }
          }
        )
      } else {
        preview()
      }
    }
    .background(TerminalWindowAnchor(view: anchor).allowsHitTesting(false).accessibilityHidden(true))
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
      if let window = notification.object as? NSWindow, window === anchor.window, link.opening || link.attached {
        link.detach()
      }
    }
    .onDisappear { link.detach() }
    .onChange(of: selected()) {
      if !selected(), link.opening || link.attached {
        link.detach()
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
      if link.opening || link.attached {
        link.detach()
      }
    }
  }

  private func enterInteractiveMode() {
    guard let entry = TerminalEntryFocus(anchor) else { return }
    entryFocus = entry
    link.open(host: host, session: session, instance: instance, pane: pane) {
      selected() && entry.isCurrent(anchor, opening: link.opening)
    }
  }
}

/// Keep focus in the requesting pane while the host prepares the first grid. A later control
/// can take focus normally, and the pending request must yield to it.
struct TerminalEntryFocus {
  private weak var window: NSWindow?

  init?(_ anchor: TerminalFocusAnchor) {
    guard let window = anchor.window, window.isKeyWindow, window.makeFirstResponder(anchor),
          window.firstResponder === anchor else { return nil }
    self.window = window
  }

  func isCurrent(_ anchor: NSView, opening: Bool) -> Bool {
    guard let window, window === anchor.window, window.isKeyWindow else { return false }
    return !opening || window.firstResponder === anchor
  }
}

/// Holds first responder between the user's tap and installation of the remote grid.
final class TerminalFocusAnchor: NSView {
  override var acceptsFirstResponder: Bool {
    true
  }
}

private struct TerminalWindowAnchor: NSViewRepresentable {
  let view: NSView
  func makeNSView(context _: Context) -> NSView {
    view
  }

  func updateNSView(_: NSView, context _: Context) {}
}
