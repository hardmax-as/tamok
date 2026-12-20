import Foundation
import TamokProtocol

/// One immutable review for the lifetime of one blocked agent invocation.
struct HookApproval {
  var request: PermissionRequest
  var evidence: Data?

  init(hook: ClaudePermissionHook, agent: AgentKind, payload: Data?, now: Date) {
    let appearance = "hook-" + UUID().uuidString.lowercased()
    var request = hook.permissionRequest(id: appearance, askedAt: now)
    let raw = payload ?? Data(hook.toolInput.compactText.utf8)
    let operation = agent == .codex ? hook.toolInput["command"]?.stringValue ?? hook.toolInput.compactText
      : hook.singleQuestion?.detail ?? hook.describe().detail
    let text = String(data: raw, encoding: .utf8) ?? hook.toolInput.compactText
    let needsCommand = agent == .codex && ["Bash", "apply_patch", "exec_command", "shell_command", "shell"]
      .contains(hook.toolName)
    let validOperation = !needsCommand || hook.toolInput["command"]?.stringValue?
      .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    if agent == .codex {
      request.kind = .toolUse
      request.choices = []
      let detail = operation + "\n\n" + text
      request.detail = WireLimits.truncate(detail, to: WireLimits.maxTextCharacters)
      request.evidenceComplete = validOperation && request.detail == detail
    }
    if agent == .claude, payload != nil {
      // Unknown argument types (including large JSON integers) must survive the presentation parser.
      let detail = operation == hook.toolInput.compactText ? text : operation
      let location = hook.cwd.map { "\n\nWorking directory: " + $0 } ?? ""
      let full = detail + location
      request.detail = WireLimits.truncate(full, to: WireLimits.maxTextCharacters)
      request.evidenceComplete = request.evidenceComplete == true && request.detail == full
    }
    Self.boundPreview(&request)
    let digest = ApprovalEvidence.hash(raw)
    request.id = appearance + "-" + digest
    let question = hook.singleQuestion
    let canAnswer = agent == .codex || hook.toolName != "AskUserQuestion"
      || (question?.complete == true && question?.choices == request.choices)
    if request.evidenceComplete != true, canAnswer, validOperation {
      // The original JSON preserves new fields, numeric precision, and multiline descriptions.
      var bytes = Data((operation + "\n\n").utf8)
      bytes.append(raw)
      if bytes.count > ApprovalEvidence.maxBytes {
        bytes = raw
      }
      request.pages = ApprovalEvidence(bytes)
      evidence = bytes
    }
    self.request = request
  }

  /// A grapheme can contain many combining scalars and exceed a frame's byte limit.
  private static func boundPreview(_ request: inout PermissionRequest) {
    if request.detail.utf8.count > WireLimits.maxTextCharacters {
      request.detail = "Review the complete request."
      request.evidenceComplete = false
    }
    if request.tool.utf8.count > 512 {
      request.tool = "Tool"
      request.evidenceComplete = false
    }
    if request.summary.utf8.count > WireLimits.maxPreviewCharacters {
      request.summary = "Review the complete request."
      request.evidenceComplete = false
    }
    if request.choices.contains(where: { $0.utf8.count > 1024 }) {
      request.choices = []
      request.evidenceComplete = false
    }
  }
}
