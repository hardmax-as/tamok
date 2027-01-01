import Foundation
import TamokProtocol

extension ClaudeParsers {
  /// Main conversation only. Reports the recorded `effort`; does not infer it from `perTurnEffort`.
  static func sessionModel(_ data: Data) -> SessionModel? {
    modelRecord(data)?.model
  }

  /// The line's byte range lets discovery re-read the observation after it leaves the tail.
  static func modelRecord(_ data: Data) -> (model: SessionModel, bytes: Range<Int>)? {
    for bytes in data.split(separator: UInt8(ascii: "\n")).reversed() {
      guard bytes.count <= 2 * 1024 * 1024, let line = JSONLines.object(bytes),
            line["type"] as? String == "assistant", line["isSidechain"] as? Bool != true,
            line["isMeta"] as? Bool != true, line["isApiErrorMessage"] as? Bool != true,
            let message = line["message"] as? [String: Any],
            let name = modelIdentifier(message["model"]) else { continue }
      let model = SessionModel(
        name: name,
        effort: recordedEffort(line["effort"], agent: "claude"),
        observedAt: ISODate.parse(line["timestamp"])
      )
      return (model, bytes.startIndex ..< bytes.endIndex)
    }
    return nil
  }
}

extension CodexParsers {
  static func sessionModel(_ data: Data) -> SessionModel? {
    for line in JSONLines.objects(data).reversed() {
      guard ["turn_context", "session_meta"].contains(line["type"] as? String ?? ""),
            let payload = line["payload"] as? [String: Any],
            let name = modelIdentifier(payload["model"]) else { continue }
      let settings = (payload["collaboration_mode"] as? [String: Any])?["settings"] as? [String: Any]
      let nested = settings?["model"] as? String == name ? settings?["reasoning_effort"] : nil
      return SessionModel(
        name: name,
        effort: recordedEffort(payload["effort"] ?? nested, agent: "codex"),
        observedAt: ISODate.parse(line["timestamp"])
      )
    }
    return nil
  }
}

private func recordedEffort(_ value: Any?, agent: String) -> String? {
  guard let effort = value as? String, ModelChange.efforts(for: agent).contains(effort) else { return nil }
  return effort
}

private func modelIdentifier(_ value: Any?) -> String? {
  guard let value = value as? String, ModelChange.validName(value) else { return nil }
  return value
}

/// Exact CLI screen notices for model and effort switches. Wrapped or unfamiliar lines fail closed.
enum ModelScreen {
  private static let rejectedModelTokens: Set<String> = ["default", "unknown", "none", "error", "failed"]
  private static let bulletPrefixes = ["• ", "● ", "⎿ ", "└ ", "⏺ ", "✓ "]

