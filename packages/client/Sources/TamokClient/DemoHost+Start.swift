import Foundation
import TamokProtocol

extension DemoHost {
  func handleStart(_ frame: ClientFrame) async {
    switch frame {
    case let .readStartOptions(requestId, repoId, path):
      var options = StartOptions(
        requestId: requestId, repoId: repoId, path: path,
        targets: [StartTarget(id: "demo", sourceId: "demo", title: "Demo terminal")], conversations: []
      )
      // The permission modes a real host lists; the demo has no model choices.
      options.permissionModes = Dictionary(uniqueKeysWithValues: [StartAgent.claude, .codex].map {
        ($0.rawValue, StartPermission.choices(for: $0))
      })
      await emit(.startOptions(options))
      await emit(.writeResult(requestId: requestId, error: nil))
    case let .resumeKeeper(id, _, _), let .startManagedShell(id, _, _):
      await emit(.writeResult(requestId: id, error: WireError(code: .notSupported, message: "Keeper unavailable.")))
    case let .startSession(requestId, request):
      await demoStart(request, id: requestId)
    case let .startConfiguredSession(requestId, request, settings),
         let .startPermissionSession(requestId, request, settings):
      guard settings.model == nil, settings.effort == nil, settings.supported(for: request.agent, by: []) else {
        return await emit(.writeResult(
          requestId: requestId, error: WireError(code: .notSupported, message: "The demo has no model choices.")
        ))
      }
      await demoStart(request, id: requestId)
    case let .resumeSession(requestId, _), let .cancelResumeClaim(requestId, _):
      await emit(.writeResult(
        requestId: requestId,
        error: WireError(code: .notSupported, message: "The demo has no earlier conversations.")
      ))
    default: break
    }
  }

  private func demoStart(_ request: StartSessionRequest, id: String) async {
    guard request.brief.utf8.count <= WireLimits.maxStartBriefBytes else {
      return await emit(.writeResult(
        requestId: id,
        error: WireError(code: .tooLarge, message: "The brief can be at most 16 KB.")
      ))
    }
    let sessionId = "started-" + UUID().uuidString.lowercased()
    let cwd = request.place.newBranch.map {
      request.place.repoId + "-worktrees/" + $0.replacingOccurrences(of: "/", with: "-")
    } ?? request.place.path
    sessions[sessionId] = SessionSummary(
      id: sessionId, title: "New \(request.agent.rawValue) session", agent: request.agent.rawValue, source: "demo",
      cwd: cwd, state: .working, statusSource: .hook, updatedAt: Date(), repoRoot: request.place.repoId,
      branch: request.place.newBranch, capabilities: [.readTranscript, .readScreen, .sendText, .sendKeys]
    )
    await append(sessionId, .user, request.brief)
    await update(sessionId) { $0.preview = request.brief }
    await emit(.startResult(StartSessionResult(requestId: id, sessionId: sessionId, cwd: cwd)))
    await emit(.writeResult(requestId: id, error: nil))
  }
}
