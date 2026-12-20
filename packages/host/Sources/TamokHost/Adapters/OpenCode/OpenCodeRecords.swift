import Foundation
import TamokProtocol

enum OpenCodeRecords {
  struct Cursor: Decodable { let next: String? }

  struct Page<Item: Decodable>: Decodable {
    let data: [Item]
    let cursor: Cursor?
  }

  struct Time: Decodable {
    let created: Int64
    let updated: Int64
    let busy: Int64?
    let idle: Int64?
  }

  struct Location: Decodable {
    let directory: String
  }

  struct Model: Decodable {
    let providerID: String
    let id: String
  }

  struct Session: Decodable {
    let location: Location

    let id: String
    let title: String?
    let model: Model?
    let time: Time
    let outcome: String?

    var state: SessionState {
      if let busy = time.busy, time.idle.map({ busy > $0 }) ?? true {
        return .working
      }
      switch outcome {
      case "succeeded": return .done
      case "failed": return .failed
      case "interrupted", nil: return .idle
      default: return .unknown
      }
    }

    var updatedDate: Date {
      date(max(time.updated, time.busy ?? 0, time.idle ?? 0))
    }

    func summary(
      state: SessionState,
      credentials: OpenCodeCredentials?,
      capabilities: SessionCapabilities = [.readTranscript],
      pendingPermission: PermissionRequest? = nil
    ) -> SessionSummary {
      var row = SessionSummary(
        id: id, title: title.map { clean($0, limit: 160, credentials: credentials, singleLine: true) } ?? "OpenCode",
        agent: "opencode", agentSessionID: id, source: "opencode", cwd: nil,
        state: state, statusSource: .programStatus, updatedAt: updatedDate, capabilities: capabilities,
        pendingPermission: pendingPermission
      )
      if let model {
        row.model = SessionModel(name: clean(model.providerID + "/" + model.id, limit: 128, credentials: credentials))
      }
      return row
    }
  }

  struct Pending: Decodable, Equatable, Sendable {
    let id: String
    let sessionID: String
    let action: String?
    let resources: [String]?
    let title: String?
    let prompt: String?
    let options: [String]?

    var fingerprint: PermissionFingerprint {
      PermissionFingerprint(action: action ?? "", resources: resources ?? [])
    }

    var formFingerprint: FormFingerprint {
      FormFingerprint(prompt: prompt ?? title ?? "", options: options ?? [])
    }

    func permissionRequest(credentials: OpenCodeCredentials?, askedAt: Date) -> PermissionRequest? {
      guard validID(id, prefix: "per"), credentials?.containsSecret(id) != true else { return nil }
      let rawTool = action.flatMap { $0.isEmpty ? nil : $0 } ?? "permission"
      let tool = OpenCodeRecords.clean(rawTool, limit: 64, credentials: credentials, singleLine: true)
      let joined = (resources ?? []).joined(separator: "\n")
      let rawSummary = joined.isEmpty ? tool : "\(tool): \(joined)"
      let summary = OpenCodeRecords.clean(
        rawSummary,
        limit: WireLimits.maxPreviewCharacters,
        credentials: credentials,
        singleLine: true
      )
      let detail = OpenCodeRecords.clean(
        joined.isEmpty ? tool : joined,
        limit: WireLimits.maxTextCharacters,
        credentials: credentials
      )
      let complete = action?.isEmpty == false && resources != nil && joined.utf8.count <= WireLimits.maxTextCharacters
      return PermissionRequest(
        id: id,
        kind: .toolUse,
        tool: tool,
        summary: summary,
        detail: detail,
        choices: [],
        evidenceComplete: complete,
        askedAt: askedAt
      )
    }