  static func confirmations(_ vt: String, agent: String = "codex") -> [SessionModel] {
    guard vt.utf8.count <= WireLimits.maxScreenBytes else { return [] }
    let text = vt.replacingOccurrences(of: #"\x1B\[[0-9;]*m"#, with: "", options: .regularExpression)
    return text.split(separator: "\n").compactMap { raw in
      let line = stripBullet(raw.trimmingCharacters(in: .whitespacesAndNewlines))
      switch agent {
      case "codex": return parseCodex(line)
      case "claude": return parseClaude(line)
      case "gemini": return parseGemini(line)
      default: return nil
      }
    }
  }

  private static func stripBullet(_ value: String) -> String {
    var line = value
    for prefix in bulletPrefixes where line.hasPrefix(prefix) {
      line = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
      break
    }
    return line
  }

  private static func parseCodex(_ line: String) -> SessionModel? {
    let prefix = "Model changed to "
    let suffix = " for this session only"
    guard line.hasPrefix(prefix), line.hasSuffix(suffix) else { return nil }
    let fields = line.dropFirst(prefix.count).dropLast(suffix.count).split(separator: " ").map(String.init)
    guard let name = fields.first, ModelChange.validName(name), fields.count <= 2 else { return nil }
    let effort = fields.count == 2 && ModelChange.efforts(for: "codex").contains(fields[1]) ? fields[1] : nil
    guard fields.count == 1 || effort != nil || fields[1] == "default" else { return nil }
    return SessionModel(name: name, effort: effort)
  }

  private static func parseClaude(_ line: String) -> SessionModel? {
    for prefix in ["Set effort level to ", "Effort set to "] where line.hasPrefix(prefix) {
      let raw = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
      guard let first = raw.split(whereSeparator: \.isWhitespace).first else { return nil }
      let level = first.trimmingCharacters(in: CharacterSet(charactersIn: ".,)")).lowercased()
      guard ModelChange.efforts(for: "claude").contains(level) else { return nil }
      return SessionModel(name: nil, effort: level)
    }
    for prefix in ["Set model to ", "Model set to ", "Kept model as "] where line.hasPrefix(prefix) {
      let raw = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
      guard let name = parseClaudeModelTarget(raw) else { return nil }
      return SessionModel(name: name, effort: nil)
    }
    return nil
  }

  private static func parseClaudeModelTarget(_ raw: String) -> String? {
    var trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    // Claude Code 2.1.358: "Set model to Haiku 5.5 and saved as your default for new sessions".
    for suffix in [" for this session only", " for this session", " and saved as your default for new sessions"]
      where trimmed.hasSuffix(suffix)
    {
      trimmed = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
    }
    if let open = trimmed.lastIndex(of: "("), let close = trimmed.lastIndex(of: ")"),
       open < close, trimmed.index(after: close) == trimmed.endIndex
    {
      let inner = String(trimmed[trimmed.index(after: open) ..< close]).trimmingCharacters(in: .whitespaces)
      if ModelChange.validName(inner), !rejectedModelTokens.contains(inner.lowercased()) {
        return inner
      }
    }
    if !trimmed.contains(where: \.isWhitespace),
       ModelChange.validName(trimmed), !rejectedModelTokens.contains(trimmed.lowercased())
    {
      return trimmed
    }
    if let match = trimmed.wholeMatch(of: /(?i)(opus|sonnet|haiku)(?:\s+([0-9]+)\.([0-9]{1,2}))?/) {
      let family = String(match.1).lowercased()
      if let major = match.2, let minor = match.3 {
        return "claude-\(family)-\(major)-\(minor)"
      }
      return family
    }
    return nil
  }

  private static func parseGemini(_ line: String) -> SessionModel? {
    if line.hasPrefix("Effort set to ") {
      let raw = String(line.dropFirst("Effort set to ".count)).trimmingCharacters(in: .whitespaces)
      guard let first = raw.split(whereSeparator: \.isWhitespace).first else { return nil }
      let level = first.trimmingCharacters(in: CharacterSet(charactersIn: ".,)")).lowercased()
      guard ModelChange.efforts(for: "gemini").contains(level) else { return nil }
      return SessionModel(name: nil, effort: level)
    }
    for prefix in ["Model set to ", "Model already set to "] where line.hasPrefix(prefix) {
      var raw = String(line.dropFirst(prefix.count))
      if let separator = raw.firstIndex(where: { $0 == ":" || $0 == ";" }) {
        raw = String(raw[..<separator])
      }
      let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
      return parseGeminiModelTarget(trimmed)
    }
    return nil
  }

  private static func parseGeminiModelTarget(_ trimmed: String) -> SessionModel? {
    guard !trimmed.isEmpty else { return nil }
    if !trimmed.contains(where: \.isWhitespace),
       ModelChange.validStrictName(trimmed), !rejectedModelTokens.contains(trimmed.lowercased())
    {
      let split = GeminiParsers.splitModelSlug(trimmed)
      return SessionModel(name: split.name, effort: split.effort)
    }
    if let match = trimmed.wholeMatch(of: /Gemini ([0-9.]+) ([A-Za-z0-9-]+)(?: \(([A-Za-z]+)\))?/) {
      let name = "gemini-\(match.1)-\(match.2.lowercased())"
      let effort = match.3.map { $0.lowercased() }
      guard ModelChange.validStrictName(name),
            effort == nil || ModelChange.efforts(for: "gemini").contains(effort ?? "")
      else { return nil }
      return SessionModel(name: name, effort: effort)
    }
    switch trimmed {
    case "Orchestrator (Neon)":
      return SessionModel(name: "gemini-pro-orchestrator-neon")
    case "Orchestrator (Carbon)":
      return SessionModel(name: "gemini-pro-orchestrator")
    case "Orchestrator (Argon)":
      return SessionModel(name: "gemini-pro-orchestrator-argon")
    default:
      break
    }
    if let match = trimmed.wholeMatch(of: /Claude (Opus|Sonnet|Haiku) ([0-9]+)\.([0-9]{1,2})(?: \(([A-Za-z]+)\))?/) {
      let name = "claude-\(match.1.lowercased())-\(match.2)-\(match.3)"
      let effort = match.4.map { $0.lowercased() }
      guard effort == nil || ModelChange.efforts(for: "gemini").contains(effort ?? "") else { return nil }
      return SessionModel(name: name, effort: effort)
    }
    return nil
  }
}
