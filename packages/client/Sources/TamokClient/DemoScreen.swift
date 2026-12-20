import Foundation
import TamokProtocol

/// Renders a demo session as an 80×24 VT screen in the style of the Claude Code and Codex TUIs, with
/// SGR colours, box drawing, and (deliberately) an OSC title and an OSC 8 link that `VTSanitizer`
/// must strip before display.
nonisolated enum DemoScreen {
  private static let esc = "\u{1B}"
  private static let width = DemoHost.columns
  private static let height = DemoHost.rows

  private struct Line {
    var text: String
    var visible: Int
  }

  /// `live` are the lines a working agent is printing right now, shown under the transcript.
  static func render(_ session: SessionSummary, transcript: [TranscriptEntry], live: [String] = []) -> String {
    let header = headerLines(session)
    let footer = footerLines(session)
    let room = max(0, height - header.count - footer.count)
    let liveLines = live.map { styled("2", "  " + String($0.prefix(width - 2))) }
    let body = Array((transcript.flatMap(entryLines) + liveLines).suffix(room))
    var lines = header + body
    while lines.count < height - footer.count {
      lines.append(Line(text: "", visible: 0))
    }
    lines += footer
    let title = "\(esc)]0;\(session.agent) · \(session.title)\u{07}"
    return title + lines.prefix(height).map(\.text).joined(separator: "\r\n")
  }

  // MARK: - Parts

  private static func sgr(_ codes: String, _ text: String) -> String {
    "\(esc)[\(codes)m\(text)\(esc)[0m"
  }

  private static func plain(_ text: String) -> Line {
    Line(text: text, visible: text.count)
  }

  private static func styled(_ codes: String, _ text: String) -> Line {
    Line(text: sgr(codes, text), visible: text.count)
  }

  private static func headerLines(_ session: SessionSummary) -> [Line] {
    let repo = (session.repoRoot ?? session.cwd ?? "~").split(separator: "/").last.map(String.init) ?? "~"
    let place = "~/dev/\(repo) · \(session.branch ?? "main")"
    if session.agent == "codex" {
      let text = sgr("1", ">_ OpenAI Codex") + " " + sgr("2", "(v0.169) · \(place)")
      return [Line(text: text, visible: 16 + place.count + 11), plain("")]
    }
    // An OSC 8 hyperlink around the product name: the sanitizer removes the link, keeps the text.
    let link = "\(esc)]8;;https://example.com/claude\(esc)\\Claude Code\(esc)]8;;\(esc)\\"
    let text = sgr("38;5;208", "✻") + " " + "\(esc)[1m" + link + "\(esc)[0m" + " " + sgr("2", "v2.1 · \(place)")
    return [Line(text: text, visible: 2 + 11 + 1 + 7 + place.count), plain("")]
  }

  private static func wrap(_ text: String, width: Int) -> [String] {
    var result: [String] = []
    for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
      var line = ""
      for word in paragraph.split(separator: " ") {
        if line.isEmpty {
          line = String(word.prefix(width))
        } else if line.count + 1 + word.count <= width {
          line += " " + word
        } else {
          result.append(line)
          line = String(word.prefix(width))
        }
      }
      result.append(line)
    }
    return result
  }

  private static func entryLines(_ entry: TranscriptEntry) -> [Line] {
    let wrapped = wrap(entry.text, width: width - 4)
    switch entry.role {
    case .user:
      return wrapped.prefix(2).enumerated().map { index, text in
        Line(text: sgr("2", index == 0 ? ">" : " ") + " " + sgr("37", text), visible: 2 + text.count)
      } + [plain("")]
    case .assistant:
      return wrapped.prefix(4).enumerated().map { index, text in
        Line(text: (index == 0 ? sgr("97", "●") : " ") + " " + text, visible: 2 + text.count)
      } + [plain("")]
    case .tool:
      let name = entry.toolName ?? "Tool"
      let first = wrapped.first ?? ""
      let rest = wrapped.dropFirst().prefix(2).map { "     " + $0 }
      return [Line(text: sgr("32", "●") + " " + sgr("1", name), visible: 2 + name.count)]
        + [Line(text: sgr("2", "  ⎿  " + first), visible: 5 + first.count)]
        + rest.map { styled("2", $0) } + [plain("")]
    case .system:
      return [styled("33", "! " + (wrapped.first ?? "")), plain("")]
    }
  }

  private static func box(_ rows: [Line], color: String) -> [Line] {
    let inner = width - 4
    let top = sgr(color, "╭" + String(repeating: "─", count: width - 2) + "╮")
    let bottom = sgr(color, "╰" + String(repeating: "─", count: width - 2) + "╯")
    let side = sgr(color, "│")
    let middle = rows.map { row in
      let pad = String(repeating: " ", count: max(0, inner - row.visible))
      return Line(text: side + " " + row.text + pad + " " + side, visible: width)
    }
    return [Line(text: top, visible: width)] + middle + [Line(text: bottom, visible: width)]
  }

  private static func footerLines(_ session: SessionSummary) -> [Line] {
    if let permission = session.pendingPermission {
      return permissionBox(permission)
    }
    var lines: [Line] = []
    if session.state == .working {
      lines.append(Line(
        text: sgr("38;5;208", "✻ Working…") + " " + sgr("2", "(esc to interrupt)"), visible: 29
      ))
    }
    lines += box([Line(text: sgr("2", ">") + " ", visible: 2)], color: "2")
    lines.append(styled("2", "  ? for shortcuts"))
    return lines
  }

  private static func permissionBox(_ permission: PermissionRequest) -> [Line] {
    var rows: [Line]
    if permission.kind == .question {
      rows = [styled("1;38;5;75", "Question"), plain("")]
      rows += wrap(permission.detail, width: width - 6).prefix(2).map(plain)
      rows.append(plain(""))
      for (index, choice) in permission.choices.enumerated() {
        let label = "\(index + 1). \(choice)"
        rows.append(index == 0 ? styled("36", "❯ " + label) : plain("  " + label))
      }
    } else {
      rows = [styled("1;38;5;75", "\(permission.tool) command"), plain("")]
      rows += wrap(permission.detail, width: width - 8).prefix(3).map { styled("1", "  " + $0) }
      rows.append(styled("2", "  " + permission.summary))
      rows.append(plain(""))
      rows.append(plain("Do you want to proceed?"))
      rows.append(styled("36", "❯ 1. Yes"))
      rows.append(plain("  2. Yes, and don't ask again for this command"))
      rows.append(plain("  3. No, and tell Claude what to do differently (esc)"))
    }
    return box(rows, color: "38;5;75")
  }
}
