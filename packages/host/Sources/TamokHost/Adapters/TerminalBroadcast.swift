#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// A terminal offer binds the reviewed status to the actual foreground process and its controlling tty.
struct BroadcastProcess: Equatable, Sendable {
  let pid: pid_t
  let image: String
  let terminalPID: pid_t
  let device: UInt32
  let seconds: UInt64
  let micros: UInt64
  let agent: AgentKind

  static func foreground(_ pid: pid_t, terminalPID: pid_t) -> Self? {
    guard let image = PlatformProcess.executablePath(pid: pid),
          let info = HookProgramTerminal.foreground(pid),
          ZmxScreenSizeReader.device(shellPID: terminalPID) == info.ttyDevice,
          let args = HookProgramTerminal.arguments(pid),
          let agent = AgentProcessFinder.agent(of: args.prefix(2).joined(separator: " ")),
          let start = StartAgent(rawValue: agent.rawValue), HookProgramTerminal.interactive(args, agent: start)
    else { return nil }
    let executable = URL(filePath: image).lastPathComponent
    guard ["node", "bun"].contains(executable) || AgentProcessFinder.agent(of: executable) == agent else { return nil }
    return Self(
      pid: pid,
      image: image,
      terminalPID: terminalPID,
      device: UInt32(truncatingIfNeeded: info.ttyDevice),
      seconds: info.startSeconds,
      micros: info.startMicros,
      agent: agent
    )
  }
}

struct TerminalBroadcastRecipient: Equatable, Sendable {
  let process: BroadcastProcess
  let nativeID: String
  let agent: AgentKind
  let instance: UUID?
  var status: BroadcastStatus?
}

struct BroadcastStatus: Equatable, Sendable {
  var at: Date
  var revision = UUID()
  var app: String?
  var keeperRevision: UInt32?

  func matches(_ agent: AgentKind) -> Bool {
    app == agent.rawValue || (agent == .claude && app == "claude-code")
  }
}

protocol TerminalBroadcastEvidence: AnyObject, SessionSource {
  func broadcastRecipient(_ id: String) async -> TerminalBroadcastRecipient?
  func screenAllowsBroadcast(_ id: String) async -> Bool
}

protocol TerminalBroadcastSource: TerminalBroadcastEvidence {
  /// Return a writer only if the input owner can compare the complete editor contents and input mode
  /// as part of each write. Obtaining the writer must not take the keyboard or send session input.
  func broadcastWriter(_ id: String, for recipient: TerminalBroadcastRecipient) async -> TerminalBroadcastWriter?
}

struct TerminalBroadcastWriter: Sendable {
  typealias Check = @Sendable () async -> Bool
  /// The owner checks foreground identity, prompt, paste mode and an empty draft at the insertion point.
  var pasteIfEmpty: @Sendable (String) async throws -> Void
  /// The owner checks the same recipient and prompt, and byte-exact draft contents, at submission.
  var submitIfExact: @Sendable (String) async throws -> Void
  var delay: Duration

  func send(_ text: String, ready: Check) async throws {
    guard !Task.isCancelled, await ready() else { throw BroadcastOffer.changed }
    do {
      try await pasteIfEmpty(text)
    } catch let error as WireError where error.noSessionInput == true {
      throw error
    } catch {
      throw Self.attention
    }
    do {
      try await Task.sleep(for: delay)
      guard await ready(), !Task.isCancelled else { throw Self.attention }
      try await submitIfExact(text)
    } catch {
      throw Self.attention
    }
  }

  private static var attention: WireError {
    WireError(
      code: .refused,
      message: "Needs attention. Check the draft in the original terminal before sending again."
    )
  }

  static func permitsInput(_ screen: String) -> Bool {
    let plain = RostaText.stripANSI(Data(screen.utf8))
    return ScreenDialog.parse(plain) == nil && ScreenActivity.statusLine(plain) == nil
  }
}

extension TerminalBroadcastRecipient {
  init?(
    pid: Int32?, terminalPID: Int32?, agent: AgentKind?, nativeID: String?, instance: UUID?,
    status: BroadcastStatus? = nil,
    current: (Int32, Int32) -> BroadcastProcess?
  ) {
    guard let pid, let terminalPID, let agent, [.claude, .codex].contains(agent), let nativeID,
          UUID(uuidString: nativeID) != nil,
          let process = current(pid, terminalPID), process.agent == agent else { return nil }
    self.init(
      process: process,
      nativeID: nativeID,
      agent: agent,
      instance: instance,
      status: status?.matches(agent) == true ? status : nil
    )
  }
}

extension ZmxSource: TerminalBroadcastEvidence {
  func screenAllowsBroadcast(_ id: String) async -> Bool {
    guard let record = try? await record(for: id), let screen = passScreens[record.entry.name] else { return false }
    return TerminalBroadcastWriter.permitsInput(screen)
  }

  func broadcastRecipient(_ id: String) async -> TerminalBroadcastRecipient? {
    guard let record = try? await record(for: id), record.takesLiveDraft else { return nil }
    return .init(
      pid: record.match.agentPid,
      terminalPID: record.entry.pid,
      agent: record.match.agent,
      nativeID: record.enrichment?.agentSessionID,
      instance: record.instance,
      current: configuration.broadcastProcess
    )
  }
}
