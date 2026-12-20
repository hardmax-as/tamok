import SwiftUI
import TamokClient
import TamokProtocol

/// How long the Mac keeps files sent from the phone (TAM-25). Hidden for hosts that do not report it.
struct AttachmentSettingsSection: View {
  let model: HostSettingsModel

  var body: some View {
    if let days = model.settings?.attachmentRetentionDays {
      Section {
        Picker(selection: Binding(get: { days }, set: { value in Task { await model.setRetention(days: value) } })) {
          ForEach(HostSettingKey.attachmentRetentionChoices, id: \.self) { choice in
            Text(verbatim: Self.title(choice)).tag(choice)
          }
        } label: {
          HStack(spacing: 6) {
            Text("Delete attachments")
              .font(.hanken(.body))
              .foregroundStyle(Palette.ink)
            if model.saving.contains(HostSettingKey.attachmentRetentionDays) {
              ProgressView().controlSize(.mini)
            }
          }
        }
        .disabled(model.saving.contains(HostSettingKey.attachmentRetentionDays))
        .accessibilityIdentifier("setting-attachment-retention")
      } header: {
        Text("Attachments")
      } footer: {
        Text("Photos and files you send are kept in Tamok's folder on the Mac, never in your repository.")
      }
      .listRowBackground(Palette.card)
    }
  }

  static func title(_ days: Int) -> String {
    switch days {
    case 0: "Never"
    case 1: "After 1 day"
    default: "After \(days) days"
    }
  }
}
