import SwiftUI
import TamokClient
import TamokProtocol

struct StartSettingsSection: View {
  @Bindable var model: StartSessionModel

  var body: some View {
    Section {
      if model.settingsAvailable {
        Picker("Model", selection: Binding(get: { model.settings.model }, set: { model.selectModel($0) })) {
          Text("CLI default").tag(nil as String?)
          ForEach(model.modelOptions, id: \.name) { Text(verbatim: $0.name).tag(Optional($0.name)) }
        }
        .accessibilityIdentifier("start-model")
        .disabled(model.modelOptions.isEmpty)
        Picker("Reasoning effort", selection: $model.settings.effort) {
          Text("CLI default").tag(nil as String?)
          ForEach(model.effortOptions, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
        }
        .accessibilityIdentifier("start-effort")
        .disabled(model.effortOptions.isEmpty)
        if !model.permissionOptions.isEmpty {
          Picker("Permissions", selection: $model.settings.permission) {
            Text("Agent default").tag(nil as StartPermission?)
            ForEach(model.permissionOptions, id: \.self) { mode in
              Text(verbatim: Self.label(mode)).tag(Optional(mode))
            }
          }
          .accessibilityIdentifier("start-permission")
        }
      } else {
        let chosen = [model.settings.model, model.settings.effort, model.settings.permission.map(Self.label)]
        let selection = chosen.compactMap(\.self).joined(separator: " · ")
        Text("\(selection) is unavailable on this host.")
        Button("Use CLI defaults") { model.settings = StartSettings() }
      }
    } header: {
      Text("Launch settings")
    } footer: {
      if !model.permissionOptions.isEmpty {
        Text("Every mode still asks before anything it does not allow, and the question reaches this phone.")
      }
    }
  }

  static func label(_ mode: StartPermission) -> String {
    switch mode {
    case .plan: "Plan first, no edits"
    case .acceptEdits: "Accept file edits"
    case .readOnly: "Read-only sandbox"
    case .workspaceWrite: "Write in the workspace"
    }
  }
}
