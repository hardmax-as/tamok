import SwiftUI
import TamokClient
import TamokProtocol

/// Model and effort on one page. The user picks either or both; one tap applies what changed, model first, then
/// effort, each confirmed by the agent before the next. A busy agent gets "Switch when this turn ends" instead.
struct ModelPickerSheet: View {
  let sessionId: String
  let store: HostStore
  let client: (any HostClient)?
  @Environment(\.dismiss) private var dismiss
  /// nil keeps the current setting; "other" is a custom model typed below.
  @State private var model: String?
  @State private var other = ""
  @State private var effort: String?
  @State private var isSending = false
  @State private var result: String?
  @State private var asksInterrupt = false

  /// `model` and `effort` preselect a choice (snapshots); the sheet normally opens with nothing picked.
  init(sessionId: String, store: HostStore, client: (any HostClient)?, model: String? = nil, effort: String? = nil) {
    self.sessionId = sessionId
    self.store = store
    self.client = client
    _model = State(initialValue: model)
    _effort = State(initialValue: effort)
  }

  private var session: SessionSummary? {
    store.sessions[sessionId]
  }

  var agent: String {
    session?.agent ?? ""
  }

  var label: ComposerModelLabel {
    ComposerModelLabel(agent: agent, model: session?.model)
  }

  private var chosenModel: String? {
    model == "other" ? (other.isEmpty ? nil : other) : model
  }

  private var policy: ModelSheetPolicy {
    ModelSheetPolicy.evaluate(ModelSheetPolicy.Input(
      session: session, model: chosenModel, effort: effort, customModel: model == "other",
      isLive: store.connection.isLive, hasClient: client != nil, isSending: isSending
    ))
  }

  var locked: Bool {
    isSending || session?.model?.pendingChange != nil || session?.model?.scheduled?.isOpen == true
  }

  var body: some View {
    NavigationStack {
      Form {
        if let scheduled = session?.model?.scheduled {
          ScheduledSwitchSection(scheduled: scheduled, isSending: isSending) { Task { await cancelScheduled() } }
        }
        modelSection
        effortSection
        changesSection
        actionSection
      }
      .font(.hanken(.body))
      .tint(Palette.ink)
      .navigationTitle("Model and effort")
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
      .confirmationDialog("Interrupt the agent and switch?", isPresented: $asksInterrupt, titleVisibility: .visible) {
        Button("Interrupt and switch", role: .destructive) { Task { await apply(.interruptAndSwitch) } }
          .disabled(policy.secondary != .interruptAndSwitch)
      } message: {
        Text("Esc stops the current turn first. The change is sent only after the agent stops.")
      }
    }
  }

  // MARK: Sections

  private var modelSection: some View {
    Section {
      Text(verbatim: "Current: \(String((label.identifier ?? "unknown").prefix(128)))")
        .font(.mono(.footnote))
        .accessibilityIdentifier("model-current")
      ForEach(modelOptions, id: \.self) { option in
        optionRow(
          option,
          isCurrent: ModelSheetPolicy.isCurrent(model: option, current: label.identifier),
          isSelected: model == option
        ) { model = model == option ? nil : option }
      }
      Button("Other…") { model = model == "other" ? nil : "other" }
        .accessibilityIdentifier("model-option-other")
        .disabled(locked)
      if model == "other" {
        TextField("Model identifier", text: $other)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .onChange(of: other) { _, value in other = String(value.prefix(ModelChange.maxNameBytes)) }
          .accessibilityIdentifier("model-other")
          .disabled(locked)
        Text(agent == "gemini"
          ? "Letters, digits, dots, underscores, slashes and hyphens. Start with a letter or digit."
          : "Letters, digits, dots, underscores, slashes, colons and hyphens. Start with a letter or digit.")
          .font(.footnote)
      }
    } header: {
      Text("Model")
    }
  }

  private var effortSection: some View {
    Section {
      Text(verbatim: "Current: \(label.effort ?? "not reported")")
        .font(.mono(.footnote))
        .accessibilityIdentifier("effort-current")
      ForEach(ModelChange.efforts(for: agent), id: \.self) { option in
        optionRow(option, isCurrent: option == label.effort, isSelected: effort == option) {
          effort = effort == option ? nil : option
        }
      }
    } header: {
      Text("Effort")
    } footer: {
      if label.effort == nil {
        Text("The agent has not reported its effort in this conversation yet.")
      }
    }
  }

  private var changesSection: some View {
    Section {
      if policy.plan.isEmpty {
        Text(ModelSheetPolicy.hasInvalidModel(chosenModel, agent: agent)
          ? "Enter a valid model identifier."
          : "Pick a model, an effort or both. Nothing changes until you tap below.")
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("model-changes-none")
      }
      if let value = policy.plan.model {
        changeRow("Model", from: label.identifier ?? "unknown", to: value, id: "model-change-model")
      }
      if let value = policy.plan.effort {
        changeRow("Effort", from: label.effort ?? "not reported", to: value, id: "model-change-effort")
      }
    } header: {
      Text("Will change")
    } footer: {
      Text(ModelSheetPolicy.footer(agent: agent))
    }
  }

