import Foundation
import TamokProtocol

enum TerminalStart {
  /// Once a launch is dispatched, silence, malformed replies and transport errors are ambiguous.
  /// Only a local preflight refusal or an explicit negative acknowledgement proves it did not start.
  static func definitelyRejected(_ error: any Error) -> Bool {
    switch error {
    case CommandRunnerError.launchFailed, SourceError.notSupported, KittyError.refused: true
    case let error as WireError where error.code == .notSupported: true
    default: false
    }
  }

  static func run(_ request: CommandRequest, runner: any CommandRunner) async throws -> String {
    let result = try await runner.run(request)
    guard result.status == 0, !result.truncated else { throw SourceError.commandFailed("Terminal start failed") }
    return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func requireTarget(_ id: String, in targets: [StartTarget]) throws {
    guard targets.contains(where: { $0.id == id }) else {
      throw WireError(code: .notSupported, message: "That terminal is no longer available. Choose a terminal again.")
    }
  }

  static func target(_ id: String, source: String) -> StartTarget {
    StartTarget(id: id, sourceId: source, title: "\(source) · \((id as NSString).lastPathComponent)")
  }
}
