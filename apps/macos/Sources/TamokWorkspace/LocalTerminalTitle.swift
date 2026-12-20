import AppKit
import Foundation
import SwiftTerm
import TamokClient
import TamokProtocol

/// Per attachment, memory only. PTY titles, metadata and detected foreground agents expire with the foreground job.
final class LocalTerminalTitle: TerminalViewDelegate {
  struct Observation: Equatable, Sendable {
    let title: String?
    let agent: AgentIdentity.Mark?
  }

  private let signals: LocalTerminalSignals
  private let isVisible: @MainActor () -> Bool
  private let waitUntilVisible: @MainActor () async -> Void
  private let pollInterval: Duration

  init(
    signals: LocalTerminalSignals,
    isVisible: @escaping @MainActor () -> Bool = LocalTerminalTitle.defaultAppIsVisible,
    waitUntilVisible: @escaping @MainActor () async -> Void = { await ScreenPresence.untilVisible() },
    pollInterval: Duration = .seconds(2)
  ) {
    self.signals = signals
    self.isVisible = isVisible
    self.waitUntilVisible = waitUntilVisible
    self.pollInterval = pollInterval
  }

  static func defaultAppIsVisible() -> Bool {
    guard let app = NSApp else { return true }
    return app.activationPolicy() != .regular || app.occlusionState.contains(.visible)
  }

