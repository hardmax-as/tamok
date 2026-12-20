import Foundation
import TamokProtocol

/// The real title and body of an alert (TAM-30), before they are sealed for each device:
/// - title: "<agent> needs you · <repo>" (the repo is the last path component of the main repo root, else
///   of the working directory, else the session title);
/// - body: the open permission prompt as "<tool>: <command>" (or the question text), else the agent's
///   last assistant message (`SessionSummary.preview`), else "on <host>".
///
/// Session text is untrusted terminal output: escape sequences and control characters are removed,
/// whitespace collapsed, and both parts capped. It is only ever sealed, never logged.
enum PushPreviewText {
  static let maxBodyCharacters = 180
  static let maxProjectCharacters = 40

  static func content(kind: PushPayload.Kind, session: SessionSummary, hostName: String) -> PushPreviewContent {
    let agent = PushPayload.agentDisplayName(session.agent)
    let what = switch kind {
    case .needsYou: "\(agent) needs you"
    case .failed: "\(agent) failed"
    case .done: "\(agent) is done"
    }
    let project = projectName(session)
    let title = project.isEmpty ? what : "\(what) · \(project)"
    var body = clean(bodyText(kind: kind, session: session), limit: maxBodyCharacters)
    if body.isEmpty {
      body = "on \(clean(hostName, limit: 64))"
    }
    return PushPreviewContent(title: title, body: body).capped
  }

  private static func bodyText(kind: PushPayload.Kind, session: SessionSummary) -> String {
    if kind == .needsYou, let prompt = session.pendingPermission {
      let detail = prompt.detail.isEmpty ? prompt.summary : prompt.detail
      switch prompt.kind {
      case .toolUse:
        return "\(clean(prompt.tool, limit: 40)): \(detail)"
      case .question:
        return detail
      }
    }
    return session.preview ?? ""
  }

  private static func projectName(_ session: SessionSummary) -> String {
    let path = [session.repoRoot, session.cwd].compactMap(\.self).first { !$0.isEmpty }
    let name = path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? session.title
    return clean(name == "/" ? session.title : name, limit: maxProjectCharacters)
  }

  /// Removes ANSI/VT escape sequences (CSI, OSC and two-byte escapes) and control characters, collapses
  /// whitespace to single spaces and caps the result at `limit` characters.
  static func clean(_ text: String, limit: Int) -> String {
    // Bound the work for a huge input before scanning it.
    let input = text.unicodeScalars.prefix(limit * 8)
    var output = String.UnicodeScalarView()
    var index = input.startIndex
    var lastWasSpace = true
    func appendSpace() {
      if !lastWasSpace {
        output.append(" ")
        lastWasSpace = true
      }
    }
    while index < input.endIndex {
      let scalar = input[index]
      index = input.index(after: index)
      if scalar == "\u{1B}" {
        let skipped = skipEscape(in: input, from: index)
        if skipped.insertsSpace {
          appendSpace()
        }
        index = skipped.next
        continue
      }
      switch scalar.properties.generalCategory {
      case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator:
        appendSpace()
      case .format where scalar != "\u{200D}":
        continue
      default:
        output.append(scalar)
        lastWasSpace = false
      }
    }
    let collapsed = String(output).trimmingCharacters(in: .whitespaces)
    return WireLimits.truncate(collapsed, to: limit)
  }

  /// Skips the rest of an escape sequence that started with ESC at `start - 1`.
  private static func skipEscape(
    in input: Substring.UnicodeScalarView,
    from start: Substring.UnicodeScalarView.Index
  ) -> (next: Substring.UnicodeScalarView.Index, insertsSpace: Bool) {
    guard start < input.endIndex else { return (start, false) }
    var index = input.index(after: start)
    switch input[start] {
    case "[":
      // CSI: parameters and intermediates, then one final byte in 0x40...0x7E.
      var digitsOnly = true
      while index < input.endIndex {
        let value = input[index].value
        index = input.index(after: index)
        if (0x40 ... 0x7E).contains(value) {
          return (index, value == 0x43 && digitsOnly)
        }
        if !(0x30 ... 0x39).contains(value) {
          digitsOnly = false
        }
      }
    case "]", "P", "_", "^":
      // OSC/DCS/APC/PM: up to BEL or ST (ESC \).
      while index < input.endIndex {
        let scalar = input[index]
        index = input.index(after: index)
        if scalar == "\u{07}" {
          break
        }
        if scalar == "\u{1B}", index < input.endIndex, input[index] == "\\" {
          index = input.index(after: index)
          break
        }
      }
    default:
      break
    }
    return (index, false)
  }
}
