import SwiftUI
import TamokClient
import TamokProtocol

/// Park, snooze or unpark a paired session from the sidebar's context menu (TAM-138). The host keeps the state for
/// every paired device; nothing here reaches the agent. Offered only by hosts with `.park`, and not while the agent
/// needs the user.
struct SidebarParkActions: View {
  let workspace: Workspace
  let key: HostSessionKey
  let chooseTime: () -> Void

  var body: some View {
    if let session = workspace.host(key.hostId)?.store.sessions[key.sessionId],
       session.capabilities.contains(.park), !Self.needsYou(session.state)
    {
      if session.parking == nil {
        Button("Park") { park(until: nil) }
        Menu("Snooze") {
          ForEach(SnoozePreset.allCases) { preset in
            Button(preset.label) { park(until: preset.until(from: Date())) }
          }
          Button("Choose Time…", action: chooseTime)
        }
      } else {
        Button("Unpark") {
          let connection = workspace.host(key.hostId)?.connection
          let id = key.sessionId
          Task { try? await connection?.unpark(sessionId: id) }
        }
      }
    }
  }

  private func park(until: Date?) {
    let connection = workspace.host(key.hostId)?.connection
    let id = key.sessionId
    Task { try? await connection?.park(sessionId: id, until: until) }
  }

  static func needsYou(_ state: SessionState) -> Bool {
    if case .needsYou = state {
      true
    } else {
      false
    }
  }
}

/// "Choose Time…" on the Mac: a date and time within the next 30 days, as the host accepts.
struct SnoozeTimePanel: View {
  let title: String
  let snooze: (Date) -> Void
  @State private var until: Date
  @Environment(\.dismiss) private var dismiss
  private let earliest: Date
  private let latest: Date

  init(title: String, now: Date = Date(), snooze: @escaping (Date) -> Void) {
    self.title = title
    self.snooze = snooze
    earliest = now.addingTimeInterval(60)
    latest = now.addingTimeInterval(30 * 24 * 3600 - 60)
    _until = State(initialValue: SnoozePreset.tomorrowMorning.until(from: now))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(verbatim: "Snooze \(VTSanitizer.plainText(title))")
        .font(.headline)
        .lineLimit(1)
      DatePicker("Until", selection: $until, in: earliest ... latest)
        .datePickerStyle(.graphical)
      Text("It comes back sooner if the agent needs you.")
        .font(.caption)
        .foregroundStyle(.secondary)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button("Snooze") {
          snooze(until)
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 320)
  }
}

/// The session to snooze until a chosen time.
struct SidebarSnoozeTarget: Identifiable {
  let key: HostSessionKey
  let title: String

  var id: String {
    key.description
  }
}
