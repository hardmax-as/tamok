import Foundation
import TamokProtocol

extension ClaudePermissionHook {
  struct Question {
    let text: String
    let choices: [String]
    let detail: String
    let content: PermissionRequest.Question
    let complete: Bool
  }

  /// One question can be answered with one choice. Preserve the descriptions that explain each answer.
  var singleQuestion: Question? {
    guard toolName == "AskUserQuestion", case let .object(input) = toolInput,
          let questions = input["questions"]?.arrayValue, questions.count == 1,
          case let .object(fields) = questions[0], let text = fields["question"]?.stringValue else { return nil }
    var complete = input.count == 1 && Set(fields.keys).isSubset(of: ["question", "header", "options", "multiSelect"])
      && (fields["multiSelect"] == nil || fields["multiSelect"] == .bool(false))
    var detail = [text]
    if let header = fields["header"] {
      if let title = header.stringValue {
        detail.append(title)
      } else {
        complete = false
      }
    }
    let options = fields["options"]?.arrayValue ?? []
    var choices: [String] = []
    var descriptions: [String] = []
    for option in options {
      guard case let .object(values) = option, let label = values["label"]?.stringValue else {
        complete = false
        continue
      }
      choices.append(label)
      descriptions.append(values["description"]?.stringValue ?? "")
      if !Set(values.keys).isSubset(of: ["label", "description"]) {
        complete = false
      }
      if let description = values["description"] {
        if let body = description.stringValue {
          detail.append("\(label): \(body)")
        } else {
          complete = false
        }
      }
    }
    return Question(
      text: text,
      choices: choices,
      detail: detail.joined(separator: "\n\n"),
      content: .init(header: fields["header"]?.stringValue ?? "", text: text, descriptions: descriptions),
      complete: complete && !choices.isEmpty && Set(choices).count == choices.count
    )
  }

  /// Maps the hook to the wire `PermissionRequest` the app shows as a card.
  public func permissionRequest(id: String, askedAt: Date) -> PermissionRequest {
    let question = singleQuestion
    let (summary, detail) = question.map { (firstLine($0.text), $0.detail) } ?? describe()
    let shownSummary = WireLimits.truncate(firstLine(summary), to: WireLimits.maxPreviewCharacters)
    let shownDetail = WireLimits.truncate(detail, to: WireLimits.maxTextCharacters)
    let choices = question?.choices ?? []
    let shownChoices = choices.prefix(HookLimits.maxChoices).map {
      WireLimits.truncate($0, to: WireLimits.maxPreviewCharacters)
    }
    let supported = toolName != "AskUserQuestion" || question?.complete == true
    let complete = toolNameComplete && supported && (question != nil || summary == shownSummary) && detail ==
      shownDetail
      && choices == shownChoices
    var request = PermissionRequest(
      id: id, kind: question == nil ? .toolUse : .question, tool: toolName, summary: shownSummary,
      detail: shownDetail, choices: shownChoices,
      evidenceComplete: complete,
      askedAt: askedAt
    )
    if complete {
      request.question = question?.content
    }
    return request.withinQuestionBudget()
  }

  func describe() -> (summary: String, detail: String) {
    let input = toolInput
    guard usesFormattedFields else {
      return ("Use \(toolName)", input.compactText)
    }
    switch toolName {
    case "Bash", "PowerShell":
      let command = input["command"]?.stringValue ?? input.compactText
      let summary = input["description"]?.stringValue ?? "Run \(firstLine(command))"
      return (summary, command)
    case "Edit", "MultiEdit":
      return describeEdits()
    case "Write":
      let path = input["file_path"]?.stringValue ?? ""
      let content = input["content"]?.stringValue ?? ""
      return ("Write \(lastPathComponent(path))", path + "\n\n" + content)
    case "NotebookEdit":
      let path = input["notebook_path"]?.stringValue ?? ""
      return ("Edit \(lastPathComponent(path))", path + "\n\n" + (input["new_source"]?.stringValue ?? ""))
    case "WebFetch":
      let url = input["url"]?.stringValue ?? ""
      return ("Fetch \(url)", url)
    case "WebSearch":
      let query = input["query"]?.stringValue ?? ""
      return ("Search the web: \(query)", query)
    case "ExitPlanMode":
      return ("Approve the plan", input["plan"]?.stringValue ?? "")
    case "AskUserQuestion":
      let questions = (input["questions"]?.arrayValue ?? []).compactMap { $0["question"]?.stringValue }
      return ("Claude asks \(questions.count) questions (answer at the Mac)", questions.joined(separator: "\n"))
    default:
      return ("Use \(toolName)", input.compactText)
    }
  }

  private func describeEdits() -> (String, String) {
    let path = toolInput["file_path"]?.stringValue ?? ""
    let summary = "Edit \(lastPathComponent(path))"
    var lines = [path]
    let edits = toolInput["edits"]?.arrayValue ?? [toolInput]
    let keys: Set<String> = toolName == "MultiEdit" ? ["old_string", "new_string"] : formattedFields
    for edit in edits {
      guard case let .object(fields) = edit, Set(fields.keys).isSubset(of: keys),
            let old = edit["old_string"]?.stringValue, let new = edit["new_string"]?.stringValue
      else { return (summary, toolInput.compactText) }
      lines.append(contentsOf: old.split(separator: "\n", omittingEmptySubsequences: false).map { "- \($0)" })
      lines.append(contentsOf: new.split(separator: "\n", omittingEmptySubsequences: false).map { "+ \($0)" })
    }
    return (summary, lines.joined(separator: "\n"))
  }

  /// New tool arguments must remain visible even when this host knows an older shape for the tool.
  private var usesFormattedFields: Bool {
    guard case let .object(fields) = toolInput else { return false }
    let known = formattedFields
    return fields.allSatisfy { key, value in
      guard known.contains(key) else { return false }
      return key == "edits" || key == "questions" ? value.arrayValue != nil : value.stringValue != nil
    }
  }

  private var formattedFields: Set<String> {
    switch toolName {
    case "Bash", "PowerShell": ["description", "command"]
    case "Edit": ["file_path", "old_string", "new_string"]
    case "MultiEdit": ["file_path", "edits"]
    case "Write": ["file_path", "content"]
    case "NotebookEdit": ["notebook_path", "new_source"]
    case "WebFetch": ["url"]
    case "WebSearch": ["query"]
    case "ExitPlanMode": ["plan"]
    case "AskUserQuestion": ["questions"]
    default: []
    }
  }
}

private func firstLine(_ text: String) -> String {
  text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
}

private func lastPathComponent(_ path: String) -> String {
  path.split(separator: "/").last.map(String.init) ?? path
}
