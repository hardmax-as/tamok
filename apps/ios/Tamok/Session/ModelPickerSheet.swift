import SwiftUI
import TamokClient
import TamokProtocol

/// One setting and one explicit action at a time. The host confirms before allowing another switch.
struct ModelPickerSheet: View {
  let sessionId: String
  let store: HostStore
  let client: (any HostClient)?
  @Environment(\.dismiss) private var dismiss
  @State private var field: ModelChange.Field = .model
  @State private var selected = ""
  @State private var other = ""
  @State private var isSending = false
  @State private var result: String?
  @State private var asksInterrupt = false

  private var session: SessionSummary? {
    store.sessions[sessionId]
  }

  private var agent: String {
    session?.agent ?? ""
  }

  private var value: String {
    selected == "other" ? other : selected
  }

  private var current: String? {
    let label = ComposerModelLabel(agent: agent, model: session?.model)
    return field == .model ? label.identifier : label.effort
  }

  private var policy: ModelPickerPolicy {
    ModelPickerPolicy.evaluate(ModelPickerPolicy.Input(
      session: session,
      field: field,
      value: value,
      current: current,
      isLive: store.connection.isLive,
      hasClient: client != nil,
      isSending: isSending
    ))
  }

  private var canSwitch: Bool {
    policy.canSwitch
  }

  private var footerText: String {
    if field == .model, agent == "codex" {
      return "Applies to this session only. Codex also selects the model's default effort. "
        + "Change effort with a separate tap."
    }
    if field == .model, agent == "claude" {
      return "Sends /model to the idle Claude Code session. Each change must be confirmed before the next."
    }
    if field == .model, agent == "gemini" {
      return "Sends /model to the idle Gemini session. Each change must be confirmed before the next."
    }
    return "Applies to this session only. Each change must be confirmed before the next."
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Picker("Setting", selection: $field) {
            Text("Model").tag(ModelChange.Field.model)
            Text("Effort").tag(ModelChange.Field.effort)
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("model-setting")
          .disabled(isSending || session?.model?.pendingChange != nil)
          Text(verbatim: "Current: \(String((current ?? "CLI default").prefix(128)))")
            .font(.mono(.footnote))
          choices
          if selected == "other" {
            TextField("Model identifier", text: $other)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .onChange(of: other) { _, value in other = String(value.prefix(ModelChange.maxNameBytes)) }
              .accessibilityIdentifier("model-other")
              .disabled(isSending || session?.model?.pendingChange != nil)
            Text(agent == "gemini"
              ? "Letters, digits, dots, underscores, slashes and hyphens. Start with a letter or digit."
              : "Letters, digits, dots, underscores, slashes, colons and hyphens. Start with a letter or digit.")
              .font(.footnote)
          }
        } footer: {
          Text(footerText)
        }
        if let note = policy.readOnlyMessage, session?.model?.pendingChange == nil {
          Section {
            Text(note).accessibilityIdentifier("model-readonly-note")
          }
        }
        Section {
          if session?.model?.pendingChange != nil {
            Text(
              "Waiting for confirmation. Check the terminal or send your next message so the "
                + "agent records its settings."
            )
            .accessibilityIdentifier("model-pending")
          }
          if let result {
            Text(verbatim: result).accessibilityIdentifier("model-result")
          }
          Button(policy.requiresInterrupt ? "Interrupt and switch…" : "Switch") {
            if policy.requiresInterrupt {
              asksInterrupt = true
            } else {
              Task { await send(interrupt: false) }
            }
          }
          .disabled(!canSwitch)
          .accessibilityIdentifier("model-switch")
          if isSending {
            ProgressView("Confirming change…")
          }
        }
      }
      .font(.hanken(.body))
      .tint(Palette.ink)
      .navigationTitle("Model and effort")
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
      .onChange(of: field) { _, _ in selected = ""; other = ""; result = nil }
      .confirmationDialog("Interrupt the agent and switch?", isPresented: $asksInterrupt, titleVisibility: .visible) {
        Button("Interrupt and switch", role: .destructive) { Task { await send(interrupt: true) } }
          .disabled(!canSwitch)
      } message: {
        Text("The change is sent only after the agent stops. If it keeps working, the switch is refused.")
      }
    }
  }

  private var choices: some View {
    let builtIn = field == .model ? ModelChange.models(for: agent) : ModelChange.efforts(for: agent)
    let options = current.map { builtIn.contains($0) ? builtIn : [$0] + builtIn } ?? builtIn
    return VStack(alignment: .leading, spacing: 0) {
      ForEach(options, id: \.self) { option in
        Button {
          selected = option
        } label: {
          HStack {
            Text(verbatim: option).font(.mono(.body))
            if option == current {
              Text("Current").font(.caption)
            }
            Spacer()
            if option == selected {
              Image(systemName: "checkmark")
            }
          }
          .padding(.vertical, 9)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("model-option-\(option)")
        .disabled(isSending || session?.model?.pendingChange != nil)
      }
      if field == .model {
        Button("Other…") { selected = "other" }
          .buttonStyle(.plain)
          .accessibilityIdentifier("model-option-other")
          .padding(.vertical, 9)
          .disabled(isSending || session?.model?.pendingChange != nil)
      }
    }
  }

  private func send(interrupt: Bool) async {
    guard canSwitch, let client else { return }
    isSending = true
    result = nil
    defer { isSending = false }
    let change = ModelChange(field: field, value: value, interrupt: interrupt)
    do {
      try await client.setModel(change, sessionId: sessionId)
      result = "Change confirmed by the agent."
    } catch {
      result = error.message
    }
  }
}

