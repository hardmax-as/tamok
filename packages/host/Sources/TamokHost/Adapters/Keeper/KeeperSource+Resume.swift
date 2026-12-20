#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

extension KeeperSource {
  func resume(
    name: String,
    revision: String,
    device: String?,
    requestId: String? = nil,
    authorized: @Sendable () async -> Bool = { true }
  ) async throws -> String {
    guard let recovery, let shellStart, shellStart.verifiedCodeHash != nil else { throw KeeperStart.unavailable }
    return try await recovery.start(
      name: name, revision: revision, device: device, authorized: authorized
    ) { record, automatic in
      guard let root = directory.openRoot() else { throw KeeperStart.unavailable }
      defer { close(root) }
      guard flock(root, LOCK_EX | LOCK_NB) == 0, hasLaunchCapacity else { throw KeeperStart.unavailable }
      return try shellStart.launch(
        directory: directory,
        cwd: record.cwd,
        device: device ?? "keeper-rule",
        requestId: name + ":" + revision + ":" + (requestId ?? "rule"),
        resume: record,
        automatic: automatic
      )
    }
  }

  func scanRecovery() async -> [SessionSummary] {
    guard let recovery else { return [] }
    var rows: [SessionSummary] = []
    for name in recovery.names() {
      guard let offer = recovery.offer(name) else { continue }
      if offer.automatic, let revision = offer.row.keeperResume?.revision,
         await (try? resume(name: name, revision: revision, device: nil)) != nil
      {
        continue
      }
      var row = offer.row
      if shellStart == nil {
        row.keeperResume = nil
        row.preview = "Enable managed start on this host to resume."
      }
      rows.append(row)
      if rows.count == 16 {
        break
      }
    }
    return rows
  }

  func resumeOrigins(_ live: [SessionSummary]) -> [String: String] {
    var origins: [String: String] = [:]
    for row in live {
      let pane = URL(fileURLWithPath: directory.path).appending(path: row.id)
      if FileManager.default.fileExists(atPath: pane.appending(path: "resume.automatic").path) {
        origins[row.id] = "Resumed by rule"
      } else if FileManager.default.fileExists(atPath: pane.appending(path: "resume.tap").path) {
        origins[row.id] = "Resumed by tap"
      }
    }
    return origins
  }

  func recoveredRows(live: [SessionSummary], saved: [SessionSummary], origins: [String: String]) -> [SessionSummary] {
    let marked = live.map { row in
      var row = row
      if let origin = origins[row.id] {
        row.title = origin + " · " + row.title
      }
      return row
    }
    return marked + saved.filter { row in !live.contains { $0.id == row.id } }
  }
}
