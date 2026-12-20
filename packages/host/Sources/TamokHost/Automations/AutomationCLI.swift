import Foundation
import TamokProtocol

/// `tamok-host automations list|add|enable|disable|delete|run-now|status` (`TAM-249`).
public extension TamokCommandLine {
  enum AutomationAction: Equatable, Sendable {
    case list(json: Bool)
    case status(json: Bool)
    case add(AutomationRule, json: Bool)
    case enable(id: String, json: Bool)
    case disable(id: String, json: Bool)
    case delete(id: String, json: Bool)
    case runNow(id: String, json: Bool)
  }

  static func parseAutomations(_ arguments: [String]) throws -> Command {
    guard arguments.count >= 2 else {
      throw ParseError.invalid("use: tamok-host automations list|status|add|enable|disable|delete|run-now")
    }
    let sub = arguments[1]
    let rest = Array(arguments.dropFirst(2))
    let json = rest.contains("--json")
    let filtered = rest.filter { $0 != "--json" }
    if sub == "list" || sub == "status" {
      guard filtered.isEmpty else { throw ParseError.invalid("automations \(sub) takes at most --json") }
      return .automations(sub == "list" ? .list(json: json) : .status(json: json))
    }
    if sub == "add" {
      return try .automations(.add(parseAutomationAdd(filtered), json: json))
    }
    return try .automations(parseTargetedAutomation(sub: sub, args: filtered, json: json))
  }

  private static func parseTargetedAutomation(
    sub: String, args: [String], json: Bool
  ) throws -> AutomationAction {
    guard args.count == 1, !args[0].hasPrefix("-") else {
      throw ParseError.invalid("automations \(sub) requires one rule ID")
    }
    let id = args[0]
    switch sub {
    case "enable": return .enable(id: id, json: json)
    case "disable": return .disable(id: id, json: json)
    case "delete", "remove": return .delete(id: id, json: json)
    case "run-now": return .runNow(id: id, json: json)
    default: throw ParseError.invalid("unknown automations subcommand \(sub)")
    }
  }

  private static func parseAutomationAdd(_ arguments: [String]) throws -> AutomationRule {
    var flags = AddFlags()
    var rest = arguments[...]
    while let option = rest.popFirst() {
      switch option {
      case "--disabled": flags.enabled = false
      case "--pr-comments": flags.triggerKind = .prComments
      case "--ci-failure": flags.triggerKind = .ciFailure
      default:
        guard let value = rest.popFirst() else {
          throw ParseError.invalid("\(option) requires a value")
        }
        try flags.apply(option: option, value: value)
      }
    }
    return try flags.build()
  }

  static func runAutomations(
    _ action: AutomationAction,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) async throws -> Int32 {
    let dataDirectory = try HostConfig.defaultDataDirectory(environment: environment)
    let request = cliRequest(for: action)
    let isRunNow = if case .runNow = action {
      true
    } else {
      false
    }
    var client = TamokCLI.Client(directory: dataDirectory)
    client.timeout = isRunNow ? 30 : 3
    do {
      let reply = try await client.post("/cli/automations", request, as: AutomationCLIResponse.self)
      try printAutomationReply(reply, action: action)
      return 0
    } catch let failure as LocalCommand.Failure {
      printError("tamok-host: \(failure.message)")
      return 1
    } catch {
      // Fall back to direct file access only when the running host's local socket cannot be reached.
      if isRunNow {
        printError("tamok-host: run-now requires a running tamok-host serve instance.")
        return 1
      }
      let store = AutomationStore(fileURL: AutomationStore.fileURL(in: dataDirectory, environment: environment))
      let reply = try await offlineAutomationReply(for: request, store: store)
      try printAutomationReply(reply, action: action)
      return 0
    }
  }

  private static func cliRequest(for action: AutomationAction) -> AutomationCLIRequest {
    switch action {
    case .list: .list
    case .status: .status
    case let .add(rule, _): .upsert(rule)
    case let .enable(id, _): .toggle(id: id, enabled: true)
    case let .disable(id, _): .toggle(id: id, enabled: false)
    case let .delete(id, _): .delete(id: id)
    case let .runNow(id, _): .runNow(id: id)
    }
  }

  private static func offlineAutomationReply(
    for request: AutomationCLIRequest, store: AutomationStore
  ) async throws -> AutomationCLIResponse {
    switch request {
    case .list, .status:
      let state = try await store.load()
      return .snapshot(AutomationsSnapshot(rules: state.rules, recentRuns: state.recentRuns))
    case let .upsert(rule):
      let result = try await store.upsertRule(rule)
      let snap = AutomationsSnapshot(rules: result.state.rules, recentRuns: result.state.recentRuns)
      return .upserted(AutomationRuleUpsertResponse(rule: result.rule, snapshot: snap))
    case let .delete(id):
      let state = try await store.deleteRule(id: id)
      return .deleted(AutomationDeleteResponse(
        deletedId: id, snapshot: AutomationsSnapshot(rules: state.rules, recentRuns: state.recentRuns)
      ))
    case let .toggle(id, enabled):
      let result = try await store.toggleRule(id: id, enabled: enabled)
      let snap = AutomationsSnapshot(rules: result.state.rules, recentRuns: result.state.recentRuns)
      return .upserted(AutomationRuleUpsertResponse(rule: result.rule, snapshot: snap))
    case .runNow:
      throw AutomationStoreError.storage("run-now requires a running host.")
    }
  }

