import Foundation
import TamokProtocol

extension ZmxInstallation {
  var environment: [String: String] {
    ["ZMX_DIR": directory.path]
  }
}

extension ZmxSessionEntry {
  /// The socket with symlinks resolved: one socket listed by two CLIs, or kept from an earlier pass, counts once.
  var resolvedSocket: String {
    installation?.directory.resolvingSymlinksInPath().appending(component: name).path ?? name
  }
}

extension ZmxSource {
  func executable(for entry: ZmxSessionEntry) -> String {
    entry.installation?.executable ?? configuration.zmxPath
  }

  /// One discovery pass's `zmx ls` results.
  struct Listing {
    var entries: [ZmxSessionEntry] = []
    /// Installations whose list failed, timed out or exceeded its limit in this pass.
    var failed: [ZmxInstallation] = []
    /// Individual session sockets whose `zmx ls` line reported `err=…` in this pass.
    var erroredSockets: Set<String> = []
  }

  /// Lists each installation on its own, so one that fails costs only its own sessions. Throws when nothing could
  /// be listed. A name is unique only within its socket directory. Two CLIs can also list the same socket.
  func listedEntries() async throws -> Listing {
    let installs: [ZmxInstallation?] = configuration.installations.isEmpty ? [nil] : configuration.installations
    var listing = Listing()
    var seen: Set<String> = []
    for installation in installs {
      let path = installation?.executable ?? configuration.zmxPath
      do {
        let list = try await runner.run(CommandRequest(
          path, ["ls"], maxOutputBytes: 1024 * 1024, environment: installation?.environment ?? [:]
        ))
        guard list.status == 0, !list.truncated else { throw SourceError.commandFailed("Incomplete zmx list") }
        let parsed = ZmxParsers.listWithErrors(list.stdoutString)
        for name in parsed.erroredNames {
          let socket = installation?.directory.resolvingSymlinksInPath().appending(component: name).path ?? name
          listing.erroredSockets.insert(socket)
        }
        for var entry in parsed.entries where ZmxParsers.isAddressable(entry.name) {
          entry.installation = installation
          if seen.insert(entry.resolvedSocket).inserted {
            listing.entries.append(entry)
          }
        }
      } catch {
        DiscoveryCoverage.incomplete()
        guard let installation, installs.count > 1 else { throw error }
        listing.failed.append(installation)
      }
    }
    guard listing.failed.count < installs.count else { throw SourceError.commandFailed("No zmx list succeeded") }
    return listing
  }

  /// The sessions an installation whose list failed keeps from the last pass, without input, until it lists again,
  /// as the registry keeps a failing source's last list. Nothing typed can reach a process that was not listed.
  func keptRecords(_ listing: Listing, now: Date) -> [Record] {
    let listed = Set(listing.entries.map(\.resolvedSocket))
    return records.values
      .filter { !listed.contains($0.entry.resolvedSocket) }
      .filter { record in
        if record.entry.installation.map(listing.failed.contains) == true {
          return true
        }
        return listing.erroredSockets.contains(record.entry.resolvedSocket)
          && TerminalScanContinuity.isWithinGrace(
            since: record.degradedSince, now: now, window: configuration.graceWindow
          )
      }
      .sorted { $0.entry.socketKey < $1.entry.socketKey }
      .map { record in
        var kept = record
        kept.allowsInput = false
        if listing.erroredSockets.contains(record.entry.resolvedSocket) {
          kept.degradedSince = record.degradedSince ?? now
        }
        return kept
      }
  }

  /// Resolve only the generation the client selected. A legacy name cannot authorize a mutation.
  func record(for sessionID: String) async throws -> Record {
    let prefix = "\(id):"
    guard sessionID.hasPrefix(prefix) else { throw SourceError.unknownSession(sessionID) }
    let name = String(sessionID.dropFirst(prefix.count).prefix { $0 != "~" })
    if !records.values.contains(where: { $0.entry.name == name }) {
      _ = try await discover()
    }
    guard let record = records.values.first(where: { $0.sessionID == sessionID }) else {
      if records.values.contains(where: { $0.entry.name == name }) {
        throw SourceError.stalePrompt
      }
      throw SourceError.unknownSession(sessionID)
    }
    return record
  }

  /// Ask the exact CLI used for discovery for its ABI and resolved socket directory.
  func interactiveInstallation(_ expected: ZmxInstallation?) async throws -> ZmxInstallation {
    let path = expected?.executable ?? configuration.zmxPath
    let request = CommandRequest(path, ["version"], timeout: .seconds(2), maxOutputBytes: 4096)
    let result = try await runner.run(request)
    guard result.status == 0, !result.truncated,
          let installation = ZmxInstallation(executable: path, versionOutput: result.stdoutString),
          expected == nil || expected == installation
    else { throw SourceError.notSupported }
    return installation
  }
}
