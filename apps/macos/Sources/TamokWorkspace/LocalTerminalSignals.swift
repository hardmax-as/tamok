import Foundation
import Observation
import SwiftTerm
import SwiftUI
import SystemConfiguration
import TamokProtocol

/// Live state belongs to one viewer. Only the validated directory leaves it as terminal-supplied text.
@Observable
final class LocalTerminalSignals {
  private(set) var directory: String?
  private(set) var progress: Terminal.ProgressReport?
  private var program: SessionState?
  private var attention = false
  @ObservationIgnored private var lastAttention: ContinuousClock.Instant?

  var state: SessionState? {
    if case .needsYou = program {
      return program
    }
    if attention {
      return .needsYou(reason: .input)
    }
    if let program {
      return program
    }
    switch progress?.state {
    case .set, .indeterminate: return .working
    case .error: return .failed
    case .pause: return .needsYou(reason: .input)
    default: return nil
    }
  }

  func requestAttention(at now: ContinuousClock.Instant = .now) {
    // Match the host's per-session push cooldown. A bell and a notification share it.
    if let lastAttention, now - lastAttention < .seconds(600) {
      return
    }
    lastAttention = now
    if !attention {
      attention = true
    }
  }

  func acknowledge() {
    if attention {
      attention = false
    }
  }

  func update(progress report: Terminal.ProgressReport) {
    let next = report.state == .remove ? nil : report
    if progress != next {
      progress = next
    }
  }

  func update(records: [TerminalProgramStatus]) {
    // SwiftTerm supplies oldest first. As on the host, the newest equally urgent record wins.
    var urgency = -1
    var next: SessionState?
    for record in records {
      guard let reported = ProgramStatusState(rawValue: record.state.rawValue), reported.urgency >= urgency
      else { continue }
      urgency = reported.urgency
      next = reported.sessionState(kind: record.kind.flatMap { ProgramStatusState.Kind(rawValue: $0.rawValue) })
    }
    if next != program {
      program = next
      acknowledge()
    }
  }

  func update(directory raw: String?) {
    let next = raw.flatMap(Self.localDirectory)
    if directory != next {
      directory = next
    }
  }

  /// The kernel hostname and the Bonjour `.local` name, the names a shell puts in its `file://` reports. Read from
  /// the kernel and configd, never through reverse DNS, which can hold the main thread for half a minute (TAM-207).
  static func machineNames() -> [String] {
    var buffer = [CChar](repeating: 0, count: 256)
    let kernel = if gethostname(&buffer, buffer.count) == 0 {
      String(bytes: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), encoding: .utf8) ?? ""
    } else {
      ""
    }
    let bonjour = (SCDynamicStoreCopyLocalHostName(nil) as String?).map { $0 + ".local" } ?? ""
    return [kernel, bonjour].filter { !$0.isEmpty }
  }

  private static func localDirectory(_ raw: String) -> String? {
    guard raw.utf8.count <= 4096, raw.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
          let url = URLComponents(string: raw), url.scheme?.lowercased() == "file",
          url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil
    else { return nil }
    let host = (url.host ?? "").lowercased()
    let machines = machineNames().map { $0.lowercased() }
    guard ["", "localhost"].contains(host) || machines.contains(host)
      || machines.contains(where: { String($0.prefix { $0 != "." }) == host }) else { return nil }
    let path = url.path
    guard path.hasPrefix("/"), !path.hasPrefix("//"),
          path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    else { return nil }
    return path
  }
}

struct LocalSignalBadge: View {
  let signals: LocalTerminalSignals

  var body: some View {
    HStack(spacing: 3) {
      if let state = signals.state, state != .unknown {
        TabStatusMark(state: state)
          .accessibilityLabel(Text(verbatim: TabStatusMark.label(for: state)))
      }
      if let report = signals.progress {
        if let percent = report.progress {
          Text(verbatim: "\(percent)%").monospacedDigit()
            .accessibilityLabel(Text(verbatim: "\(percent) percent"))
        } else {
          Image(systemName: "ellipsis").accessibilityLabel("Progress")
        }
      }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .accessibilityElement(children: .combine)
  }
}

extension LocalWorkspace {
  func workingDirectory(for shell: LocalShell) -> String {
    attachment(for: shell.id)?.signals.directory ?? shell.folder
  }
}
