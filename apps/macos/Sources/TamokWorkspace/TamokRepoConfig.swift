import CryptoKit
import Foundation
import Observation

/// Repository-level `tamok.json` (or `.tamok/config.json`) lifecycle and script configuration.
/// Treated strictly as untrusted input: scripts never run until the user explicitly approves the
/// file's exact SHA-256 content hash for that repository.
nonisolated struct TamokRepoConfig: Codable, Equatable, Sendable {
  var setup: String?
  var run: String?
  var archive: String?
  var copyIgnored: [String]?
  var scripts: [String: String]?

  static let maxFileBytes = 64 * 1024
  static let candidateRelativePaths = ["tamok.json", ".tamok/config.json"]

  var namedScripts: [(name: String, command: String)] {
    (scripts ?? [:])
      .compactMap { key, value -> (String, String)? in
        let cleanName = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCmd = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanCmd.isEmpty else { return nil }
        return (cleanName, cleanCmd)
      }
      .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
  }

  var hasAnyRunnableScript: Bool {
    cleaned(setup) != nil || cleaned(run) != nil || cleaned(archive) != nil || !namedScripts.isEmpty
  }

  func cleaned(_ raw: String?) -> String? {
    guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    return value
  }
}

/// Verified snapshot of a repository's `tamok.json` on disk with its SHA-256 fingerprint.
nonisolated struct LoadedTamokRepoConfig: Equatable, Sendable {
  let repoRoot: String
  let filePath: String
  let sha256: String
  let config: TamokRepoConfig

  var shortFingerprint: String {
    String(sha256.prefix(12))
  }

  /// Reads and decodes `<repoRoot>/tamok.json` (or `.tamok/config.json`) with a 64 KiB cap and
  /// no symlink traversal outside the repo root.
  static func load(repoRoot: String) -> LoadedTamokRepoConfig? {
    let canonicalRoot = LocalRepositories.resolvedPath(repoRoot)
    let fileManager = FileManager.default
    for relative in TamokRepoConfig.candidateRelativePaths {
      let candidate = URL(filePath: canonicalRoot).appending(path: relative).path
      var info = stat()
      guard lstat(candidate, &info) == 0,
            (info.st_mode & S_IFMT) == S_IFREG,
            info.st_size > 0,
            info.st_size <= TamokRepoConfig.maxFileBytes
      else { continue }
      guard let data = fileManager.contents(atPath: candidate),
            data.count <= TamokRepoConfig.maxFileBytes,
            let decoded = try? JSONDecoder().decode(TamokRepoConfig.self, from: data)
      else { return nil }
      let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
      return LoadedTamokRepoConfig(
        repoRoot: canonicalRoot,
        filePath: candidate,
        sha256: digest,
        config: decoded
      )
    }
    return nil
  }
}

/// Persists explicit user trust approvals for repository `tamok.json` files keyed by canonical
/// repository root and bound strictly to the approved SHA-256 digest.
@MainActor
@Observable
final class TamokRepoTrustStore {
  static let storageKey = "workspace.tamokRepoConfig.trustedHashes"

  private let defaults: UserDefaults
  private(set) var approvedHashes: [String: String]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    approvedHashes = defaults.dictionary(forKey: Self.storageKey) as? [String: String] ?? [:]
  }

  func isTrusted(_ loaded: LoadedTamokRepoConfig) -> Bool {
    let key = LocalRepositories.resolvedPath(loaded.repoRoot)
    return approvedHashes[key] == loaded.sha256
  }

  func approve(_ loaded: LoadedTamokRepoConfig) {
    let key = LocalRepositories.resolvedPath(loaded.repoRoot)
    approvedHashes[key] = loaded.sha256
    defaults.set(approvedHashes, forKey: Self.storageKey)
  }

  func revoke(repoRoot: String) {
    let key = LocalRepositories.resolvedPath(repoRoot)
    guard approvedHashes.removeValue(forKey: key) != nil else { return }
    defaults.set(approvedHashes, forKey: Self.storageKey)
  }
}
