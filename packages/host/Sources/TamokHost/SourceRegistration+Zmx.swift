import Foundation
import TamokProtocol

/// One installation a zmx probe found, and whether its last complete list had sessions.
struct ZmxProbeResult: Equatable, Sendable {
  let installation: ZmxInstallation
  let hasSessions: Bool
}

extension SourceRegistration {
  static func zmxProbe(
    _ context: TerminalProbeContext, candidates: [String] = ZmxInstallation.candidates()
  ) -> SourceProbe {
    let selected = SharedValue<[ZmxProbeResult]>([])
    // The installations of the source the detector registered; empty while it has none.
    let registered = SharedValue<[ZmxInstallation]>([])
    let hint = "Install zmx \(ZmxInstallation.supportedVersions) and open a session for Tamok to list."
    return SourceProbe(
      id: "zmx",
      check: {
        let (found, unsupported) = await probeZmx(context, candidates: candidates, previous: selected.value)
        selected.set(found)
        guard found.contains(where: \.hasSessions) else {
          registered.set([])
          return unsupported ? .needsSetup(hint) : .inactive
        }
        // A source lists the installations it was made with. Another set means making it again, so this pass
        // reports inactive and the next one registers the new set.
        let installs = found.map(\.installation)
        let before = registered.value
        guard before.isEmpty || before == installs else {
          registered.set([])
          return .inactive
        }
        registered.set(installs)
        return .active
      },
      isInstalled: { candidates.contains(where: FileManager.default.isExecutableFile(atPath:)) },
      hint: hint,
      make: {
        let installs = selected.value.map(\.installation)
        var config = ZmxSource.Configuration(
          zmxPath: installs.first?.executable ?? ZmxInstallation.bundled,
          enterDelay: .milliseconds(150)
        )
        config.installations = installs
        return ZmxSource(
          configuration: config, runner: context.runner, claude: context.claude,
          codex: context.codex, gemini: context.gemini, worktrees: context.worktrees
        )
      }
    )
  }

  /// Every supported installation that answered, in the candidates' order, including one with no sessions, so a
  /// session ending or starting in one installation leaves the set alone. An installation whose `version` or `ls`
  /// fails, times out or is cut keeps its result from the previous pass. One slow installation then never changes
  /// the set, which would take the other installation's sessions offline until the source is made again.
  private static func probeZmx(
    _ context: TerminalProbeContext, candidates: [String], previous: [ZmxProbeResult]
  ) async -> (found: [ZmxProbeResult], unsupported: Bool) {
    var found: [ZmxProbeResult] = []
    var unsupported = false
    // Two CLIs that share an ABI and socket directory list the same daemons: the first one with sessions lists them.
    func index(of new: ZmxInstallation) -> Int? {
      found.firstIndex { $0.installation.abi == new.abi && $0.installation.directory == new.directory }
    }
    func add(_ result: ZmxProbeResult) {
      guard let index = index(of: result.installation) else { return found.append(result) }
      if result.hasSessions, !found[index].hasSessions {
        found[index] = result
      }
    }
    guard candidates.contains(where: FileManager.default.isExecutableFile(atPath:)) else { return ([], false) }
    for path in candidates {
      let kept = previous.first { $0.installation.executable == path }
      guard FileManager.default.isExecutableFile(atPath: path) else {
        kept.map(add)
        continue
      }
      let version = CommandRequest(path, ["version"], timeout: .seconds(2), maxOutputBytes: 4096)
      guard let result = try? await context.runner.run(version), result.status == 0, !result.truncated else {
        kept.map(add)
        continue
      }
      guard let installation = ZmxInstallation(executable: path, versionOutput: result.stdoutString) else {
        unsupported = true
        continue
      }
      if let index = index(of: installation), found[index].hasSessions {
        continue
      }
      let list = CommandRequest(
        path, ["ls"], timeout: .seconds(3), maxOutputBytes: 1024 * 1024, environment: installation.environment
      )
      guard let sessions = try? await context.runner.run(list), sessions.status == 0, !sessions.truncated else {
        // A changed version or socket directory is a different installation: its old result no longer applies.
        if let kept, kept.installation == installation {
          add(kept)
        }
        continue
      }
      add(ZmxProbeResult(installation: installation, hasSessions: !ZmxParsers.list(sessions.stdoutString).isEmpty))
    }
    return (found, unsupported)
  }
}
