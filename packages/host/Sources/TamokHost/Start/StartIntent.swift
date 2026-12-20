import TamokProtocol

protocol ManagedShellStarting: SessionSource {
  func availableShell() async -> String?
  func startShell(cwd: String, shell: String, device: String, requestId: String) async throws -> String
}

enum StartIntent {
  case agent(StartSessionRequest, String?, StartSettings?, parentSessionId: String? = nil)
  case shell(StartPlace, String)

  var kind: AuditEntry.Kind {
    if case .agent(_, .some, _, _) = self {
      return .resumeSession
    }
    return .startSession
  }

  var place: StartPlace {
    switch self {
    case let .agent(request, _, _, _): request.place
    case let .shell(place, _): place
    }
  }

  var byteCount: Int {
    if case let .agent(request, _, _, _) = self {
      return request.brief.utf8.count
    }
    return 0
  }
}
