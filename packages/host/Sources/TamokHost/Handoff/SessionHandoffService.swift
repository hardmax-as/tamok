import Foundation
import TamokProtocol

/// Coordinates host-side cross-host session handoff exports and imports.
public struct SessionHandoffService: Sendable {
  public let exporter: HandoffExporter
  public let importer: HandoffImporter

  public static func makeDefault(
    registry: SessionRegistry,
    changes: ChangesService,
    repos: RepoCatalogSource?,
    audit: AuditLog,
    runner: any CommandRunner = ProcessCommandRunner(),
    git: String? = nil,
    hostEnvironment: [String: String] = ProcessInfo.processInfo.environment
  ) -> SessionHandoffService {
    let loadCatalog: @Sendable () async -> RepoCatalog? = {
      guard let repos else { return nil }
      if let latest = await repos.latest {
        return latest.catalog
      }
      await repos.poll()
      return await repos.latest?.catalog
    }
    let allowedRepos: @Sendable () async -> [String] = {
      guard let catalog = await loadCatalog() else { return [] }
      return catalog.repos.filter { $0.kind == .git }.map(\.id)
    }
    let allowedWorktrees: @Sendable () async -> [String] = {
      guard let catalog = await loadCatalog() else { return [] }
      var roots: [String] = []
      for repo in catalog.repos where repo.kind == .git {
        roots.append(repo.id)
        for worktree in repo.worktrees ?? [] {
          roots.append(worktree.path)
        }
      }
      return roots
    }
    let resolveSession: @Sendable (String) async -> String? = { sessionId in
      guard let session = await registry.session(sessionId) else { return nil }
      return await changes.worktreeRoot(for: session)
    }
    let exporter = HandoffExporter(
      runner: runner,
      git: git,
      hostEnvironment: hostEnvironment,
      resolveSessionWorktree: resolveSession,
      allowedRoots: allowedWorktrees,
      audit: audit
    )
    let importer = HandoffImporter(
      runner: runner,
      git: git,
      hostEnvironment: hostEnvironment,
      allowedRepoRoots: allowedRepos,
      audit: audit
    )
    return SessionHandoffService(exporter: exporter, importer: importer, onImportSuccess: {
      await repos?.poll()
    })
  }

  private let onImportSuccess: (@Sendable () async -> Void)?

  public init(
    exporter: HandoffExporter,
    importer: HandoffImporter,
    onImportSuccess: (@Sendable () async -> Void)? = nil
  ) {
    self.exporter = exporter
    self.importer = importer
    self.onImportSuccess = onImportSuccess
  }

  public func export(_ request: HandoffExportRequest, deviceId: String) async throws -> HandoffExportResponse {
    try await exporter.export(request, deviceId: deviceId)
  }

  public func importHandoff(_ request: HandoffImportRequest, deviceId: String) async throws -> HandoffImportResponse {
    let response = try await importer.importHandoff(request, deviceId: deviceId)
    await onImportSuccess?()
    return response
  }
}