/// Pure gating rules for `ModelPickerSheet`. Never enables live switching for busy, read-only or
/// permission-blocked Claude Code and Gemini sessions, and requires explicit `.switchModel` from the host.
struct ModelPickerPolicy: Equatable, Sendable {
  struct Input: Sendable {
    let session: SessionSummary?
    let field: ModelChange.Field
    let value: String
    let current: String?
    let isLive: Bool
    let hasClient: Bool
    let isSending: Bool
  }

  let canSwitch: Bool
  let requiresInterrupt: Bool
  let readOnlyMessage: String?

  static func evaluate(_ input: Input) -> Self {
    guard let session = input.session else {
      return Self(canSwitch: false, requiresInterrupt: false, readOnlyMessage: nil)
    }
    let agent = session.agent
    let isCodex = agent == "codex"
    guard ["claude", "codex", "gemini"].contains(agent) else {
      return blocked("Model switching is not supported for this agent.")
    }
    if session.pendingPermission != nil || session.isPermissionPending {
      return blocked(isCodex ? nil : "Resolve the pending request before switching model or effort.")
    }
    guard session.capabilities.contains(.sendText), session.codexConversationScope == nil else {
      return blocked(isCodex ? nil : "This session is read-only. Connect to a writable terminal to switch models.")
    }
    let ready = isSelectionReady(input, session: session)
    if isCodex {
      let allowed = [SessionState.idle, .needsYou(reason: .input), .working].contains(session.state)
      return Self(canSwitch: ready && allowed, requiresInterrupt: session.state == .working, readOnlyMessage: nil)
    }
    return idleOnlyPolicy(session: session, ready: ready)
  }

  private static func idleOnlyPolicy(session: SessionSummary, ready: Bool) -> Self {
    if session.state == .working {
      return blocked("Wait until the agent finishes its current turn before switching model or effort.")
    }
    guard session.state == .idle || session.state == .needsYou(reason: .input) else {
      return blocked("Wait for the agent's input prompt before switching model or effort.")
    }
    guard session.capabilities.contains(.switchModel) else {
      return blocked("Live model switching is unavailable on this host for this session.")
    }
    return Self(canSwitch: ready, requiresInterrupt: false, readOnlyMessage: nil)
  }

  private static func isSelectionReady(_ input: Input, session: SessionSummary) -> Bool {
    let validValue = if input.field == .effort {
      ModelChange.efforts(for: session.agent).contains(input.value)
    } else if session.agent == "gemini" {
      ModelChange.validStrictName(input.value)
    } else {
      ModelChange.validName(input.value)
    }
    return input.isLive && input.hasClient && !input.isSending
      && session.model?.pendingChange == nil && validValue && input.value != input.current
  }

  private static func blocked(_ message: String?) -> Self {
    Self(canSwitch: false, requiresInterrupt: false, readOnlyMessage: message)
  }
}
