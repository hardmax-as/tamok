import Foundation
import TamokProtocol

extension ClientConnection {
  func handleChangesOrStart(_ frame: ClientFrame) async {
    switch frame {
    case let .cancelResumeClaim(id, claimID):
      await write(requestId: id, sessionId: "resume-claim", kind: .cancelResumeClaim, byteCount: 0) {
        try await self.server.registry.cancelResumeClaim(claimID)
      }
    case .resumeKeeper, .startManagedShell, .readStartOptions, .startSession, .startConfiguredSession,
         .startPermissionSession, .resumeSession:
      await handleStart(frame)
    default:
      await handleChanges(frame)
    }
  }

  func handleStart(_ frame: ClientFrame) async {
    switch frame {
    case let .readStartOptions(requestId, repoId, path):
      do {
        try await outbox.yield(.startOptions(server.starts.options(requestId: requestId, repoId: repoId, path: path)))
        outbox.yield(.writeResult(requestId: requestId, error: nil))
      } catch {
        outbox.yield(.writeResult(requestId: requestId, error: Self.wireError(error)))
      }
    case let .resumeKeeper(id, session, revision):
      guard session.utf8.count <= 55, session.wholeMatch(of: /keeper:[a-zA-Z0-9][a-zA-Z0-9_-]{0,47}/) != nil,
            revision.utf8.count == 64, revision.wholeMatch(of: /[a-f0-9]{64}/) != nil
      else {
        outbox.yield(.writeResult(requestId: id, error: KeeperRecovery.stale))
        return
      }
      await write(requestId: id, sessionId: session, kind: .resumeSession, byteCount: 0, detail: "tap") {
        guard let keeper = await self.server.registry.startSources().compactMap({ $0 as? KeeperSource }).first else {
          throw KeeperStart.unavailable
        }
        let next = try await keeper.resume(
          name: String(session.dropFirst(7)),
          revision: revision,
          device: self.deviceId, requestId: id
        ) { [server, deviceId] in
          await server.devices.contains(id: deviceId)
        }
        self.outbox.yield(.startResult(.init(requestId: id, sessionId: "keeper:" + next)))
        await self.server.registry.refreshAfterWrite(sourceID: keeper.id)
      }
    case let .startManagedShell(id, place, shell):
      await finishStart(server.starts.start(.shell(place, shell), requestId: id, deviceId: deviceId))
    case let .startSession(requestId, request):
      await finishStart(server.starts.start(request, requestId: requestId, deviceId: deviceId))
    case let .startConfiguredSession(id, request, settings), let .startPermissionSession(id, request, settings):
      await finishStart(server.starts.start(request, requestId: id, deviceId: deviceId, settings: settings))
    case let .resumeSession(requestId, request):
      await finishStart(server.starts.start(
        request.start, requestId: requestId, deviceId: deviceId, conversationId: request.conversationId
      ))
    default:
      break
    }
  }

  private func finishStart(_ result: StartSessionResult) {
    outbox.yield(.startResult(result))
    outbox.yield(.writeResult(requestId: result.requestId, error: result.error))
  }
}