  private var root: LocalTitleProcess?
  private var emitted: (job: LocalTitleProcess, title: String)?
  private var metadata: (job: LocalTitleProcess, title: String)?
  private var observation: Task<Void, Never>?
  private var changed: ((Observation) -> Void)?
  /// Receives a program's OSC 52 copy. `LocalTerminal` decides whether it reaches the clipboard (TAM-193).
  var copied: ((Data) -> Void)?
  /// Notifies `LocalTerminal` whenever SwiftTerm recalculates terminal grid dimensions.
  var onSizeChanged: ((Int, Int) -> Void)?
  /// Opens a validated web URL after an explicit user Cmd+Click or context-menu Open Link action.
  var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }

  static func resolve(metadata: String?, emitted: String?, agent: AgentIdentity.Mark?) -> Observation {
    let title = metadata ?? emitted ?? agent.flatMap(LocalConversationTitle.fallbackLabel(for:))
    return Observation(title: title, agent: agent)
  }

  private struct ObservationTarget: Sendable {
    let identity: SocketIdentity
    let socketPath: String
    let home: URL
    let environment: [String: String]
  }

  func observe(
    shell: LocalShell, backend: ZmxInstallation, home: URL, environment: [String: String],
    changed: @escaping (Observation) -> Void
  ) {
    guard let identity = shell.socket else { return }
    let target = ObservationTarget(
      identity: identity,
      socketPath: backend.directory.appending(path: shell.name).path,
      home: home,
      environment: environment
    )
    observeSocket(target: target, resolveRoot: {
      await LocalTitleProcess.root(
        name: shell.name,
        socket: identity,
        backend: backend,
        environment: environment
      )
    }, changed: changed)
  }

  func observe(
    shell: LocalShell, rosta: RostaInstallation, home: URL, environment: [String: String],
    changed: @escaping (Observation) -> Void
  ) {
    guard let identity = shell.socket else { return }
    let target = ObservationTarget(
      identity: identity,
      socketPath: rosta.socketPath(for: shell.name),
      home: home,
      environment: environment
    )
    observeSocket(target: target, resolveRoot: {
      await LocalTitleProcess.rostaRoot(
        name: shell.name,
        socket: identity,
        rosta: rosta
      )
    }, changed: changed)
  }

  private func observeSocket(
    target: ObservationTarget,
    resolveRoot: @escaping @Sendable () async -> LocalTitleProcess?,
    changed: @escaping (Observation) -> Void
  ) {
    observation?.cancel()
    self.changed = changed
    observation = Task { [weak self] in
      var owner: LocalTitleProcess?
      for _ in 0 ..< 5 {
        guard !Task.isCancelled, SocketIdentity(target.socketPath) == target.identity else { return }
        owner = await resolveRoot()
        if owner != nil {
          break
        }
        try? await Task.sleep(for: .milliseconds(200))
      }
      guard let root = owner, !Task.isCancelled else { return }
      self?.root = root
      await self?.runPollLoop(
        isAlive: { [weak self] in self != nil && SocketIdentity(target.socketPath) == target.identity },
        sample: { [weak self] in
          let job = root.foreground()
          let title: String? = if let job {
            await LocalConversationTitle.metadata(for: job, home: target.home, environment: target.environment)
          } else {
            nil
          }
          if Task.isCancelled {
            return
          }
          self?.metadata = job.flatMap { job in title.map { (job, $0) } }
          self?.validateForeground()
        }
      )
      self?.stop()
    }
  }

  func runPollLoop(isAlive: () -> Bool, sample: () async -> Void) async {
    var sampledInitial = false
    while !Task.isCancelled, isAlive() {
      let visible = isVisible()
      if visible || !sampledInitial {
        sampledInitial = true
        await sample()
        if Task.isCancelled {
          return
        }
        if visible {
          try? await Task.sleep(for: pollInterval)
        } else {
          await waitUntilVisible()
        }
      } else {
        await waitUntilVisible()
      }
    }
  }

  /// True while the terminal runs work (TAM-122): a foreground job other than the process zmx started, or that
  /// process itself when it is an agent. An idle shell, or a session whose process has ended, has none.
  /// Whether the process zmx started is known yet, so `hasWork` can tell an idle shell from an unknown one.
  var knowsForeground: Bool {
    root != nil
  }

  func hasWork(agent: Bool) -> Bool {
    guard let root, let job = root.foreground() else { return false }
    return job != root || agent
  }

  func validateForeground() {
    applyForeground(root?.foreground())
  }

  /// Resolves the foreground job off the main actor so tab switches never run `proc_pidinfo` or `sysctl`
  /// on the click frame.
  func validateForegroundAsync() {
    guard let root else {
      applyForeground(nil)
      return
    }
    Task { [weak self] in
      let job = await Self.readForeground(of: root)
      guard let self, self.root == root else { return }
      applyForeground(job)
    }
  }

  @concurrent private static func readForeground(of root: LocalTitleProcess) async -> LocalTitleProcess? {
    root.foreground()
  }

  private func applyForeground(_ job: LocalTitleProcess?) {
    if emitted?.job != job {
      emitted = nil
    }
    if metadata?.job != job {
      metadata = nil
    }
    changed?(Self.resolve(metadata: metadata?.title, emitted: emitted?.title, agent: job?.agent))
  }

  func stop() {
    observation?.cancel()
    observation = nil
    root = nil
    emitted = nil
    metadata = nil
    changed?(Observation(title: nil, agent: nil))
    changed = nil
  }

  func setTerminalTitle(source _: TerminalView, title: String) {
    emitted = nil
    if let job = root?.foreground(), job.allowsTerminalTitle,
       let text = LocalConversationTitle.terminal(title, directory: job.directoryName)
    {
      emitted = (job, text)
    }
    validateForeground()
  }

  func send(source: TerminalView, data: ArraySlice<UInt8>) {
    // SwiftTerm routes alternate-screen wheel arrows through its view delegate.
    (source as? LocalPointerRenderer)?.collectPointerBytes(data)
  }

  func sizeChanged(source _: TerminalView, newCols: Int, newRows: Int) {
    onSizeChanged?(newCols, newRows)
  }

  func scrolled(source: TerminalView, position: Double) {
    (source as? TerminalInputView)?.scrolled(to: position)
  }

  func hostCurrentDirectoryUpdate(source _: TerminalView, directory: String?) {
    signals.update(directory: directory)
  }

  func programStatusChanged(source _: TerminalView, records: [TerminalProgramStatus]) {
    signals.update(records: records)
  }

  func progressReport(source _: TerminalView, report: Terminal.ProgressReport) {
    signals.update(progress: report)
  }

  /// A local attention mark uses no OS notification and retains no notification content.
  func notification(source _: TerminalView, title _: String, body _: String) {
    signals.requestAttention()
  }

  func bell(source _: TerminalView, style _: BellStyle) {
    signals.requestAttention()
  }

  func rangeChanged(source: TerminalView, startY _: Int, endY _: Int) {
    (source as? TerminalInputView)?.geometryChanged()
  }

  func clipboardCopy(source _: TerminalView, content: Data) {
    copied?(content)
  }

  /// A program never reads the clipboard (TAM-193): an OSC 52 query gets no reply. The renderer's replies are also
  /// dropped by `send` above, so this holds even if SwiftTerm answered on its own.
  func clipboardRead(source _: TerminalView) -> Data? {
    nil
  }

  /// No OSC 5522 clipboard service, so its reads, writes and paste events stay off. Explicit, not SwiftTerm's default.
  func kittyClipboardCapabilities(source _: TerminalView) -> KittyClipboardCapabilities {
    []
  }

  func requestOpenLink(source _: TerminalView, request: TerminalLinkRequest) {
    TerminalLinkOpener.open(request, openURL: openLink)
  }
}