  private static func printAutomationReply(_ reply: AutomationCLIResponse, action: AutomationAction) throws {
    let asJSON: Bool = switch action {
    case let .list(json), let .status(json), let .add(_, json),
         let .enable(_, json), let .disable(_, json), let .delete(_, json), let .runNow(_, json):
      json
    }
    switch reply {
    case let .snapshot(snapshot):
      if asJSON {
        try FileHandle.standardOutput.write(contentsOf: WireCoding.wireEncoder().encode(snapshot))
      } else {
        print(formatSnapshot(snapshot))
      }
    case let .upserted(result):
      if asJSON {
        try FileHandle.standardOutput.write(contentsOf: WireCoding.wireEncoder().encode(result))
      } else {
        print("\(result.rule.id)  \(result.rule.enabled ? "enabled" : "disabled")  \(result.rule.name)")
      }
    case let .deleted(result):
      if asJSON {
        try FileHandle.standardOutput.write(contentsOf: WireCoding.wireEncoder().encode(result))
      } else {
        print("Deleted automation \(result.deletedId).")
      }
    case let .ran(result):
      if asJSON {
        try FileHandle.standardOutput.write(contentsOf: WireCoding.wireEncoder().encode(result))
      } else {
        print("\(result.record.outcome.rawValue)  \(result.record.summary)")
      }
    }
  }

  private static func formatSnapshot(_ snapshot: AutomationsSnapshot) -> String {
    var lines: [String] = []
    let weekly = snapshot.weeklyPercentUsed.map { "\(Int($0.rounded()))%" } ?? "unknown"
    lines.append("Quota guard: \(snapshot.quotaGuardPaused ? "PAUSED" : "ready") (weekly usage: \(weekly))")
    if snapshot.rules.isEmpty {
      lines.append("No automations configured.")
    } else {
      lines.append("ID\tSTATE\tAGENT\tTRIGGER\tNAME")
      for rule in snapshot.rules {
        let state = rule.enabled ? "on" : "off"
        lines.append("\(rule.id)\t\(state)\t\(rule.agentKind.rawValue)\t\(rule.trigger.displayLabel)\t\(rule.name)")
      }
    }
    return lines.joined(separator: "\n")
  }
}

private struct AddFlags {
  enum TriggerChoice {
    case interval(Int)
    case daily(Int, Int)
    case prComments
    case ciFailure
  }

  var id: String?
  var name: String?
  var repo: String?
  var agent: StartAgent = .claude
  var template: AutomationTemplate = .dailyDigest
  var triggerKind: TriggerChoice?
  var prompt: String?
  var quota = AutomationLimits.defaultWeeklyQuotaPausePercent
  var group = AutomationLimits.defaultInboxGroup
  var enabled = true

  mutating func apply(option: String, value: String) throws {
    if try applyMetadata(option: option, value: value) {
      return
    }
    try applySchedule(option: option, value: value)
  }

  private mutating func applyMetadata(option: String, value: String) throws -> Bool {
    switch option {
    case "--id": id = value
    case "--name": name = value
    case "--repo": repo = value
    case "--prompt": prompt = value
    case "--group": group = value
    case "--agent":
      guard let parsed = StartAgent(rawValue: value) else {
        throw TamokCommandLine.ParseError.invalid("unknown agent \(value)")
      }
      agent = parsed
    case "--template":
      guard let parsed = AutomationTemplate(rawValue: value) else {
        throw TamokCommandLine.ParseError.invalid("unknown template \(value)")
      }
      template = parsed
    default: return false
    }
    return true
  }

  private mutating func applySchedule(option: String, value: String) throws {
    switch option {
    case "--interval":
      guard let minutes = Int(value) else { throw TamokCommandLine.ParseError.invalid("--interval needs minutes") }
      triggerKind = .interval(minutes)
    case "--daily":
      let parts = value.split(separator: ":")
      guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]) else {
        throw TamokCommandLine.ParseError.invalid("--daily needs HH:MM")
      }
      triggerKind = .daily(hour, minute)
    case "--quota":
      guard let parsed = Int(value) else { throw TamokCommandLine.ParseError.invalid("--quota needs a number") }
      quota = parsed
    default: throw TamokCommandLine.ParseError.invalid("unknown option \(option)")
    }
  }

  func build() throws -> AutomationRule {
    guard let name, let repo else {
      throw TamokCommandLine.ParseError.invalid("automations add requires --name and --repo")
    }
    let trigger: AutomationTrigger = switch triggerKind {
    case let .interval(minutes): .intervalMinutes(minutes)
    case let .daily(hour, minute): .dailyAt(hour: hour, minute: minute)
    case .prComments: .prReviewComments(repoPath: repo)
    case .ciFailure: .ciFailure(repoPath: repo)
    case nil: .intervalMinutes(60)
    }
    let rule = AutomationRule(
      id: id ?? "auto-\(UUID().uuidString.prefix(8).lowercased())",
      name: name, enabled: enabled, repoPath: repo, agentKind: agent, template: template,
      trigger: trigger, customPrompt: prompt, weeklyQuotaPausePercent: quota, inboxGroup: group
    )
    do {
      return try AutomationSafety.validatedRule(rule)
    } catch {
      throw TamokCommandLine.ParseError.invalid(error.message)
    }
  }
}
