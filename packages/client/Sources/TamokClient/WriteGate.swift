import Foundation
import Observation
import TamokProtocol

/// Whether this version of the app may still write to a Mac. The iPhone app closes it while a required update waits
/// (`AppUpdateRecord`); Workspace never does. Reading always works, so nobody loses sight of their agents.
///
/// There is one check per way out of the app, not one per button: `HostConnection` puts every WebSocket frame through
/// `GatedTransport`, and the HTTP and tunnel clients ask the gate before they open a request.
@Observable
public final class WriteGate {
  /// The version to install before the app may write again; nil while nothing is required.
  public private(set) var requiredVersion: AppVersion?

  public init() {}

  public var isClosed: Bool {
    requiredVersion != nil
  }

  /// Closes the gate until `version` is installed, or opens it with nil.
  public func require(_ version: AppVersion?) {
    if requiredVersion != version {
      requiredVersion = version
    }
  }

  /// One line for every write the gate refuses.
  public nonisolated static let refusal = "Update Tamok to do this. Your agents stay readable until then."

  /// The same line when `error` is the gate's own refusal.
  nonisolated static func refusal(_ error: any Error) -> String? {
    error as? ConnectionError == .updateRequired ? refusal : nil
  }
}

public extension PortForwardManager {
  /// Tunnels that open only while `writeGate` does; nil for a client without one.
  convenience init(
    socketFactory: any TunnelWebSocketFactory = URLSessionTunnelFactory(), writeGate: WriteGate?
  ) {
    self.init(socketFactory: writeGate.map { GatedTunnelFactory(base: socketFactory, gate: $0) } ?? socketFactory)
  }
}

/// The connection's transport with the write gate in front of it. A refused frame never reaches the socket, and the
/// connection stays up.
nonisolated struct GatedTransport: HostTransport {
  let base: any HostTransport
  let gate: WriteGate

  func connect() async throws(ConnectionError) {
    try await base.connect()
  }

  func send(_ frame: ClientFrame) async throws(ConnectionError) {
    if frame.needsCurrentVersion, await gate.isClosed {
      throw .updateRequired
    }
    try await base.send(frame)
  }

  func receive() async throws(ConnectionError) -> ServerFrame {
    try await base.receive()
  }

  func receiveUpdate() async throws(ConnectionError) -> (frame: ServerFrame, partial: Bool) {
    try await base.receiveUpdate()
  }

  func close() async {
    await base.close()
  }
}

/// Opens no tunnel while the gate is closed. A tunnel carries any bytes both ways, so a read cannot be told from a
/// write in it.
nonisolated struct GatedTunnelFactory: TunnelWebSocketFactory {
  let base: any TunnelWebSocketFactory
  let gate: WriteGate

  func open(endpoint: PortForwardEndpoint) async throws -> any TunnelWebSocketConnection {
    if await gate.isClosed {
      throw ConnectionError.updateRequired
    }
    return try await base.open(endpoint: endpoint)
  }
}

nonisolated extension ClientFrame {
  /// True for a frame that a required update blocks: it types, answers, starts, or changes something on the Mac.
  ///
  /// No `default` on purpose. A new frame does not compile until someone decides which side it is on, and
  /// `WriteGateTests` then asks for the same decision in its list of what stays allowed.
  var needsCurrentVersion: Bool {
    switch self {
    // Reads, and what keeps the connection and notifications alive.
    case .hello, .ping, .subscribe, .unsubscribe, .viewing, .registerPushToken, .registerPushRelay, .liveActivityToken,
         .requestTestPush, .readStartOptions, .readCodexConversation, .searchAgentSessions, .readApprovalPage,
         .readTerminalHistory, .readSendReceipt, .readSubagent, .readTranscriptPage, .readChanges, .readPullRequest,
         .readDiff, .readBranchDiff, .readRepoLogo, .readWorktreeCleanup, .listGroups, .readLocalModels, .readSettings,
         .planHooks, .readNjunisInstallStatus, .readFile:
      false
    // Esc is what the Stop button sends. Someone must always be able to stop a running agent.
    case let .sendKey(_, _, key, _):
      key != .escape
    // These take something back: a resume nobody confirmed, a phone's access to the Mac, a kept model switch.
    case .cancelResumeClaim, .revokeDevice, .cancelModelSwitch:
      false
    case .resumeKeeper, .startManagedShell, .startSession, .startConfiguredSession, .startPermissionSession,
         .resumeSession, .sizeControl, .deleteAgentSearchIndex, .sendText, .sendToPrompt, .broadcastText, .sheetInput,
         .interruptAndSend, .sendQueuedNow, .deliverReviewedQueue, .paste, .answerPermission, .commit, .commitFiles,
         .push, .removeWorktree, .createGroup, .renameGroup, .setGroupTint, .deleteGroup, .reorderGroups,
         .reorderGroupsIfCurrent, .moveGroupMember, .updateSettings, .applyHooks, .restartHost, .installNjunis,
         .parkSession, .unparkSession, .archiveSession, .renameSession, .closeSession, .uploadAttachment,
         .saveRepositoryAttachment, .setModel, .scheduleModelSwitch, .liveDraft, .submitLiveDraft:
      true
    }
  }
}