    func formRequest(credentials: OpenCodeCredentials?, askedAt: Date) -> PermissionRequest? {
      guard OpenCodeRecords.validFormID(id), credentials?.containsSecret(id) != true else { return nil }
      let rawTitle = (title?.isEmpty == false ? title : nil) ?? "Question"
      let rawPrompt = (prompt?.isEmpty == false ? prompt : nil) ?? rawTitle
      let summary = OpenCodeRecords.clean(
        rawPrompt,
        limit: WireLimits.maxPreviewCharacters,
        credentials: credentials,
        singleLine: true
      )
      let detail = OpenCodeRecords.clean(rawPrompt, limit: WireLimits.maxTextCharacters, credentials: credentials)
      let choices: [String] = (options ?? []).prefix(8).map { label in
        OpenCodeRecords.clean(label, limit: 120, credentials: credentials, singleLine: true)
      }
      return PermissionRequest(
        id: id,
        kind: .question,
        tool: OpenCodeRecords.clean(rawTitle, limit: 64, credentials: credentials, singleLine: true),
        summary: summary,
        detail: detail,
        choices: choices,
        evidenceComplete: true,
        askedAt: askedAt
      )
    }
  }

  static func validFormID(_ id: String) -> Bool {
    validID(id, prefix: "frm") || validID(id, prefix: "form")
  }

  struct PermissionFingerprint: Equatable, Sendable {
    let action: String
    let resources: [String]
  }

  struct FormFingerprint: Equatable, Sendable {
    let prompt: String
    let options: [String]
  }

  struct SinglePermission: Decodable {
    let data: Pending
  }

  struct PendingList: Decodable {
    let location: Location
    let data: [Pending]
  }

  struct Stamp: Decodable { let created: Int64 }

  struct Part: Decodable {
    let type: String
    let text: String?
    let name: String?

    func display() throws -> (TranscriptEntry.Role, String)? {
      switch type {
      case "text":
        guard let text else { throw URLError(.cannotParseResponse) }
        return (.assistant, text)
      case "tool":
        guard let name else { throw URLError(.cannotParseResponse) }
        return (.tool, name)
      default: return nil
      }
    }
  }

  struct Message: Decodable {
    let id: String
    let type: String
    let time: Stamp
    let text: String?
    let content: [Part]?

    func entries(credentials: OpenCodeCredentials?) throws -> [TranscriptEntry] {
      func entry(_ role: TranscriptEntry.Role, _ value: String, suffix: String = "") -> TranscriptEntry {
        TranscriptEntry(
          id: id + suffix,
          role: role,
          text: clean(value, limit: WireLimits.maxTextCharacters, credentials: credentials),
          timestamp: date(time.created)
        )
      }
      guard validID(id, prefix: "msg") else { throw URLError(.cannotParseResponse) }
      guard credentials?.containsSecret(id) != true else { return [] }
      switch type {
      case "user", "system":
        guard let text else { throw URLError(.cannotParseResponse) }
        return [entry(type == "user" ? .user : .system, text)]
      case "assistant":
        guard let content else { throw URLError(.cannotParseResponse) }
        return try content.enumerated().compactMap { index, part in
          try part.display().map { entry($0.0, $0.1, suffix: "#\(index)") }
        }
      default: return []
      }
    }
  }

  static func validID(_ value: String, prefix: String) -> Bool {
    value.hasPrefix(prefix) && value.utf8.count <= 128 && value.utf8.allSatisfy {
      (65 ... 90).contains($0) || (97 ... 122).contains($0) || (48 ... 57).contains($0) || $0 == 45 || $0 == 95
    }
  }

  private static func date(_ ms: Int64) -> Date {
    Date(timeIntervalSince1970: Double(ms) / 1000)
  }

  private static func clean(
    _ text: String, limit: Int, credentials: OpenCodeCredentials?, singleLine: Bool = false
  ) -> String {
    let safe = credentials?.redact(text) ?? text
    let scalars = safe.unicodeScalars.filter {
      $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0)
    }
    let visible = String(String.UnicodeScalarView(scalars))
    let normalized = singleLine ? visible.split(whereSeparator: \.isWhitespace).joined(separator: " ") : visible
    let redacted = credentials?.redact(normalized) ?? normalized
    let bounded = String(redacted.unicodeScalars.prefix(limit))
    return bounded + (bounded.utf8.count < redacted.utf8.count ? "…" : "")
  }
}
