import Foundation
import TamokProtocol

/// What the settings screen lists under tools (TAM-50): each agent's hooks, the terminal sources and the Njunis
/// integration, as `HostSettings.tools`.
extension HostSettingsService {
  func tools(njunisEnabled: Bool) async -> [DetectedTool] {
    var tools = [hookTool(agent: "claude"), hookTool(agent: "codex")]
    await tools += environment.terminals(registry.sourceIDs)
    await tools.append(njunisTool(enabled: njunisEnabled))
    return tools
  }

  private func hookTool(agent: String) -> DetectedTool {
    let claude = agent == "claude"
    let id = "\(agent)-hooks"
    let name = claude ? "Claude Code" : "Codex"
    guard FileManager.default.fileExists(atPath: environment.home.appending(path: claude ? ".claude" : ".codex").path)
    else {
      return DetectedTool(
        id: id, name: name, kind: .agentHooks, state: .notInstalled,
        hint: "Not found on this Mac. Install \(name), then add Tamok's hooks here."
      )
    }
    let plan = try? filePlan(agent: agent, install: true)
    let installed = (try? installedEvents(agent: agent)) ?? []
    switch (plan?.changes, installed.isEmpty) {
    case (false, _):
      return DetectedTool(id: id, name: name, kind: .agentHooks, state: .connected)
    case (true, false):
      return DetectedTool(
        id: id, name: name, kind: .agentHooks, state: .needsUpdate,
        hint: "Tamok's hooks are out of date. Install them again."
      )
    case (true, true):
      return DetectedTool(
        id: id, name: name, kind: .agentHooks, state: .available,
        hint: "Add Tamok's hooks so prompts reach the phone at once."
      )
    case (nil, _):
      return DetectedTool(
        id: id, name: name, kind: .agentHooks, state: .needsUpdate,
        hint: "Its settings file could not be read. Check it on the Mac."
      )
    }
  }

  private func njunisTool(enabled: Bool) async -> DetectedTool {
    let reachable = await environment.njunisReachable()
    let state: DetectedTool.State
    let hint: String?
    switch (enabled, reachable) {
    case (true, true): (state, hint) = (.connected, nil)
    case (true, false): (state, hint) = (.available, "Turned on, but the Njunis daemon does not answer.")
    case (false, true): (state, hint) = (.off, "Show earnings on the Today card.")
    case (false, false): (state, hint) = (.notInstalled, "See what your agents earn.")
    }
    return DetectedTool(id: "njunis", name: "Njunis", kind: .integration, state: state, hint: hint)
  }
}
