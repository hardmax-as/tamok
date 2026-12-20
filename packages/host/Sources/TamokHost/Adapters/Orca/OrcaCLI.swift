import Foundation
import TamokProtocol

/// The bundled client talks to the already running local runtime. Its launcher accepts executable and
/// environment overrides, so a service must give it a clean environment and an explicit destination.
struct OrcaCLI: Sendable {
  static let path = "/Applications/Orca.app/Contents/Resources/bin/orca"
  let runner: any CommandRunner

  func read<Result: Decodable>(_ arguments: [String], as _: Result.Type) async throws -> Result {
    let process = ProcessInfo.processInfo.environment
    var environment = process.filter { ["HOME", "USER", "TMPDIR", "LANG"].contains($0.key) }
    environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    let result = try await runner.run(CommandRequest(
      Self.path, arguments + ["--environment", "local", "--json"], timeout: .seconds(5),
      maxOutputBytes: 4 * 1024 * 1024, environment: environment, inheritsEnvironment: false, currentDirectory: "/"
    ))
    guard result.status == 0, !result.truncated else {
      throw SourceError.commandFailed("Orca could not return a complete local reply.")
    }
    guard let reply = try? JSONDecoder().decode(Reply<Result>.self, from: result.stdout), reply.ok else {
      throw SourceError.commandFailed("Orca returned an unsupported local reply.")
    }
    return reply.result
  }

  private struct Reply<T: Decodable>: Decodable {
    let ok: Bool
    let result: T
  }

  struct Listing: Decodable {
    let installationId: UUID
    let worktrees: [Workspace]
    let truncated: Bool
  }

  struct Workspace: Decodable {
    let worktreeId: String
    let hostId: String
    let path: String
    let branch: String
    let displayName: String
    let agents: [Agent]
  }

  struct Activity: Decodable {
    let status: String?
  }

  struct MainAgent: Decodable {
    let outcome: String?
  }

  struct Agent: Decodable {
    let orcaSessionId: String?
    let paneKey: String
    let address: String?
    let agentType: String?
    let state: String
    let updatedAt: Double
    let conversationName: String?
    let displayName: String?
    let lastAssistantMessage: String?
    let restoredUnconfirmed: Bool?
    let activity: Activity?
    let mainAgent: MainAgent?
    let interrupted: Bool?

    var sessionState: SessionState {
      guard restoredUnconfirmed != true else { return .unknown }
      switch activity?.status ?? state {
      case "working", "monitoring": return .working
      case "blocked", "waiting", "permission": return .needsYou(reason: .input)
      case "failed": return .failed
      case "interrupted", "idle": return .idle
      case "done":
        if mainAgent?.outcome == "failure" {
          return .failed
        }
        return interrupted == true ? .idle : .done
      default: return .unknown
      }
    }

    var terminal: String? {
      guard let address, address.hasPrefix("term_"), UUID(uuidString: String(address.dropFirst(5))) != nil,
            restoredUnconfirmed != true else { return nil }
      return address
    }
  }

  struct Terminal: Decodable {
    let handle: String
    let source: String
    let tail: [String]
    let truncated: Bool
    let limited: Bool?
  }

  struct Screen: Decodable {
    let terminal: Terminal
  }
}