  private var actionSection: some View {
    Section {
      if let note = policy.readOnlyMessage, session?.model?.pendingChange == nil {
        Text(note).accessibilityIdentifier("model-readonly-note")
      }
      if session?.model?.pendingChange != nil {
        Text("Waiting for confirmation. Check the terminal or send your next message so the agent records its "
          + "settings.")
          .accessibilityIdentifier("model-pending")
      }
      if let result {
        Text(verbatim: result).accessibilityIdentifier("model-result")
      }
      if policy.offersAfterTurn {
        Text("The agent is working. Tamok types the commands only when this turn ends, into the same conversation "
          + "with an empty input line. Nothing is typed if that changes, after 15 minutes, or if you cancel.")
          .font(.footnote)
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("model-after-turn-note")
        Button("Switch when this turn ends") { Task { await apply(.afterTurn) } }
          .disabled(policy.primary != .afterTurn)
          .accessibilityIdentifier("model-switch-after-turn")
      } else {
        Button(policy.plan.model != nil && policy.plan.effort != nil ? "Switch model and effort" : "Switch") {
          Task { await apply(.switchNow) }
        }
        .disabled(policy.primary != .switchNow)
        .accessibilityIdentifier("model-switch")
      }
      if session?.agent == "codex", session?.state == .working {
        Button("Interrupt and switch…") { asksInterrupt = true }
          .disabled(policy.secondary != .interruptAndSwitch)
          .accessibilityIdentifier("model-interrupt-switch")
      }
      if isSending {
        ProgressView("Confirming change…")
      }
    }
  }

  // MARK: Actions

  private func apply(_ action: ModelSheetPolicy.Action) async {
    let current = policy
    guard let client, action != .none, action == current.primary || action == current.secondary else { return }
    isSending = true
    result = nil
    defer { isSending = false }
    if action == .afterTurn {
      do {
        try await client.scheduleModelSwitch(current.plan, sessionId: sessionId)
        result = "Tamok will switch to \(current.plan.summary) when this turn ends."
        resetSelection()
      } catch {
        result = error.message
      }
      return
    }
    result = await ModelSwitchSequence.run(
      current.plan, interrupt: action == .interruptAndSwitch, sessionId: sessionId, client: client
    )
    resetSelection()
  }

  private func cancelScheduled() async {
    guard let client else { return }
    isSending = true
    defer { isSending = false }
    do {
      try await client.cancelModelSwitch(sessionId: sessionId)
      result = nil
    } catch {
      result = error.message
    }
  }

  private func resetSelection() {
    model = nil
    other = ""
    effort = nil
  }
}

extension ModelPickerSheet {
  var modelOptions: [String] {
    let builtIn = ModelChange.models(for: agent)
    guard let current = label.identifier,
          !builtIn.contains(where: { ModelSheetPolicy.isCurrent(model: $0, current: current) }) else { return builtIn }
    return [current] + builtIn
  }

  func optionRow(
    _ option: String, isCurrent: Bool, isSelected: Bool, toggle: @escaping () -> Void
  ) -> some View {
    Button(action: toggle) {
      HStack {
        Text(verbatim: option).font(.mono(.body))
        if isCurrent {
          Text("Current").font(.caption).foregroundStyle(Palette.inkSecondary)
        }
        Spacer()
        if isSelected {
          Image(systemName: "checkmark").accessibilityLabel("Selected")
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("model-option-\(option)")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .disabled(locked)
  }

  func changeRow(_ title: String, from: String, to: String, id: String) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(title)
      Spacer()
      Text(verbatim: "\(String(from.prefix(64))) → \(String(to.prefix(64)))")
        .font(.mono(.footnote))
        .multilineTextAlignment(.trailing)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(id)
  }
}

/// Types the plan's changes one at a time and stops at the first that is not confirmed.
enum ModelSwitchSequence {
  static func run(
    _ plan: ModelSwitchPlan, interrupt: Bool, sessionId: String, client: any HostClient
  ) async -> String {
    var done: [String] = []
    for (index, change) in plan.changes.enumerated() {
      do {
        let request = ModelChange(field: change.field, value: change.value, interrupt: interrupt && index == 0)
        try await client.setModel(request, sessionId: sessionId)
        done.append(change.field == .model ? "model \(change.value)" : "effort \(change.value)")
      } catch {
        let skipped = plan.changes.dropFirst(index + 1).map(\.field.rawValue)
        var parts: [String] = []
        if !done.isEmpty {
          parts.append("Switched \(done.joined(separator: " and ")).")
        }
        parts.append(error.message)
        if !skipped.isEmpty {
          parts.append("The \(skipped.joined(separator: " and ")) change was not sent.")
        }
        return parts.joined(separator: " ")
      }
    }
    return done.count > 1 ? "Both changes confirmed by the agent." : "Change confirmed by the agent."
  }
}

/// The switch the host keeps for when the turn ends, or how it ended, with the one control that fits.
private struct ScheduledSwitchSection: View {
  let scheduled: ScheduledModelSwitch
  let isSending: Bool
  let cancel: () -> Void

  var body: some View {
    Section {
      Text(verbatim: headline)
        .font(.hanken(.body, weight: .semibold))
        .accessibilityIdentifier("model-scheduled")
      if let message = scheduled.message {
        Text(verbatim: message).font(.footnote).accessibilityIdentifier("model-scheduled-message")
      }
      switch scheduled.status {
      case .waiting:
        Button("Cancel switch", role: .destructive, action: cancel)
          .disabled(isSending)
          .accessibilityIdentifier("model-scheduled-cancel")
      case .applying:
        ProgressView("Switching…")
      case .applied, .dropped:
        Button("Dismiss", action: cancel)
          .disabled(isSending)
          .accessibilityIdentifier("model-scheduled-dismiss")
      }
    } header: {
      Text("After this turn")
    }
  }

  private var headline: String {
    switch scheduled.status {
    case .waiting: "\(scheduled.plan.summary) after this turn"
    case .applying: "Switching to \(scheduled.plan.summary)"
    case .applied: "Switched to \(scheduled.plan.summary)"
    case .dropped: "Switch to \(scheduled.plan.summary) not applied"
    }
  }
}
